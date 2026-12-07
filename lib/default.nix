# Summary: Core Nix library for HomeProd, provides functions for Home Manager and NixOS configuration generation.
{
  inputs,
  outputs,
  stateVersion,
  hosts,
  overlays,
}:

rec {
  # Exposes nixpkgs-unstable as `pkgs.unstable` for Home Manager configs.
  # Shared by mkAllHomes and mkHome so the two can't drift apart.
  unstableOverlay = final: prev: {
    unstable = import inputs.nixpkgs-unstable {
      system = final.stdenv.hostPlatform.system;
      config.allowUnfree = true;
    };
  };

  # Generate all Home Manager configurations for all users in hosts
  # Filters out hosts with enableHomeManager = false (those use integrated HM via Darwin/NixOS modules)
  mkAllHomes =
    let
      homeHosts = inputs.nixpkgs.lib.filterAttrs (
        _: v: (v.type == null || v.type == "nixos" || v.type == "darwin") && (v.enableHomeManager or true) # Exclude hosts with enableHomeManager = false
      ) hosts;
    in
    inputs.nixpkgs.lib.mapAttrs (
      hostName: hostConfig:
      inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = import inputs.nixpkgs {
          system = hostConfig.platform;
          config.allowUnfree = true;
          overlays = overlays ++ [ unstableOverlay ];
        };
        extraSpecialArgs = {
          inherit inputs outputs stateVersion;
          hostName = hostName;
          username = hostConfig.user;
          desktop = hostConfig.desktop or null;
          platform = hostConfig.platform;
        };
        modules = [
          inputs.catppuccin.homeModules.catppuccin
          { catppuccin.autoEnable = inputs.nixpkgs.lib.mkDefault false; catppuccin.enable = inputs.nixpkgs.lib.mkDefault true; }
          (
            { config, specialArgs, ... }:
            {
              home.username = specialArgs.username;
              home.homeDirectory =
                if specialArgs.platform == "aarch64-darwin" || specialArgs.platform == "x86_64-darwin" then
                  "/Users/${specialArgs.username}"
                else
                  "/home/${specialArgs.username}";
            }
          )
          (../homemanager/users + "/${hostConfig.user}/default.nix")
        ];
      }
    ) homeHosts;
  mkAllNixosConfigs =
    let
      nixosHosts = inputs.nixpkgs.lib.filterAttrs (_: v: v.type == "nixos") hosts;
    in
    inputs.nixpkgs.lib.mapAttrs mkNixosConfig nixosHosts;

  mkAllDarwinConfigs =
    let
      darwinHosts = inputs.nixpkgs.lib.filterAttrs (_: v: v.type == "darwin") hosts;
    in
    inputs.nixpkgs.lib.mapAttrs mkDarwinConfig darwinHosts;
  mkHome =
    hostName: hostConfig:
    let
      userConfigPath = ../homemanager/users/${hostConfig.user}/default.nix;
      hmConfig = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = import inputs.nixpkgs {
          system = hostConfig.platform;
          config.allowUnfree = true;
          overlays = overlays ++ [ unstableOverlay ];
        };
        extraSpecialArgs = {
          inherit inputs outputs stateVersion;
          username = hostConfig.user;
          desktop = hostConfig.desktop or null;
          platform = hostConfig.platform;
        };
        modules = [
          (
            { config, specialArgs, ... }:
            {
              home.username = specialArgs.username;
              home.homeDirectory =
                if specialArgs.platform == "aarch64-darwin" || specialArgs.platform == "x86_64-darwin" then
                  "/Users/${specialArgs.username}"
                else
                  "/home/${specialArgs.username}";
            }
          )
          userConfigPath
        ];
      };
    in
    {
      config = hmConfig;
      pkgs = hmConfig.pkgs;
    };

  # Build Darwin configurations
  mkDarwinConfig =
    hostName: hostConfig:
    let
      modulesList = [
        {
          nixpkgs.overlays = overlays;
          nixpkgs.config.allowUnfree = true;
        }
        inputs.sops-nix.darwinModules.sops
        ../hosts/darwin/default.nix
        (../hosts/darwin + "/${hostName}")
      ]
      ++ (
        # Enable Home Manager integration for Darwin hosts unless explicitly disabled
        if !(hostConfig.enableHomeManager or true) then
          [ ]
        else
          [
            inputs.home-manager.darwinModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "backup";
                sharedModules = [
                  inputs.catppuccin.homeModules.catppuccin
                  { catppuccin.autoEnable = inputs.nixpkgs.lib.mkDefault false; catppuccin.enable = inputs.nixpkgs.lib.mkDefault true; }
                ];
                extraSpecialArgs = {
                  inherit inputs outputs stateVersion;
                  hostName = hostName;
                  username = hostConfig.user;
                  desktop = hostConfig.desktop or null;
                  platform = hostConfig.platform;
                };
                users.${hostConfig.user} = ../homemanager;
              };
            }
          ]
      );
    in
    inputs.nix-darwin.lib.darwinSystem {
      system = hostConfig.platform;
      specialArgs = {
        inherit inputs stateVersion;
        hostname = hostName;
        username = hostConfig.user;
        platform = hostConfig.platform;
        desktop = hostConfig.desktop or null;
        hostRoles = hostConfig.roles or [ ];
      };
      modules = modulesList;
    };

  # Build NixOS configurations
  mkNixosConfig =
    hostName: hostConfig:
    let
      isArm = hostConfig.platform == "aarch64-linux";
      modulesList = [
        { nixpkgs.overlays = overlays; }
        inputs.disko.nixosModules.disko
      ]
      ++ [
        (import
          (
            if isArm then ../hosts/nixos-arm/${hostName}/default.nix else ../hosts/nixos/${hostName}/default.nix
          )
          {
            inherit inputs stateVersion overlays;
            hostname = hostName;
            username = hostConfig.user;
            platform = hostConfig.platform;
            desktop = hostConfig.desktop or null;
            hostRoles = hostConfig.roles or [ ];
            lib = inputs.nixpkgs.lib;
            config = { };
            pkgs = import inputs.nixpkgs { system = hostConfig.platform; };
          }
        )
      ];

    in
    inputs.nixpkgs.lib.nixosSystem {
      system = hostConfig.platform;
      specialArgs = {
        inherit inputs stateVersion;
        hostname = hostName;
        username = hostConfig.user;
        platform = hostConfig.platform;
        desktop = hostConfig.desktop or null;
        isWorkstation = (hostConfig.desktop or null) != null;
        minimalImage = false;
        hostRoles = hostConfig.roles or [ ];
        generateManCache = hostConfig.generateManCache or false;
        enableHomeManager = hostConfig.enableHomeManager or true;
        lib = inputs.nixpkgs.lib;
      };
      modules = modulesList;
    };
  mkMinimalNixosConfig =
    hostName: hostConfig:
    let
      isArm = hostConfig.platform == "aarch64-linux";
      modulesList = [
        { nixpkgs.overlays = overlays; }
        {
          # Pass minimalImage and enableWifi to all modules
          _module.args = {
            minimalImage = true;
            hostname = hostName;
          };
          # Configure WiFi if enabled for this host. mkDefault so NetworkManager's own
          # internal `wireless.enable = true` (set when NM is active and not using iwd)
          # doesn't conflict with this at the same priority.
          networking.wireless.enable = inputs.nixpkgs.lib.mkDefault (hostConfig.enableWifi or false);
        }
      ]
      ++ [
        inputs.disko.nixosModules.disko
      ]
      ++ (
        if isArm then
          [
            (import (inputs.nixpkgs + "/nixos/modules/installer/sd-card/sd-image.nix"))
            ../modules/sdImage/base.nix
          ]
        else
          [ ]
      )
      ++ [
        (
          if isArm then ../hosts/nixos-arm/${hostName}/minimal.nix else ../hosts/nixos/${hostName}/minimal.nix
        )
      ];
    in
    inputs.nixpkgs.lib.nixosSystem {
      system = hostConfig.platform;
      specialArgs = {
        inherit inputs stateVersion;
        hostname = hostName;
        username = hostConfig.user;
        platform = hostConfig.platform;
        desktop = hostConfig.desktop or null;
        isWorkstation = (hostConfig.desktop or null) != null;
        minimalImage = true;
        hostRoles = hostConfig.roles or [ ];
        generateManCache = hostConfig.generateManCache or false;
        # Module-arg defaults (`enableHomeManager ? true` in base-nixos.nix) are
        # never used by the module system, so every arg must be provided.
        enableHomeManager = false;
      };
      modules = modulesList;
    };
  forAllHosts =
    f:
    let
      nixosHosts = builtins.filter (host: hosts.${host}.type == "nixos") (builtins.attrNames hosts);
    in
    builtins.listToAttrs (
      map (host: {
        name = "${host}-minimal";
        value = f host hosts.${host};
      }) nixosHosts
    );
  forAllSystems = inputs.nixpkgs.lib.genAttrs [
    "x86_64-linux"
    "aarch64-linux"
    "x86_64-darwin"
    "aarch64-darwin"
  ];
}
