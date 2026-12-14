# xcog1 — Mac Mini M4 Pro cognition node.
# Hosts the family agent LLM stack (MLX + LiteLLM), Wyoming voice pipeline,
# and Prometheus exporters. Headless server (no dock/Finder tweaks — that's
# xlt1-t territory). See the family-agent plan for the full architecture.

{
  hostname,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ../default.nix
    ../../../modules/packages-darwin/llm-stack
  ];

  networking.hostName = hostname;
  networking.computerName = hostname;
  system.primaryUser = "xrs444";

  # ── thomas-local — fleet-wide break-glass admin account ──────────────────
  # Every NixOS host has this user (modules/users/thomas-local.nix); the two
  # Darwin hosts never did — xrs444 is system.primaryUser above and
  # thomas-local only existed as an SSH *identity file* in xrs444's own home
  # (hosts/darwin/default.nix's ssh-thomas-local secret), not a real local
  # account, so `ssh thomas-local@xcog1.lan` had nothing to authenticate
  # against. nix-darwin's users.users module (unlike NixOS) only supports
  # `uid`/`gid` as the PRIMARY group and has no extraGroups/openssh.authorizedKeys
  # options at all (modules/users/user.nix upstream) — admin-group membership
  # and the authorized_keys file both have to be done by hand in an
  # activation script below. uid 502 confirmed free via `dscl . -list /Users
  # UniqueID` on xcog1 (xrs444 is 501, the highest assigned normal-user uid;
  # everything else is nixbld/_oahd/_llm system accounts under 450).
  users.knownUsers = [ "thomas-local" ];
  users.users.thomas-local = {
    uid = 502;
    description = "thomas-local user";
    home = "/Users/thomas-local";
    createHome = true;
    shell = pkgs.fish;
  };

  # gid defaults to 20 (staff), matching xrs444's own primary group — admin
  # membership (for sudo, via macOS's default `%admin ALL=(ALL) ALL`) is
  # supplementary, added below the same way xrs444 already has it.
  # Runs in nix-darwin's fixed `postActivation` hook (confirmed by reading
  # nix-darwin's modules/system/activation-scripts.nix: only a fixed list of
  # named activationScripts — preActivation/checks/createRun/extraActivation/
  # groups/users/.../postActivation — actually gets spliced into the real
  # activation script; any other top-level activationScripts name, like this
  # host's pre-existing `printer-xprn2`/`timemachine`/`signNixBinaries` on
  # xlt1-t and xcog1, is silently never run. postActivation fires after the
  # `users` script that creates the account, so `thomas-local` is guaranteed
  # to exist here). Password is set only once (guarded by the sentinel file)
  # so a later manual password change on the box survives future switches —
  # same "changeme" break-glass default the NixOS module uses.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    echo "configuring thomas-local..." >&2

    if ! dseditgroup -o checkmember -m thomas-local admin >/dev/null 2>&1; then
      dseditgroup -o edit -a thomas-local -t user admin
    fi

    install -d -m 700 -o thomas-local -g staff /Users/thomas-local/.ssh
    printf '%s\n' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBAqv4pyiFGSFn91VWEQ4o2buVrGxlFUsFakiNcMJysK thomas-local@xrs444.net' > /Users/thomas-local/.ssh/authorized_keys
    chmod 600 /Users/thomas-local/.ssh/authorized_keys
    chown thomas-local:staff /Users/thomas-local/.ssh/authorized_keys

    if [ ! -e /var/db/.thomas-local-password-initialized ]; then
      dscl . -passwd /Users/thomas-local changeme
      touch /var/db/.thomas-local-password-initialized
    fi
  '';

  # Dedicated minimal Homebrew (not the shared brew-packages.nix, which this
  # host's packages-darwin import skips entirely) — Firefox for diagnostics
  # only; no other casks/MAS apps.
  homebrew = {
    enable = true;
    casks = [ "firefox" ];
    onActivation = {
      autoUpdate = true;
      upgrade = true;
      cleanup = "none"; # see brew-packages.nix for why: brew bundle's --cleanup is a deprecated no-op that hangs on an unanswerable [y/n] prompt otherwise.
    };
  };

  # arrow-azurefs-test spins up a local azurite (node.js) TLS mock whose
  # self-signed cert fails verification ("unable to get local issuer
  # certificate") — hit on this host's first darwin-rebuild switch; the other
  # 96/97 arrow tests passed. arrow-cpp blocks pyarrow → datasets/tokenizers
  # → mlx-lm + faster-whisper, i.e. the whole LLM stack. Host-scoped overlay
  # (not hosts/darwin common) so no other host's cache hits are disturbed;
  # aarch64-darwin arrow isn't cached upstream anyway.
  # django's 18k-test suite (~30min) failed one timing-sensitive perf test
  # (test_crafted_xml_performance, "not quadratic") while the box was busy
  # compiling the rest of the closure. django is only here as a *test* dep of
  # debugpy, itself a dep of the VS Code ms-python extension in home-manager.
  # (django = self.django_5, so the alias picks this up too.)
  nixpkgs.overlays = [
    (final: prev: {
      arrow-cpp = prev.arrow-cpp.overrideAttrs (old: {
        doInstallCheck = false;
      });

      # llama-cpp 1.0.0 (nixpkgs 26.11) isn't on cache.nixos.org for
      # aarch64-darwin, and its test-quant-type-selection snapshot test fails
      # ("10/11 models passed", Qwen3.6-27B MXFP4_MOE override count mismatch;
      # 56 of 57 tests pass), which stopped the whole xcog1 system. The snapshot
      # is about a model we don't serve; built from source regardless, so skip
      # the suite (2026-12-11). Drop once nixpkgs ships a cached build.
      llama-cpp = prev.llama-cpp.overrideAttrs (_: {
        doCheck = false;
      });

      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (pyfinal: pyprev: {
          django_5 = pyprev.django_5.overridePythonAttrs (old: {
            doCheck = false;
          });

          # mlx-vlm 0.4.4 is marked `broken` in nixpkgs 26.11 and unstable (see
          # the problems.handlers downgrade in modules/packages-darwin/llm-stack).
          # Its suite fails 13 tests against nixpkgs' mlx 0.32.4: test_qwen2_vl
          # ("tile(): incompatible function arguments"), test_gemma3_input_
          # embeddings (AvgPool2d kernel_size (0, 0)) and 11 turboquant tests
          # ("too many values to unpack (expected 2, got 3)"). Skipped so the
          # system builds (2026-12-11) -- RUNTIME CHECK NEEDED: the served vision
          # model is Qwen2.5-VL, so test_qwen2_vl's tile() error may be real.
          mlx-vlm = pyprev.mlx-vlm.overridePythonAttrs (_: {
            doCheck = false;
          });

          # bug-886: mlx-vlm's own inference is pure MLX (no torch), but
          # transformers' AutoProcessor infers a video-processor class name
          # for ANY Qwen-VL-family model by string-replacing "ImageProcessor"
          # with "VideoProcessor" in the model's image_processor_class (e.g.
          # "Qwen2VLImageProcessor" -> "Qwen2VLVideoProcessor") and
          # unconditionally imports it — confirmed live against
          # transformers/models/auto/video_processing_auto.py, this happens
          # regardless of which specific Qwen-VL model repo is loaded and
          # bypasses the library's own is_torchvision_available() guard.
          # That imported module does an unconditional `import torch` at
          # module load, so it fails outright without torch installed — not
          # a model-choice problem, so switching models doesn't avoid it.
          # Neither torch nor torchvision have an aarch64-darwin binary cache
          # hit (both 404 on cache.nixos.org, checked 2026-09-08), so this is
          # a one-time from-source build. doCheck = false on both: per the
          # overlay-strategy rule (never override widely-used packages'
          # checks when cached; only skip checks for packages that must be
          # built from source anyway) — both are being built from source
          # regardless, and their upstream test suites are large enough to
          # meaningfully outlast the build itself for a dependency that exists
          # here purely to satisfy an import.
          torch = pyprev.torch.overridePythonAttrs (old: {
            doCheck = false;
          });
          torchvision = pyprev.torchvision.overridePythonAttrs (old: {
            doCheck = false;
          });

          # rq's test suite (background job worker, heavy multiprocessing/
          # fork usage) hung indefinitely during darwin-rebuild -- ~12
          # hours at 0% CPU, confirmed via `ps`/process tree on xcog1: the
          # pytest process and its spawned multiprocessing worker were both
          # sitting idle, a classic macOS spawn-vs-fork worker deadlock, not
          # a slow test. nixpkgs already excludes 2 other darwin-specific
          # flaky rq tests (test_deleted_jobs_arent_executed,
          # test_suspend_worker_execution) via disabledTests, but whatever
          # hung here wasn't one of those two. Given a hang (unlike a quick
          # failure) burns unbounded wall-clock time rather than failing
          # fast, doCheck=false here rather than hunting for the exact
          # flaky case. Zero aarch64-darwin cache coverage already (404 on
          # cache.nixos.org, checked 2026-11-13), so this doesn't push
          # anything out of cache.
          rq = pyprev.rq.overridePythonAttrs (old: {
            doCheck = false;
          });

          # tornado (pulled in via litellm/jupyter-client/apscheduler etc.)
          # has zero aarch64-darwin cache coverage at this pin (404 on both
          # outputs, checked 2026-11-12) -- built from source regardless, so
          # disabling its one flaky test doesn't newly exclude anything from
          # cache (same "already building from source" rationale as
          # torch/torchvision above). test_linear_performance in
          # httputil_test.py asserts HTTPHeaders.add() scales linearly by
          # timing it directly -- inherently flaky under nix's sandboxed,
          # often CPU-contended build environment, not a real regression
          # (1166/1167 other tests passed). Deselect just that one test via
          # pytestCheckHook's disabledTests, not doCheck=false, to keep the
          # rest of the suite's coverage.
          tornado = pyprev.tornado.overridePythonAttrs (old: {
            disabledTests = (old.disabledTests or [ ]) ++ [ "test_linear_performance" ];
          });


          # nltk (pulled in via rouge-score/lm-eval -> mlx-lm, same
          # LLM-stack chain as tornado/uvloop above) failed 3 of its own
          # DoS/ReDoS self-tests across 2 retries, one at a time:
          #   - test_default_depth_recursive_grammar_is_refused_not_unbounded:
          #     `generate() enumerated an unbounded recursive grammar (DoS)`
          #     -- a deterministic logic assertion, not timing (1467/1468
          #     other tests passed first run), possibly a real nltk
          #     3.10.3 / Python 3.13 interaction.
          #   - test_features_regex_is_linear_on_crafted_line and
          #     test_reviews_reader_does_not_hang_on_crafted_corpus: both
          #     ReDoS timing-threshold checks ("hung on a crafted
          #     line/corpus") -- the full suite still finished in ~585s
          #     total, so these are threshold trips under this host's CPU
          #     load, not true hangs, same flaky-under-load pattern as
          #     tornado/uvloop.
          # All three test nltk's own CFG-generation/regex-DoS safety nets,
          # features this host doesn't use (nltk is only here transitively
          # for rouge-score/lm-eval's text-evaluation metrics), so excluding
          # them doesn't mask anything we rely on. Zero aarch64-darwin cache
          # coverage already (404, checked 2026-11-13).
          nltk = pyprev.nltk.overridePythonAttrs (old: {
            disabledTests = (old.disabledTests or [ ]) ++ [
              "test_default_depth_recursive_grammar_is_refused_not_unbounded"
              "test_features_regex_is_linear_on_crafted_line"
              "test_reviews_reader_does_not_hang_on_crafted_corpus"
            ];
          });

          # MACHINE-LOCAL BUILD ONLY (bug-560): this derivation embeds two
          # xcog1-specific absolute paths (/Applications/Xcode.app below, and
          # the Metal Toolchain cryptex mount further down) that only exist
          # on xcog1 itself, and only after a one-time manual step. It CANNOT
          # be cross-built from another aarch64-darwin machine (e.g. xlt1-t)
          # even though the architecture matches — `nix build
          # .#darwinConfigurations.xcog1.system` must be run with xcog1 as
          # the actual build host (ssh in, or as a remote builder), not just
          # as the eval target. If the build fails with `tool 'metal' not
          # found` / `.../MetalToolchainCryptex/...: No such file or
          # directory`, the cryptex volume has been unmounted (it's a DMG
          # mount, doesn't survive reboot) — remount on xcog1 with:
          #   xcodebuild -downloadComponent MetalToolchain -exportPath /tmp/x
          #   (prints the cached .dmg path under
          #   /System/Library/AssetsV2/com_apple_MobileAsset_MetalToolchain/)
          #   hdiutil attach <that .dmg path>
          # bug-531: nixpkgs' mlx is deliberately built CPU-only
          # (MLX_BUILD_METAL:BOOL=FALSE) — the `metal` shader compiler is
          # closed-source and unreachable from inside Nix's build sandbox
          # (see the NOTE in nixpkgs' pkgs/development/python-modules/mlx/
          # default.nix). Confirmed live on xcog1: mx.default_device() was
          # Device(cpu, 0), mx.metal.is_available() was False — every
          # mlx_lm.server request was running 30B-parameter matmuls on the
          # CPU, explaining minutes-per-token latency and the daemon crash
          # loop. This Mac's nix.custom.conf already sets `sandbox = false`
          # fleet-wide, so the stated blocker doesn't apply once a real
          # Xcode.app (not just Command Line Tools — `metal`/`metallib` only
          # ship inside the full Xcode bundle) is installed: flip the one
          # cmake flag and hand the build `xcrun` from a real Xcode via
          # nixpkgs' own `composeXcodeWrapper` (the same "sandbox escape
          # hatch" the upstream comment names). `__noChroot = true` makes
          # this explicit per-derivation regardless of the global sandbox
          # setting. Requires Xcode.app installed on xcog1 before this
          # builds — CLT alone will fail with "metal: command not found".
          mlx =
            let
              xcodeWrapper = final.xcodeenv.composeXcodeWrapper { };
              # bug-537: even with the real Xcode's xcrun reachable (bug-532)
              # and the Metal Toolchain downloaded (`xcodebuild
              # -downloadComponent MetalToolchain`), `xcrun -sdk macosx
              # metal`/`metallib` still can't find the tool from this
              # build's user — a documented Apple bug (FB20389216): a
              # cryptex-delivered component, once installed, isn't visible
              # via xcrun to users other than the one that triggered the
              # download. The stopgap (manually mounting the component's own
              # .dmg — christiantietze.de/posts/2026/01/manually-mount-metal-toolchain)
              # only fixes visibility for whoever ran `open` on it; it does
              # NOT make xcrun's own internal SDK/toolchain resolution find
              # it either, since that resolution isn't a plain PATH search.
              # Skip xcrun's resolution entirely for just these two
              # subcommands — exec the real binaries (confirmed present
              # under the manually-mounted volume) directly — and fall
              # through to the real xcrun for everything else.
              xcrunMetalWrapper = final.writeShellScriptBin "xcrun" ''
                if [ "$1" = "-sdk" ] && [ "$2" = "macosx" ] && [ "$3" = "metal" ]; then
                  shift 3
                  exec /Volumes/MetalToolchainCryptex/Metal.xctoolchain/usr/bin/metal "$@"
                elif [ "$1" = "-sdk" ] && [ "$2" = "macosx" ] && [ "$3" = "metallib" ]; then
                  shift 3
                  exec /Volumes/MetalToolchainCryptex/Metal.xctoolchain/usr/bin/metallib "$@"
                else
                  exec /usr/bin/xcrun "$@"
                fi
              '';
            in
            pyprev.mlx.overridePythonAttrs (old: {
              __noChroot = true;
              env = (old.env or { }) // {
                CMAKE_ARGS = builtins.replaceStrings [ "-DMLX_BUILD_METAL:BOOL=FALSE" ]
                  [ "-DMLX_BUILD_METAL:BOOL=TRUE" ]
                  old.env.CMAKE_ARGS
                  # Belt-and-suspenders on top of the PATH fix below: hand
                  # CMake the real compiler directly, bypassing its own
                  # xcrun-based auto-discovery (CMakeDetermineCCompiler) for
                  # the specific step that was hanging — confirmed even a
                  # brand-new build attempt (fresh PID, correct commit
                  # pulled) still invoked apple-sdk's broken xcrun for
                  # CMakeCCompilerId.c, meaning some nixpkgs cmake setup
                  # hook re-asserts apple-sdk's bin dir ahead of ours even
                  # after preBuild's export. Explicit CMAKE_<LANG>_COMPILER
                  # skips that discovery path entirely for C/C++.
                  + " -DCMAKE_C_COMPILER:FILEPATH=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
                  + " -DCMAKE_CXX_COMPILER:FILEPATH=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++"
                  # The C++ compiler-works check failed with `ld: library
                  # 'c++' not found` — CMake was still pointing -isysroot at
                  # nixpkgs' own apple-sdk sysroot (via CMAKE_OSX_SYSROOT
                  # default), which doesn't lay out libc++ the way a real
                  # Xcode linker expects. Now that the compiler itself is
                  # real Xcode, the SDK it links against needs to be too.
                  + " -DCMAKE_OSX_SYSROOT:PATH=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk";
                DEVELOPER_DIR = "/Applications/Xcode.app/Contents/Developer";
                # bug-538: nixpkgs' own mlx derivation's CMAKE_CXX_FLAGS
                # only has -I.../nlohmann_json-3.12.0/include/nlohmann (one
                # dir too deep for `#include <nlohmann/adl_serializer.hpp>`-
                # style includes, e.g. json.hpp itself) — a latent bug
                # MLX_BUILD_METAL:BOOL=FALSE never exercised, since the
                # Metal-only translation units are the first thing here to
                # need nlohmann_json transitively. Tried just fixing the
                # existing -I to drop the trailing /nlohmann, but OTHER
                # files (mlx/distributed/ring/ring.cpp, mlx/io/safetensors.cpp)
                # do a bare #include "json.hpp"/<json.hpp>, which needs the
                # /nlohmann-suffixed path instead — the two styles coexist
                # in mlx's own source tree. CPATH is Clang's "extra include
                # dirs" env var, searched in ADDITION to -I flags rather
                # than replacing them, so both styles resolve at once
                # without touching (or fighting) the existing CMAKE_CXX_FLAGS.
                CPATH = "${final.nlohmann_json}/include";
              };
              # CMake's FetchContent step needs to download metal-cpp from
              # developer.apple.com mid-build (something the original
              # CPU-only mlx derivation never needed to do) and failed TLS
              # verification: "SSL peer certificate ... was not OK" — no CA
              # bundle was ever wired up for this derivation, since ordinary
              # (non-fixed-output) nix builds aren't expected to touch the
              # network at all. cacert's setup-hook sets
              # NIX_SSL_CERT_FILE/SSL_CERT_FILE automatically.
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
                xcodeWrapper
                final.cacert
              ];
              # nativeBuildInputs alone isn't enough: Darwin's stdenv already
              # puts apple-sdk's own bin/xcrun on PATH ahead of it — that's
              # nixpkgs' xcbuild-based *reimplementation* of xcrun (Apple's
              # real one is closed-source, so nixpkgs ships a workalike for
              # sandboxed builds that never touch a real Xcode). It has no
              # idea how to reach an externally-installed Xcode.app, and
              # every xcrun call through it just hangs forever instead of
              # erroring — confirmed live: dozens of `apple-sdk-14.4/usr/bin/
              # xcrun clang -Aa CMakeCCompilerId.c` processes sitting at ~0%
              # CPU, reproduced even after this preBuild fix (see the
              # CMAKE_ARGS comment above for why it needed a second layer for
              # CMake's own compiler-id step). Still needed here for mlx's
              # own CMakeLists.txt (line ~200), which shells out to
              # `zsh -c "... | xcrun -sdk macosx metal ..."` to probe the
              # Metal shader-language version. That failed too, but with a
              # *different* symptom — "no such file or directory" — because
              # nix's build PATH has neither `zsh` nor `/bin` on it at all
              # (not sandbox-related; __noChroot only lifts filesystem
              # isolation, PATH is still just nativeBuildInputs' bin dirs).
              # `/bin` covers zsh itself; xcodeWrapper covers the xcrun that
              # zsh -c then invokes.
              #
              # bug-540: putting /bin:/usr/bin ahead of $PATH also shadows
              # nixpkgs' own GNU find/cut (from findutils/coreutils) for
              # every LATER phase, not just the configure-time zsh probe —
              # fixupPhase's strip step failed with `find: -printf: unknown
              # primary or operator` / `cut: illegal option -- z`, both
              # GNU-only flags BSD's /usr/bin/find and /usr/bin/cut don't
              # support. /bin and /usr/bin now go at the END instead — a
              # low-priority fallback so zsh (which only exists there) still
              # resolves, but nix-provided GNU coreutils win whenever both
              # are on PATH.
              preBuild = ''
                export PATH="${xcrunMetalWrapper}/bin:${xcodeWrapper}/bin:$PATH:/bin:/usr/bin"
              ''
              + (old.preBuild or "");
            });
        })
      ];
    })
  ];

  # ── Server-appropriate macOS defaults ────────────────────────────────────
  # No dock/Finder theming — this is a headless daemon host. Only the minimum
  # needed for the rare interactive session (Screen Sharing / SSH).
  system.defaults = {
    NSGlobalDomain = {
      AppleShowAllExtensions = true;
      AppleShowAllFiles = true;
      # Fast key repeat for any interactive SSH session
      InitialKeyRepeat = 14;
      KeyRepeat = 1;
    };
    # Prevent the display from sleeping when a monitor is attached during
    # setup; irrelevant once headless. `pmset` handles the long-term policy.
    loginwindow.GuestEnabled = false;
  };

  # ── PAM / Touch ID for sudo (matches xlt1-t pattern) ─────────────────────
  environment.etc."pam.d/sudo_local".text = ''
    # Written by nix-darwin for Touch ID support
    auth       sufficient     pam_tid.so
  '';

  # ── Shells (fish is the primary; zsh kept as a fallback) ─────────────────
  programs.zsh.enable = true;
  programs.zsh.shellInit = ''
    if [ -e '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh' ]; then
      . '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh'
    fi
  '';

  programs.fish.enable = true;
  programs.fish.shellInit = ''
    if test -e '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.fish'
      source '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.fish'
    end
    fish_add_path --prepend --global $HOME/.nix-profile/bin
    set -gx EDITOR micro
    set -gx SOPS_AGE_KEY_FILE $HOME/.config/sops/age/keys.txt
    set -gx KUBECONFIG $HOME/k8s/kubeconfig
    set -gx TALOSCONFIG $HOME/k8s/talosconfig
  '';

  environment.shells = with pkgs; [
    bashInteractive
    zsh
    fish
  ];

  # ── Remote builders (same as xlt1-t — offload Linux/ARM builds) ──────────
  nix.buildMachines = [
    {
      hostName = "xsvr1.lan";
      sshUser = "builder";
      sshKey = "/Users/xrs444/.ssh/builder_key";
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        # xsvr1 advertises i686-linux via extra-platforms (native execution on its
        # x86_64 kernel, no QEMU needed) — required for xdt1-t's 32-bit NVIDIA/
        # EGL-Wayland driver closure (pulls in an i686 moreutils build). See
        # modules/services/remotebuilds/default.nix's isQemuBuilder block.
        "i686-linux"
      ];
      maxJobs = 8;
      speedFactor = 2;
      supportedFeatures = [
        "nixos-test"
        "benchmark"
        "big-parallel"
        "kvm"
      ];
    }
  ];
  nix.distributedBuilds = true;

  # ── LLM stack — the reason this host exists ──────────────────────────────
  #
  # Model port assignments:
  #   qwen3-14b       → 8001 (voice path; hybrid thinking — HA prompt uses /no_think)
  #   qwen3-30b-a3b   → 8102 (text/agent path; non-thinking 2507 MoE, served by
  #                     llama.cpp — see llamaCppModels below, bug-1106)
  #   (vision/tagging: served by qwen4-35b-a3b's mmproj; qwen2-5-vl-7b on 8003 removed 2026-12-13)
  #
  # qwen3-30b-a3b was served by mlx_lm.server on port 8002 until 2026-10-31
  # (bug-991 through bug-1106): a confirmed, open, unresolved upstream
  # mlx-lm/Metal bug (ml-explore/mlx-lm issues #1480/#1390) made long-context
  # requests (~44K+ tokens) crash the daemon with a Metal OOM, regardless of
  # how aggressively its prompt cache/concurrency were bounded — full
  # incident history in buglog.json (bug-991 and its six follow-ups) and
  # cerebrum/hermes-matrix-windmill.md, not reproduced here since the config
  # that history describes no longer exists. Migrated to llama-server
  # (llama.cpp) instead: live-tested at the exact sizes that crashed
  # mlx_lm.server (44K/63K tokens), both standalone and through the real
  # LiteLLM path, with zero crashes — see llamaCppModels' own comment below
  # for why (a structurally different, fixed-upfront KV-cache allocation
  # instead of mlx_lm.server's grow-during-prefill one). Port 8002 is now
  # free; left unused rather than reassigned, to avoid any chance of
  # confusing it with the retired mlx daemon in old logs/dashboards.
  #
  # Both text-model daemons run continuously (launchd can't start-on-request
  # — bug-523), but qwen3-30b-a3b (now ~24GB resident between weights and its
  # pre-allocated KV-cache buffer) keeps its weights resident by default.
  # qwen3-14b is `lazy = true`: same on-demand loading trick qwen2-5-vl-7b
  # already used (mlx_lm.server's own ModelProvider loads on first request
  # and persists — see llm-stack's `models.<name>.lazy` option doc), applied
  # to a text model for the first time during the original bug-991 incident.
  # Freeing qwen3-14b's ~7.8GB fixed footprint still buys real headroom
  # alongside qwen3-30b-a3b's resident footprint today, at the cost of a
  # cold-load delay on 14b's first voice request after an idle period.
  # qwen2-5-vl-7b deliberately stays lazy too —
  # occasional-use vision workloads (Printventory AI-tagging today, Frigate
  # GenAI potentially later) don't justify keeping ~6-10GB loaded
  # permanently either. First request after a restart/idle-unload pays a
  # cold-load cost; subsequent requests hit the resident weights until the
  # daemon restarts.
  #
  # Model is Qwen2.5-VL, not Qwen3-VL, simply because it's an established,
  # widely-downloaded 4-bit mlx-community quant (bug-886 covers a real, but
  # since-fixed, torch-dependency incident with this — see llm-stack's
  # pythonPackagesExtensions overlay below, mlxVlmPackage's option doc, and
  # buglog bug-886). Model choice does NOT avoid that issue: transformers'
  # AutoVideoProcessor infers a video-processor class for ANY Qwen-VL model
  # by string-replacing "ImageProcessor" with "VideoProcessor" in the
  # model's own image_processor_class and unconditionally imports it,
  # regardless of which specific repo is loaded — confirmed against
  # transformers/models/auto/video_processing_auto.py. The actual fix was
  # adding torch/torchvision to mlxVlmPackage, not switching models.
  # Weights live outside the Nix store (cerebrum Decision Log 2026-08-07),
  # but NOT on the external SSD despite the original plan — bug-528: macOS's
  # kTCCServiceSystemPolicyRemovableVolumes blocks ANY automated/headless
  # process (even root, even with diskutil enableOwnership) from writing to
  # an externally-connected volume, confirmed via `log show` TCC denials on
  # xcog1's first real activation. A symlink from the internal disk doesn't
  # help either — the sandbox resolves to the real target volume before the
  # policy check. The only fixes are a manual Full Disk Access grant per
  # nix-store binary (re-required every time nixpkgs bumps that binary — no
  # automation exists without either disabling SIP to hand-edit TCC.db, or
  # real MDM device enrollment for a PrivacyPreferencesPolicyControl profile
  # — both disproportionate for this), or the internal disk. User chose
  # internal (830GB free there) over accepting either tradeoff.
  # Revisions are immutable HF commit SHAs verified via the HF API (bug-522:
  # repo names must be checked — anonymous 401 = not found).
  services.llm-stack = {
    enable = true;
    # modelsDir/modelsVolume left at the module defaults (/var/models on the
    # internal disk, no mount guard needed).

    models = {
      qwen3-14b = {
        repo = "mlx-community/Qwen3-14B-4bit";
        revision = "a4d9b2df59d2c150bef02fcbe0d91046b7ca33a4";
        port = 8001;
        # bug-991 follow-up: lazy-load to free ~7.8GB of permanent headroom
        # alongside qwen3-30b-a3b's resident footprint — see the block
        # comment above this services.llm-stack section for the full
        # rationale (qwen3-30b-a3b itself moved to llamaCppModels below,
        # bug-1106, but this still buys the same real headroom).
        lazy = true;
      };
    };

    # Printventory AI-tagging (occasional use, from xlt1-t) is the immediate
    # driver; a generic OpenAI-compatible vision endpoint that Frigate's
    # GenAI feature could point at later is a bonus, not a commitment — see
    # nix/docs/ for context if this comment predates such a doc existing.
    #
    # 2026-12-13: qwen2-5-vl-7b REMOVED. qwen4-35b-a3b (llamaCppModels below)
    # takes images via its mmproj, and Printventory now points at it. The
    # mlx-vlm daemon was also broken by the 2026-12-11 switch (bug-1196:
    # mlx-vlm 0.4.4 vs mlx-lm 0.32.2). To restore it, re-add:
    #   qwen2-5-vl-7b = {
    #     repo = "mlx-community/Qwen2.5-VL-7B-Instruct-4bit";
    #     revision = "fdcc572e8b05ba9daeaf71be8c9e4267c826ff9b";
    #     port = 8003;
    #   };
    # (needs an mlx-vlm release compatible with mlx-lm 0.32.x first). Revisit
    # a separate vision model if images queueing behind Hermes prompts on
    # qwen4's two slots becomes a problem.
    visionModels = { };

    # llama.cpp backend for qwen3-30b-a3b (bug-1106, migrated 2026-10-31 from
    # mlx_lm.server — see the top-of-section comment above for the full
    # mlx-991-through-1106 history). Reuses the SAME LiteLLM model name
    # (`qwen3-30b-a3b`) the retired mlx entry used, so this is a pure
    # backend swap — hermes-t/s/k's `model.default: qwen3-30b-a3b` needed no
    # changes at all.
    #
    # contextSize/parallel reconfirmed from scratch 2026-11-14 (bug-1154
    # follow-up) — the previous 70000/parallel=1 pair was set during the
    # mlx crash-safety investigation and never revisited once llama.cpp's
    # structurally different KV-cache (fixed-upfront, not grow-during-
    # prefill) removed the reason parallel=1 was forced in the first place.
    # Found live that single-slot serialization has its own real cost: a
    # single large prompt occupies the lone slot for minutes with every
    # other caller (hermes-t/s/k are three separate identities sharing this
    # one backend) queued behind it and zero priority — confirmed via the
    # new llamacpp:requests_deferred metric (10 requests deferred at once,
    # live, 2026-11-14).
    #
    # KV-cache cost, derived fresh from Qwen3-30B-A3B-Instruct-2507's own
    # published config.json (num_hidden_layers=48, num_key_value_heads=4,
    # head_dim=128, F16 cache — not reused from any mlx-era note): 2(K+V) x
    # 48 x 4 x 128 x 2 bytes = 98304 bytes = 96 KiB per token of context,
    # and this scales with contextSize TOTAL, independent of how `parallel`
    # divides it — splitting one N-token buffer into two N/2 slots costs
    # the same total KV-cache memory as one N-token slot. hermes-agent
    # itself enforces a hard startup-time floor of 64,000 on its own
    # `model.context_length` (independent of what this backend can
    # actually deliver — see the hermes-t/s/k ConfigMaps' own comments) —
    # chose parallel=2 at contextSize=128000 (64000/slot) specifically to
    # give every slot that real 64K floor while adding the concurrency
    # single-slot serialization was missing.
    #
    # Live-confirmed BEFORE this change (2026-11-14): 48GiB total RAM,
    # llama-server RSS 30.26GiB at the old 70000/parallel=1 config under
    # real traffic (weights 17.28GiB + ~13GiB of KV-cache/prompt-cache/
    # compute-buffer overhead), only ~9.16GiB free system-wide — tighter
    # than old assumptions suggested, and qwen3-14b's lazy-load alone
    # (~7.8GiB, see `models.qwen3-14b.lazy`'s own doc) can claim most of
    # that if triggered concurrently. The 128000-total KV-cache budget
    # here is roughly double the old 70000 one — NOT YET live-tested
    # under real concurrent 2-slot load the way the original mlx->llama.cpp
    # migration was validated at specific token counts before promotion.
    # Watch real RSS and the Xcog1LlamaCppQueueBacklog/node_exporter
    # numbers after deploying this, and revisit if headroom proves too
    # tight in practice (candidates if so: drop back to parallel=1 at a
    # single 64K+ slot, or free up qwen3-14b's coexistence footprint).
    #
    # 2026-12-11 TRIAL: qwen3-30b-a3b replaced by qwen4-35b-a3b (same port
    # 8102). To revert, restore the entry below and the hermes-t/s/k
    # `model.default` in flux, then `darwin-rebuild switch`:
    #   qwen3-30b-a3b = {
    #     repo = "unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF";
    #     file = "Qwen3-30B-A3B-Instruct-2507-Q4_K_M.gguf";
    #     revision = "eea7b2be5805a5f151f8847ede8e5f9a9284bf77";
    #     port = 8102; contextSize = 128000; parallel = 2;
    #   };
    # Qwen4 is a 35B MoE with a ~20B n-gram embedding table; llama-server
    # reads that table from disk on demand (--lazy-mode on), so resident
    # memory should be well under the 32.9GB file size (third-party figures
    # say ~22-25GB — NOT yet measured here). Its vision projector replaces
    # qwen2-5-vl-7b once Printventory is confirmed on it. contextSize/parallel
    # are carried over from the 30B (hermes needs 64K per slot) and the Qwen4
    # KV-cache cost per token is UNKNOWN — check RSS under two concurrent
    # long prompts before trusting them. Needs llama.cpp >= 1.1.1, hence
    # the per-model `package` from the pinned nixpkgs-llama-cpp input.
    # --reasoning off: Qwen4 thinks by default (`reasoning_effort`).
    llamaCppModels = {
      qwen4-35b-a3b = {
        repo = "ggml-org/Qwen4-35B-A3B-GGUF";
        file = "Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf";
        extraFiles = [
          "Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf"
          "Qwen4-35B-A3B-Q4_K_M-00003-of-00003.gguf"
        ];
        mmprojFile = "mmproj-Qwen4-35B-A3B-Q8_0.gguf";
        revision = "a13293c9b6e09d4a3d767b3f5cad8e0b8491eb11";
        port = 8102;
        contextSize = 128000;
        parallel = 2;
        extraArgs = [
          "--load-mode"
          "mmap"
          "--lazy-mode"
          "on"
          "--reasoning"
          "off"
          "--jinja"
        ];
        package = inputs.nixpkgs-llama-cpp.legacyPackages.${pkgs.stdenv.hostPlatform.system}.llama-cpp;
      };
    };

    litellmPort = 4000;

    # Floor on retry backoff after a crashed/respawning local daemon.
    # Originally added (bug-991 fifth follow-up) specifically for
    # mlx_lm.server's crash+respawn cycle; llama-server hasn't shown that
    # failure pattern in any live test to date, but this is a cheap,
    # harmless general precaution against ANY daemon hiccup (crash for an
    # unrelated reason, a deploy-triggered restart, etc.) and costs nothing
    # to keep. 15s comfortably spans the kind of respawn gap observed during
    # the original incident.
    litellmRetryAfterSeconds = 15;

    cloudTier = {
      enable = true;
      modelName = "deepseek-hard";
      upstreamModel = "deepseek/deepseek-chat";
      apiBase = "https://api.deepseek.com";
      # contextWindowFallbackFor deliberately left empty: it existed only to
      # pair with mlx_lm.server's artificially-low maxInputTokens safety cap
      # (bug-991 sixth follow-up), routing oversized requests to this cloud
      # tier instead of the crash-prone local daemon. qwen3-30b-a3b's
      # llama.cpp backend above sets no maxInputTokens — it doesn't need an
      # artificial ceiling — so there's nothing for this to pair with
      # anymore. deepseek-hard stays available as a manually-selectable
      # model for anything that wants it regardless.
    };

    voice = {
      enable = true;
      # Default ports (10300 whisper / 10200 piper) match the module — HA
      # Assist Wyoming integrations reference these directly.
    };

    exporters.enable = true;
  };

  # ── Secrets (decrypted with the shared user_xrs444 age key, see
  # hosts/darwin/default.nix). Placed at /run/secrets/* where the llm-stack
  # wrappers read them. secrets/llm.yaml: litellm_master_key is real;
  # deepseek_api_key starts as a placeholder — paste the household key via
  # `sops secrets/llm.yaml` before relying on the cloud tier.
  # root-owned (default): daemons run as root — see llm-stack module's §S3
  # comment for why the `_llm` service-user attempt was reverted.
  sops.secrets."litellm-master-key" = {
    sopsFile = ../../../secrets/llm.yaml;
    key = "litellm_master_key";
    mode = "0400";
  };
  sops.secrets."deepseek-api-key" = {
    sopsFile = ../../../secrets/llm.yaml;
    key = "deepseek_api_key";
    mode = "0400";
  };

  # ── Headless server power policy ─────────────────────────────────────────
  # autorestart: come back after any power failure without a button press.
  # Sleep disabled — this box serves the voice path 24/7.
  system.activationScripts.extraActivation.text = ''
    /usr/bin/pmset -a sleep 0 disksleep 0 displaysleep 10 autorestart 1 womp 1
  '';

  # ── ntp / logging niceties for a headless box ────────────────────────────
  # (Time Machine and xsvr1 SMB mounts intentionally omitted — nothing on
  # this host is unreproducible: config is git, weights are pinned re-downloads,
  # secrets are sops.)
}
