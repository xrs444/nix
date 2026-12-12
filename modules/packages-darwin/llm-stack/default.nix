# LLM stack module for Darwin — MLX-lm + LiteLLM + Wyoming voice pipeline.
#
# Owns:
#   - one launchd daemon per served MLX text model (mlx_lm.server per port,
#     resident)
#   - one launchd daemon per served MLX vision model (mlx_vlm.server per
#     port, lazy-loaded — see visionModels)
#   - one launchd daemon per served llama.cpp (GGUF) text model
#     (llama-server per port, resident) — an alternative backend to the MLX
#     models above, added 2026-10-30 (bug-1106 follow-up) after live-testing
#     showed it survives the exact prompt sizes (44K/63K tokens) that
#     reliably crash mlx_lm.server on this hardware (bug-991): llama-server
#     pre-allocates its whole KV cache as one fixed-size buffer at model
#     load (--ctx-size), rather than growing it during prefill the way
#     mlx_lm.server does, so there's no transient-growth term to overrun the
#     Metal ceiling. See llamaCppModels below.
#   - LiteLLM launchd daemon fronting the MLX + llama.cpp ports + upstream
#     cloud tier
#   - Wyoming faster-whisper (STT) and Piper (TTS) launchd daemons
#   - Prometheus node_exporter
#
# Does NOT own:
#   - model weights in the Nix store. Weights live under `modelsDir` (the
#     internal disk by default — bug-528: macOS blocks headless/automated
#     processes, even root, from writing to externally-connected volumes via
#     kTCCServiceSystemPolicyRemovableVolumes, with no scriptable way around
#     it short of disabling SIP or real MDM enrollment, so `modelsVolume`
#     support exists but isn't used on xcog1) and are downloaded at daemon
#     start by a self-healing wrapper pinned to an immutable HuggingFace
#     commit SHA (see .wolf/cerebrum.md Decision Log 2026-08-07: large
#     single-host data stays out of the store so builds/cache/remote
#     builders never carry it).
#   - secrets. sops-nix delivers the LiteLLM master key and DeepSeek API key
#     as files under /run/secrets; wrappers read them into env at exec time
#     (launchd has no file-to-env primitive).
#
# Design notes:
#   - MLX-lm has no single-daemon model registry (unlike Ollama); one launchd
#     unit per served model on a distinct port. LiteLLM routes between them by
#     model name. KeepAlive daemons are always running — launchd cannot do
#     start-on-request without socket activation, which mlx_lm.server does not
#     support (bug-523) — but each is independently resident-by-default
#     (models.<name>.lazy = false) or lazy-loaded within that always-running
#     process (models.<name>.lazy = true, bug-991: mlx_lm.server's own
#     ModelProvider already loads on demand and persists, the same mechanism
#     visionModels below always uses). Residency is a per-model RAM/latency
#     tradeoff made in the host config, not an all-or-nothing module default.
#   - Every daemon that touches modelsDir first waits for the backing volume
#     to be mounted. Writing to /Volumes/<name> before mount would create a
#     plain directory on the internal disk and block the volume from mounting.
#   - Runs as system daemons (launchd.daemons) not user agents, because they
#     must survive user logout and expose network ports. Every daemon runs as
#     the dedicated `_llm` service user (Phase B hardening, plan §S3) rather
#     than root — these parse untrusted network input (LiteLLM's HTTP API,
#     Wyoming's audio protocol) with Python/C++ stacks.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.llm-stack;

  # Shell fragment equivalent to nix-darwin's own `/bin/wait4path /nix/store`
  # guard (see bug-705 below) — inlined into each daemon's own script instead
  # of relying on nix-darwin's auto-generated `/bin/sh -c "wait4path && exec
  # ..."` wrapper, which invokes /bin/sh directly as the posix_spawn target.
  nixStoreGuard = "/bin/wait4path /nix/store";

  # Shell fragment: block until the models volume is mounted (no-op when
  # modelsVolume is null, e.g. models on the boot disk).
  mountGuard =
    lib.optionalString (cfg.modelsVolume != null) ''
      until /sbin/mount | /usr/bin/grep -q " on ${cfg.modelsVolume} "; do
        echo "llm-stack: waiting for ${cfg.modelsVolume} to mount..." >&2
        /bin/sleep 5
      done
    '';

  # Shell fragment: block until a sops-nix secret file exists and is
  # non-empty. sops-install-secrets runs as its own launchd service
  # (org.nixos.sops-install-secrets) with no ordering guarantee relative to
  # other launchd.daemons — on a cold boot, a RunAtLoad daemon that reads a
  # secret can start (and read a missing/empty file) before sops has
  # populated /run/secrets, then run with a broken key for its whole
  # KeepAlive lifetime (bug-555, found live on xcog1 after a reboot).
  secretGuard = file: ''
    until [ -s "${file}" ]; do
      echo "llm-stack: waiting for secret ${file} (sops-install-secrets)..." >&2
      /bin/sleep 2
    done
  '';

  # LiteLLM YAML config generated from the model attrset + upstream tier
  # config (JSON is valid YAML). Secrets arrive via os.environ/ references —
  # no key material in the nix store.
  litellmConfigFile = pkgs.writeText "litellm-config.yaml" (
    builtins.toJSON ({
      model_list =
        # Local MLX-served models
        (lib.mapAttrsToList (name: m: {
          # model_name is the consumer-facing alias LiteLLM routes on
          # (picks which api_base/port to hit). The forwarded litellm_params
          # `model` value is deliberately NOT this name for an eagerly-loaded
          # (non-lazy) model: mlx_lm.server only recognizes the literal
          # string "default_model" for its single CLI-`--model`-loaded model
          # (its _model_map has no other alias) — any other value falls
          # through and mlx_lm.server tries to fetch it fresh from
          # HuggingFace as a bare repo id (bug-530, found live: it attempted
          # "https://huggingface.co/api/models/qwen3-30b-a3b/...").
          #
          # For a `lazy = true` model (bug-991 follow-up), mkMlxDaemon omits
          # --model entirely, so "default_model" maps to nothing and would
          # hit the same bug-530 failure the OTHER way. Forward the exact
          # on-disk path instead (${cfg.modelsDir}/<name>) — confirmed live
          # by reading mlx_lm/server.py: ModelProvider.load() does
          # `self._model_map.get(model_path, model_path)`, i.e. any string
          # not in the map (which only has "default_model") is used AS the
          # load path directly. This is the exact same mechanism the vision
          # daemons below already rely on for their own lazy loading.
          model_name = name;
          litellm_params = {
            model =
              if m.lazy then "openai/${cfg.modelsDir}/${name}" else "openai/default_model";
            api_base = "http://127.0.0.1:${toString m.port}/v1";
            api_key = "not-used";
            # additional_drop_params, not litellm_settings.drop_params
            # (bug-1144 follow-up, 2026-11-11): hermes-agent's provider:custom
            # path unconditionally emits a top-level reasoning_effort on
            # every request since v0.21.5 (upstream NousResearch/hermes-agent
            # issue #72649, confirmed against our own exact setup — LiteLLM
            # 1.86.0 fronting a local model, same error text, same version
            # boundary). litellm_settings.drop_params = true (below) was
            # already set and does NOT stop this — matches known open litellm
            # bugs (BerriAI/litellm #5501, #16090, #19700) where the global
            # proxy-level flag doesn't reliably reach this exact
            # get_optional_params/_check_valid_arg call path. The per-model
            # additional_drop_params key is a different, more specific code
            # path that the issue thread confirmed live (0 failures across
            # 270 real requests after setting it, versus 400s on every
            # request without it) — mirror that exact fix here.
            additional_drop_params = [ "reasoning_effort" ];
          };
        } // lib.optionalAttrs (m.maxInputTokens != null) {
          model_info.max_input_tokens = m.maxInputTokens;
        }) cfg.models)
        # Local MLX-served vision models. Unlike mlx_lm.server above,
        # mlx_vlm.server does NOT special-case a literal "default_model" — it
        # keys its model cache on whatever `model` string arrives and swaps
        # models on a mismatch (loading fresh from HF if the string isn't a
        # local path it already has). Forwarding "openai/default_model" here
        # would hit the bug-530 failure in a new place (mlx_vlm trying to
        # fetch "default_model" from HuggingFace); omitting `model` entirely
        # falls through to mlx_vlm's own default,
        # "mlx-community/nanoLLaVA-1.5-8bit", silently loading the wrong
        # model. Forwarding the exact on-disk directory the daemon downloads
        # into (${cfg.modelsDir}/<name>) makes the request-time cache key
        # match the local weights exactly, so it never touches HF at request
        # time. Do NOT "simplify" this to match the mlx_lm entries above —
        # they are deliberately different because the two servers' model
        # resolution behaves differently.
        ++ (lib.mapAttrsToList (name: m: {
          model_name = name;
          litellm_params = {
            model = "openai/${cfg.modelsDir}/${name}";
            api_base = "http://127.0.0.1:${toString m.port}/v1";
            api_key = "not-used";
            # See additional_drop_params comment on the MLX text models above
            # (bug-1144 follow-up) — same hermes-agent behavior, same fix.
            additional_drop_params = [ "reasoning_effort" ];
          };
        }) cfg.visionModels)
        # Local llama.cpp-served models (added 2026-10-30, bug-1106
        # follow-up). Unlike mlx_lm.server, llama-server is a genuinely
        # single-model-per-process server with no model-name registry to
        # match against — its OpenAI-compatible endpoint accepts any string
        # in the request's `model` field without validating it (there is
        # nothing else it could possibly serve). That means none of the
        # mlx_lm "default_model" sentinel/bug-530 handling above applies
        # here: forwarding the model's own litellm `model_name` straight
        # through is safe and simplest.
        ++ (lib.mapAttrsToList (name: m: {
          model_name = name;
          litellm_params = {
            model = "openai/${name}";
            api_base = "http://127.0.0.1:${toString m.port}/v1";
            api_key = "not-used";
            # See additional_drop_params comment on the MLX text models above
            # (bug-1144 follow-up) — same hermes-agent behavior, same fix.
            # This is the entry actually hit live by qwen3-30b-a3b today.
            additional_drop_params = [ "reasoning_effort" ];
          };
        }) cfg.llamaCppModels)
        # Cloud fallback tier (DeepSeek) — key injected via env at exec time
        ++ lib.optional cfg.cloudTier.enable {
          model_name = cfg.cloudTier.modelName;
          litellm_params = {
            model = cfg.cloudTier.upstreamModel;
            api_base = cfg.cloudTier.apiBase;
            api_key = "os.environ/DEEPSEEK_API_KEY";
          };
        };

      general_settings = {
        # Reject unauthenticated requests — consumers present this as a
        # Bearer token. Without a DB there are no per-consumer virtual keys;
        # one household master key is the accepted tier (plan §S1).
        master_key = "os.environ/LITELLM_MASTER_KEY";
        telemetry = false;
        store_model_in_db = false;
        # Without this, LiteLLM's auth path still probes for a Postgres
        # connection on every request (even master-key-only requests) and
        # fails closed with "No connected db" when none exists — bug-529,
        # found live on xcog1's first end-to-end test. We deliberately run
        # DB-less (store_model_in_db = false, single household master key,
        # no per-consumer virtual keys) so this must be explicit.
        allow_requests_on_db_unavailable = true;
      };
      litellm_settings = {
        set_verbose = false;
        json_logs = true;
        # bug-991 (2026-09-22): confirmed via this same file that neither
        # request_timeout nor num_retries nor fallbacks were ever set, so a
        # crashed local-MLX request always surfaced as an immediate 500 with
        # zero server-side cushion — cloudTier's DeepSeek entry is a
        # separately-named model a client must explicitly request, NOT an
        # automatic fallback for a failed local one (confirmed: no
        # `fallbacks` config exists anywhere in this file). A retry here
        # gives a request one more shot after launchd's KeepAlive has
        # already respawned the crashed daemon (ThrottleInterval=30 in
        # mkMlxDaemon, so the daemon is back within ~30s) instead of
        # surfacing the crash to the caller immediately. Independent of
        # actually fixing the OOM — softens how bad a residual crash looks.
        # bug-991 fifth follow-up (2026-10-02): 2 was never enough on its
        # own — see litellmRetryAfterSeconds below for why the default
        # backoff timing made these retries close to useless against a
        # crash/respawn cycle specifically. Bumped to 3 for a bit more
        # margin once the backoff floor actually gives retries a real
        # chance to land.
        num_retries = 3;
        # drop_params (2026-10-30, cosmetic): hermes-agent's auxiliary
        # title-generation call sends `reasoning_effort` on every request
        # regardless of backend; mlx_lm.server's OpenAI-compat surface (routed
        # here as litellm_provider "openai") doesn't accept it, so every one
        # of those calls logged a litellm.UnsupportedParamsError before
        # hermes's own client silently retried without the param (confirmed
        # live in hermes-t's agent.log — functionally harmless, pure log
        # noise). This is exactly the scenario LiteLLM's own docs name
        # drop_params for: silently strip params a backend doesn't support
        # instead of erroring, rather than every caller needing its own
        # retry-without-it fallback.
        drop_params = true;
      };
    } // lib.optionalAttrs
      (lib.any (m: m.maxInputTokens != null) (lib.attrValues cfg.models)
        || cfg.litellmRetryAfterSeconds != null
        || cfg.cloudTier.contextWindowFallbackFor != [ ])
      {
        router_settings =
          # Only enable_pre_call_checks actually enforces model_info's
          # max_input_tokens (see the maxInputTokens option doc above) —
          # omit when no model sets it, so an unused feature isn't silently
          # turned on for every deployment.
          lib.optionalAttrs (lib.any (m: m.maxInputTokens != null) (lib.attrValues cfg.models)) {
            enable_pre_call_checks = true;
          }
          // lib.optionalAttrs (cfg.litellmRetryAfterSeconds != null) {
            retry_after = cfg.litellmRetryAfterSeconds;
          }
          // lib.optionalAttrs (cfg.cloudTier.contextWindowFallbackFor != [ ]) {
            context_window_fallbacks = map (m: {
              ${m} = [ cfg.cloudTier.modelName ];
            }) cfg.cloudTier.contextWindowFallbackFor;
          };
      })
  );

  # launchd daemon for a single mlx_lm.server serving one model. The wrapper
  # downloads the pinned revision into modelsDir on first start (or after a
  # revision bump) and is a fast no-op otherwise. KeepAlive + ThrottleInterval
  # make an interrupted download self-retry without hammering HuggingFace.
  mkMlxDaemon = modelName: m:
    let
      # bug-991: mlx_lm.server has no CLI flag to lower its own Metal wired-
      # memory ceiling (it unconditionally claims device_info()'s
      # max_recommended_working_set_size — sized for one process owning the
      # whole machine — regardless of other resident daemons), but it DOES
      # expose flags to bound the actual runaway growth vector: an unbounded
      # multi-conversation prompt/KV cache plus unthrottled prefill/decode
      # concurrency. Only set per-model via host config; null here means
      # "omit the flag, use mlx_lm.server's own default" (unchanged behavior).
      extraArgs = lib.concatStringsSep " " (
        lib.optional (m.promptCacheBytes != null) "--prompt-cache-bytes ${m.promptCacheBytes}"
        ++ lib.optional (m.promptCacheSize != null) "--prompt-cache-size ${toString m.promptCacheSize}"
        ++ lib.optional (m.promptConcurrency != null) "--prompt-concurrency ${toString m.promptConcurrency}"
        ++ lib.optional (m.decodeConcurrency != null) "--decode-concurrency ${toString m.decodeConcurrency}"
        ++ lib.optional (m.prefillStepSize != null) "--prefill-step-size ${toString m.prefillStepSize}"
      );
    in
    {
      name = "mlx-lm-${modelName}";
      value = {
        serviceConfig = {
          Label = "net.xrs444.mlx-lm-${modelName}";
          # bug-989 (2026-09-21) reverses bug-705's direct-ProgramArguments fix:
          # after a UPS-triggered unclean shutdown/reboot, every daemon in this
          # module started failing every boot with `last exit code = 78:
          # EX_CONFIG`, deterministically, with the exact wrapper script (an
          # ad-hoc/linker-signed, non-Apple-signed Mach-O-independent
          # #!/nix/store/.../bash script) as ProgramArguments[0]. Exhaustively
          # ruled out first: resource exhaustion, a wedged launchd, a corrupted
          # Gatekeeper ExecPolicy DB (rebuilt it — no change), a stale `_llm`
          # UserName reference (plists confirmed root-owned, no UserName key),
          # BTM disallowed (`sfltool dumpbtm` showed `allowed` for every one of
          # these jobs), missing/broken log dirs, and XProtect BehaviorService
          # "bastion violation" log lines (confirmed via research to be
          # non-blocking telemetry). The actual, confirmed-live fix: put
          # `/bin/sh` (Apple-signed) back as the literal ProgramArguments[0]
          # spawn target, reaching the real ad-hoc-signed script only via
          # `exec` from inside it. This does NOT reintroduce bug-705's original
          # problem — that was `/bin/sh` denied via LWCR specifically for a
          # non-root `UserName` daemon on the xpcproxy path; these daemons are
          # root-owned with no `UserName` set. Whatever changed appears to
          # require the *direct* spawn target to be Apple-signed, independent
          # of bug-705's UserName-scoped mechanism. Root cause of what flipped
          # after this particular reboot (vs. weeks of this exact ad-hoc-signed
          # direct-binary setup working fine before it) is still not fully
          # confirmed — flagged as a real gap, not silently worked around.
          ProgramArguments = [
            "/bin/sh"
            "-c"
            "exec ${pkgs.writeShellScript "mlx-lm-${modelName}" ''
              set -euo pipefail
              ${nixStoreGuard}
              ${mountGuard}
              dir="${cfg.modelsDir}/${modelName}"
              if [ ! -f "$dir/.revision" ] || [ "$(/bin/cat "$dir/.revision")" != "${m.revision}" ]; then
                echo "llm-stack: fetching ${m.repo} @ ${m.revision}" >&2
                /bin/rm -rf "$dir"
                export HF_HOME="${cfg.modelsDir}/.hf-cache"
                export HF_HUB_DISABLE_TELEMETRY=1
                ${cfg.hfPackage}/bin/hf download ${m.repo} --revision ${m.revision} --local-dir "$dir"
                printf '%s' "${m.revision}" > "$dir/.revision"
              fi
              exec ${cfg.mlxLmPackage}/bin/mlx_lm.server ${lib.optionalString (!m.lazy) ''--model "$dir"''} --host 127.0.0.1 --port ${toString m.port} ${extraArgs}
            ''}"
          ];
          # Always world-traversable — daemons otherwise inherit whatever cwd
          # they were spawned from (bug-703: httpx→rich calls os.getcwd() at
          # import time, unconditionally, and crashes with EX_CONFIG if _llm
          # can't traverse into it).
          WorkingDirectory = "/";
          # bug-704: _llm's real home (not /var/empty) for HF/tiktoken/rich
          # caches that assume a writable $HOME.
          EnvironmentVariables = {
            HOME = "/var/lib/llm-stack";
          };
          KeepAlive = true;
          RunAtLoad = true;
          ThrottleInterval = 30;
          StandardErrorPath = "/var/log/llm-stack/mlx-lm-${modelName}.stderr";
          StandardOutPath = "/var/log/llm-stack/mlx-lm-${modelName}.stdout";
          ProcessType = "Adaptive"; # macOS scheduler hint: not a background-only task
        };
      };
  };

  # launchd daemon for a single mlx_vlm.server serving one vision model.
  # Near-identical to mkMlxDaemon above (same download wrapper, same
  # bug-703/704/705 workarounds) with one deliberate difference: no `--model`
  # flag. mlx_vlm.server starts with nothing loaded and loads a model lazily
  # on its first request (keyed on the incoming `model` string — see the
  # litellmConfigFile comment above for why that string must be the on-disk
  # path). That makes this genuinely on-demand: near-zero RAM at idle, cost
  # paid only on first use after a restart. KeepAlive still applies so a
  # crashed/unloaded server relaunches, not so the model stays resident.
  mkMlxVlmDaemon = modelName: m: {
    name = "mlx-vlm-${modelName}";
    value = {
      serviceConfig = {
        Label = "net.xrs444.mlx-vlm-${modelName}";
        # bug-989: /bin/sh back as ProgramArguments[0] — see mkMlxDaemon above.
        ProgramArguments = [
          "/bin/sh"
          "-c"
          "exec ${pkgs.writeShellScript "mlx-vlm-${modelName}" ''
            set -euo pipefail
            ${nixStoreGuard}
            ${mountGuard}
            dir="${cfg.modelsDir}/${modelName}"
            if [ ! -f "$dir/.revision" ] || [ "$(/bin/cat "$dir/.revision")" != "${m.revision}" ]; then
              echo "llm-stack: fetching ${m.repo} @ ${m.revision}" >&2
              /bin/rm -rf "$dir"
              export HF_HOME="${cfg.modelsDir}/.hf-cache"
              export HF_HUB_DISABLE_TELEMETRY=1
              ${cfg.hfPackage}/bin/hf download ${m.repo} --revision ${m.revision} --local-dir "$dir"
              printf '%s' "${m.revision}" > "$dir/.revision"
            fi
            exec ${cfg.mlxVlmPackage}/bin/mlx_vlm.server --host 127.0.0.1 --port ${toString m.port}
          ''}"
        ];
        # Same bug-703/704 rationale as mkMlxDaemon: always world-traversable
        # cwd, and a real writable $HOME for HF/tiktoken/rich caches.
        WorkingDirectory = "/";
        EnvironmentVariables = {
          HOME = "/var/lib/llm-stack";
        };
        KeepAlive = true;
        RunAtLoad = true;
        ThrottleInterval = 30;
        StandardErrorPath = "/var/log/llm-stack/mlx-vlm-${modelName}.stderr";
        StandardOutPath = "/var/log/llm-stack/mlx-vlm-${modelName}.stdout";
        ProcessType = "Adaptive";
      };
    };
  };

  # launchd daemon for a single llama-server (llama.cpp) serving one GGUF
  # model. Added 2026-10-30 (bug-1106 follow-up) as an alternative backend
  # to mkMlxDaemon above. Two deliberate differences from the MLX download
  # wrapper: (1) a GGUF HF repo typically hosts many quantizations of the
  # same model as separate files (e.g. Q4_K_M, Q8_0, ...) at many GB each —
  # downloading the whole repo the way mkMlxDaemon does would be wasteful,
  # so this passes the exact filename positionally to `hf download` (live-
  # verified via `hf download --help`: `hf download REPO [FILENAMES]...`
  # downloads only the named file(s), not the full repo). (2) llama-server
  # itself gets `-m` pointed at that one file directly, not a directory.
  mkLlamaCppDaemon = modelName: m:
    let
      # Extra downloaded files (split-GGUF shards 2..N, mmproj) are fetched
      # in the same `hf download` call as `file` — llama-server is pointed
      # at the first shard and finds its siblings in the same directory.
      downloadFiles = [ m.file ] ++ m.extraFiles ++ lib.optional (m.mmprojFile != null) m.mmprojFile;
      extraArgs = lib.concatStringsSep " " (
        lib.optional (m.ubatchSize != null) "-ub ${toString m.ubatchSize}"
        ++ lib.optional (m.mmprojFile != null) ''--mmproj "$dir/${m.mmprojFile}"''
        ++ map lib.escapeShellArg m.extraArgs
      );
      llamaServer = "${if m.package != null then m.package else cfg.llamaCppPackage}/bin/llama-server";
    in
    {
      name = "llama-cpp-${modelName}";
      value = {
        serviceConfig = {
          Label = "net.xrs444.llama-cpp-${modelName}";
          # bug-989: /bin/sh back as ProgramArguments[0] — see mkMlxDaemon's
          # comment above for the full incident this works around.
          ProgramArguments = [
            "/bin/sh"
            "-c"
            "exec ${pkgs.writeShellScript "llama-cpp-${modelName}" ''
              set -euo pipefail
              ${nixStoreGuard}
              ${mountGuard}
              dir="${cfg.modelsDir}/${modelName}"
              file="$dir/${m.file}"
              if [ ! -f "$dir/.revision" ] || [ "$(/bin/cat "$dir/.revision")" != "${m.revision}" ]; then
                echo "llm-stack: fetching ${m.repo}/${m.file} @ ${m.revision}" >&2
                /bin/rm -rf "$dir"
                /bin/mkdir -p "$dir"
                export HF_HOME="${cfg.modelsDir}/.hf-cache"
                export HF_HUB_DISABLE_TELEMETRY=1
                ${cfg.hfPackage}/bin/hf download ${m.repo} ${lib.concatStringsSep " " downloadFiles} --revision ${m.revision} --local-dir "$dir"
                printf '%s' "${m.revision}" > "$dir/.revision"
              fi
              # --metrics (bug-1154 follow-up, 2026-11-14): exposes
              # llama-server's own Prometheus-format /metrics endpoint —
              # disabled by default upstream. Loopback-only (--host
              # 127.0.0.1), so this adds no new LAN-reachable surface; the
              # metricsScrapeScript daemon below reads it locally and
              # republishes via node_exporter's textfile collector, which IS
              # already LAN-scraped. Added specifically for
              # llamacpp:requests_processing/requests_deferred — found live
              # that a single large prompt can occupy the lone --parallel
              # slot for minutes with every other caller queued behind it
              # and zero visibility from outside (a busy queue and an
              # actually-wedged daemon looked identical from the monitoring
              # side until this).
              exec ${llamaServer} -m "$file" --host 127.0.0.1 --port ${toString m.port} -c ${toString m.contextSize} -ngl ${toString m.gpuLayers} --parallel ${toString m.parallel} --metrics ${extraArgs}
            ''}"
          ];
          WorkingDirectory = "/";
          EnvironmentVariables = {
            HOME = "/var/lib/llm-stack";
          };
          KeepAlive = true;
          RunAtLoad = true;
          ThrottleInterval = 30;
          StandardErrorPath = "/var/log/llm-stack/llama-cpp-${modelName}.stderr";
          StandardOutPath = "/var/log/llm-stack/llama-cpp-${modelName}.stdout";
          ProcessType = "Adaptive";
        };
      };
  };

  # Periodic scraper (bug-1154 follow-up, 2026-11-14): pulls each
  # llama-server's loopback-only /metrics into node_exporter's textfile
  # collector. One shared script/daemon for all llamaCppModels rather than
  # one per model — there's no per-model tuning here, just a repo/port loop.
  # `curl -f` + a temp-file-then-rename means a failed scrape (daemon
  # mid-restart) leaves the last-good file in place rather than clobbering
  # it with an error body; node_exporter's own `node_textfile_mtime_seconds`
  # then makes a stuck/stale scrape independently visible too.
  metricsScrapeScript = pkgs.writeShellScript "llm-stack-metrics-scrape" (
    ''
      # Deliberately no -e (unlike every other script in this module): one
      # model's curl failing should not stop the rest from being scraped.
      set -uo pipefail
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (name: m: ''
        ${pkgs.curl}/bin/curl -sf -m 5 http://127.0.0.1:${toString m.port}/metrics \
          -o ${cfg.exporters.textfileCollectorDir}/llama-cpp-${name}.prom.tmp \
          && /bin/mv ${cfg.exporters.textfileCollectorDir}/llama-cpp-${name}.prom.tmp ${cfg.exporters.textfileCollectorDir}/llama-cpp-${name}.prom
      '') cfg.llamaCppModels
    )
  );
in

{
  options.services.llm-stack = with lib; {
    enable = mkEnableOption "MLX + LiteLLM + Wyoming voice pipeline for family agent";

    modelsDir = mkOption {
      type = types.str;
      default = "/var/models";
      description = ''
        Filesystem root for model weights (MLX models, whisper/piper caches).
        Deliberately NOT a Nix store path — weights are host-local data.
        Defaults to the internal disk: bug-528 found that macOS's
        kTCCServiceSystemPolicyRemovableVolumes blocks headless/automated
        writes (even as root) to externally-connected volumes with no
        scriptable workaround, so an external `modelsVolume` isn't viable
        for an unattended host without either disabling SIP or real MDM
        enrollment. Left configurable in case a future host's storage layout
        differs (e.g. genuinely internal-only expansion storage).
      '';
    };

    modelsVolume = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/Volumes/xcog1-models";
      description = ''
        Mount point backing modelsDir, if it lives on a separate volume.
        Daemons wait for this mount before touching modelsDir, preventing the
        macOS trap of writing to an unmounted /Volumes path (which creates a
        plain directory on the boot disk and blocks the real mount). NOTE:
        this does not help with EXTERNALLY-connected (USB/Thunderbolt)
        volumes specifically — see modelsDir's description (bug-528).
      '';
    };

    # ── MLX inference ──────────────────────────────────────────────────────

    mlxLmPackage = mkOption {
      type = types.package;
      default = pkgs.python3.withPackages (ps: [ ps.mlx-lm ]);
      description = "Python environment providing the mlx_lm.server entrypoint.";
    };

    hfPackage = mkOption {
      type = types.package;
      default = pkgs.python3.withPackages (ps: [ ps.huggingface-hub ]);
      description = "Python environment providing the `hf` download CLI.";
    };

    models = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            repo = mkOption {
              type = types.str;
              example = "mlx-community/Qwen3-14B-4bit";
              description = "HuggingFace repo path (org/name). Verify existence via the HF API before pinning.";
            };
            revision = mkOption {
              type = types.str;
              description = "Immutable HF commit SHA. Never a branch name — the wrapper re-downloads on change.";
            };
            port = mkOption {
              type = types.port;
              description = "Localhost port for this model's mlx_lm.server.";
            };
            lazy = mkOption {
              type = types.bool;
              default = false;
              description = ''
                bug-991 follow-up (2026-09-21): if true, mkMlxDaemon omits
                --model entirely (same trick as visionModels below) — the
                daemon starts with nothing loaded and loads on the first
                request that names it (mlx_lm.server's own ModelProvider is
                already a "load on demand, persist" design; confirmed live
                by reading mlx_lm/server.py). Weights still get downloaded
                to modelsDir at daemon start either way, only whether
                they're loaded into memory changes. Set true to recover this
                model's static RAM footprint as headroom for OTHER resident
                daemons: on xcog1, keeping both qwen3-14b and qwen3-30b-a3b
                permanently resident left too little slack for a single
                large-context request on the 30B model to avoid a real
                Metal OOM (bug-991), even after bounding its own prompt
                cache/concurrency — freeing 14b's ~7.8GB fixed footprint
                trades a few seconds of cold-load latency on 14b's first
                request after an idle period for that headroom back.
              '';
            };
            promptCacheBytes = mkOption {
              type = types.nullOr types.str;
              default = null;
              example = "8G";
              description = ''
                Passed as mlx_lm.server's `--prompt-cache-bytes` (accepts
                "<N>", "<N>M"/"MB", or "<N>G"/"GB"). Bounds total KV-cache
                memory across all cached conversations; unset leaves it
                unbounded (mlx_lm.server's own default — bug-991: this let a
                resident model's cache grow without limit under concurrent
                multi-conversation traffic until the process hit a real
                Metal OOM).
              '';
            };
            promptCacheSize = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              description = ''
                Passed as mlx_lm.server's `--prompt-cache-size`: max number
                of distinct conversation KV caches held at once (its own
                default is 10). Unset leaves the mlx_lm.server default.
              '';
            };
            promptConcurrency = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              description = ''
                Passed as mlx_lm.server's `--prompt-concurrency`: how many
                prompts it will prefill in parallel when batchable (its own
                default is 8). Unset leaves the mlx_lm.server default.
              '';
            };
            decodeConcurrency = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              description = ''
                Passed as mlx_lm.server's `--decode-concurrency`: how many
                requests it will decode in parallel when batchable (its own
                default is 32). Unset leaves the mlx_lm.server default.
              '';
            };
            prefillStepSize = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              example = 512;
              description = ''
                Passed as mlx_lm.server's `--prefill-step-size` (its own
                default is 2048): tokens processed per prefill chunk.
                bug-991 refinement (2026-09-28): confirmed by reading
                mlx_lm/server.py that --prompt-cache-bytes/--prompt-cache-size
                bound only the RETAINED KV cache, sampled once at request
                insert time before prefill runs — they do nothing for the
                TRANSIENT working memory (attention score matrices,
                activations) a single large prefill needs while actively
                computing. This is the only exposed knob that bounds that
                transient term. Unset leaves the mlx_lm.server default.
              '';
            };
            maxInputTokens = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              description = ''
                Emitted as this model's `model_info.max_input_tokens` in
                litellmConfigFile, and only enforced because setting it also
                turns on `router_settings.enable_pre_call_checks` (LiteLLM
                gates the check on that flag — the field alone is inert
                metadata). An oversized request is rejected with a clean
                ContextWindowExceededError (400) instead of ever reaching the
                daemon; litellm_settings.num_retries does NOT retry it (that
                error subclasses BadRequestError). Unset leaves requests
                unbounded.
              '';
            };
          };
        }
      );
      default = { };
      description = ''
        MLX models to serve, one resident mlx_lm.server launchd daemon each.
        Which models to include is a host-level RAM decision (all are pinned
        resident; launchd cannot start-on-request — bug-523).
      '';
    };

    # ── MLX vision inference ────────────────────────────────────────────────

    mlxVlmPackage = mkOption {
      type = types.package;
      default = pkgs.python3.withPackages (ps: [ ps.mlx-vlm ps.torch ps.torchvision ]);
      description = ''
        Python environment providing the mlx_vlm.server entrypoint. Kept as a
        separate python env from mlxLmPackage — mlx-vlm pins its own
        transformers/mlx version floors, and a future pin conflict here
        shouldn't be able to break the working text-model daemons.

        torch/torchvision are NOT used for inference (mlx-vlm runs entirely
        on MLX) — they're here because transformers' AutoProcessor
        unconditionally imports a torch-requiring video-processor module for
        any Qwen-VL-family model, regardless of which specific model is
        loaded (bug-886). Don't remove these thinking they're dead weight.
      '';
    };

    visionModels = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            repo = mkOption {
              type = types.str;
              example = "mlx-community/Qwen2.5-VL-7B-Instruct-4bit";
              description = "HuggingFace repo path (org/name). Verify existence via the HF API before pinning.";
            };
            revision = mkOption {
              type = types.str;
              description = "Immutable HF commit SHA. Never a branch name — the wrapper re-downloads on change.";
            };
            port = mkOption {
              type = types.port;
              description = "Localhost port for this model's mlx_vlm.server.";
            };
          };
        }
      );
      default = { };
      description = ''
        Vision-capable MLX models to serve, one mlx_vlm.server launchd
        daemon each. Unlike `models` above, these are deliberately NOT kept
        resident — the daemon starts with no model loaded and loads lazily on
        first request (bug-523 still applies: launchd itself can't do
        start-on-request, but mlx_vlm.server's own lazy-load makes an
        always-running daemon cost near-zero RAM at idle, which is the right
        tradeoff for occasional-use vision workloads like AI-tagging tools).
      '';
    };

    # ── llama.cpp inference ─────────────────────────────────────────────────
    # Added 2026-10-30 (bug-1106 follow-up): an alternative backend to the
    # MLX models above, for the same GGUF-format quantized model files
    # llama.cpp's wider ecosystem publishes. See mkLlamaCppDaemon's own
    # comment for why this exists and what was live-tested before adding it.

    llamaCppPackage = mkOption {
      type = types.package;
      default = pkgs.llama-cpp;
      description = ''
        Package providing the llama-server entrypoint. nixpkgs builds this
        with Metal GPU support on by default for Darwin
        (metalSupport = stdenv.hostPlatform.isDarwin in nixpkgs' own
        pkgs/by-name/ll/llama-cpp/package.nix) — no overlay needed, unlike
        mlx's MLX_BUILD_METAL overlay in this host's own config.
      '';
    };

    llamaCppModels = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            repo = mkOption {
              type = types.str;
              example = "unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF";
              description = ''
                HuggingFace repo path (org/name) hosting the GGUF file.
                Unlike the MLX `models`/`visionModels` repos above, a GGUF
                repo commonly bundles many quantizations of the same model
                as separate multi-GB files — `file` below picks exactly one.
              '';
            };
            file = mkOption {
              type = types.str;
              example = "Qwen3-30B-A3B-Instruct-2507-Q4_K_M.gguf";
              description = "Exact GGUF filename within `repo` to download (passed positionally to `hf download`, which fetches only the named file).";
            };
            revision = mkOption {
              type = types.str;
              description = "Immutable HF commit SHA. Never a branch name — the wrapper re-downloads on change.";
            };
            port = mkOption {
              type = types.port;
              description = "Localhost port for this model's llama-server.";
            };
            contextSize = mkOption {
              type = types.ints.positive;
              default = 4096;
              description = ''
                Passed as llama-server's `--ctx-size`. With `parallel = 1`
                (the default below), the whole value is pre-allocated as
                ONE fixed-size KV-cache buffer at model load time — unlike
                mlx_lm.server, which grows its KV cache during prefill.
                That fixed-upfront allocation is why llama-server survived
                live tests at 44K/63K-token prompts (2026-10-30) that
                reliably crash mlx_lm.server with a Metal OOM on this same
                hardware (bug-991): there's no transient growth term during
                prefill for the Metal ceiling to catch it mid-request. Only
                raise this to a value actually live-tested at that size —
                pre-allocating a much larger buffer than has been tested
                (e.g. jumping straight to the model's full advertised
                context window) is an unverified extrapolation, not a
                proven-safe one.
              '';
            };
            gpuLayers = mkOption {
              type = types.ints.positive;
              default = 999;
              description = ''
                Passed as llama-server's `-ngl`/`--n-gpu-layers`: number of
                model layers to offload to Metal. 999 offloads every layer
                regardless of the model's real layer count (llama.cpp clamps
                it) — omitting this risks a CPU-only build/run path on some
                setups, which would make an already-slow prefill far worse.
              '';
            };
            parallel = mkOption {
              type = types.ints.positive;
              default = 1;
              description = ''
                Passed as llama-server's `--parallel`: number of concurrent
                request slots, each getting `contextSize / parallel` tokens
                of KV cache. Defaults to 1, matching the full serialization
                bug-991 already forced on the MLX models
                (promptConcurrency = decodeConcurrency = 1) — raising this
                changes what `contextSize` actually buys each request and
                should be live-tested before trusting it, the same way the
                current `contextSize` default here was.
              '';
            };
            ubatchSize = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              example = 512;
              description = ''
                Passed as llama-server's `-ub`/`--ubatch-size` when set
                (its own default is 512): the physical batch size used
                during prefill. Rough llama.cpp analogue of mlx_lm's
                prefillStepSize. Unset leaves llama-server's own default.
              '';
            };
            extraFiles = mkOption {
              type = types.listOf types.str;
              default = [ ];
              example = [ "Model-Q4_K_M-00002-of-00003.gguf" ];
              description = ''
                Additional files from `repo` downloaded alongside `file` —
                the remaining shards of a split GGUF. `file` must be the
                first shard; llama-server locates the others by name in the
                same directory.
              '';
            };
            mmprojFile = mkOption {
              type = types.nullOr types.str;
              default = null;
              example = "mmproj-Model-Q8_0.gguf";
              description = ''
                Vision projector file within `repo`. Downloaded with the
                model and passed as `--mmproj`. Null serves text only.
              '';
            };
            extraArgs = mkOption {
              type = types.listOf types.str;
              default = [ ];
              example = [ "--reasoning" "off" ];
              description = "Extra llama-server arguments, each shell-escaped as one word.";
            };
            package = mkOption {
              type = types.nullOr types.package;
              default = null;
              description = ''
                llama.cpp build for this model only. Null uses
                `llamaCppPackage`. Lets one model run a newer build than the
                rest without overriding pkgs.llama-cpp for everything.
              '';
            };
          };
        }
      );
      default = { };
      description = ''
        GGUF models to serve via llama-server (llama.cpp), one resident
        daemon each — an alternative backend to `models` above. Which
        models to include is a host-level decision; nothing here replaces
        or depends on anything in `models`, so both backends can run the
        same underlying model side by side under different LiteLLM model
        names while one is being validated against the other.
      '';
    };

    # ── LiteLLM router ─────────────────────────────────────────────────────

    litellmPackage = mkOption {
      type = types.package;
      default = pkgs.python3.withPackages (
        ps: [ ps.litellm ps.prisma ] ++ ps.litellm.optional-dependencies.proxy
      );
      description = ''
        Python environment providing the litellm proxy CLI (needs the proxy extras).
        `prisma` is included even though this deployment runs DB-less
        (store_model_in_db = false, no Postgres) — litellm's own
        user_api_key_auth exception-handling path unconditionally imports it
        to check whether an auth failure was caused by a database connection
        problem. Without it installed, that check itself crashes with
        ModuleNotFoundError, masking the REAL underlying auth exception
        behind a generic unhandled-exception 500 — confirmed live via
        litellm.stdout's uvicorn.error traceback (bug-1116 follow-up,
        2026-11-04): the original exception was a real
        litellm.proxy._types.ProxyException from user_api_key_auth, not a
        server crash. This package is never used to actually connect to a
        database.
      '';
    };

    litellmPort = mkOption {
      type = types.port;
      default = 4000;
      description = "Port LiteLLM exposes on the LAN (hermes, HA, and app-to-LLM integrations all point here).";
    };

    litellmRetryAfterSeconds = mkOption {
      type = types.nullOr types.ints.positive;
      default = null;
      example = 15;
      description = ''
        Emitted as router_settings.retry_after (a real litellm.Router
        constructor kwarg, confirmed via proxy_server.py's router_settings
        validation against Router.get_valid_args()). Sets a MINIMUM floor on
        every retry's backoff delay.
        bug-991 fifth follow-up (2026-10-02): with a single deployment per
        model (our exact setup — one local daemon, no replicas), LiteLLM's
        Router does NOT take the instant-retry path (that only applies with
        multiple healthy deployments or fallbacks); it computes real
        exponential backoff via _calculate_retry_after, starting at
        INITIAL_RETRY_DELAY=0.5s and doubling — with num_retries=2 that's
        roughly 1s then 2s, a few seconds total across both retries. A
        crashed local mlx_lm.server daemon takes several seconds to
        multiple tens of seconds to respawn and start serving again
        (launchd KeepAlive + ThrottleInterval=30, plus the time to actually
        reopen its listener) — confirmed live: crash at 22:12:35, still
        down through two default-backoff retries, serving again by
        22:12:48 (13s later). The default backoff was finishing and giving
        up on the caller well before the daemon could possibly be back,
        making retries against THIS failure mode close to useless. Setting
        a floor here that's long enough to span a typical respawn gives a
        retry an actual chance to land after the daemon is back, instead of
        retrying into the same dead window every time. Unset leaves
        LiteLLM's own default (no floor, i.e. the fast backoff above).
      '';
    };

    masterKeyFile = mkOption {
      type = types.str;
      default = "/run/secrets/litellm-master-key";
      description = "File containing the LiteLLM master key (sops-delivered). Read into env at exec time.";
    };

    cloudTier = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Register DeepSeek as `tier: hard` upstream and failure fallback.";
      };
      modelName = mkOption {
        type = types.str;
        default = "deepseek-hard";
        description = "LiteLLM model name that maps to the cloud tier.";
      };
      upstreamModel = mkOption {
        type = types.str;
        default = "deepseek/deepseek-chat";
        description = "LiteLLM provider/model identifier for the cloud upstream.";
      };
      apiBase = mkOption {
        type = types.str;
        default = "https://api.deepseek.com";
      };
      apiKeyFile = mkOption {
        type = types.str;
        default = "/run/secrets/deepseek-api-key";
        description = "File containing the DeepSeek API key (sops-delivered).";
      };
      contextWindowFallbackFor = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "qwen3-30b-a3b" ];
        description = ''
          model_names (from `models`) that should automatically fall back to
          this cloud tier when a request is rejected for exceeding that
          model's own `maxInputTokens`. Emitted as
          `router_settings.context_window_fallbacks`, a real litellm.Router
          feature confirmed by reading router.py directly on xcog1 (1.86.0):
          `_pre_call_checks` raises `litellm.ContextWindowExceededError` when
          every deployment in a model group fails the `max_input_tokens`
          check (single-deployment groups like ours always fail all-of-them
          when oversized), and `context_window_fallbacks` is specifically
          what `async_function_with_fallbacks` checks for on that exact
          exception type to pick a replacement model group — unrelated to
          the generic `fallbacks` list, which only fires on other error
          classes. A model listed here only makes sense alongside its own
          `maxInputTokens` being set below the point where it's actually
          unsafe to run locally (see bug-991's sixth follow-up) — the ceiling
          existing on its own just turns an OOM crash into a clean rejection
          with no reply; pairing it with a cloud fallback here means the
          caller still gets an answer instead of either outcome.
        '';
      };
    };

    # ── Voice pipeline (Wyoming) ───────────────────────────────────────────

    voice = {
      enable = mkEnableOption "Wyoming voice services (faster-whisper STT, Piper TTS)";

      whisper = {
        package = mkOption {
          type = types.package;
          default = pkgs.wyoming-faster-whisper;
          description = "Wyoming faster-whisper package.";
        };
        port = mkOption {
          type = types.port;
          default = 10300;
        };
        model = mkOption {
          type = types.str;
          # CTranslate2 is CPU-only on macOS — turbo keeps voice latency sane
          # at near-identical accuracy for command STT (plan §D6).
          default = "large-v3-turbo";
        };
        language = mkOption {
          type = types.str;
          default = "en";
        };
      };

      piper = {
        package = mkOption {
          type = types.package;
          # withTrain drags in pysilero-vad (broken on darwin: GNU-ld flag) and
          # torch/lightning — inference needs none of it.
          default = pkgs.wyoming-piper.override {
            piper-tts = pkgs.piper-tts.override { withTrain = false; };
          };
          description = "Wyoming Piper TTS package (bundles piper-tts, inference-only; Kokoro upgrade is plan §D7/Phase D).";
        };
        port = mkOption {
          type = types.port;
          default = 10200;
        };
        voice = mkOption {
          type = types.str;
          default = "en_US-lessac-medium";
          description = "Piper voice name; downloaded into modelsDir/piper on first start.";
        };
      };
    };

    # ── Observability exporters ────────────────────────────────────────────

    exporters = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Prometheus node_exporter. (Apple-silicon GPU/ANE exporter is unpackaged — plan §D4, Phase D.)";
      };
      nodeExporterPort = mkOption {
        type = types.port;
        default = 9100;
      };
      textfileCollectorDir = mkOption {
        type = types.str;
        default = "/var/lib/llm-stack/textfile-collector";
        description = ''
          node_exporter's --collector.textfile.directory (bug-1154
          follow-up, 2026-11-14): republishes metrics from loopback-only
          daemons (llama-server's own --metrics endpoint, which never gets
          a LAN-reachable port of its own) onto node_exporter's own,
          already LAN-scraped /metrics endpoint, via the periodic scrape
          script in launchd.daemons below. No new scrape target/
          ServiceMonitor needed on the Prometheus side — node_exporter's
          existing target just gains more series.
        '';
      };
    };
  };

  # ── Implementation ───────────────────────────────────────────────────────

  config = lib.mkIf cfg.enable {
    # nixpkgs 26.11 (and unstable as of 2026-12) marks python3Packages.mlx-vlm
    # 0.4.4 broken with no reason given. Downgrade to a warning so the host
    # evaluates; if the build really fails, CI's darwin build stops the deploy
    # before activation -- then drop the vision models or override mlxVlmPackage.
    nixpkgs.config.problems.handlers.mlx-vlm.broken = "warn";

    # Dedicated service account, reserved but currently UNUSED by any daemon
    # (plan §S3 — attempted, reverted; see bug-702 through bug-705 in
    # buglog.json and the matching cerebrum.md entries for the full
    # investigation). Running these daemons as `_llm` instead of root hit an
    # Apple-documented, unfixable limitation: a LaunchDaemon with a non-root
    # `UserName` runs in a "mixed execution context" (BSD UID/GID switches,
    # but other macOS security-context components — notably Local Network
    # access, which LiteLLM's :4000 listener needs — stay in the root/daemon
    # context), confirmed via Apple DTS on the developer forums, with root
    # explicitly recommended for daemons needing local network access. Every
    # daemon in this module was reverted to running as root. Left defined
    # (rather than removed) because nix-darwin hard-errors an activation that
    # tries to delete/modify an existing account's core attributes — safer
    # to leave uid/gid 442 permanently reserved and dormant than risk another
    # failed switch. Revisit only if Apple changes this behavior upstream.
    # Fixed uid/gid 442: the gap between macOS's own last system account
    # (`_oahd`, 441) and the first human account (`xrs444`, 501) on xcog1,
    # confirmed free via `dscl . -list /Users UniqueID` before picking it.
    # `knownUsers`/`knownGroups` are required by nix-darwin before it's
    # allowed to manage a user/group via dscl.
    users.knownUsers = [ "_llm" ];
    users.knownGroups = [ "_llm" ];
    users.groups._llm = {
      gid = 442;
      description = "LLM stack service group (MLX/LiteLLM/Wyoming daemons)";
    };
    users.users._llm = {
      uid = 442;
      gid = 442;
      # /var/empty (bug-704): nix-darwin refuses to change an EXISTING
      # user's home directory declaratively ("nix-darwin does not support
      # changing the home directory of existing users" — hard-errors the
      # whole activation rather than applying it), so this can't be fixed by
      # changing the account's registered home. Instead, every Python-based
      # daemon below sets EnvironmentVariables.HOME explicitly to a real
      # writable directory — Python's os.path.expanduser (and most ML
      # libraries' cache-path resolution: rich, huggingface_hub/tiktoken-
      # adjacent code in mlx-lm and the Wyoming daemons) reads the $HOME env
      # var first, before ever consulting the account's actual dscl home, so
      # this is sufficient without needing to touch this attribute.
      home = "/var/empty";
      shell = "/usr/bin/false";
      description = "LLM stack service user (MLX/LiteLLM/Wyoming daemons)";
    };

    # Log directory for all daemons in this module. modelsDir is only
    # created here when it's NOT on a separate mounted volume — touching the
    # path before an external volume mounts would shadow the mount point
    # (see modelsVolume). When modelsVolume is null (bug-528: external
    # volumes are TCC-blocked for headless writes, so this is the common
    # case), each daemon's own `mkdir -p`/`parents=True` would create it
    # anyway, but doing it once here up front is cheaper and keeps ownership
    # consistent from the start. Owned by `_llm` (not root:wheel) since every
    # daemon writing here now runs as `_llm` (§S3).
    #
    # MUST be wired into `postActivation`, not a made-up custom key
    # (bug-702): nix-darwin's actual activation script
    # (modules/system/activation-scripts.nix `system.activationScripts.script.text`)
    # hardcodes an explicit list of ~24 named slots it interpolates
    # (preActivation, checks, createRun, extraActivation, groups, users,
    # applications, pam, patches, openssh, etc, defaults, userDefaults,
    # launchd, userLaunchd, nix-daemon, time, networking, power, keyboard,
    # fonts, nvram, homebrew, postActivation) — any OTHER attribute name
    # under `system.activationScripts.<name>` evaluates fine (the option
    # type is an open attrsOf) but is silently never executed, since nothing
    # in the master script references it. `postActivation` is the correct
    # hook here: it runs dead last (after `users`, so `_llm` exists for the
    # chown to succeed, and after `launchd`, so even the daemons' very first
    # KeepAlive load attempt — which may still race ahead of this fix within
    # the same switch — gets corrected permissions in place well before the
    # ThrottleInterval retry).
    system.activationScripts.postActivation.text = ''
      /bin/mkdir -p /var/log/llm-stack
      /usr/sbin/chown root:wheel /var/log/llm-stack
      /bin/chmod 755 /var/log/llm-stack
      /bin/mkdir -p /var/lib/llm-stack
      /usr/sbin/chown root:wheel /var/lib/llm-stack
      /bin/chmod 755 /var/lib/llm-stack
      /bin/mkdir -p ${cfg.exporters.textfileCollectorDir}
      /usr/sbin/chown root:wheel ${cfg.exporters.textfileCollectorDir}
      /bin/chmod 755 ${cfg.exporters.textfileCollectorDir}
    ''
    + lib.optionalString (cfg.modelsVolume == null) ''
      /bin/mkdir -p ${cfg.modelsDir}
      /usr/sbin/chown root:wheel ${cfg.modelsDir}
      /bin/chmod 755 ${cfg.modelsDir}
    '';

    # Rotate daemon logs: 10MB per file, 5 bzip2'd archives (G = glob entry).
    environment.etc."newsyslog.d/llm-stack.conf".text = ''
      # logfilename                      mode count size(KB) when flags
      /var/log/llm-stack/*.stdout        644  5     10240    *    GJ
      /var/log/llm-stack/*.stderr        644  5     10240    *    GJ
    '';

    launchd.daemons = lib.mkMerge [
      # One daemon per MLX-served model.
      (lib.listToAttrs (lib.mapAttrsToList mkMlxDaemon cfg.models))

      # One daemon per MLX-served vision model (lazy-loaded, see visionModels).
      (lib.listToAttrs (lib.mapAttrsToList mkMlxVlmDaemon cfg.visionModels))

      # One daemon per llama.cpp-served (GGUF) model.
      (lib.listToAttrs (lib.mapAttrsToList mkLlamaCppDaemon cfg.llamaCppModels))

      # LiteLLM router — launchd has no ordering primitives; LiteLLM retries
      # its upstream connections by default, so model daemons may come up
      # after it. KeepAlive so it survives model daemon restarts.
      {
        litellm = {
          serviceConfig = {
            Label = "net.xrs444.litellm";
            # bug-989: /bin/sh back as ProgramArguments[0] — see mkMlxDaemon's
            # comment above for the full incident (bug-705's direct-binary
            # fix started failing every boot with EX_CONFIG 78 after a
            # UPS-triggered unclean shutdown; this does not reintroduce
            # bug-705's UserName-scoped LWCR problem since these are
            # root-owned daemons with no UserName set).
            ProgramArguments = [
              "/bin/sh"
              "-c"
              "exec ${pkgs.writeShellScript "litellm-wrapped" ''
                set -euo pipefail
                ${nixStoreGuard}
                ${secretGuard cfg.masterKeyFile}
                export LITELLM_MASTER_KEY="$(/bin/cat ${cfg.masterKeyFile})"
                ${lib.optionalString cfg.cloudTier.enable ''
                  ${secretGuard cfg.cloudTier.apiKeyFile}
                  export DEEPSEEK_API_KEY="$(/bin/cat ${cfg.cloudTier.apiKeyFile})"
                ''}
                exec ${cfg.litellmPackage}/bin/litellm --config ${litellmConfigFile} \
                  --port ${toString cfg.litellmPort} --host 0.0.0.0
              ''}"
            ];
            # bug-703: httpx→rich calls os.getcwd() at import time — must
            # not inherit an ambient cwd it can't traverse.
            WorkingDirectory = "/";
            # bug-704: real writable $HOME for HF/tiktoken/rich caches.
            EnvironmentVariables = {
              HOME = "/var/lib/llm-stack";
            };
            KeepAlive = true;
            RunAtLoad = true;
            ThrottleInterval = 15;
            StandardErrorPath = "/var/log/llm-stack/litellm.stderr";
            StandardOutPath = "/var/log/llm-stack/litellm.stdout";
          };
        };
      }

      # Wyoming voice services. Both cache their model data under modelsDir,
      # so they carry the same mount guard as the MLX daemons.
      (lib.mkIf cfg.voice.enable {
        wyoming-whisper = {
          serviceConfig = {
            Label = "net.xrs444.wyoming-whisper";
            # bug-989: /bin/sh back as ProgramArguments[0] — see mkMlxDaemon's
            # comment above.
            ProgramArguments = [
              "/bin/sh"
              "-c"
              "exec ${pkgs.writeShellScript "wyoming-whisper" ''
                set -euo pipefail
                ${nixStoreGuard}
                ${mountGuard}
                /bin/mkdir -p ${cfg.modelsDir}/whisper
                exec ${cfg.voice.whisper.package}/bin/wyoming-faster-whisper \
                  --model ${cfg.voice.whisper.model} \
                  --language ${cfg.voice.whisper.language} \
                  --uri tcp://0.0.0.0:${toString cfg.voice.whisper.port} \
                  --data-dir ${cfg.modelsDir}/whisper
              ''}"
            ];
            WorkingDirectory = "/";
            EnvironmentVariables = {
              HOME = "/var/lib/llm-stack";
            };
            KeepAlive = true;
            RunAtLoad = true;
            ThrottleInterval = 30;
            StandardErrorPath = "/var/log/llm-stack/wyoming-whisper.stderr";
            StandardOutPath = "/var/log/llm-stack/wyoming-whisper.stdout";
          };
        };
        wyoming-piper = {
          serviceConfig = {
            Label = "net.xrs444.wyoming-piper";
            # bug-989: /bin/sh back as ProgramArguments[0] — see mkMlxDaemon's
            # comment above.
            ProgramArguments = [
              "/bin/sh"
              "-c"
              "exec ${pkgs.writeShellScript "wyoming-piper" ''
                set -euo pipefail
                ${nixStoreGuard}
                ${mountGuard}
                /bin/mkdir -p ${cfg.modelsDir}/piper
                exec ${cfg.voice.piper.package}/bin/wyoming-piper \
                  --voice ${cfg.voice.piper.voice} \
                  --uri tcp://0.0.0.0:${toString cfg.voice.piper.port} \
                  --data-dir ${cfg.modelsDir}/piper
              ''}"
            ];
            WorkingDirectory = "/";
            EnvironmentVariables = {
              HOME = "/var/lib/llm-stack";
            };
            KeepAlive = true;
            RunAtLoad = true;
            ThrottleInterval = 30;
            StandardErrorPath = "/var/log/llm-stack/wyoming-piper.stderr";
            StandardOutPath = "/var/log/llm-stack/wyoming-piper.stdout";
          };
        };
      })

      # Prometheus node_exporter.
      (lib.mkIf cfg.exporters.enable {
        node-exporter = {
          serviceConfig = {
            Label = "net.xrs444.node-exporter";
            # bug-989: /bin/sh back as ProgramArguments[0] — see mkMlxDaemon's
            # comment above. node-exporter previously needed no wrapper at
            # all (bug-705's fix pointed straight at the binary); now even
            # this simplest possible daemon — a single static, dependency-free
            # Go binary, no script, no env, no secrets — got EX_CONFIG 78
            # until wrapped, which is what ruled out anything specific to the
            # *content* of the other 6 daemons' wrapper scripts.
            ProgramArguments = [
              "/bin/sh"
              "-c"
              "exec ${pkgs.prometheus-node-exporter}/bin/node_exporter --web.listen-address=:${toString cfg.exporters.nodeExporterPort} --collector.textfile.directory=${cfg.exporters.textfileCollectorDir}"
            ];
            WorkingDirectory = "/";
            KeepAlive = true;
            RunAtLoad = true;
            StandardErrorPath = "/var/log/llm-stack/node-exporter.stderr";
            StandardOutPath = "/var/log/llm-stack/node-exporter.stdout";
          };
        };
      })

      # Periodic llama.cpp /metrics -> textfile-collector scrape (bug-1154
      # follow-up, 2026-11-14) — see metricsScrapeScript's own comment above
      # for why this is one shared script/daemon rather than per-model.
      # StartInterval, not KeepAlive: this is meant to run, exit, and run
      # again, not stay resident.
      (lib.mkIf (cfg.exporters.enable && cfg.llamaCppModels != { }) {
        llm-stack-metrics-scrape = {
          serviceConfig = {
            Label = "net.xrs444.llm-stack-metrics-scrape";
            ProgramArguments = [
              "/bin/sh"
              "-c"
              "exec ${metricsScrapeScript}"
            ];
            WorkingDirectory = "/";
            RunAtLoad = true;
            StartInterval = 15;
            StandardErrorPath = "/var/log/llm-stack/metrics-scrape.stderr";
            StandardOutPath = "/var/log/llm-stack/metrics-scrape.stdout";
          };
        };
      })
    ];
  };
}
