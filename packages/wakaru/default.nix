{
  lib,
  rustPlatform,
  fetchFromGitHub,
  nix-update-script,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "wakaru";
  version = "1.18.0";

  __structuredAttrs = true;
  strictDeps = true;

  src = fetchFromGitHub {
    owner = "pionxzh";
    repo = "wakaru";
    tag = "v${finalAttrs.version}";
    hash = "sha256-9cH/mpvLuZjbn+aN/mwKJYPhKQIjMrhVg57PvvuuiGI=";
  };

  cargoHash = "sha256-28BDqwGAOaZzbQxBmY19fjeB1U+JnFH4bbo4l6XBdjI=";

  cargoBuildFlags = [
    "--package"
    "wakaru-cli"
  ];
  cargoTestFlags = finalAttrs.cargoBuildFlags;

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "JavaScript decompiler and bundle splitter";
    homepage = "https://github.com/pionxzh/wakaru";
    license = lib.licenses.asl20;
    platforms = lib.platforms.unix;
    mainProgram = "wakaru";
  };
})
