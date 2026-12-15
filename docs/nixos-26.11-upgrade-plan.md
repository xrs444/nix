# NixOS 26.05 → 26.11 ("Zokor") upgrade plan

Prepared 2026-12-07 against `main` @ `81b9155`. Sources: nixpkgs `release-26.11`
(`nixos/doc/manual/release-notes/rl-2611.section.md`, `doc/release-notes/rl-2611.section.md`
and the module sources), home-manager `release-26.11` (`docs/release-notes/rl-2611.md`),
fail2ban 1.1.1 ChangeLog. Branches confirmed to exist: `nixos-26.11`, `release-26.11`
(home-manager), `nix-darwin-26.11`.

Legend: **[BREAKS]** must change or the upgrade fails / something silently stops working ·
**[CHECK]** verify during rollout · **[IMPROVE]** optional, new in 26.11 · **[NEW]** requested deployment.

---

## 0. Summary

| # | Item | Severity | Where |
|---|------|----------|-------|
| 1 | lego 5: `--dns.disable-cp` no longer exists → every ACME renewal on xsvr1 fails | **[BREAKS]** | `modules/services/letsencrypt/default.nix:80` |
| 2 | `pkexec` setuid wrapper is now opt-in → GParted elevation breaks | **[BREAKS]** | desktop.nix of xdt1-t, xcomm1, xlt2-s, xsvr3, xsvr4 |
| 3 | `programs.fuse` now opt-in → `borg mount` / `restic mount` restores break | **[BREAKS]** (restore path only) | borgbackup module, xsvr2 |
| 4 | Flake inputs pinned to 26.05 branches | **[BREAKS]** | `flake.nix:28,32,34` |
| 5 | New default SSH host key `ssh_host_mldsa44_ed25519_key` on every host | **[CHECK]** | openssh, state-backup, xsvr1/xsvr2 backup paths |
| 6 | fail2ban 1.1.1: socket activation, new `fail2ban` group, sshd-session filter fix, iptables action rewrite | **[CHECK]** | `modules/services/openssh/default.nix` |
| 7 | Kanidm: module now always sets `migration_path`; `kanidm`/`kanidmWithSecretProvisioning` aliases throw; unstable pin no longer needed | **[CHECK]/[IMPROVE]** | `overlays/kanidm.nix`, `modules/services/kanidm/` |
| 8 | `networking.firewall.checkReversePath` default `true` → `"loose"` | **[CHECK]** | fleet-wide (nothing sets it) |
| 9 | HM 26.11 removed every deprecated alias; nushell `loadSessionVariables` stateVersion warning | **[CHECK]** | `homemanager/` |
| 10 | GCC 16, default kernel 6.18, ZFS 2.4.5, age 1.4 (PQ keys default) | **[CHECK]** | overlays, ZFS pair, sops workflow |
| 11 | fail2ban Prometheus exporter | **[IMPROVE]** | `modules/services/monitoring/exporters.nix` |
| 12 | `nix.buildLogRetention` | **[IMPROVE]** | `hosts/base-nixos.nix` |
| 13 | `programs.ssh.hosts` structured Host blocks | **[IMPROVE]** | remotebuilds, offsite-backup |
| 14 | `programs.fish.shellFunctions` / HM fish functions | **[IMPROVE]** | `homemanager/users/xrs444/shell/fish.nix` |
| 15 | bootvine on all x86_64-linux hosts | **[NEW]** | `hosts/nixos/common/boot.nix` |
| 16 | nix-output-monitor on all Nix hosts | **[NEW]** | `modules/packages-common/default.nix` |
| 17 | carapace + nushell for xrs444, fish stays login shell | **[NEW]** | `homemanager/users/xrs444/shell/` |

---

## 1. Flake inputs  **[BREAKS]**

`flake.nix`:

```nix
home-manager.url = "github:nix-community/home-manager/release-26.11";
nixpkgs.url      = "github:nixos/nixpkgs/nixos-26.11";
nix-darwin.url   = "github:nix-darwin/nix-darwin/nix-darwin-26.11"; # LnL7 now redirects here
```

Then `nix flake update nixpkgs home-manager nix-darwin determinate deploy-rs`.
Update `nixpkgs-unstable` in a **separate** commit (it moves kanidm, atuin, vscode,
noctalia, claude-code etc. independently — see §6).

- Keep `stateVersion = "25.05"`. Nothing in this release needs a bump, and bumping changes
  PostgreSQL/Nextcloud/Flarum/Grav defaults and HM state-version defaults.
- Comments to refresh while there: `determinate-nix/default.nix` ("NixOS 25.11
  compatibility"), `exporters.nix:83`, `xdt1-t/desktop.nix:45` & `xlt1-t-vnixos/desktop.nix:83`
  ("not yet in nixos-25.11").
- **[IMPROVE]** Optional: `nixpkgs.url = "https://channels.nixos.org/nixos-26.11/nixexprs.tar.zst"`
  — smaller download, IPv6. Only if Renovate/`lockupdater.yml` handles tarball URLs; otherwise skip.
- **[CHECK]** nix-darwin 26.11 notes were not part of this review — read them before
  switching xlt1-t / xcog1.

---

## 2. SSH (`services.openssh`, `programs.ssh`)

### 2.1 New hybrid post-quantum host key  **[CHECK]**

`services.openssh.hostKeys` now defaults to rsa + ed25519 + **`mldsa44-ed25519`**
(`/etc/ssh/ssh_host_mldsa44_ed25519_key`). `sshd-keygen` creates it on first boot/switch on
every host. KEX already prefers `mlkem768x25519-sha256`.

Impact in this repo:

| Area | Effect | Action |
|------|--------|--------|
| Pinned `programs.ssh.knownHosts` (remotebuilds, letsencrypt xpbx1) and syncoid `targetHostKeys` — all `ssh-ed25519` | OpenSSH clients order host-key algorithms to prefer types already in known_hosts, so pinned ed25519 keeps being used. **No break.** | None required. |
| `StrictHostKeyChecking=accept-new` paths (deploy-rs, state-backup, acme push, offsite) | Existing entries are ed25519 → unchanged. Brand-new hosts may learn the mldsa key if the client supports it. | None. |
| **state-backup `identityPaths`** (`modules/services/state-backup/default.nix:134`) and xsvr1/xsvr2 `stateBackup.paths` | New key not backed up. After a restore, sshd generates a *different* mldsa key; any client that learned it gets "REMOTE HOST IDENTIFICATION HAS CHANGED". | Add `/etc/ssh/ssh_host_mldsa44_ed25519_key{,.pub}` to all three lists. |
| sops-nix / agenix identities | Filter `type == "ed25519"` exactly; sops uses `/etc/ssh/sops-age-key.txt` anyway. | None. |
| macOS clients (system OpenSSH) | Don't support the algorithm; just negotiate ed25519. | None. |

If you'd rather defer PQ host keys, pin the old list explicitly in `modules/services/openssh/default.nix`
(`services.openssh.hostKeys = [ {type="rsa";bits=4096;path=...;} {type="ed25519";path=...;} ];`).
**[IMPROVE]** Recommended instead: keep it, and also consider dropping the RSA host key
(nothing in the repo pins RSA host keys; only legacy *switch* configs need `+ssh-rsa`, which is
client-side).

### 2.2 `programs.ssh.hosts`  **[IMPROVE]**

New structured `Host` blocks with an explicit `order` (first-match semantics made explicit;
duplicate `order` values are an eval error). Rendered **after** `programs.ssh.extraConfig`,
and it can only emit `Host` blocks — **`Match` blocks must stay in `extraConfig`**.

Candidates:
- `modules/services/remotebuilds/default.nix:346` — the build-host `Host` block →
  `programs.ssh.hosts."${lib.concatStringsSep " " (map buildHostname buildHosts)}" = { order = 100; User = "builder"; IdentityFile = "/etc/ssh/id_builder"; ServerAliveInterval = 15; ServerAliveCountMax = 3; ConnectTimeout = 10; };`
- `hosts/nixos/xsvr2/offsite-backup.nix:68` — Synology block → `hosts.${synologyHost} = { order = 200; ... }`.
- Keep `modules/users/thomas-local.nix:67` (`Match host *.lan user thomas-local`) in `extraConfig`.

Benefit: today four modules concatenate `extraConfig` strings in module-merge order, and
`User`/`IdentitiesOnly` are first-wins — exactly the class of bug behind bug-510/524/527.

### 2.3 OpenSSH `sshd-session` logging  **[CHECK]**

fail2ban 1.1.1's `sshd` filter now also matches messages tagged `sshd-session`
(OpenSSH ≥ 9.8). Expect the jail to **count failures it previously missed** → more bans.
Given the history of bans hitting CI/deploy sources (see 3.3), watch `f2b` bans for 48h after rollout.

---

## 3. fail2ban

### 3.1 What changed  **[CHECK]**

- fail2ban **1.1.0 → 1.1.1**. Relevant upstream compatibility notes:
  - `action.d/iptables.conf` rewritten (multi-chain); custom actions using `<chain>` /
    `<_ipt_for_proto-iter>` break. **This fleet uses the iptables firewall** (`networking.nftables.enable`
    is false everywhere) → `banaction = iptables-multiport`. The repo's custom `apprise-ntfy`
    action uses no iptables tags, and `%(action_)s` pulls the stock action, so **no change needed** —
    but verify chains after upgrade (3.4).
  - Note: the comment in `openssh/default.nix` says "Keep the default **nftables** ban action" — it's
    actually iptables-multiport. Fix the comment.
  - `systemd` backend gains `rotated = false` default (far fewer open journal fds) — good for
    the Pi hosts.
  - `asterisk` filter fixed (relevant if you add a jail on xpbx1, see 3.5).
- NixOS module: **`fail2ban.socket`** (systemd socket activation) owned by new system group
  **`fail2ban`**, mode `0660` (was root, `0600`). `fail2ban-client` as root is unaffected.
  Anything non-root that talks to the socket can now be granted via the group.
- `services.prometheus.exporters.fail2ban` now runs as `DynamicUser` with
  `SupplementaryGroups = [ "fail2ban" ]` — i.e. it works without any socket permission hacks.

### 3.2 Prometheus reporting  **[IMPROVE]**

Add to `modules/services/monitoring/exporters.nix` (needs `config` in the arg list):

```nix
services.prometheus.exporters.fail2ban = lib.mkIf config.services.fail2ban.enable {
  enable = true;
  port = 9191;
  host = "0.0.0.0";      # scoped by the scrapeCidrs iptables rules below
  # exitOnError = true (default): exporter exits if the socket is gone; the exporter
  # unit restarts, and socket activation means the socket is always there anyway.
};
```

and add `9191 # fail2ban_exporter` to `exporterPorts`. The existing per-CIDR
`nixos-fw` rules then only admit the Talos node subnet.

Also required outside this repo:
- **kube-prometheus-stack (flux repo)**: add `<host>.lan:9191` to the static scrape targets
  (same list as `:9100`).
- **Alert rules** (suggested): `f2b_up == 0` for 10m (fail2ban down = SSH unprotected);
  `increase(f2b_jail_banned_total[15m]) > 0` with `jail="sshd"` routed to the same ntfy topic
  (lets you drop/keep the Apprise action — keep it for now, it's independent of the cluster);
  `f2b_errors > 0`.
- **cmrpi1** has no `monitoring-client` role (push-based Alloy): keep the exporter on
  `127.0.0.1` there and add to `modules/services/alloy-cmr/default.nix`:
  `prometheus.scrape "fail2ban" { targets = [{"__address__" = "127.0.0.1:9191"}] forward_to = [prometheus.remote_write.home.receiver] }`.
- **xlt1-t-vnixos** has fail2ban but no monitoring role — skip.

### 3.3 Centralise `ignoreIP`  **[IMPROVE]**

`ignoreIP` is currently copy-pasted per host (`172.20.3.0/24` on xsvr1–4, `172.20.1.10`
on xts1/xidm1). Given 2.3 will raise ban counts, move both into
`modules/services/openssh/default.nix` (`services.fail2ban.ignoreIP = [ "172.20.3.0/24" "172.20.1.10" ];`)
so every host (incl. xcomm1, xdt1-t, xpbx1, vocibuild) exempts the Termix pods and the deploy hub.

### 3.4 Post-upgrade verification

```bash
systemctl status fail2ban.socket fail2ban.service
fail2ban-client status sshd
fail2ban-client set sshd banip 192.0.2.1 && iptables -S | grep -i f2b && fail2ban-client set sshd unbanip 192.0.2.1
curl -s localhost:9191/metrics | grep ^f2b_
```
The test ban also fires the Apprise/ntfy notification — expected.

### 3.5 Optional jails  **[IMPROVE]**

`recidive` (long bans for repeat offenders across jails) fleet-wide; `asterisk` jail on xpbx1
only if SIP is reachable from anything beyond the LAN.

---

## 4. Kanidm

State today: all three servers (xsvr1 primary, xsvr2 + xidm1 replicas) run **1.12.x pinned
from nixpkgs-unstable** via `overlays/kanidm.nix`, because stable 1.12.0 had the broken
replication-cert issuer.

26.11 facts:
- Ships `kanidm_1_10`, `kanidm_1_11`, `kanidm_1_12` (**1.12.2**) and their
  `WithSecretProvisioning` variants. `kanidm_1_8/1_9` removed.
- `pkgs.kanidm` and `pkgs.kanidmWithSecretProvisioning` **throw** ("use a versioned package").
  The overlay already redefines both, and `modules/packages-common/kanidm/default.nix` uses
  `pkgs.kanidm` (incl. Darwin) — keep the overlay's `kanidm =` line or switch that module to
  `pkgs.kanidm_1_12`.
- New **`services.kanidm.server.entryManagement.migrations`**: JSON person/group records
  imported natively by kanidmd on startup. The module now **unconditionally** sets
  `server.settings.migration_path` (to an empty linkFarm if unused).
- Option renames are already done in this repo (`server.enable`, `unix.settings.kanidm.pam_allowed_login_groups`, …);
  the new assertion only fires on the *old* flat `unix.settings.pam_allowed_login_groups`.

Actions:
1. **[CHECK]** Because `migration_path` is now always written, confirm the pinned kanidmd
   accepts it: deploy to **xidm1 first** (replica, push-only, easiest to roll back), check
   `journalctl -u kanidm` for config parse errors, then xsvr2, then xsvr1.
2. **[IMPROVE]** Drop the unstable pin: stable 26.11 now has 1.12.2. Verify 1.12.2 contains the
   replication-cert fix (compare with what `nixpkgs-unstable` currently resolves:
   `nix eval .#nixosConfigurations.xsvr1.config.services.kanidm.package.version`), then in
   `overlays/kanidm.nix` source `pinned` from `prev` instead of `pkgsUnstable`, or delete the
   overlay and set `services.kanidm.package = pkgs.kanidm_1_12` /
   `pkgs.kanidmWithSecretProvisioning_1_12` directly. This removes the risk that an unrelated
   `nixpkgs-unstable` lock bump changes the IdM version (and kanidm forbids skipping minors).
   Keep `kanidm-provision` from stable too.
3. **[IMPROVE]** Remove the stale `kanidm_1_4` / `kanidm_1_7` aliases and their comment — the
   module default is no longer `pkgs.kanidm_1_4`.
4. **[IMPROVE, low value]** `entryManagement` can't model OAuth2 clients, so `provision.nix`
   (and the patched secret-provisioning build) must stay. Not worth migrating persons/groups
   now; if you ever do, set it **only on the primary** — every server that has it applies the
   migrations at startup.
5. **[CHECK]** The idm.xrs444.net certificate is issued by ACME on xsvr1 — §5.1 must be fixed
   or kanidm's TLS cert will eventually expire on all three servers.

---

## 5. Other breaking / behaviour changes that hit this repo

### 5.1 ACME → lego 5  **[BREAKS]**

`security.acme` now uses lego 5.x (account state migrated automatically; `lego renew` replaced by
`lego run`). `modules/services/letsencrypt/default.nix:80`:

```nix
extraLegoFlags = [ "--dns.resolvers=1.1.1.1:53" "--dns.disable-cp" ];
```

`--dns.disable-cp` is a lego v4 flag → lego 5 rejects it → **every renewal fails** (host certs,
`xpbx1.xrs444.net` push, `idm.xrs444.net` for kanidm). `--dns.resolvers` duplicates
`dnsResolver`, which the module already passes. Replace with:

```nix
defaults = {
  # ... email, dnsProvider, dnsResolver, environmentFile unchanged
  dnsAuthoritativePropagationCheck = false;  # was --dns.disable-cp
  # dnsRecursivePropagationCheck defaults to false already
};
```
(and delete `extraLegoFlags`). The old `dnsPropagationCheck` option is now a hard removal error.

**[CHECK]** after switching xsvr1: `systemctl start acme-order-renew-xpbx1.xrs444.net.service`
and `journalctl -u acme-order-renew-*` — confirm the Cloudflare env vars
(`CLOUDFLARE_DNS_API_TOKEN_FILE`, `CLOUDFLARE_PROPAGATION_TIMEOUT`, …) are still honoured by lego 5
and that the `postRun` rsync pushes still run. `/var/lib/acme` is already in xsvr1's state backup —
take a fresh snapshot before the switch.

### 5.2 `pkexec` opt-in  **[BREAKS]**

`security.polkit.enablePkexecWrapper` is new and **off** by default. GParted elevates via pkexec
and is installed in the `desktop.nix` of **xdt1-t, xcomm1, xlt2-s, xsvr3, xsvr4**. Add
`security.polkit.enablePkexecWrapper = true;` to each (or once in a shared desktop module).

### 5.3 `programs.fuse` opt-in  **[BREAKS, restore path]**

`/etc/fuse.conf` and `fusermount3` are only installed by modules that declare it (gvfs and
flatpak do). `borg mount` (borg-client hosts xdt1-t, xlt2-s) and `restic mount` (xsvr2) won't
work. Add `programs.fuse.enable = true;` in `modules/services/borgbackup/default.nix` and
`hosts/nixos/xsvr2/offsite-backup.nix`.

### 5.4 Reverse-path filter default  **[CHECK]**

`networking.firewall.checkReversePath` default changed `true` (strict) → `"loose"`. Nothing in the
repo sets it, so non-Tailscale hosts relax from strict to loose. That's harmless (and matches what
`hardening.nix` already assumes for keepalived), but if you want strict on plain leaf hosts set it
explicitly there.

### 5.5 Home Manager 26.11  **[CHECK]**

- All aliases that warned for ≥1 release are removed. Audit: repo already uses
  `programs.git.settings`, `programs.ssh.settings` + `enableDefaultConfig = false`,
  `programs.vscode.profiles`, no zsh `initExtra`, no `nixpkgs.*` under `useGlobalPkgs`. Expect a
  clean eval; any miss errors with the replacement name.
- `fonts.fontconfig.configFile.<name>.enable` default flips only at stateVersion 26.11 —
  you'll get a warning only if you use `configFile`; not used.
- fzf integrations now source packaged scripts — only matters with a custom `programs.fzf.package` (not used).

### 5.6 Toolchain / platform  **[CHECK]**

- **GCC 16** and newer Python: everything you build from source can break. Re-validate every
  override in `overlays/pkgs.nix` (giscanner distutils patch, `claude-code`, `vikunja-desktop`,
  `catppuccin-whiskers`, `openscad`, `openscad-bosl2`, `openrsat`) with `just check-overlay-cache`;
  delete ones that are no longer needed.
- Default kernel **6.18 LTS**, `zfs = zfs_2_4` (2.4.5, supports ≤ 7.3). Don't run `zpool upgrade`
  on xsvr1 until xsvr2 (replication target) is on the same ZFS — syncoid sends can fail to a
  pool with fewer features.
- RPi kernels pinned to `linux_6_12` still exist in 26.11.
- **age 1.4**: `age-keygen` now makes post-quantum keys by default and `age` warns on legacy
  keys. Existing X25519 recipients in `.sops.yaml` keep working. For new hosts keep using
  `ssh-to-age` (as vocibuild's README does) unless you've confirmed the sops version in use
  supports PQ age recipients.
- `systemd-boot` entries are renamed to `nixos-<hash>.conf` on the next switch (automatic).
- GNOME 51 on xlt2-s — check any GNOME extensions in Samantha's HM config.
- `services.nginx` now defaults `worker_processes auto` — nixcache (xsvr1) and xpbx1 don't set it,
  so no duplicate-directive error.
- AdGuard Home on cmrpi1: `settings.schema_version < 23` is no longer accepted. With
  `mutableSettings = true` and a config imported from the old Docker install, check
  `schema_version` in `/var/lib/AdGuardHome/AdGuardHome.yaml` before upgrading cmrpi1.
- Nix itself: 26.11 defaults to Nix 2.35, **but every host uses Determinate Nix**
  (`modules/services/determinate-nix/`), so the version comes from the `determinate` input.
  Re-check whether the `doCheck = false` / `pname` override is still needed after updating it.

### 5.7 Not affected (checked)

podman (unused), nextcloud/postgresql/grafana (not on NixOS here), `security.wrappers`
non-ELF (none), `systemd.user.extraConfig` / `timesyncd.extraConfig` / `logrotate.configFile` (unused),
`boot.vesa` (unused), Avahi nssmdns change (xsvr1 resolves `.local` only), userborn (unused),
scripted stage 1 (no host disables systemd initrd), `lib.nixosSystem` `extraArgs`/`check` (unused).

---

## 6. Fish

- NixOS `programs.fish.shellFunctions` is new (structured functions instead of string-concatenating
  into `interactiveShellInit`). Only `programs.fish.enable` is set at NixOS level today
  (`modules/users/xrs444.nix`), so there's nothing to migrate system-wide.
- **[IMPROVE]** The same anti-pattern lives in HM `homemanager/users/xrs444/shell/fish.nix`.
  Home Manager already has the structured equivalents:

  ```nix
  programs.fish = {
    enable = pkgs.stdenv.isLinux;
    interactiveShellInit = ''
      set -gx XDG_RUNTIME_DIR /run/user/(id -u)
    '';
    shellAliases.j = "just";
    functions.__auto_just_hint = {
      onVariable = "PWD";
      body = ''
        if test -f justfile -o -f Justfile -o -f .justfile
          echo "💡 Justfile detected! Run 'just' or 'just --list' to see available commands"
        end
      '';
    };
  };
  ```
  and drop `just --completions fish | source`: the `just` package already ships fish completions
  in `share/fish/vendor_completions.d`, so this only slows every shell start.
- Darwin fish is configured by nix-darwin (`hosts/darwin/*`), which doesn't get `shellFunctions`;
  leave it as is.

---

## 7. Nix build log retention  **[IMPROVE]**

`nix.buildLogRetention` (systemd time span) adds a `systemd-tmpfiles` age rule on
`/nix/var/log/nix/drvs` (mtime-based, cleaned daily). It applies whenever the NixOS nix-daemon
module is active and `nix.package.pname != "lix"` — the Determinate override keeps
`pname = "nix"`, so it works here.

```nix
# hosts/base-nixos.nix, next to nix.gc
nix.buildLogRetention = lib.mkDefault "30d";
```

Builders (xsvr1 CI/nixcache, xsvr2–4, xdt1-t as remote builders) accumulate most logs; measure
first with `du -sh /nix/var/log/nix/drvs` and consider `"14d"` there. Verify after deploy:
`systemd-tmpfiles --cat-config | grep drvs`. Darwin (`nix.enable = false`, Determinate-managed)
doesn't get this; add a launchd job there only if the logs actually get big.

---

## 8. Requested deployments

### 8.1 bootvine on all x86_64-linux hosts  **[NEW]**  (26.11+ only)

Hosts: xsvr1, xsvr2, xsvr3, xsvr4, xcomm1, xdt1-t, xlt2-s. All of them (and only they) import
`hosts/nixos/common/boot.nix`, so:

```nix
# hosts/nixos/common/boot.nix
services.bootvine.enable = lib.mkDefault true;
```

How it works / risks:
- Starts in the **systemd initrd** (scripted stage 1 is gone, so all hosts qualify), draws on
  **tty12** and switches the console there, survives switch-root, hands the console back when the
  display manager takes its VT or the default target is reached, and comes back for shutdown.
- **[CHECK] greetd hosts (xdt1-t, xcomm1)**: bootvine orders itself `before = display-manager.service`;
  greetd provides that as an alias and runs tuigreet on VT1. Test on **xcomm1 first** and make sure
  the greeter appears on VT1 rather than the console staying on tty12. If it misbehaves, add
  `systemd.services.bootvine.before = [ "greetd.service" ];`.
- GDM (xlt2-s) and LightDM (xsvr3/xsvr4) are regular `display-manager.service` — expected to work.
- Servers: output goes to the VGA/IPMI console only; serial consoles (xsvr3 `serial.nix` is
  ser2net-style USB devices, not the kernel console) are unaffected.
- It's a 0.1.x package: if a host ever fails to show a login prompt after boot, `Alt+F1` / disabling
  the service is the fallback. It is not a hard dependency of any target, so it can't block boot.
- It is built from source (Rust) on first deploy unless cache.nixos.org has it — it should.

### 8.2 nix-output-monitor on all Nix hosts  **[NEW]**

```nix
# modules/packages-common/default.nix — imported by every NixOS and nix-darwin host
environment.systemPackages = with pkgs; [
  # ...
  nix-output-monitor   # nom, nom-build, nom-shell
];
```
and remove the now-duplicate entry from `hosts/nixos-arm/vocibuild/default.nix:82`.
Covers all 13 NixOS hosts + xlt1-t + xcog1. (The Ansible-managed `hosts/nixable/*` machines have no
Nix and are out of scope.)

**Gotcha:** Home Manager's `programs.nom` is an **RSS reader**, not nix-output-monitor — don't use it.

**[IMPROVE]** Use it in the `justfile` build recipes (`nix build ... --log-format internal-json -v |& nom --json`
or simply `nom build ...`). Don't pipe CI (non-TTY) logs through it.

### 8.3 carapace + nushell for xrs444, fish stays default  **[NEW]**

xrs444 exists on xdt1-t, xlt1-t-vnixos (NixOS) and xlt1-t, xcog1 (Darwin). Login shell stays
`pkgs.fish` (`modules/users/xrs444.nix` and `hosts/darwin/default.nix` — untouched). New file
`homemanager/users/xrs444/shell/nushell.nix`, imported next to `fish.nix`:

```nix
{ ... }:
{
  programs.nushell = {
    enable = true;
    # HM stateVersion is 25.05: without an explicit value HM warns, and only defaults
    # to true at 26.11. true = nushell sees home.sessionVariables / system env.
    loadSessionVariables = true;
    settings.show_banner = false;
    shellAliases.j = "just";
  };

  programs.carapace = {
    enable = true;
    enableNushellIntegration = true;
    enableFishIntegration = false;   # see decision below
    # Fall back to fish's/bash's own completions for commands carapace has no spec for.
    environment.CARAPACE_BRIDGES = "fish,bash";
  };
}
```

- starship and atuin automatically add nushell integration (`home.shell.enableNushellIntegration`
  defaults to true); atuin comes from `pkgs.unstable`, which is fine for nushell.
- **Decision needed — carapace in fish:** `enableFishIntegration = true` runs
  `carapace _carapace fish | source`, which **replaces fish's native completions** for every
  command carapace knows. Recommendation: leave it off (fish's own completions are good, and
  the bridge above gives nushell fish-quality completions). If you want it on for Linux, flip it;
  on Darwin, HM fish is disabled (`fish.enable = isLinux`), so it would have to go into
  nix-darwin's `programs.fish.interactiveShellInit` instead.
- On xcog1 (headless server, `isServer`): cheap; include unless you want to keep that box minimal.
- None of this depends on 26.11 — it can land on 26.05 first.

---

## 9. Other 26.11 improvements worth considering

- **systemd-boot Automatic Boot Assessment** (`boot.loader.systemd-boot.bootCounting.enable`) on
  xsvr1–4: a generation that doesn't reach `boot-complete.target` is marked bad and the previous
  one boots automatically. Complements deploy-rs `magicRollback`, which only covers the live switch,
  not the next reboot.
- **`programs.noctalia`** NixOS module now exists — could replace `pkgs.unstable.noctalia` on
  xdt1-t / xcomm1 / xlt1-t-vnixos if the stable version is new enough.
- `services.harmonia.gc` — only relevant if nixcache ever moves to harmonia.

---

## 10. Rollout order

0. Land §8.2 / §8.3 / fish cleanup on 26.05 if you want them earlier (no dependency on 26.11).
1. Single bump commit: §1 + §5.1 + §5.2 + §5.3 + §2.1 backup paths. Build every host:
   `nix flake check` and the `just` build-all recipe; fix eval errors (HM aliases, overlays).
2. Second commit: §3.2 exporter + ignoreIP, §7 log retention, §8.1 bootvine, kanidm overlay changes.
3. Pre-flight on hosts: snapshot `/var/lib/acme` on xsvr1; kanidm online backup is current (02:00 job).
4. Deploy order. **Offline, excluded from this rollout:** xlt1-t-vnixos, xdt1-t, cmrpi1. They take the
   26.11 bump whenever they return (see "Deferred" below).
   1. **xcomm1** (canary: greetd + bootvine test) → 2. **xsvr4, xsvr3** (LightDM + bootvine,
   iptables/fail2ban checks) → 3. **xlt2-s** (GNOME 51, Handy / `systems-linux` input) →
   4. **ARM**: xts1, xpbx1, vocibuild →
   5. **kanidm**: xidm1 → xsvr2 → **xsvr1 last** (kanidm primary, ACME issuer, nixcache, CI runner).
   Reboot each x86 host once to see bootvine and the new boot entries.
5. After xsvr1: force one ACME renewal (§5.1) and confirm pushes to xpbx1 / xsvr2 / xsvr3 / xidm1.
6. Darwin (xcog1, xlt1-t) via `darwin-rebuild` after reading nix-darwin 26.11 notes.
7. Flux repo: add `:9191` scrape targets + fail2ban alert rules.
8. 48h watch: fail2ban bans (sshd-session filter), ACME timers, kanidm replication, CI deploy runs.

### Deferred: xlt1-t-vnixos, xdt1-t, cmrpi1 (offline)

- No canary VM; xcomm1 is the first host to see 26.11.
- **xdt1-t**: first deploy exercises the gtk2 allowance for OpenRSAT (`problems.handlers."gtk+"`),
  the niri `swww` → `awww` rename, pkexec wrapper and NVIDIA. Check GParted elevation and `borg mount`.
- **cmrpi1**: before deploying, confirm `schema_version >= 23` in `/var/lib/AdGuardHome/AdGuardHome.yaml`
  (§ AdGuard). The web UI address now comes from `settings.http.address`. No `:9191` scrape target until it is back.
- **xlt1-t-vnixos**: has fail2ban but no monitoring role, so no exporter target is needed.
- Last eval on 26.11: all three evaluate (xlt1-t-vnixos and cmrpi1 verified; xdt1-t after the gtk2 fix).

## 11. Validation checklist (per host)

- `systemctl --failed` empty; `nixos-version` shows 26.11.
- `ls /etc/ssh/ssh_host_mldsa44_ed25519_key*`; `ssh -o HostKeyAlgorithms=ssh-ed25519 <host>` still matches pinned keys.
- §3.4 fail2ban commands; `curl -s <host>.lan:9191/metrics` from the cluster.
- `systemd-tmpfiles --cat-config | grep drvs`.
- `which nom`; x86: `systemctl status bootvine` (inactive/exited after boot is expected).
- xsvr1: ACME renewal journal, `kanidmd` healthy, replication to xsvr2/xidm1.
- xdt1-t: GParted elevates; `borg mount` works.

---

## 12. Rollout log (as executed, 2026-12-07 → 2026-12-14)

**Pin:** nixpkgs `4d32be5` (`nixos-26.11` head, 2026-12-08). The first pin, `dd3cfca` (12-03),
had no aarch64-darwin cache for `nodejs-slim`, `scikit-learn` or `llama-cpp`, which broke xcog1.
home-manager `release-26.11` and nix-darwin `nix-darwin-26.11` are as in §1.

**How it actually went:** CI (`Build and Deploy`) deploys every host in one run, so the order in §10 was
not followed. Result: xsvr1, xsvr2, xsvr3, xsvr4, xcomm1, xts1, xidm1, xpbx1 and vocibuild activated on
26.11. xlt1-t-vnixos, xdt1-t and cmrpi1 are offline and were skipped; xlt2-s was powered off. xlt1-t
(darwin) was rebuilt by hand; xcog1 was updated from another session.

### 12.1 Fixes needed beyond the plan

| Issue | Where | Fix |
|---|---|---|
| gtk2 marked broken (OpenRSAT's binary is GTK2, even v0.4.519) | xdt1-t | `nixpkgs.config.problems.handlers."gtk+".broken = "warn"` in `desktop.nix` |
| `swww` renamed `awww` | niri HM config | package, user unit and `awww img` calls renamed |
| Handy's `bun2nix` flake enumerates x86_64-darwin (dropped in 26.11) | `flake.nix` / lock | new `systems-linux` input (`nix-systems/default-linux`) followed by `handy/bun2nix`; `handy.inputs.bun2nix.url` pinned explicitly (CI failed with `cannot find flake 'flake:bun2nix'`) |
| Handy link error `-lsqlite3` | xlt2-s | `pkgs.sqlite` added via `overrideAttrs` in `apps.nix` (not yet built: xlt2-s was off) |
| `-minimal` image evals (pre-existing bugs) | `lib/default.nix`, x86 `minimal.nix` | pass `enableHomeManager = false`; `canTouchEfiVariables` priority clash. Four more `-minimal` configs still fail for their own reasons (xdt1-t, xlt2-s, xidm1, vocibuild); CI does not build them |
| `services.adguardhome.host/port` deprecated | adguard module | `settings.http.address` |
| `services.journald.extraConfig` removed | xidm1 | `services.journald.settings.Journal.SystemMaxUse` |
| xcog1 from-source build failures | darwin | uncached `httpcore2`, `llama-cpp` and `mlx-vlm` fail their own tests: `doCheck = false` in `overlays/pkgs.nix` (httpcore2) and in the xcog1 overlay (llama-cpp, mlx-vlm). The darwin-wide `inline-snapshot` override was removed because it changed `pydantic → lief → nodejs-slim` and forced a from-source nodejs. **mlx-vlm needs a runtime check**: 13 tests fail against mlx 0.32.4, including `test_qwen2_vl` (`tile()`), and Qwen2.5-VL is the served model |
| mlx-vlm marked broken | llm-stack | `nixpkgs.config.problems.handlers.mlx-vlm.broken = "warn"` |

### 12.2 Disk incidents and the automation added

- **xidm1** (14 GB SD card): the 26.11 closure copy hit 91% and deploy-rs rolled the activation back. Fixed by
  rebooting out of the booted 26.05 system and GC. xidm1 now has daily GC of generations older than 2 days,
  a 100 MB journal cap, and `min-free`/`max-free` of 1/4 GiB.
- **xsvr3**: `/` at 88% with only 37 GB in the store. The cause was `/nix/var/nix/builds` (~270 GB of
  leftover build trees). Clearing entries older than 2 hours took `/` to 30%. Now every NixOS host has the
  tmpfiles age rule `e /nix/var/nix/builds - - - 2d` (confirmed installed on xsvr1–4) and `min-free`/`max-free`
  of 10/30 GiB (`hosts/base-nixos.nix`).
  **Correction 2026-12-15:** the first version set only `nix.settings.min-free`/`max-free`. Determinate Nix
  ignores `nix.settings` for daemon settings and reads only `/etc/nix/nix.custom.conf`, so `nix show-config`
  still said `min-free = 0` on xsvr1–4 (xsvr2–4 already had 10/50 GiB set the same ineffective way). Fixed in
  `e990c4fc`: the values are rendered from `nix.settings` into `nix.custom.conf`, so per-host values (xsvr2–4
  10/50 GiB, xidm1 1/4 GiB) now apply, and the existing `restartTriggers` restart `nix-daemon`.
  **Verify after that deploy**: `nix show-config | grep -E "min-free|max-free"` on each host.
- **Alerts** (flux `c6c1703d`): `HostRootDiskUsageHigh` (<20% free, 15m), `HostRootDiskUsageCritical` (<10%, 10m),
  `HostRootDiskFillingUp` (24h projection), plus `Fail2banExporterDown`, `Fail2banSocketErrors`,
  `Fail2banBanSurge`, and a `ScrapeConfig` for `:9191` on xsvr1–4, xidm1, xts1, xpbx1.

### 12.3 Verified

- All reachable hosts run `26.11.20261208.4d32be5`, no failed units, `:9191/metrics` serves `f2b_*`
  (12 series), both mldsa44 host key files exist, `nom` is installed.
- ACME: timers ran on every host after deploy, no ACME unit failed, lego 5 accepted the new
  `dnsAuthoritativePropagationCheck`/`dnsRecursivePropagationCheck` flags. A *forced* renewal was not done.
- Kanidm: xidm1 replication healthy after the deploy (`migration_path` change accepted).
- **bootvine on greetd (xcomm1)**: after reboot, `bootvine` started, handed the console over and exited;
  `greetd`/`display-manager` active.

### 12.4 Still open

- ~~Reboots~~ **Done 2026-12-14/15**: xsvr1–4 (nodes drained; Longhorn `block-if-contains-last-replica` stalled the
  `instance-manager` eviction on two idle detached volumes, so the drain was finished by rebooting), xcomm1, xidm1,
  xts1, xpbx1 all booted 26.11 (`booted == current`, no failed units, bootvine ran on xsvr1–4 and xcomm1).
  xcomm1 is not reachable from the Mac's tool process (local-network block), only from a terminal.
- Longhorn volume review: Hermes card `t_0a943572` (`beets-state`, `hermes-k-data` single replica on xsvr4,
  orphan `pvc-58b2f853`).
- Forced ACME renewal on xsvr1 (needs sudo) and confirm the push to xpbx1/xsvr2/xsvr3/xidm1.
- xcog1: after the rebuild, test the Qwen2.5-VL (`mlx-vlm`) daemon.
- Add fail2ban scrape targets for xcomm1, xdt1-t, xlt2-s once their exporters are confirmed.
- Offline hosts (§10 Deferred): xdt1-t also needs its builder host key refreshed in `ssh_known_hosts`
  (CI saw `REMOTE HOST IDENTIFICATION HAS CHANGED`); cmrpi1 needs the AdGuard `schema_version >= 23` check.
- vocibuild did not resolve by name from the workstation.
- `ssh` to `xcomm1.lan` also tries a bogus `::` AAAA record; and plain-IP SSH offers no key (the `Match host *.lan`
  stanzas only apply to names).
