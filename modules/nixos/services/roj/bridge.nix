{
  config,
  inputs,
  namespace,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.${namespace}.services.roj.bridge;
  ports = config.${namespace}.ports;
  generatorName = "roj-bridge-${config.networking.hostName}";
  serverEndpointId = inputs.clan-core.clanLib.getPublicValue {
    flake = config.clan.core.settings.directory;
    machine = cfg.serverMachine;
    generator = "roj-iroh";
    file = "endpoint-id";
    default = "";
  };
in
{
  options.${namespace}.services.roj.bridge = {
    enable = mkEnableOption "the roj local Torznab bridge";
    port = mkOption {
      type = types.port;
      default = 8481;
      description = "Local TCP port the Torznab bridge listens on.";
    };
    relayUrl = mkOption {
      type = types.str;
      default = "https://roj.elxreno.com";
      description = "Base URL of the roj-web embedded iroh relay.";
    };
    serverMachine = mkOption {
      type = types.str;
      default = "BIMBA";
      description = "Clan machine hosting roj-web whose public endpoint ID the bridge connects to.";
    };
  };

  config = mkIf cfg.enable {
    ${namespace}.ports.roj-bridge = cfg.port;

    clan.core.vars.generators.${generatorName} = {
      share = false;
      files."secret-key".secret = true;
      files."endpoint-id".secret = false;
      runtimeInputs = [
        pkgs.roj-web
        pkgs.coreutils
      ];
      script = ''
        roj-web keygen --out "$out/secret-key" | tr -d '\n' > "$out/endpoint-id"
      '';
    };

    services.roj-bridge = {
      enable = true;
      package = pkgs.roj-bridge;
      listen = "127.0.0.1:${toString ports.roj-bridge}";
      inherit serverEndpointId;
      inherit (cfg) relayUrl;
      secretKeyFile = config.clan.core.vars.generators.${generatorName}.files."secret-key".path;
    };
  };
}
