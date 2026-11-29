{ inputs, ... }:
_final: prev:
let
  inherit (prev.stdenv.hostPlatform) system;
  optimized = inputs.nix-optimized.packages.${system};
in
{
  inherit (optimized) nix-optimized;

  nix-eval-jobs-optimized =
    let
      inherit (prev) lib;
      evalJobs = inputs.nix-optimized.inputs.nixpkgs.legacyPackages.${system}.nix-eval-jobs;
      majorMinor = lib.versions.majorMinor evalJobs.passthru.nixComponents.version;
      attr = "nix-optimized-${lib.replaceStrings [ "." ] [ "_" ] majorMinor}";
      plainAttr = "${attr}-plain";
      linkWith =
        nixPkg:
        evalJobs.override {
          nixComponents = nixPkg.libs // {
            inherit (nixPkg) version nix-cli;
          };
        };
    in
    if optimized ? ${attr} then
      linkWith optimized.${attr}
    else if optimized ? ${plainAttr} then
      lib.warn "nix-eval-jobs-optimized: no ${attr}, using ${plainAttr}" (linkWith optimized.${plainAttr})
    else
      lib.warn "nix-eval-jobs-optimized: no ${attr} in nix-optimized, falling back to stock nix-eval-jobs" evalJobs;
}
