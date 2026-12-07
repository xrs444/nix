{ inputs, ... }:
# Pin kanidm to one explicit minor version for the whole fleet (servers, unix
# clients, Darwin CLI).
#
# Source: the *stable* nixpkgs input. Until NixOS 26.05 this came from
# nixpkgs-unstable because stable's 1.12.0 had the broken replication-cert
# issuer; 26.11 ships 1.12.2 (newer than the 1.12.1 the unstable pin last
# resolved to), so the unstable dependency is gone and a nixpkgs-unstable lock
# bump can no longer change the IdM version behind our backs.
#
# To upgrade: change pinnedVersion (e.g. "kanidm_1_13"). Kanidm forbids
# skipping minor versions (https://kanidm.github.io/kanidm/stable/server_updates.html),
# so step one minor at a time and roll replicas (xidm1, xsvr2) before xsvr1.
#
# The unversioned `kanidm` / `kanidmWithSecretProvisioning` attributes throw in
# nixpkgs >= 26.11 ("use a versioned package") — they're redefined here because
# modules/packages-common/kanidm uses pkgs.kanidm and the NixOS module's
# package option defaults to it.
let
  pinnedVersion = "kanidm_1_12";
in
(final: prev:
  let
    pinned = prev.${pinnedVersion};
    pinnedWithProvisioning = prev."kanidmWithSecretProvisioning_${prev.lib.removePrefix "kanidm_" pinnedVersion}";
  in
  {
    kanidm = pinned;
    kanidmWithSecretProvisioning = pinnedWithProvisioning;
  })
