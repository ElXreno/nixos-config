{
  inputs,
  self,
  lib,
  flake-parts-lib,
  ...
}:
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { config, pkgs, ... }:
    let
      settings =
        (lib.evalModules {
          modules = [
            "${inputs.git-hooks-nix}/modules/all-modules.nix"
            {
              rootSrc = self.outPath;
              tools = import "${inputs.git-hooks-nix}/nix/call-tools.nix" pkgs;
              install.marker = "flakeModules/git-hooks.nix";
              hooks = {
                treefmt = {
                  enable = true;
                  package = lib.mkOverride 900 config.treefmt.build.wrapper;
                };
                convco = {
                  enable = true;
                  settings.configPath = toString (
                    (pkgs.formats.yaml { }).generate "convco.yaml" {
                      stripRegex = "^(fixup|squash|amend)! ";
                    }
                  );
                };
              };
            }
          ];
          specialArgs = { inherit pkgs; };
        }).config;
    in
    {
      options.pre-commit.devShell = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
      };

      config = {
        checks.pre-commit = settings.run;
        pre-commit.devShell = pkgs.mkShell {
          inherit (settings) shellHook;
          nativeBuildInputs = settings.enabledPackages;
        };
      };
    }
  );
}
