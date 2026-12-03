{
  inventory.instances.sshd = {
    roles.server.tags = [ "all" ];
    roles.server.settings = {
      authorizedKeys =
        let
          sshKeys = import ../_ssh-keys.nix;
        in
        {
          root = sshKeys.desktop;
          root-pq = sshKeys.pq;
        };
      hostKeys.mldsa44Ed25519.enable = true;
    };
  };
}
