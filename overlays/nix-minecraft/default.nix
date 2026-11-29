{ inputs, ... }:
final: prev:
let
  mc = inputs.nix-minecraft.overlays.default final prev;
in
{
  inherit (mc)
    vanillaServers
    fabricServers
    quiltServers
    legacyFabricServers
    paperServers
    purpurServers
    velocityServers
    neoforgeServers
    minecraftServers
    vanilla-server
    fabric-server
    quilt-server
    paper-server
    purpur-server
    velocity-server
    minecraft-server
    neoforge-server
    fetchCurseForgeModpack
    fetchModrinthModpack
    fetchPackwizModpack
    nix-curseforge-genlocks
    nix-modrinth-prefetch
    ;
}
