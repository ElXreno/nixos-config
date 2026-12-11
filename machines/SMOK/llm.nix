{
  config,
  namespace,
  ...
}:
{
  ${namespace} = {
    services = {
      searxng.enable = true;

      llm-gateway.enable = true;

      digger = {
        enable = true;
        peer = "xolotl-swift";
      };

      xolotl = {
        enable = true;
        cacheDir = "/mnt/models/xolotl-cache";
        instances.swift =
          let
            root = "/mnt/models/qwen3.8-flash-next-swift-1.5-xq-uncensored";
          in
          {
            engine = "strata";
            model = "${root}/Qwen3.8-Flash-Next-Swift-1.5-XQ-45GB-Uncensored-00001-of-00002.gguf";
            pack = "${root}/pack-qfn45";
            mtp = "${root}/mtp/rt";
            servedModelName = "swift-1.5-xq";
            port = 8100;
            backendPort = 18100;
            ctxSize = 262144;
            batch = 2;
            batchMtp = true;
            environment = {
              STRATA_ROUTE_RESIDENT = "0.8";
              STRATA_ROUTE_RESIDENT_RANKS = "5-9";
              STRATA_POOL_UMWAIT = "50000";
            };
            webSearch.searxng = "http://127.0.0.1:${toString config.${namespace}.ports.searxng}";
          };
        instances.deepseek =
          let
            root = "/mnt/models/deepseek-v4.1-flash-1017-xolotl";
            unsloth = "/mnt/models/deepseek-v4.1-flash-1017-unsloth-ud-q2kxl";
            exl3 = "/mnt/models/deepseek-v4.1-flash-1017-exl3-eaq-v1-2.9bpw";
          in
          {
            model = "${unsloth}/DeepSeek-V4.1-Flash-1017-UD-Q2_K_XL-00001-of-00007.gguf";
            lora = "${unsloth}/abliteration-lora.gguf";
            rank = "${root}/xq/v4/rank-1017-v4.bin";
            engram = [
              "${root}/engram-a"
              "${root}/engram-b"
            ];
            tokenizer = "${root}/xq/tokenizer";
            dspark = "${root}/xq/V41-MTP-Vision-1017.Q2_K.gguf";
            vision = {
              enable = true;
              weights = "${unsloth}/mmproj-BF16.gguf";
            };
            port = 8101;
            backendPort = 18101;
            ctxSize = 524288;
            extraArgs = [
              "--vram-margin"
              "1.3"
              "--exl3-experts"
              "${exl3}/experts.exl3e"
            ];
            environment = {
              STRATA_ZFS_ARC = "1";
              STRATA_TIER_BATCH_PCIE = "0.5";
              STRATA_PCIE_SPLIT = "1";
              STRATA_POOL_UMWAIT = "50000";
              STRATA_D3_DMA_STREAM = "1";
              STRATA_D3_FILE_OVERLAP = "1";
              STRATA_PASSV_FUSE = "1";
              STRATA_PASSV_FPRED = "1";
              STRATA_PASSV_AHEAD = "1";
              STRATA_PASSV_CONC = "2";
              STRATA_HIT_PAR = "1";
              STRATA_SHEXP_GLU = "1";
              STRATA_INPUT_PACK = "1";
              STRATA_ENG_ASYNC = "1";
              STRATA_SERVE_KEEP_TIGHT = "1";
              STRATA_CHUNK_CPU = "1";
              STRATA_CHUNK_CPU_FRAC = "0.70";
              STRATA_CHUNK_CPU_MAXTOK = "16";
              STRATA_CHUNK_CPU_MAXN = "3500";
              STRATA_SERVE_REGROW_FREE_GIB = "1.0";
              STRATA_SERVE_PREFIX_SAVE = "1";
              STRATA_PREFIX_CACHE_SAVE_GAP = "16384";
              STRATA_DENSE_REQUANT_HEAD = "0";
              XOLOTL_UMWAIT_SYNC = "c01";
            };
            settings = {
              api_monitor = true;
              loop_guard = false;
              reasoning_close_retry = true;
              anthropic_thinking = "on_request";
            };
            webSearch.searxng = "http://127.0.0.1:${toString config.${namespace}.ports.searxng}";
          };
      };
    };
  };
}
