_:

final: prev:
let
  dropFlag =
    names: flag:
    !(final.lib.any (
      n: final.lib.hasPrefix "-D${n}=" flag || final.lib.hasPrefix "-D${n}:" flag
    ) names);
in
{
  llama-cpp-rerank = (prev.llama-cpp.override { cpuArchDynamicDispatch = false; }).overrideAttrs (
    prevAttrs:
    let
      isCuda = final.lib.any (f: f == "-DGGML_CUDA=ON" || f == "-DGGML_CUDA:BOOL=TRUE") (
        prevAttrs.cmakeFlags or [ ]
      );
    in
    {
      outputs = [ "out" ];
      patches = (prevAttrs.patches or [ ]) ++ [ ./rerank-prefix-reuse.patch ];
      nativeBuildInputs = builtins.filter (
        p: p != final.nodejs_latest && p != final.npmHooks.npmConfigHook && p != final.installShellFiles
      ) (prevAttrs.nativeBuildInputs or [ ]);
      npmDeps = null;
      preConfigure = "";
      postInstall = "";
      doCheck = false;
      cmakeFlags =
        builtins.filter (dropFlag [
          "CMAKE_CUDA_ARCHITECTURES"
          "BUILD_SHARED_LIBS"
          "LLAMA_BUILD_TESTS"
          "LLAMA_BUILD_APP"
          "LLAMA_BUILD_UI"
          "LLAMA_USE_PREBUILT_UI"
          "GGML_CUDA_FA_QUANTS"
        ]) (prevAttrs.cmakeFlags or [ ])
        ++ [
          (final.lib.cmakeBool "BUILD_SHARED_LIBS" false)
          (final.lib.cmakeBool "LLAMA_BUILD_TESTS" false)
          (final.lib.cmakeBool "LLAMA_BUILD_APP" false)
          (final.lib.cmakeBool "LLAMA_BUILD_UI" false)
          (final.lib.cmakeBool "LLAMA_USE_PREBUILT_UI" false)
        ]
        ++ final.lib.optionals isCuda [
          (final.lib.cmakeFeature "CMAKE_CUDA_ARCHITECTURES" "89-real")
          (final.lib.cmakeFeature "GGML_CUDA_FA_QUANTS" "f16-f16,bf16-bf16")
        ]
        ++
          map
            (
              language:
              final.lib.cmakeFeature "CMAKE_${language}_COMPILER_LAUNCHER" "${final.ccacheTools.launcher}"
            )
            [
              "C"
              "CXX"
              "CUDA"
            ];
      ninjaFlags = [ "llama-server" ];
      installPhase = ''
        runHook preInstall
        install -Dm755 bin/llama-server $out/bin/llama-server
        runHook postInstall
      '';
    }
  );

  llama-cpp-rerank-noblas =
    (final.llama-cpp-rerank.override { blasSupport = false; }).overrideAttrs
      (prevAttrs: {
        cmakeFlags =
          (prevAttrs.cmakeFlags or [ ])
          ++ map (feature: final.lib.cmakeBool "GGML_${feature}" true) [
            "SSE42"
            "AVX"
            "F16C"
            "FMA"
            "AVX2"
            "BMI2"
            "AVX512"
            "AVX512_VBMI"
            "AVX512_VNNI"
            "AVX512_BF16"
          ];
      });
}
