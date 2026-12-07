{
  config,
  namespace,
  lib,
  pkgs,
  ...
}@args:

let
  inherit (lib)
    mkIf
    mkEnableOption
    mkOption
    optionals
    types
    ;
  cfg = config.${namespace}.services.xolotl;
  json = pkgs.formats.json { };
  idle = import ../_idle-backend.nix args;
  mib = n: toString (n * 1024 * 1024);

  visionPython = pkgs.python3.withPackages (
    ps: with ps; [
      numpy
      pillow
      torch-bin
    ]
  );

  visionRef = pkgs.linkFarm "deepseek-v41-vision-ref" [
    {
      name = "vision.py";
      path = pkgs.fetchurl {
        url = "https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017/resolve/08c8657f02291e11b6f6b63e0e16014f8e748518/inference/vision.py";
        hash = "sha256-XUntwZak7yI4Sr5201pACYy+HnS1hsj2ai7f9PB2smw=";
      };
    }
    {
      name = "image_processor.py";
      path = pkgs.fetchurl {
        url = "https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017/resolve/08c8657f02291e11b6f6b63e0e16014f8e748518/inference/image_processor.py";
        hash = "sha256-SCdZ47zE6bte5YKyRMxWP10OFj2LSN2pHrtxBuYvknI=";
      };
    }
  ];

  ds41Config =
    name: i:
    {
      exe = "${cfg.package}/share/xolotl/tools/v41/serve/ds41-engine.sh";
      args = [
        "-m"
        i.model
        "--backend"
        "cuda"
        "--experts"
        "gpu"
        "--engram"
        (lib.concatStringsSep ":" i.engram)
        "--rank"
        i.rank
        "--ctx"
        (toString i.ctxSize)
        "--stop"
        "1"
        "--arena-adapt"
        "--route-bias"
        (toString i.routeBias)
        "--route-bias-file"
        (toString i.routeBiasFile)
        "--arena-gib"
        (toString i.arenaGib)
        "--prompt-batch"
        (toString i.promptBatch)
      ]
      ++ optionals i.kvFp4 [ "--kv-fp4" ]
      ++ optionals i.vision.enable [ "--vision" ]
      ++ optionals (i.lora != null) (
        [
          "--lora"
          i.lora
        ]
        ++ optionals (i.loraScale != 1.0) [
          "--lora-scale"
          (toString i.loraScale)
        ]
      )
      ++ i.extraArgs;
      cwd = cfg.stateDir;
      inherit (i) tokenizer;
      arch = "deepseek41";
      model_name = i.servedModelName;
      log = "${cfg.stateDir}/${name}.log";
      gpu = 0;
      sampling = {
        temperature = 1;
        top_p = 1;
      };
      fit_max_tokens = true;
      answer_room = i.answerRoom;
      reasoning_budget_tokens = i.reasoningBudget;
      env = {
        STRATA_BUILD_DIR = "${cfg.package}/share/xolotl/build-xolotl";
        STRATA_NO_SCOPE = "1";
        STRATA_ATTN_F16_GATHER = "1";
        STRATA_KV_GATHER = "1";
        STRATA_INDEXER_NVIS = "1";
        GGML_CUDA_MXFP4_WMMA = "1";
        STRATA_WIDE_PROMPT = "1";
        DS4_LOCK = "${cfg.stateDir}/${name}.lock";
      }
      // lib.optionalAttrs i.vision.enable { STRATA_ROUTE_FUSE = "2"; }
      // lib.optionalAttrs (i.dspark != null) { STRATA_SERVE_DSPARK = i.dspark; }
      // lib.optionalAttrs (i.shadow != [ ]) { XOLOTL_SHADOW = lib.concatStringsSep ":" i.shadow; }
      // lib.optionalAttrs i.umwaitSync { XOLOTL_UMWAIT_SYNC = "1"; }
      // lib.optionalAttrs (i.denseCacheDir != null) { STRATA_DENSE_REQUANT_CACHE = i.denseCacheDir; }
      // lib.optionalAttrs (i.conversationCache.disk.dir != null) {
        STRATA_PREFIX_CACHE_DIR = i.conversationCache.disk.dir;
        STRATA_PREFIX_CACHE_BYTES = mib i.conversationCache.disk.mib;
        STRATA_PREFIX_CACHE_MIN_FREE_BYTES = mib i.conversationCache.disk.minFreeMib;
        STRATA_PREFIX_CACHE_QUEUE_BYTES = mib i.conversationCache.disk.queueMib;
      }
      // i.environment;
    }
    // lib.optionalAttrs (i.webSearch.searxng != null) {
      web_search = {
        inherit (i.webSearch) searxng;
        max_results = i.webSearch.maxResults;
      };
    }
    // lib.optionalAttrs i.vision.enable {
      vision = {
        exe = "${cfg.package}/share/xolotl/tools/v41/vision/ds41_vision.py";
        python = "${visionPython}/bin/python3";
        inherit (i.vision) mmproj device dtype;
        inherit (i) model;
        reference_dir = "${visionRef}";
        gpu = false;
        max_tokens = i.vision.maxTokens;
      }
      // lib.optionalAttrs (i.vision.weights != null) { inherit (i.vision) weights; }
      // lib.optionalAttrs (i.vision.device == "cuda") {
        per_image = i.vision.perImage;
        inherit (i.vision) standby;
        lend_mib = i.vision.lendMib;
      };
    };

  strataConfig =
    name: i:
    {
      exe = "${cfg.package}/bin/strata";
      args = [
        "--pack"
        i.pack
        "--native"
        i.model
        "--ple-gguf"
        i.pleGguf
        "--ple-io"
        i.pleIo
        "--expert-profile"
        i.expertProfile
        "--expert-cache"
        "auto"
        "--prefill"
        "auto"
        "--max-context"
        (toString i.ctxSize)
        "--kv"
        i.kv
        "--kv-resident"
        (toString i.kvResident)
      ]
      ++ optionals (i.mtp != null) [
        "--spec"
        (toString i.spec)
        "--spec-min-p"
        (toString i.specMinP)
        "--mtp"
        i.mtp
      ]
      ++ optionals (i.batch > 1) (
        [
          "--batch"
          (toString i.batch)
        ]
        ++ optionals (i.batchMtp && i.mtp != null) [ "--batch-mtp" ]
      )
      ++ optionals (i.conversationCache.ram.mib > 0) [
        "--conversation-cache-mib"
        (toString i.conversationCache.ram.mib)
        "--conversation-cache-slots"
        (toString i.conversationCache.ram.slots)
        "--conversation-cache-min-free-mib"
        (toString i.conversationCache.ram.minFreeMib)
        "--conversation-cache-min-tokens"
        (toString i.conversationCache.ram.minTokens)
      ]
      ++ i.extraArgs;
      cwd = cfg.stateDir;
      inherit (i) tokenizer;
      model_name = i.servedModelName;
      log = "${cfg.stateDir}/${name}.log";
      gpu = 0;
      sampling = {
        temperature = 1;
        top_p = 0.95;
        top_k = 20;
      };
      fit_max_tokens = true;
      answer_room = i.answerRoom;
      reasoning_budget_tokens = i.reasoningBudget;
      env = i.environment;
    }
    // lib.optionalAttrs (i.webSearch.searxng != null) {
      web_search = {
        inherit (i.webSearch) searxng;
        max_results = i.webSearch.maxResults;
      };
    };

  serveConfig =
    name: i:
    json.generate "xolotl-${name}.json" (
      lib.recursiveUpdate (
        if i.engine == "strata" then strataConfig name i else ds41Config name i
      ) i.settings
    );

  runner =
    name: i:
    idle.runner {
      name = "xolotl-${name}-run";
      command = lib.concatStringsSep " " [
        "${cfg.package}/bin/${
          if i.engine == "strata" then "xolotl-serve" else "xolotl-ds41-serve"
        } --engine strata"
        "--config ${serveConfig name i}"
        "--host 127.0.0.1"
        "--port ${toString i.backendPort}"
      ];
      healthCheck = "${pkgs.curl}/bin/curl -sf -m 2 \"http://127.0.0.1:${toString i.backendPort}/health\" 2>/dev/null \\\n    | ${pkgs.gnugrep}/bin/grep -q '\"loaded\": *true'";
      interval = "1";
    };

  instanceOpts = types.submodule (
    { name, config, ... }:
    {
      options = idle.instanceOptions { idleTimeout = "1h"; } // {
        engine = mkOption {
          type = types.enum [
            "ds41"
            "strata"
          ];
          default = "ds41";
          description = "Xolotl engine binary: ds41 (DeepSeek-V4.1) or strata (Qwen3.8-Flash-Next).";
        };
        model = mkOption {
          type = types.str;
          description = "Model GGUF (-m for ds41, --native for strata).";
        };
        rank = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Expert rank file that seeds the ds41 tiers (--rank).";
        };
        engram = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Engram table directories for ds41 (--engram).";
        };
        pack = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Strata engine pack directory (--pack).";
        };
        pleGguf = mkOption {
          type = types.nullOr types.str;
          default = config.model;
          defaultText = "model";
          description = "GGUF holding the PLE n-gram table for strata (--ple-gguf).";
        };
        pleIo = mkOption {
          type = types.enum [
            "direct"
            "ram"
            "auto"
          ];
          default = "direct";
          description = "How strata reads the PLE n-gram table (--ple-io).";
        };
        expertProfile = mkOption {
          type = types.str;
          default = "${cfg.package}/share/xolotl/data/expert-profile.bin";
          defaultText = "\${package}/share/xolotl/data/expert-profile.bin";
          description = "Routing profile seeding strata's VRAM expert cache (--expert-profile).";
        };
        mtp = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Runtime MTP drafter directory for strata (--mtp); null disables speculation.";
        };
        spec = mkOption {
          type = types.ints.positive;
          default = 4;
          description = "Solo speculative draft depth for strata (--spec).";
        };
        specMinP = mkOption {
          type = types.float;
          default = 0.5;
          description = "Minimum cumulative draft probability for strata (--spec-min-p).";
        };
        kv = mkOption {
          type = types.enum [
            "fp16"
            "int8"
          ];
          default = "int8";
          description = "KV cache dtype for strata (--kv).";
        };
        kvResident = mkOption {
          type = types.ints.unsigned;
          default = 32768;
          description = "KV cells kept in VRAM per QSA layer for strata (--kv-resident).";
        };
        batch = mkOption {
          type = types.ints.positive;
          default = 1;
          description = "Parallel decode slots for strata (--batch).";
        };
        batchMtp = mkOption {
          type = types.bool;
          default = false;
          description = "Verify one MTP proposal per slot in strata batch mode (--batch-mtp).";
        };
        tokenizer = mkOption {
          type = types.nullOr types.str;
          default =
            if config.engine == "strata" && config.pack != null then "${config.pack}/tokenizer" else null;
          defaultText = "\${pack}/tokenizer for strata";
          description = "Directory with the tokenizer files.";
        };
        dspark = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "DSpark MTP drafter GGUF; null decodes without it.";
        };
        shadow = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Fast-mode sidecar files (XOLOTL_SHADOW); empty keeps every expert exact.";
        };
        lora = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "GGUF LoRA adapter merged into dense weights at load (--lora).";
        };
        loraScale = mkOption {
          type = types.float;
          default = 1.0;
          description = "Multiplier applied to the LoRA adapter (--lora-scale).";
        };
        vision = {
          enable = mkEnableOption "image encoder for DeepSeek-V4.1 (--vision)";
          mmproj = mkOption {
            type = types.nullOr types.str;
            default = config.dspark;
            defaultText = "dspark";
            description = "V4.1 sidecar GGUF carrying vision_config and image_token_id.";
          };
          weights = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "BF16 mmproj GGUF or safetensors tower replacing the sidecar Q8_0 copy.";
          };
          device = mkOption {
            type = types.enum [
              "cuda"
              "cpu"
            ];
            default = "cuda";
            description = "Device running ds41_vision.py.";
          };
          dtype = mkOption {
            type = types.enum [
              "f32"
              "bf16"
              "f16"
            ];
            default = "f32";
            description = "Compute dtype for the vision encoder.";
          };
          maxTokens = mkOption {
            type = types.ints.positive;
            default = 1024;
            description = "Maximum image tokens per picture (--max-tokens).";
          };
          perImage = mkOption {
            type = types.bool;
            default = true;
            description = "Run the CUDA encoder only during image turns and release VRAM back to the engine.";
          };
          standby = mkOption {
            type = types.bool;
            default = true;
            description = "Keep weights in host RAM between image turns without opening a CUDA context.";
          };
          lendMib = mkOption {
            type = types.ints.unsigned;
            default = 3600;
            description = "VRAM MiB the engine temporarily lends from its expert cache for an image turn.";
          };
        };
        servedModelName = mkOption {
          type = types.str;
          default = if config.engine == "ds41" then "deepseek-v4.1-flash" else name;
          defaultText = "deepseek-v4.1-flash for ds41, instance name for strata";
          description = "Model id advertised on the OpenAI and Anthropic APIs.";
        };
        ctxSize = mkOption {
          type = types.int;
          default = 262144;
          description = "Context window in tokens.";
        };
        kvFp4 = mkOption {
          type = types.bool;
          default = true;
          description = "Whether the KV cache is stored in FP4 (--kv-fp4).";
        };
        arenaGib = mkOption {
          type = types.int;
          default = 64;
          description = "Pinned RAM arena for experts that miss VRAM.";
        };
        routeBias = mkOption {
          type = types.float;
          default = 0.5;
          description = "Decode routing bonus for experts already in VRAM; 0 routes exactly.";
        };
        routeBiasFile = mkOption {
          type = types.float;
          default = 0.3;
          description = "Decode routing penalty for experts read from the file tier; 0 routes exactly.";
        };
        promptBatch = mkOption {
          type = types.int;
          default = 32768;
          description = "Prompt tokens read per batch, at most; the engine narrows it to the VRAM that is free.";
        };
        reasoningBudget = mkOption {
          type = types.ints.unsigned;
          default = 0;
          description = "Thinking tokens allowed per reply unless a request sets its own; 0 disables the cap.";
        };
        answerRoom = mkOption {
          type = types.bool;
          default = false;
          description = "Whether Xolotl closes thinking at 75% of max_tokens when no thinking budget is set (answer_room).";
        };
        umwaitSync = mkOption {
          type = types.bool;
          default = true;
          description = "Whether CUDA stream waits sleep in UMWAIT instead of spinning (XOLOTL_UMWAIT_SYNC).";
        };
        denseCacheDir = mkOption {
          type = types.nullOr types.str;
          default = if config.engine == "ds41" then "${cfg.cacheDir}/${name}/dense" else null;
          defaultText = "\${cacheDir}/<instance>/dense for ds41, null for strata";
          description = "Directory keeping the requantized dense weights between loads; null keeps the engine default next to the model.";
        };
        conversationCache = {
          ram = {
            mib = mkOption {
              type = types.ints.unsigned;
              default = 8192;
              description = "RAM budget in MiB for parked strata conversations (--conversation-cache-mib); 0 disables it.";
            };
            slots = mkOption {
              type = types.ints.positive;
              default = 8;
              description = "Maximum parked strata conversations in RAM (--conversation-cache-slots).";
            };
            minFreeMib = mkOption {
              type = types.ints.unsigned;
              default = 0;
              description = "Free RAM floor for strata conversation parking (--conversation-cache-min-free-mib).";
            };
            minTokens = mkOption {
              type = types.ints.unsigned;
              default = 2048;
              description = "Minimum prompt tokens to park in strata RAM cache (--conversation-cache-min-tokens).";
            };
          };
          disk = {
            dir = mkOption {
              type = types.nullOr types.str;
              default = if config.engine == "ds41" then "${cfg.cacheDir}/${name}/prefix" else null;
              defaultText = "\${cacheDir}/<instance>/prefix for ds41, null for strata";
              description = "Directory of the persistent prompt-prefix cache; null disables it.";
            };
            mib = mkOption {
              type = types.ints.positive;
              default = 131072;
              description = "Disk budget of the prefix cache.";
            };
            minFreeMib = mkOption {
              type = types.ints.positive;
              default = 51200;
              description = "Free space the prefix cache leaves on its filesystem.";
            };
            queueMib = mkOption {
              type = types.ints.positive;
              default = 2048;
              description = "RAM held by prefix-cache writes that are not on disk yet.";
            };
          };
        };
        settings = mkOption {
          inherit (json) type;
          default = { };
          description = "Keys merged over the generated serve config.";
        };
        environment = mkOption {
          type = types.attrsOf types.str;
          default = { };
          description = "Engine tuning variables (STRATA_*, XOLOTL_*).";
        };
        memoryMax = mkOption {
          type = types.str;
          default = "88G";
          description = "Hard cgroup memory cap for the backend.";
        };
        webSearch = {
          searxng = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "http://127.0.0.1:8888";
            description = "SearXNG instance that runs Anthropic web_search server tool calls; null leaves them to the client.";
          };
          maxResults = mkOption {
            type = types.ints.positive;
            default = 10;
            description = "Results given to the model per search.";
          };
        };
      };
    }
  );
in
{
  options.${namespace}.services.xolotl = {
    enable = mkEnableOption "running Xolotl inference servers";

    package = mkOption {
      type = types.package;
      default = pkgs.${namespace}.xolotl;
      defaultText = "pkgs.\${namespace}.xolotl";
      description = "Xolotl build to run.";
    };

    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/xolotl";
      description = "State directory holding the engine logs and locks.";
    };

    cacheDir = mkOption {
      type = types.str;
      default = "${cfg.stateDir}/cache";
      defaultText = "\${stateDir}/cache";
      description = "Parent of the per-instance prefix and dense-weight caches.";
    };

    instances = mkOption {
      type = types.attrsOf instanceOpts;
      default = { };
    };
  };

  config = mkIf cfg.enable (
    let
      cacheDirs =
        i:
        lib.filter (d: d != null) [
          i.conversationCache.disk.dir
          i.denseCacheDir
        ];
      withCache = lib.filterAttrs (_: i: cacheDirs i != [ ]) cfg.instances;
    in
    lib.mkMerge [
      (idle.units {
        name = "xolotl";
        label = "Xolotl";
        inherit (cfg) stateDir instances;
        describe = i: i.servedModelName;
        backend = name: i: {
          requires = lib.optional (cacheDirs i != [ ]) "xolotl-${name}-cache-dir.service";
          after = lib.optional (cacheDirs i != [ ]) "xolotl-${name}-cache-dir.service";
          path = with pkgs; [
            bashInteractive
            coreutils
            gnugrep
            iproute2
            util-linux
          ];
          environment = {
            HOME = cfg.stateDir;
            STRATA_TEXT_LOG = "0";
          };
          serviceConfig = {
            ExecStart = runner name i;
            ReadWritePaths = [ cfg.stateDir ] ++ cacheDirs i;
            TimeoutStartSec = "10min";
            TimeoutStopSec = 90;
            KillMode = "mixed";
            LimitMEMLOCK = "infinity";
            MemoryMax = i.memoryMax;
            OOMScoreAdjust = 500;
          };
        };
      })
      {
        assertions = lib.concatLists (
          lib.mapAttrsToList (name: i: [
            {
              assertion = i.tokenizer != null;
              message = "services.xolotl.instances.${name}.tokenizer must be set";
            }
            {
              assertion = i.engine != "ds41" || (i.rank != null && i.engram != [ ]);
              message = "services.xolotl.instances.${name} (ds41) requires rank and engram";
            }
            {
              assertion = i.engine != "ds41" || !i.vision.enable || i.vision.mmproj != null;
              message = "services.xolotl.instances.${name}.vision.mmproj (or dspark) must be set when vision is enabled";
            }
            {
              assertion = i.engine != "strata" || i.pack != null;
              message = "services.xolotl.instances.${name} (strata) requires pack";
            }
            {
              assertion = i.engine != "strata" || i.ctxSize < 65536 || i.kvResident > 0;
              message = "services.xolotl.instances.${name} (strata) with ctxSize >= 65536 requires kvResident > 0";
            }
          ]) cfg.instances
        );

        systemd.services = lib.mapAttrs' (
          name: i:
          lib.nameValuePair "xolotl-${name}-cache-dir" {
            description = "Cache directories of Xolotl (${i.servedModelName})";
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = map (
                d: "${pkgs.coreutils}/bin/install -d -m 0700 -o xolotl -g xolotl ${lib.escapeShellArg d}"
              ) (cacheDirs i);
            };
          }
        ) withCache;
      }
    ]
  );
}
