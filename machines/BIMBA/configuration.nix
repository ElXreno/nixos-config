{
  namespace,
  ...
}:

{
  imports = [
    ./network.nix
    ./llm.nix
  ];

  ${namespace} = {
    tailscale.trusted = false;

    system = {
      ccache = {
        enable = true;
        aliases = [ "/nix/ccache" ];
      };
      networking.dns.addresses = {
        v4 = "159.195.56.52";
        v6 = "2a0a:4cc0:c1:e9be::";
      };

      networking.tunnels = {
        warp.enable = true;
        airvpn = {
          mtu = 1440;
          # Piautos and Amansinaya, entry 3
          endpoints = [
            "134.19.178.169:1637"
            "146.70.179.196:1637"
          ];
        };
      };

      fs.zfs = {
        hostId = "0fa43409";
        remoteUnlock.enable = true;
        autoSnapshot.filesystems = {
          "rpool/home-persist" = true;
          "rpool/root-persist" = true;
          "rpool/root-persist/matrix" = true;
          "rpool/root-persist/minecraft" = true;
          "rpool/root-persist/postgres" = true;
        };
      };
    };

    services = {
      clickhouse = {
        nativePort = 9010;
        httpPort = 8124;
        memoryRatio = 0.9;
        maxMemory = 12884901888;
      };
      matrix.enable = false;
      niks3 = {
        enable = true;
        capacity = "500GB";
      };
      nix-farm = {
        enable = true;
        ci.enable = true;
      };
      nixbot = {
        enable = true;
        repositories = {
          "ElXreno/agent-kit" = {
            url = "https://github.com/ElXreno/agent-kit";
            extraBranches = [ "renovate/*" ];
          };
          "ElXreno/roj" = {
            url = "https://github.com/ElXreno/roj";
            extraBranches = [ "renovate/*" ];
          };
          "ElXreno/nixos-config" = {
            url = "https://github.com/ElXreno/nixos-config";
            extraBranches = [
              "auto-update"
              "renovate/*"
            ];
          };
        };
      };
      minecraft.atm10.enable = false;
      minecraft.atm10-sky.enable = false;
      minecraft.gtnh.enable = false;
      caddy = {
        enable = true;
        enableDefaultVhost = true;
      };

      ripe-atlas.enable = true;

      roj = {
        enable = true;
        forwardedPort = 38320;
        scalingFactor = 25;
        web = {
          enable = true;
          domain = "roj.elxreno.com";
          posters = true;
          classifier = true;
          reindexMemory = 4000000000;
        };
      };
    };
  };

  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];
}
