{
  description = "Native macOS notch HUD for YubiKey touch prompts";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      darwinSystems = [
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs darwinSystems (
          system:
          f {
            inherit system;
            pkgs = nixpkgs.legacyPackages.${system};
          }
        );

      mkPackage =
        pkgs:
        pkgs.stdenv.mkDerivation (finalAttrs: {
          pname = "yknotch";
          version = pkgs.lib.trim (builtins.readFile ./VERSION);
          src = self;
          doCheck = true;
          checkTarget = "test";

          makeFlags = [
            "PREFIX=${placeholder "out"}"
            "VERSION=${finalAttrs.version}"
          ];

          meta = {
            description = "Native macOS notch HUD for YubiKey touch prompts";
            homepage = "https://github.com/syhner/yknotch";
            license = pkgs.lib.licenses.mit;
            platforms = pkgs.lib.platforms.darwin;
            mainProgram = "yknotch";
          };
        });

      mkModule =
        target:
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.services.yknotch;
          agentConfig = {
            ProgramArguments = [
              (lib.getExe cfg.package)
              "run"
            ]
            ++ lib.optional cfg.silent "--silent"
            ++ lib.optional cfg.webauthn "--webauthn";
            KeepAlive = true;
            RunAtLoad = true;
            ProcessType = "Interactive";
          };
        in
        {
          options.services.yknotch = {
            enable = lib.mkEnableOption "yknotch, a macOS notch HUD for YubiKey touch prompts";

            package = lib.mkOption {
              type = lib.types.package;
              default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
              defaultText = lib.literalExpression "yknotch.packages.\${pkgs.stdenv.hostPlatform.system}.default";
              description = "The yknotch package to use.";
            };

            silent = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Disable sound effects.";
            };

            webauthn = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Detect browser WebAuthn FIDO2 touch prompts.";
            };
          };

          config = lib.mkIf cfg.enable (
            if target == "home-manager" then
              {
                home.packages = [ cfg.package ];
                launchd.agents.yknotch = {
                  enable = true;
                  config = agentConfig;
                };
              }
            else
              {
                environment.systemPackages = [ cfg.package ];
                launchd.user.agents.yknotch.serviceConfig = agentConfig;
              }
          );
        };
    in
    {
      packages = forAllSystems (
        { pkgs, ... }:
        let
          yknotch = mkPackage pkgs;
        in
        {
          default = yknotch;
          inherit yknotch;
        }
      );

      checks = forAllSystems ({ system, ... }: { inherit (self.packages.${system}) yknotch; });

      overlays.default = _final: prev: {
        yknotch = mkPackage prev;
      };

      homeManagerModules.default = mkModule "home-manager";
      darwinModules.default = mkModule "nix-darwin";

      devShells = forAllSystems (
        { pkgs, system }:
        {
          default = pkgs.mkShell {
            inputsFrom = [ self.packages.${system}.default ];
            packages = [ pkgs.nixfmt ];
          };
        }
      );

      formatter = forAllSystems ({ pkgs, ... }: pkgs.nixfmt);
    };
}
