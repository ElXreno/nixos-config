_:

_final: prev:
let
  orig = prev.zed-editor;
in
{
  zed-editor =
    prev.runCommand orig.name
      {
        inherit (orig)
          pname
          version
          outputs
          meta
          passthru
          ;
        nativeBuildInputs = [
          prev.makeBinaryWrapper
          prev.patchelf
          prev.removeReferencesTo
        ];
        disallowedReferences = [
          orig
          prev.livekit-libwebrtc.dev
        ];
      }
      ''
        cp -a ${orig} $out
        chmod -R u+w $out
        rpath=$(patchelf --print-rpath $out/libexec/.zed-editor-wrapped)
        new_rpath=$(printf '%s' "$rpath" | sed "s|${prev.livekit-libwebrtc.dev}|${prev.livekit-libwebrtc.out}|g")
        test "$new_rpath" != "$rpath"
        patchelf --set-rpath "$new_rpath" $out/libexec/.zed-editor-wrapped
        patchelf --print-rpath $out/libexec/.zed-editor-wrapped | grep -qF "${prev.livekit-libwebrtc.out}/lib"
        remove-references-to -t ${prev.livekit-libwebrtc.dev} $out/libexec/.zed-editor-wrapped
        rm $out/libexec/zed-editor
        makeBinaryWrapper $out/libexec/.zed-editor-wrapped $out/libexec/zed-editor \
          --inherit-argv0 \
          --suffix PATH : ${
            prev.lib.makeBinPath [
              prev.nodejs
              prev.bubblewrap
            ]
          }
        ${prev.lib.optionalString (orig ? remote_server) "cp -a ${orig.remote_server} $remote_server"}
      '';
}
