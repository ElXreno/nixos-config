{
  lib,
  fetchFromGitHub,
  applyPatches,
  autoAddDriverRunpath,
  cudaPackages,
  cmake,
  ninja,
  git,
  ccacheTools,
  python3,
  makeWrapper,
  cudaCapabilities ? [ "12.0" ],
  ggmlCpuFeatures ? [ "AVX_VNNI" ],
}:
let
  src = fetchFromGitHub {
    owner = "ElXreno";
    repo = "Xolotl";
    rev = "754d2d08c661b905c7dc6e923ea7b4ef6ba2f92f";
    hash = "sha256-np6RWc5H3gh3QvtXxkuNN/ZdDBGkRu4/KQmJvfEBjvE=";
  };

  llamaCpp = applyPatches {
    name = "llama.cpp-xolotl";
    src = fetchFromGitHub {
      owner = "ggml-org";
      repo = "llama.cpp";
      rev = "6050b467c07a95c7b87debd4ddac2f8ba8d9b807";
      hash = "sha256-MLaDdiMcu3GwitwwuatrUf0onFaXxzOKajfDxWSk5Ec=";
    };
    patches = [ "${src}/tools/xolotl/ggml/xolotl-ggml.patch" ];
    postPatch = ''
      substituteInPlace ggml/src/ggml-cuda/CMakeLists.txt \
        --replace-fail 'CUDA::cudart_static CUDA::cublas_static CUDA::cublasLt_static' \
                       'CUDA::cudart CUDA::cublas'
    '';
  };

  python = python3.withPackages (
    ps: with ps; [
      jinja2
      numpy
      pillow
      psutil
      pyyaml
      regex
      requests
      tqdm
    ]
  );

  cudaArchitectures = lib.concatMapStringsSep ";" (lib.replaceStrings
    [ "." ]
    [ "" ]
  ) cudaCapabilities;
in
(ccacheTools.wrapStdenv cudaPackages.backendStdenv).mkDerivation {
  pname = "xolotl";
  version = "0-unstable-2026-12-07";

  inherit src;

  nativeBuildInputs = [
    autoAddDriverRunpath
    cmake
    ninja
    git
    makeWrapper
    cudaPackages.cuda_nvcc
  ];

  buildInputs = with cudaPackages; [
    cccl
    cuda_cudart
    cuda_culibos
    nvtx
    cuda_profiler_api
    libcublas
  ];

  disallowedReferences = [ llamaCpp ];

  cmakeFlags = [
    (lib.cmakeBool "STRATA_ENABLE_CUDA" true)
    (lib.cmakeBool "STRATA_GGML_CUDA" true)
    (lib.cmakeBool "STRATA_MMQ_KQUANTS" true)
    (lib.cmakeBool "STRATA_DSV41_FQ_OP" true)
    (lib.cmakeBool "STRATA_DSV41_HC_MIX" true)
    (lib.cmakeBool "STRATA_DSV41_COPIES_OP" true)
    (lib.cmakeBool "STRATA_BUILD_TESTS" false)
    (lib.cmakeBool "STRATA_PORTABLE" true)
  ]
  ++ map (feature: lib.cmakeBool "GGML_${feature}" true) ggmlCpuFeatures
  ++ [
    (lib.cmakeFeature "STRATA_GGML_DIR" "${llamaCpp}")
    (lib.cmakeFeature "CMAKE_CUDA_ARCHITECTURES" cudaArchitectures)
    (lib.cmakeFeature "CMAKE_CUDA_COMPILER_LAUNCHER" "${ccacheTools.launcher}")
  ];

  ninjaFlags = [
    "ds41_generate"
    "strata"
  ];

  installPhase = ''
    runHook preInstall

    install -Dm755 ds41_generate $out/bin/ds41_generate
    install -Dm755 strata $out/bin/strata

    share=$out/share/xolotl
    mkdir -p $share/tools $share/third_party/llama.cpp $share/build-xolotl
    cp -r $src/serve $src/strata_control $src/strata_cli $src/data $share/
    cp -r $src/tools/v41 $share/tools/
    cp $src/tools/*.py $share/tools/
    cp -r ${llamaCpp}/gguf-py $share/third_party/llama.cpp/
    chmod -R u+w $share
    rm -rf $share/data/packs $share/tools/v41/engine
    ln -s $out/bin/ds41_generate $share/build-xolotl/ds41_generate
    ln -s $out/bin/strata $share/build-xolotl/strata

    makeWrapper ${python.interpreter} $out/bin/xolotl-ds41-serve \
      --add-flags $share/tools/v41/serve/serve_ds41.py
    makeWrapper ${python.interpreter} $out/bin/xolotl-serve \
      --add-flags $share/serve/server.py
    makeWrapper ${python.interpreter} $out/bin/xolotl-extract-engram \
      --add-flags $share/tools/v41/extract_engram.py

    runHook postInstall
  '';

  passthru = {
    inherit cudaCapabilities ggmlCpuFeatures llamaCpp;
  };

  meta = {
    description = "DeepSeek-V4.1-Flash engine with experts tiered across VRAM, pinned RAM and NVMe";
    homepage = "https://github.com/Indras-Mirror/Xolotl";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "ds41_generate";
  };
}
