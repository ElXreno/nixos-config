{ inputs, ... }:

_final: prev:
let
  orig = inputs.niri.packages.${prev.stdenv.hostPlatform.system}.niri-unstable;
in
{
  niri-unstable =
    prev.runCommand orig.name
      {
        inherit (orig)
          pname
          version
          outputs
          meta
          ;
        passthru = orig.passthru // {
          inherit (orig) cargoBuildNoDefaultFeatures cargoBuildFeatures;
        };
        nativeBuildInputs = [ prev.bintools ];
        disallowedReferences = [ orig ];
      }
      ''
        cp -a ${orig} $out
        chmod -R u+w $out
        strip --strip-all $out/bin/niri
        substituteInPlace $out/share/systemd/user/niri.service \
          --replace-fail ${orig} $out
        ${prev.lib.optionalString (orig ? doc) "cp -a ${orig.doc} $doc"}
      '';
}
