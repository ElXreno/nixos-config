{
  config,
  namespace,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    getBin
    getExe
    mapAttrsToList
    mkEnableOption
    mkIf
    ;
  nvidia = config.${namespace}.system.hardware.gpu.nvidia;

  nvcc = getBin pkgs.cudaPackages_13.cuda_nvcc;
  ptxas = pkgs.runCommand "cuda-ptxas" { disallowedReferences = [ nvcc ]; } ''
    install -Dm755 ${nvcc}/bin/ptxas $out/bin/ptxas
  '';

  environment = {
    TRITON_PTXAS_BLACKWELL_PATH = getExe pkgs.${namespace}.ptxas-fp8-blockscale;
    PTXAS_FP8_FALLBACK = "${ptxas}/bin/ptxas";
  };
in
{
  options.${namespace}.system.hardware.gpu.nvidia.fp8BlockScale.enable =
    mkEnableOption "block-scaled FP8 MMA in every Triton on GeForce Blackwell";

  config = mkIf nvidia.fp8BlockScale.enable {
    environment.sessionVariables = environment;
    systemd.settings.Manager.DefaultEnvironment = mapAttrsToList (n: v: "${n}=${v}") environment;
  };
}
