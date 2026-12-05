{
  config,
  osConfig,
  namespace,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    concatStringsSep
    filterAttrs
    hasPrefix
    length
    mapAttrs
    mkEnableOption
    mkIf
    mkOption
    optionalAttrs
    optionalString
    splitString
    tail
    types
    ;
  cfg = config.${namespace}.programs.antigravity;
  home = config.home.homeDirectory;
  guard = config.${namespace}.programs.agent-guard;
  agGuard = guard.harnesses.antigravity;

  stripFrontmatter =
    text:
    let
      parts = splitString "\n---\n" text;
    in
    if hasPrefix "---\n" text && length parts >= 2 then
      concatStringsSep "\n---\n" (tail parts)
    else
      text;

  mkAgent =
    name: description: src:
    pkgs.writeText "${name}.md" ''
      ---
      name: ${name}
      description: ${builtins.toJSON description}
      subagent: true
      mainAgent: false
      model: inherit
      ---
      ${stripFrontmatter (builtins.readFile src)}
    '';

  voiceRule = pkgs.writeText "voice.md" ''
    ---
    trigger: always_on
    description: "Terse autonomous engineering voice and execution rules."
    ---
    ${stripFrontmatter (builtins.readFile ../claude-code/output-styles/terse-autonomous.md)}
  '';

  investigateSkill = pkgs.writeText "SKILL.md" ''
    ---
    name: investigate
    description: "Engage methodical senior-engineer investigation mode for the current task."
    ---
    ${stripFrontmatter (builtins.readFile ../claude-code/commands/investigate.md)}
  '';

  sweepLedger = pkgs.writeShellScriptBin "sweep-ledger" ''
    exec ${lib.getExe pkgs.python3} ${../claude-code/skills/exhaustive-sweep/ledger.py} "$@"
  '';

  statusLineScript = pkgs.replaceVarsWith {
    name = "antigravity-statusline";
    src = ./statusline.sh;
    replacements = {
      jq = lib.getExe pkgs.jq;
      git = "${pkgs.git}/bin/git";
      hooks = lib.escapeShellArgs cfg.statusLineHooks;
    };
    isExecutable = true;
    buildInputs = [ pkgs.runtimeShellPackage ];
  };

  titleScript = pkgs.replaceVarsWith {
    name = "antigravity-title";
    src = ./title.sh;
    replacements = {
      jq = lib.getExe pkgs.jq;
    };
    isExecutable = true;
    buildInputs = [ pkgs.runtimeShellPackage ];
  };

  guardHook = {
    type = "command";
    command = "${agGuard.command} hook";
  };

  guardPlugin = pkgs.linkFarm "antigravity-plugin-agent-guard" [
    {
      name = "plugin.json";
      path = pkgs.writeText "plugin.json" (
        builtins.toJSON {
          name = "agent-guard";
          displayName = "Agent Guard";
          version = "0.2.0";
          description = "Shell, file edit, and power guards for Antigravity.";
        }
      );
    }
    {
      name = "hooks.json";
      path = pkgs.writeText "hooks.json" (
        builtins.toJSON {
          agent-guard = {
            PreToolUse = [
              {
                matcher =
                  "run_command|edit_file|write_file|write_to_file|replace_file_content|multi_replace_file_content"
                  + optionalString (
                    agGuard.agentStores != [ ]
                  ) "|read_file|view_file|grep_search|find_by_name|list_dir";
                hooks = [ guardHook ];
              }
            ];
            PreInvocation = [ guardHook ];
          }
          // optionalAttrs guard.power.enable {
            PostToolUse = [
              {
                matcher = "*";
                hooks = [ guardHook ];
              }
            ];
          };
        }
      );
    }
  ];

  mcpServers = mapAttrs (
    _: s:
    filterAttrs (
      k: v:
      builtins.elem k [
        "command"
        "args"
        "env"
        "url"
      ]
      && v != null
      && v != [ ]
      && v != { }
    ) s
  ) (filterAttrs (name: s: name != "rea" && !(s.disabled or false)) config.programs.mcp.servers);

  settingsFile = pkgs.writeText "antigravity-settings.json" (
    builtins.toJSON {
      enableTerminalSandbox = false;
      agentMode = "accept-edits";
      toolPermission = "always-proceed";
      artifactReviewPolicy = "always-proceed";
      allowNonWorkspaceAccess = true;
      altScreenMode = "always";
      verbosity = "high";
      pickerGrouping = "grouped";
      queuedMessages = "send-immediately";
      notifications = false;
      showTips = false;
      showFeedbackSurvey = false;
      historySize = 10000;
      trustedWorkspaces = [
        "${home}/Sync/PC/share/nixos-config"
      ];
      statusLine = {
        type = "command";
        command = "${statusLineScript}";
      };
      title = {
        type = "command";
        command = "${titleScript}";
      };
      permissions = {
        allow = [
          "read_file(${home}/.claude)"
          "read_file(/nix/store)"
          "read_file(/tmp)"
        ];
        deny = [
          "command(nixos-rebuild switch)"
          "command(nixos-rebuild boot)"
          "command(nixos-rebuild test)"
          "command(nixos-rebuild-ng)"
          "command(home-manager switch)"
          "command(nh os switch)"
          "command(nh os boot)"
          "command(nh os test)"
          "command(nh home switch)"
          "command(clan machines update)"
          "command(clan machines install)"
        ];
      };
    }
  );
in
{
  options.${namespace}.programs.antigravity = {
    enable = mkEnableOption "managing Antigravity";

    statusLineHooks = mkOption {
      type = types.listOf types.path;
      default = [ ];
      description = "Commands run with the status line JSON on stdin.";
    };
  };

  config = mkIf cfg.enable {
    ${namespace}.programs = {
      agent-browser.enable = true;
      camoufox-cli.enable = true;
      mcp.enable = true;

      agent-guard.harnesses.antigravity = {
        transcripts = "${home}/.gemini/antigravity-cli/brain";
        shellReadRoots = [
          "${home}/.gemini"
          "${home}/.claude"
        ];
        createRoots = [ "${home}/.gemini" ];
        memoryPaths = [ "${home}/.claude/projects/*/memory/" ];
      };
    };

    home.packages = [
      pkgs.antigravity-cli
      pkgs.antigravity-hub
      pkgs.${namespace}.rea-full
      sweepLedger
    ];

    home.file = {
      ".gemini/config/AGENTS.md".source = ../claude-code/CLAUDE.md;
      ".gemini/config/rules/voice.md".source = voiceRule;
      ".gemini/config/mcp_config.json".text = builtins.toJSON { inherit mcpServers; };
      ".gemini/config/plugins/agent-guard".source = guardPlugin;

      ".gemini/config/skills/agent-browser".source =
        "${pkgs.agent-browser}/share/agent-browser/skills/agent-browser";
      ".gemini/config/skills/camoufox".source =
        "${pkgs.${namespace}.camoufox-cli}/share/camoufox-cli/skills/camoufox";
      ".gemini/config/skills/exhaustive-sweep".source = ../claude-code/skills/exhaustive-sweep;
      ".gemini/config/skills/digger" = mkIf osConfig.${namespace}.services.digger.enable {
        source = ../claude-code/skills/digger;
      };
      ".gemini/config/skills/reverse-engineer-anything".source = pkgs.${namespace}.rea-full.skill;
      ".gemini/config/skills/ghidra-firmware-patching".source =
        ../claude-code/skills/ghidra-firmware-patching;
      ".gemini/config/skills/investigate/SKILL.md".source = investigateSkill;

      ".gemini/config/agents/researcher.md".source =
        mkAgent "researcher"
          "Open-ended discovery research on the web. Use when the task is to find everything that fits criteria: market surveys, tool or library selection, prior art, upstream status, hardware options."
          ../claude-code/agents/researcher.md;
      ".gemini/config/agents/verifier.md".source =
        mkAgent "verifier"
          "Adversarially verifies claims produced elsewhere: research findings, benchmark numbers, version pins, citations, support statements."
          ../claude-code/agents/verifier.md;
      ".gemini/config/agents/source-spelunker.md".source =
        mkAgent "source-spelunker"
          "Answers how code actually works by reading real source and git history with verbatim file:line citations."
          ../claude-code/agents/source-spelunker.md;
      ".gemini/config/agents/log-forensics.md".source =
        mkAgent "log-forensics"
          "Mines logs and runtime state for evidence: journald, systemd, Kubernetes, Flux, Helm, containers, plain log files, local or over ssh."
          ../claude-code/agents/log-forensics.md;
    };

    home.activation.antigravitySettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run ${pkgs.coreutils}/bin/install -Dm600 \
        ${settingsFile} \
        "${home}/.gemini/antigravity-cli/settings.json"
    '';
  };
}
