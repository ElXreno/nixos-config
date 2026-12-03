_:

_final: prev: {
  tailscale = prev.tailscale.overrideAttrs (
    finalAttrs: prevAttrs: {
      version = "1.106.3";

      src = prev.fetchFromGitHub {
        owner = "tailscale";
        repo = "tailscale";
        tag = "v${finalAttrs.version}";
        hash = "sha256-xdNOzdp+ZI4y2zL4nYnvccFxq/cchQ+S3AG3Qwyf2/w=";
      };

      patches = [ ];
      vendorHash = "sha256-OtxkMh/cpH2wN0+yThIRCVgtTwzK7rCqDl0LDgrVEYg=";

      postPatch = (prevAttrs.postPatch or "") + ''
        substituteInPlace wgengine/magicsock/magicsock.go \
          --replace-fail 'socketBufferSize = 7 << 20' 'socketBufferSize = 16 << 20'
      '';
    }
  );
}
