{ inputs, ... }:
let
  llm-agents = prev: inputs.llm-agents.packages.${prev.stdenv.hostPlatform.system};
in
_final: prev: {
  inherit (llm-agents prev)
    agent-browser
    herdr
    ;
  antigravity-cli = (llm-agents prev).antigravity-cli.overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ prev.python3 ];
    postInstall = (old.postInstall or "") + ''
      ${prev.python3}/bin/python3 ${./antigravity-gates.py} agy $out/bin/agy
    '';
  });
  antigravity-hub = (llm-agents prev).antigravity-hub.overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ prev.python3 ];
    postInstall = (old.postInstall or "") + ''
      ${prev.python3}/bin/python3 ${./antigravity-gates.py} hub $out/share/antigravity/resources/bin/language_server
    '';
  });
}
