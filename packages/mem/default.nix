{
  lib,
  buildGoModule,
}:

buildGoModule {
  pname = "mem";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./go.mod
      ./go.sum
      ./main.go
      ./internal
    ];
  };

  proxyVendor = true;
  vendorHash = "sha256-8m7lluxnSHSU2QoKivO2bt9p0+eeThR/R4ttJCoqmhc=";

  ldflags = [
    "-s"
    "-w"
  ];

  meta = {
    description = "Agent memory store with a duplicate gate, supersession and FTS5 recall";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "mem";
  };
}
