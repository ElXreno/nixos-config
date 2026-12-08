{
  lib,
  stdenv,
}:

stdenv.mkDerivation {
  pname = "nvpowerd-boost";
  version = "0.1.0";

  src = ./nvpowerd-boost.c;
  dontUnpack = true;

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -Wextra -Werror -fPIC -shared -o libnvpowerd-boost.so -x c $src -ldl -lpthread
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 libnvpowerd-boost.so $out/lib/libnvpowerd-boost.so
    runHook postInstall
  '';

  meta = {
    description = "LD_PRELOAD interposer scaling Dynamic Boost ceiling in nvidia-powerd";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
}
