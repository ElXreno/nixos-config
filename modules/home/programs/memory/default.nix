{
  config,
  namespace,
  lib,
  ...
}:
let
  inherit (lib) mkEnableOption mkIf;
  cfg = config.${namespace}.programs.memory;
in
{
  options.${namespace}.programs.memory.enable = mkEnableOption "the agent memory store";

  config = mkIf cfg.enable {
    programs.memory = {
      enable = true;
      antigravity.enable = config.${namespace}.programs.antigravity.enable;
    };
    ${namespace}.programs.claude-code.memoryRules =
      mkIf config.${namespace}.programs.claude-code.enable
        config.programs.memory.rulesText;
  };
}
