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
    attrNames
    attrValues
    filterAttrs
    getExe
    hasInfix
    head
    listToAttrs
    mapAttrs
    mkDefault
    mkEnableOption
    mkIf
    nameValuePair
    optional
    optionalAttrs
    removePrefix
    splitString
    ;

  cfg = config.${namespace}.programs.rethink;
  gateway = osConfig.${namespace}.services.llm-gateway;
  searxng = osConfig.${namespace}.services.searxng or { enable = false; };
  memRerankUrl = config.programs.memory.rerank.url;
  camoufoxEnabled = config.${namespace}.programs.camoufox-cli.enable or false;
  allmodelsEnabled = osConfig.${namespace}.programs.allmodels.enable or false;
  allmodelsKeyPath = osConfig.clan.core.vars.generators.allmodels.files.api-key.path;
  herdrEnabled = config.${namespace}.programs.herdr.enable;

  sweepLedger = import ../_agents/_sweep-ledger.nix { inherit lib pkgs; };

  sharedSkills = pkgs.linkFarm "rethink-skills" (
    [
      {
        name = "agent-browser";
        path = "${pkgs.agent-browser}/share/agent-browser/skills/agent-browser";
      }
      {
        name = "camoufox";
        path = "${pkgs.${namespace}.camoufox-cli}/share/camoufox-cli/skills/camoufox";
      }
      {
        name = "exhaustive-sweep";
        path = ../_agents/skills/exhaustive-sweep;
      }
      {
        name = "ghidra-firmware-patching";
        path = ../_agents/skills/ghidra-firmware-patching;
      }
      {
        name = "investigate";
        path = ../_agents/skills/investigate;
      }
      {
        name = "reverse-engineer-anything";
        path = pkgs.${namespace}.rea-full.skill;
      }
    ]
    ++ optional (osConfig.${namespace}.services.digger.enable or false) {
      name = "digger";
      path = ../_agents/skills/digger;
    }
    ++ optional herdrEnabled {
      name = "herdr";
      path = "${pkgs.herdr.src}/skills/herdr";
    }
  );

  strategistModel = "moonshotai/kimi-k3.1-pro-abliterated";
  reverserModel = "z-ai/glm-5.3-abliterated";
  shortAlias = peer: removePrefix "xolotl-" peer;

  gatewayProviders = listToAttrs (
    map (
      m:
      let
        isDeepSeek = hasInfix "deepseek" m.peer;
      in
      nameValuePair m.peer {
        protocol = "anthropic";
        base_url = "http://127.0.0.1:${toString gateway.port}";
        model_default = m.model;
        max_concurrency = 1;
        ctx_size = m.ctxSize;
        max_output_tokens = 65536;
        effort = if isDeepSeek then "max" else "high";
        response_header_timeout = "${toString gateway.responseHeaderTimeout}s";
        extra_headers.Authorization = "Bearer local";
      }
    ) gateway.models
  );

  preferredModel =
    let
      byPeer = filterAttrs (n: _: n == "deepseek" || shortAlias n == "deepseek") (
        listToAttrs (map (m: nameValuePair m.peer m) gateway.models)
      );
      matched = attrValues byPeer;
    in
    if matched != [ ] then
      head matched
    else if gateway.models != [ ] then
      head gateway.models
    else
      null;

  gatewayAliases =
    listToAttrs (map (m: nameValuePair (shortAlias m.peer) [ "${m.peer}/${m.model}" ]) gateway.models)
    // optionalAttrs (preferredModel != null) {
      main = [ "${preferredModel.peer}/${preferredModel.model}" ];
    };

  enabledMCP = filterAttrs (_: s: !(s.disabled or false)) config.programs.mcp.servers;

  mcpConfig = mapAttrs (
    _: s:
    optionalAttrs ((s.command or null) != null) { inherit (s) command; }
    // optionalAttrs ((s.args or [ ]) != [ ]) { inherit (s) args; }
    // optionalAttrs ((s.env or { }) != { }) { inherit (s) env; }
    // optionalAttrs ((s.url or null) != null) { inherit (s) url; }
    // optionalAttrs ((s.headers or { }) != { }) { inherit (s) headers; }
  ) enabledMCP;

  mcpNames = attrNames mcpConfig;
in
{
  options.${namespace}.programs.rethink.enable = mkEnableOption "managing rethink";

  config = mkIf cfg.enable {
    ${namespace}.programs = {
      agent-browser.enable = true;
      camoufox-cli.enable = true;
      mcp.enable = true;
    };

    home.packages = [
      sweepLedger
      pkgs.${namespace}.rea-full
    ];

    programs.rethink = {
      enable = true;
      skillDirs = [ "${sharedSkills}" ];
      providers =
        gatewayProviders
        // optionalAttrs allmodelsEnabled {
          allmodels = {
            protocol = "openai";
            base_url = "https://api.allmodels.io/oai";
            model_default = strategistModel;
            api_key_file = allmodelsKeyPath;
            max_concurrency = 4;
            ctx_size = 1048576;
            max_output_tokens = 32768;
            effort = "high";
            response_header_timeout = "300s";
          };
        };
      aliases =
        gatewayAliases
        // optionalAttrs allmodelsEnabled {
          kimi = [ "allmodels/${strategistModel}" ];
          glm = [ "allmodels/${reverserModel}" ];
          glm-flash = [ "allmodels/z-ai/glm-5.3-flash-abliterated" ];
          strategist = [
            "allmodels/${strategistModel}"
          ]
          ++ optional (preferredModel != null) "${preferredModel.peer}/${preferredModel.model}";
          reverser = [
            "allmodels/${reverserModel}"
          ]
          ++ optional (preferredModel != null) "${preferredModel.peer}/${preferredModel.model}";
        };
      profiles = {
        default.tools_deny = [ "mcp:*" ];
      }
      // optionalAttrs (mcpNames != [ ]) {
        re.mcp_servers = mcpNames;
      };
      mcp = mcpConfig;
      webSearch = {
        searxngUrl =
          if (searxng.enable or false) then "http://127.0.0.1:${toString searxng.port}" else null;
        rerankUrls = if memRerankUrl != null then splitString "," memRerankUrl else [ ];
        camoufoxBin = if camoufoxEnabled then getExe pkgs.${namespace}.camoufox-cli else null;
      };
      herdr.enable = herdrEnabled;
      guard.evidenceTools = optional (config.programs.mcp.servers ? rea) "mcp__rea__*";
      sharedPrompt = mkDefault ''
        Host OS is NixOS (no apt, yum, brew, or pip install).
        - One-off CLI tool: `nix run nixpkgs#<pkg> -- <args>` or `nix shell nixpkgs#<pkg> -c <cmd>`.
        - Bare `python3` has stdlib only. For Python with third-party libraries:
          `nix shell --impure --expr 'with import <nixpkgs> {}; python3.withPackages (ps: [ ps.pycryptodome ps.requests ])' -c python3 script.py`
          (never use `nixpkgs#python3.withPackages(...)` - that is not a valid attr path).
        - File search: use `fd`, not `find`. For ripgrep: `rg -n <pattern> <path>` (never `rg -r` / `rg -rn`, `-r` means `--replace`).
      '';
      agents = {
        strategist = {
          alias = mkDefault (if allmodelsEnabled then "strategist" else "main");
          maxTurns = mkDefault 24;
          readOnly = mkDefault true;
          effort = mkDefault "high";
          injectBoard = mkDefault true;
        };
        reverser = {
          alias = mkDefault (if allmodelsEnabled then "reverser" else "main");
          maxTurns = mkDefault 24;
          readOnly = mkDefault false;
          effort = mkDefault "high";
        };
        verifier = {
          alias = mkDefault "main";
          maxTurns = mkDefault 16;
          readOnly = mkDefault true;
          effort = mkDefault "high";
          temperature = mkDefault 0.0;
        };
      };
    };
  };
}
