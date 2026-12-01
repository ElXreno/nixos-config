{
  config,
  namespace,
  lib,
  ...
}:

let
  inherit (lib) mkIf mkEnableOption;
  cfg = config.${namespace}.roles.tablet;
in
{
  options.${namespace}.roles.tablet = {
    enable = mkEnableOption "tablet configuration";
  };

  config = mkIf cfg.enable {
    ${namespace} = {
      roles.laptop.enable = true;
    };

    hardware.sensor.iio.enable = true;

    security.soteria.enable = false;
    services = {
      colord.enable = false;
      pipewire.extraConfig = {
        client."80-resample"."stream.properties"."resample.quality" = 4;
        pipewire-pulse."80-resample"."stream.properties"."resample.quality" = 4;
        pipewire."80-no-x11-bell"."context.properties"."module.x11.bell" = false;
      };
    };
  };
}
