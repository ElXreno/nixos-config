{ inputs, ... }:

_final: prev:
prev.lib.optionalAttrs (prev.stdenv.hostPlatform.system == "x86_64-linux") {
  inherit (inputs.agent-kit.packages.${prev.stdenv.hostPlatform.system})
    rethink
    mem
    agent-board
    agent-guard
    rewalk
    gopls-scope
    claude-observer
    claude-goal
    ;
}
