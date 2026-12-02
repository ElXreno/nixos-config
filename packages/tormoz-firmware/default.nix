{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchgit,
  requireFile,
  symlinkJoin,
  writeShellApplication,
  coreboot-toolchain,
  python3,
  bison,
  flex,
  imagemagick,
  git,
  nasm,
  pkg-config,
  libuuid,
  openssl,
  zlib,
  ncurses,
  flashrom,
  openssh,
  coreutils,
  diffutils,
}:
let
  blobs = requireFile {
    name = "tormoz-firmware-blobs";
    hashMode = "recursive";
    hash = "sha256-/qA1sz44JpIn/8KLb6Pv0FaUTnrRy8SE55JMfiLQxxQ=";
    message = "The descriptor, TXE, MRC, VBT, GOP and B3 microcode cut from the TORMOZ flash dump are kept in the niks3 cache under the pin tormoz-firmware-blobs.";
  };

  vboot = fetchgit {
    url = "https://review.coreboot.org/vboot.git";
    rev = "f691f7675d46c8f4726146803543a095b68477c5";
    hash = "sha256-x+t+Ps0bpL+5d9n5PDveKIAL3JqEa1ZOLBu1FggVm5g=";
  };

  edk2 = fetchgit {
    url = "https://github.com/mrchromebox/edk2";
    rev = "7b08bcafb3e46df1a8164780efc3c687512eff88";
    fetchSubmodules = true;
    hash = "sha256-pV5j0SWVgacnDKRjHAIqsUtlFQrEzwyPFJWLOs0dYzE=";
  };

  toolchain = symlinkJoin {
    name = "coreboot-toolchain";
    paths = [
      coreboot-toolchain.i386
      coreboot-toolchain.x64
    ];
  };

  tormoz-firmware = stdenv.mkDerivation {
    pname = "tormoz-firmware";
    version = "0-unstable-2026-12-02";

    src = fetchFromGitHub {
      owner = "ElXreno";
      repo = "coreboot";
      rev = "b63b34501b5e77c126300121aa8c717a9b38b97d";
      hash = "sha256-rCuSxgEXSu59EWnUEUvGe2vakZWn3Ozcn3cQ2ELzDok=";
    };

    nativeBuildInputs = [
      python3
      bison
      flex
      imagemagick
      git
      nasm
      pkg-config
    ];

    buildInputs = [
      libuuid
      openssl
      zlib
      ncurses
    ];

    hardeningDisable = [ "all" ];
    enableParallelBuilding = true;

    env = {
      XGCCPATH = "${toolchain}/bin/";
      BUILD_TIMELESS = "1";
    };

    postPatch = ''
      patchShebangs util

      rm -rf 3rdparty/vboot
      cp -r ${vboot} 3rdparty/vboot
      chmod -R u+w 3rdparty/vboot

      export HOME=$TMPDIR
      mkdir -p payloads/external/edk2/workspace
      cp -r ${edk2} payloads/external/edk2/workspace/mrchromebox
      chmod -R u+w payloads/external/edk2/workspace/mrchromebox
      patchShebangs payloads/external/edk2/workspace/mrchromebox > /dev/null
      cp -r ${./TabletButtonsDxe} payloads/external/edk2/workspace/mrchromebox/UefiPayloadPkg/TabletButtonsDxe
      chmod -R u+w payloads/external/edk2/workspace/mrchromebox/UefiPayloadPkg/TabletButtonsDxe
      git -C payloads/external/edk2/workspace/mrchromebox init -q -b master
      git -C payloads/external/edk2/workspace/mrchromebox apply --ignore-whitespace ${./edk2-s210tu.patch}
      git -C payloads/external/edk2/workspace/mrchromebox add -A
      git -C payloads/external/edk2/workspace/mrchromebox -c user.name=nix -c user.email=nix@localhost commit -q -m source
      git -C payloads/external/edk2/workspace/mrchromebox update-ref refs/remotes/origin/uefipayload_2608 HEAD

      sed -e 's|@BLOBS@|${blobs}|g' ${./defconfig} > tormoz.defconfig
    '';

    configurePhase = ''
      runHook preConfigure
      make DOTCONFIG=.config KBUILD_DEFCONFIG=tormoz.defconfig defconfig
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      make -j$NIX_BUILD_CORES
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm644 build/coreboot.rom $out/coreboot.rom
      install -Dm644 .config $out/config
      runHook postInstall
    '';

    meta = {
      description = "coreboot with edk2 for TORMOZ (Clevo S210TU)";
      license = lib.licenses.unfree;
      platforms = [ "x86_64-linux" ];
    };
  };
in
{
  inherit tormoz-firmware;

  tormoz-firmware-flash = writeShellApplication {
    name = "tormoz-firmware-flash";
    excludeShellChecks = [ "SC2029" ];
    runtimeInputs = [
      openssh
      coreutils
      diffutils
    ];
    text = ''
      host=''${1:-tormoz}
      image=${tormoz-firmware}/coreboot.rom
      flashrom=${flashrom}/bin/flashrom

      echo "image $image"
      sha256sum "$image"
      nix copy --to "ssh-ng://root@$host" ${flashrom}
      backup=/var/tmp/tormoz-flash-before-$(date +%Y%m%d-%H%M%S).bin
      ssh "root@$host" "bash -c 'echo \"BAT0=\$(cat /sys/class/power_supply/BAT0/capacity)% AC=\$(cat /sys/class/power_supply/AC/online)\"; cat /dev/mtd0ro > $backup && sha256sum $backup'"
      echo "current flash saved on $host as $backup"

      read -r -p "Write the COREBOOT region of this image to $host? Type yes: " answer
      [[ $answer == yes ]] || { echo "not written"; exit 1; }

      scp "$image" "root@$host:/var/tmp/tormoz-coreboot.rom"
      ssh "root@$host" "bash -c 'set -euo pipefail
        spi=/sys/bus/platform/drivers/intel-spi
        dev=intel-spi
        rebind() {
          if [ ! -e \$spi/\$dev ]; then
            echo \$dev > \$spi/bind 2>/dev/null || true
          fi
        }
        trap rebind EXIT
        if [ -e \$spi/\$dev ]; then
          echo \$dev > \$spi/unbind
        fi
        $flashrom -p internal -c \"GD25LQ64(B)\" --fmap -i COREBOOT -w /var/tmp/tormoz-coreboot.rom --noverify-all
        $flashrom -p internal -c \"GD25LQ64(B)\" --fmap -i COREBOOT -r /var/tmp/tormoz-verify.bin
        dd if=/var/tmp/tormoz-verify.bin of=/var/tmp/tormoz-readback-cb.bin bs=4096 skip=1265 count=783 status=none
        dd if=/var/tmp/tormoz-coreboot.rom of=/var/tmp/tormoz-expected-cb.bin bs=4096 skip=1265 count=783 status=none
        cmp /var/tmp/tormoz-readback-cb.bin /var/tmp/tormoz-expected-cb.bin
        rm -f /var/tmp/tormoz-coreboot.rom /var/tmp/tormoz-verify.bin /var/tmp/tormoz-readback-cb.bin /var/tmp/tormoz-expected-cb.bin
        echo \"VERIFY OK: COREBOOT 3207168 bytes match byte-for-byte\"'"
    '';
  };
}
