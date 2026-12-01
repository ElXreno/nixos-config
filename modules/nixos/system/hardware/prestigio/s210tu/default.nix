{
  config,
  namespace,
  lib,
  ...
}:
let
  inherit (lib) mkIf mkEnableOption;
  cfg = config.${namespace}.system.hardware.prestigio.s210tu;
in
{
  options.${namespace}.system.hardware.prestigio.s210tu = {
    enable = mkEnableOption "managing Prestigio S210TU stuff" // {
      default = config.${namespace}.facts.system.board == "S210TU";
      defaultText = "Whether the SMBIOS board is S210TU.";
    };
  };

  config = mkIf cfg.enable {
    ${namespace}.system.hardware.ddc.enable = false;

    boot.loader.efi.canTouchEfiVariables = false;

    services.udev = {
      extraHwdb = ''
        evdev:atkbd:dmi:*:svnPrestigio:pnMultipadVisconte2:*
          KEYBOARD_KEY_db=prog1
      '';
      extraRules = ''
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:15.0|0000:00:1a.0|0000:00:1b.0|0000:00:1c.1|0000:00:1c.2|0000:00:1c.3|0000:04:00.0", TEST=="power/control", ATTR{power/control}="auto"
      '';
    };
  };
}
