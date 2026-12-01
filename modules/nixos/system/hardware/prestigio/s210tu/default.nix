{
  config,
  namespace,
  lib,
  pkgs,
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
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:15.0|0000:00:1a.0|0000:00:1b.0|0000:00:1c.1|0000:00:1c.2|0000:00:1c.3|0000:00:1d.0|0000:02:00.0", TEST=="power/control", ATTR{power/control}="auto"
        ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="03eb", ATTR{idProduct}=="8c25", TEST=="power/control", ATTR{power/wakeup}="enabled", ATTR{power/control}="auto"
        ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="048d", ATTR{idProduct}=="8380", TEST=="power/control", ATTR{power/wakeup}="enabled", ATTR{power/control}="auto"
        ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="8087", ATTR{idProduct}=="07e6", TEST=="power/wakeup", ATTR{power/wakeup}="enabled"
        ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="05e3", ATTR{idProduct}=="0608", TEST=="power/wakeup", ATTR{power/wakeup}="enabled"
      '';
    };

    systemd.services.s210tu-camera-sleep = {
      description = "Disable RTS5875 webcam port across suspend";
      wantedBy = [ "sleep.target" ];
      before = [ "sleep.target" ];
      unitConfig.StopWhenUnneeded = true;
      path = [ pkgs.coreutils ];
      script = ''
        for dev in /sys/bus/usb/devices/*; do
          if [ -r "$dev/idVendor" ] && [ -r "$dev/idProduct" ] \
            && [ "$(cat "$dev/idVendor")" = "5986" ] \
            && [ "$(cat "$dev/idProduct")" = "0653" ] \
            && [ -L "$dev/port" ]; then
            port=$(readlink -f "$dev/port")
            echo "$port" > /run/s210tu-rts5875-port
            echo 1 > "$port/disable"
            for _ in $(seq 1 20); do
              [ ! -e "$dev" ] && break
              sleep 0.1
            done
            break
          fi
        done
      '';
      preStop = ''
        if [ -r /run/s210tu-rts5875-port ]; then
          port=$(cat /run/s210tu-rts5875-port)
          rm -f /run/s210tu-rts5875-port
          if [ -w "$port/disable" ]; then
            echo 0 > "$port/disable"
          fi
        fi
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
    };
  };
}
