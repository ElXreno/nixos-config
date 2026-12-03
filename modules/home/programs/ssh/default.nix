{
  config,
  namespace,
  lib,
  ...
}:
let
  inherit (lib) mkIf mkEnableOption;
  cfg = config.${namespace}.programs.ssh;
in
{
  options.${namespace}.programs.ssh = {
    enable = mkEnableOption "managing ssh";
  };

  config = mkIf cfg.enable {
    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings = {
        "*" = {
          HostKeyAlgorithms = "^ssh-mldsa44-ed25519-cert,ssh-mldsa44-ed25519";
          ServerAliveInterval = 10;
          ServerAliveCountMax = 3;
          SetEnv.TERM = "xterm-256color";
        };
        "smok kurwa" = {
          ForwardAgent = true;
        };
        "biba" = {
          HostName = "109.171.24.112";
        };
        "boba" = {
          HostName = "109.171.24.112";
          Port = 23;
        };

        "nixbuild" = {
          HostName = "eu.nixbuild.net";
          IdentityFile = "~/.ssh/nixbuild";
          IdentitiesOnly = true;
        };

        "github.com gitlab.com gerrit.aospa.co aur.archlinux.org gitlab.tenders-ai.ru" = {
          IdentityFile = "~/.ssh/id_ecdsa-git";
        };
      };
    };
  };
}
