# Project Guide

## Architecture

- Flake-parts + clan-core based NixOS multi-machine config
- `modules/default.nix` auto-collects all `.nix` files under `modules/nixos/` and `modules/home/`, except files named `_*.nix`: those are plain helpers or data that their module imports itself
- Clan inventory (machines and tags, users, service instances) lives in `inventory/`; a machine's NixOS roles come from its inventory tags through `inventory/instances/roles.nix`, `machines/*` never set `roles.*.enable`; per-user home configs are imported by exact path `homes/<user>@<host>/default.nix`
- `machines/<NAME>/` ideally set only `${namespace}.*` options; an upstream option written there is a candidate for a namespace module (a guideline, not a hard rule)
- CUDA is opted into per machine with `${namespace}.nixpkgs.cudaSupport = true`; `.#legacyPackages.x86_64-linux.cuda` is that same nixpkgs instance, so packages built from it match the host
- `nixpkgs.nix` auto-collects all overlays from `overlays/`, except `_*.nix` helpers, and packages from `packages/`
- Keenetic routers are not NixOS machines: each `routers/<NAME>/default.nix` is a `nix-keenetic` module config (Nix userspace on the router's OPKG flash drive), exposed as `.#keeneticConfigurations.<NAME>` and the packages `.#<NAME>-image` (ext4 image of the partition) and `.#<NAME>-deploy` (copy over SSH and switch)
- Home-manager modules receive `inputs` and `namespace` via `extraSpecialArgs`
- Custom namespace used for options: `config.${namespace}.*`
- `flake.nix` forwards the flake-parts outputs by name from `flakeModules/_outputs.nix`, so `herculesCI` (`herculesCI.nix`, the nixbot effects, built on the unpatched inputs) evaluates even when an input patch no longer applies; a new top-level output has to be added to that list, `checks.flake-outputs` fails otherwise

## Style

- **mkEnableOption takes a noun phrase**: `mkEnableOption "managing foo"` renders as "Whether to enable managing foo.", so never start with "Whether" and never end with a period; keep it short
- **Use inherited lib functions**: when `inherit (lib) mkIf ...` exists in `let`, use `mkIf` not `lib.mkIf`

## Key Patterns

- **Overlays for external flake packages**: `overlays/<name>/default.nix` with `{ inputs, ... }: _final: prev: { inherit (inputs.<name>.packages.${prev.stdenv.hostPlatform.system}) <pkg>; }`
- **Package variants**: a package that a host class builds differently is a named attribute, not an override inside a module: a sibling in an overlay (`llama-cpp-rerank-noblas`, `power-profiles-daemon-no-min-freq`, `zfs_2_4-arclru` both top-level and in the kernel package set) or a second attribute of the package's own file: `packages/<name>/default.nix` returns one derivation or a literal attribute set of them, and every attribute becomes a package with its own `checks.package-<name>` (so CI builds exactly what the host runs); a patched kernel module replaces the stock attribute through `kernelPackagesExtensions` (`overlays/msi-ec`, `overlays/zenpower`, `overlays/ryzen-smu`). An override stays in a module only when it takes host options: the kernel build with ccache, the nvidia driver patches, the base16 themed packages
- **Home-manager program modules**: `modules/home/programs/<name>/default.nix` — wrap upstream HM options behind `${namespace}.programs.<name>.enable`
- **Roles** (`modules/nixos/roles/`, `modules/home/roles/`) aggregate enables shared by a machine class; an HM role takes its enable from the NixOS role through `osConfig`; `machines/<NAME>/` and `homes/<user>@<host>/default.nix` keep only values specific to that host
- **User names**: an option that takes a user defaults to `config.${namespace}.primaryUser` (set once in `inventory/users.nix`); never write the name as a literal
- **NixOS service modules**: `modules/nixos/services/<name>/default.nix`
- **Reverse proxy**: Caddy only (`${namespace}.services.caddy.enable`, vhosts in `services.caddy.virtualHosts.<name>.extraConfig`); public vhosts get ACME certs via `useACMEHost`, TLS 1.3, common headers and crowdsec-readable access logs. Use static attr names + `hostName` when the address is computed, quote braces as `\x7b` for `caddy fmt`, and pass `header_up X-Forwarded-For {client_ip}` behind Cloudflare
- **Cloudflare tunnel**: a service behind NAT is published with `${namespace}.services.cloudflared.ingress."<fqdn>" = "http://localhost:<port>"`; any entry starts the nixpkgs `services.cloudflared` connector on the host under a tunnel named after it. Tofu (`terraform/cloudflare-tunnels.nix`) creates the tunnel and the proxied CNAME, and hands the credentials over once: `nix run .#terraform.terraform -- output -raw <host>_tunnel_credentials | clan vars set <HOST> cloudflared/credentials`. No reverse proxy, port forward or certificate on that host
- **Own binary cache**: `${namespace}.services.niks3.enable` runs niks3 on a single-node Garage bucket (`${namespace}.services.garage`), tailnet-only (reads on `:5751` without tokens, presigned S3 uploads on `:3900` with `niks3-api-token`, GC off). Every host substitutes from `.url` and trusts `.publicKey`; `.push.enable` adds the post-build upload hook
- **CI**: `${namespace}.services.nixbot.enable` polls `repositories.<name>` every minute, builds `checks` (`flakeModules/hydraJobs.nix`: `nixos-<HOST>`, `package-<name>`, `devshell-<name>`, `router-<NAME>`) and uploads results to niks3; UI is tailnet service `svc:nixbot`
- **Build farm**: `${namespace}.services.nix-farm` runs nix-grpc-store; the `hub` (BIMBA) schedules and balances, builders dial the hub (`:50051` scheduler, `:9443` tunnels) using `nix-farm-ca` certs; `ci.enable` authenticates nixbot via OIDC build tokens. Results upload directly to niks3; builders with `acOnly` or `pauseFor` stop on battery or conflicting services and resume via `nix-farm-guard.timer`
- **Package updates**: a package under `packages/` opts in with `passthru.updateScript = nix-update-script { extraArgs = [ ... ]; }` (`--version=branch` for a commit pin); `nix run .#update-packages -- SUMMARY.md` runs nix-update for every such package and reverts the ones that fail, the daily workflow commits the result into the `auto-update` branch
- **Certificates**: `${namespace}.services.acme.enable` (set by both proxies) issues over Cloudflare DNS-01 with the per-machine `acme-cloudflare` token
- **Open ports**: a port open on every interface goes through `${namespace}.system.networking.firewall.public.<name>` (`tcp`, `udp`, `tcpRanges`, `udpRanges`), never `networking.firewall.allowed*`; a module outside the repo that opens its own ports gets `public.<name>.upstream = "<path suffix of its file>"` plus the exact ports it is expected to open, and the build fails on any difference or on an opening from anywhere else; `firewall.exposed` evaluates to what each name opens on a host. sshd is not public: `openFirewall = false`, reachable over the tailnet only. `networking.firewall.interfaces.<if>` stays direct
- **Service data outlives `enable`**: a service module with state has `retain` and a two-part `config = mkMerge [ (mkIf (cfg.enable || cfg.retain) { data }) (mkIf cfg.enable { service }) ]`; the data part holds `services.kopia.backup`, the postgres `databases` and the impermanence directories, the service part everything else. `retain` defaults to true on a host that sets `enable` at all, so `<service>.enable = false;` keeps the backups running; drop the line or set `retain = false` once the data is gone
- **Public DNS**: the `elxreno.com` records are built by tofu (`terraform/lib/dns.nix`, `terraform/cloudflare-dns.nix`) from every host: an nginx virtual host inside the zone becomes A/AAAA records to the `${namespace}.system.networking.dns.addresses` of its host; `dns.records."<fqdn>"` adds a name or sets `cname`/`proxied`. The zone's TXT records are `zoneRecords` in `terraform/cloudflare-dns.nix`; the zone's rules (WAF, origin) and settings are `terraform/cloudflare-zone.nix`; never edit the zone in the dashboard
- **Cloudflare Workers**: each `cf-workers/<name>/` is managed by wrangler, not tofu (`wrangler.toml`, `src/`, `test/`). `checks.cf-worker-<name>` runs `node --test` and `wrangler deploy --dry-run`; deploy with `nix run .#deploy-cf-workers -- [<name>...]`, drop with `wrangler delete`, debug in `nix develop .#cf-workers`
- **Cache proxy Worker** (`cf-workers/nix-cache-proxy`, `cache.nixos.elxreno.com`): pull-through edge cache for `UPSTREAMS` in `wrangler.toml`; fans out narinfos, rewrites `URL:` to `u/<upstream>/<url>` so upstream signatures stay valid, and shares Workers Cache across deploys (purge on bad responses; never rename an upstream). Verify end-to-end with `./e2e.sh <store paths>` in the `cf-workers` shell
- **Program wrappers**: `${namespace}.programs.<name>.enable` exists for every upstream `programs.<name>` (generated in `modules/{home,nixos}/programs/default.nix`); add a `programs/<name>/` module only when it needs more than the enable
- **agent-guard** (`ElXreno/agent-kit`, `agent-guard/`, HM module `agent-kit.homeModules.default`): single Go binary (`mvdan.cc/sh` shell parser + nixpkgs tree-sitter comment checks) configured via `programs.agent-guard` (`harnesses.<name>` -> validated `agent-guard-<name>.json`; `agent-guard` on PATH defaults to `antigravity` or `rethink`). `agent-guard hook` handles shell guards, script/file checks, `git push` confirmation for `protectedRepos`, and battery advisories (`power.enable`); `confine <agent>` restricts read-only agents. Test locally with `nix develop .#agent-guard -c go test ./...` in `~/projects/repos/github.com/ElXreno/agent-kit/agent-guard`, gate with `nix build .#nixosConfigurations.KURWA.pkgs.agent-guard`, and diff changes via `corpus`/`replay`/`diff`/`edits`/`explain`
- **Memory of local models**: `mem` isolates local-agent records under `agent:<name>` when `MEM_AGENT=<name>` is set (`rethink` defaults `memAgent` to `local`); core file and hook state live under `agents/<name>`. Sessions without `MEM_AGENT` do not see them; inspect/promote with `mem --as <name>` and `share` (gated by agent-guard's `mem-agent` check)
- **Facts module** (`modules/nixos/facts/default.nix`): derives `${namespace}.facts.{cpu,gpu,network,memory,system}` from `hardware.facter.report` (per-machine `machines/<NAME>/facter.json`). Use these as defaults to avoid hand-coding `mkIf hostname == "X"` checks. Home-manager modules read via `osConfig.${namespace}.facts.*`. Don't reintroduce manual hardware enables in `machines/*/configuration.nix` — extend the facts module instead; the one exception is a model module whose board has placeholder SMBIOS (`morefine.m6s` on GRATE)
- **Model modules**: board quirks (kernelParams, hwdb, thermald, out-of-tree modules) live in `modules/nixos/system/hardware/<vendor>/<model>/`, `enable` defaults to `facts.system.board == "<BOARD>"`
- **Disko-derived settings**: `boot.zfs.devNodes` (fs.zfs) and `neededForBoot` on datasets under the persistent path (impermanence) are read from disko; don't set them in `machines/`
- **Remote ZFS unlock**: `${namespace}.system.fs.zfs.remoteUnlock` (initrd SSH, `zfs-passphrase` generator, initrd copy of the statically addressed networks: matchConfig/address/routes only); unlock with `nix run .#unlock-zfs -- -m BIMBA <host>`, port read from `boot.initrd.network.ssh.port`

## Useful Commands

- System platform in modules: `pkgs.stdenv.hostPlatform.system`
- clan-core source is the fork: `nix flake metadata github:ElXreno/clan-core --json | jq -r .path`

## Nixpkgs Patches

- The `nixpkgs` input is upstream `nixos-unstable`; local changes are `patches/nixpkgs-<topic>.patch`, listed in `patchSpec.nixpkgs.patches` in `flake.nix` and applied by flake-input-patcher
- A change that exists upstream (a PR or a merged commit) is listed as `patcher.fetchpatch` with the immutable `https://github.com/NixOS/nixpkgs/commit/<full sha>.patch` URL and a hash, never `pull/N.patch`; when the PR is force-pushed, re-check that the new commits still apply and replace the shas
- An own change, or a third-party one rebased here, is a file: make it in the clone `~/projects/repos/github.com/ElXreno/nixpkgs` on top of the locked rev, write `git diff <locked rev> -- <paths>` into a patch file, `git add` it and list it
- After `nix flake update nixpkgs` run `git apply --check` for every patch on a checkout of the new rev: `patch` accepts fuzz and may apply a moved hunk in the wrong place; drop a patch once upstream has it (the daily update workflow drops a `fetchpatch` entry by itself once its commit is part of the new revision, `.github/scripts/drop-merged-patches.sh`; file patches stay manual)

## Networking

- **Tailscale** is the inter-machine network (replaced Yggdrasil). Clan domain is `angora-ide.ts.net`; modules read it as `config.clan.core.settings.domain` (HM: `osConfig.clan.core.settings.domain`), never as a literal
- **Clan host discovery** comes from the `tailscale` clanService (`clanServices/tailscale`), which exports each machine's MagicDNS hostname as `peer.hosts` (lowercase: `bimba`, `grate`, etc.)
- **Third-party binary caches** go through the Worker `cache.nixos.elxreno.com` (`cf-workers/nix-cache-proxy`); `${namespace}.system.nix` reads its address and the upstream keys from that Worker's `wrangler.toml`, so an upstream is added in one place
- **Tailscale overlay** patches `socketBufferSize` from 7MB to 16MB to eliminate UDP recv buffer drops
- **TCP buffer tuning**: desktop `tcp_rmem`/`tcp_wmem` max = 64MB, `rmem_max`/`wmem_max` = 128MB — needed because wireguard-go packet reordering causes TCP rcv_ssthresh collapse with smaller buffers

## Common Pitfalls

- **Impermanence**: every new service needs its state dirs manually added to impermanence config — missing one causes silent runtime failures after deploy
- **Clan vars are runtime-only**: if a NixOS module needs a secret value at Nix eval time (e.g. hashed passwords in `serverConfig`), generate the derived value in the clan generator and expose it as a non-secret `.value`
- **VM detection**: gate VM-specific configuration on `${namespace}.facts.system.virtualised`; `${namespace}.system.virtualisation.guest` already does (qemuGuest, facter graphics off)
- **NixOS option priority**: clan-core sets defaults with `mkDefault` — override with plain assignment (priority 100), not `mkForce`, unless semantics require it
- **Service restarts**: `nixos-rebuild switch` doesn't always restart services whose configs changed — verify with `systemctl show -p ActiveEnterTimestamp <unit>`