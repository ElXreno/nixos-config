{
  cfg,
  namespace,
  subnet,
  guestUid,
  bridges,
  stateVersion,
  kernelPackages,
}:
{
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) getExe;

  strippedKernel =
    let
      k = kernelPackages.kernel;
    in
    pkgs.runCommand "${k.name}-vmlinux"
      {
        outputs = [
          "out"
          "dev"
        ];
        nativeBuildInputs = [ pkgs.bintools ];
        disallowedReferences = [ k.dev ];
      }
      ''
        ln -s ${k} $out
        mkdir -p $dev
        cp ${k.dev}/vmlinux $dev/vmlinux
        chmod u+w $dev/vmlinux
        strip --strip-debug $dev/vmlinux
      '';

  localPorts = lib.listToAttrs (map (b: lib.nameValuePair b.name b.guestPort) bridges);

  tool =
    name: runtimeInputs:
    pkgs.writeShellApplication {
      inherit name runtimeInputs;
      text = builtins.readFile ./tools/${name}.sh;
    };

  grab = tool "grab" (
    with pkgs;
    [
      coreutils
      curl
      file
      gnused
      binutils
    ]
  );

  tools = [
    grab
    (tool "websearch" (
      with pkgs;
      [
        curl
        jq
      ]
    ))
    (tool "wayback" (
      with pkgs;
      [
        curl
        jq
        grab
      ]
    ))
    (tool "textify" (
      with pkgs;
      [
        coreutils
        file
        poppler-utils
        ocrmypdf
        tesseract
        python3Packages.trafilatura
        html2text
        p7zip
        unar
        libreoffice
        exiftool
        binwalk
        binutils
      ]
    ))
  ];

  python = pkgs.python3.withPackages (
    ps: with ps; [
      requests
      beautifulsoup4
      lxml
      pypdf
      trafilatura
      pefile
      lief
      capstone
      pyelftools
    ]
  );

  rea = pkgs.${namespace}.rea-full;

  reverse = with pkgs; [
    rea
    (rizin.withPlugins (ps: [ ps.rz-ghidra ]))
    ghidra
    jadx
    apktool
    ilspycmd
    unblob
    upx
    checksec
    yara
    dtc
    gdb
    wabt
    wireshark-cli
  ];

  packages =
    tools
    ++ [ python ]
    ++ reverse
    ++ [
      pkgs.${namespace}.camoufox-cli
      pkgs.mem
      pkgs.rethink
    ]
    ++ (with pkgs; [
      coreutils
      findutils
      which
      util-linux
      iputils
      netcat-openbsd
      tree
      bc
      gnugrep
      gnused
      gawk
      diffutils
      less
      procps
      curl
      wget
      aria2
      yt-dlp
      gallery-dl
      megatools
      gdown
      python3Packages.internetarchive
      git
      gh
      jq
      yq-go
      htmlq
      pup
      xmlstarlet
      ripgrep
      fd
      poppler-utils
      qpdf
      mupdf
      ocrmypdf
      tesseract
      pandoc
      libreoffice
      p7zip
      unar
      unzip
      zip
      gzip
      bzip2
      xz
      zstd
      cabextract
      innoextract
      binwalk
      squashfsTools
      sasquatch
      file
      binutils-unwrapped-all-targets
      xxd
      hexyl
      exiftool
      sqlite
      w3m
      lynx
      dnsutils
      whois
      openssl
      gnupg
      minisign
      signify
    ]);

  selftest = pkgs.writeShellApplication {
    name = "digger-selftest";
    runtimeInputs = packages ++ [
      pkgs.bash
      pkgs.iproute2
    ];
    text = ''
      reachable() {
        timeout 5 bash -c "</dev/tcp/$1/$2" 2>/dev/null
      }
      check() {
        local name=$1
        shift
        if "$@" >/dev/null 2>&1; then echo "ok    $name"; else echo "FAIL  $name"; fi
      }
      deny() {
        if reachable "$2" "$3"; then echo "FAIL  $1 $2:$3 is reachable"; else echo "ok    $1 $2:$3 blocked"; fi
      }

      gw=$(ip route show default | cut -d' ' -f3)
      {
        check "dns" dig +short +time=5 example.com A
        check "https" curl -sf -m 15 -o /dev/null https://example.com
        check "gateway models" curl -sf -m 10 "$GATEWAY_URL/v1/models"
        check "searxng" curl -sf -m 60 -o /dev/null "$SEARXNG_URL/search?q=binwalk&format=json"
        check "control 1.1.1.1:443" reachable 1.1.1.1 443
        deny "host" "$gw" 22
        deny "host" "$gw" ${toString localPorts.gateway}
        deny "link-local" 169.254.169.254 80
        while read -r label ip port; do
          [[ -n $label ]] && deny "$label" "$ip" "$port"
        done </work/selftest
        for t in rethink mem camoufox-cli websearch wayback grab textify 7z unar binwalk pdftotext tesseract soffice python3 yt-dlp megadl gdown ia git rg rizin ghidra-analyzeHeadless jadx apktool unblob rea tmux; do
          check "tool $t" command -v "$t"
        done
        check "work writable" touch /work/.selftest-write
        rm -f /work/.selftest-write
        check "kb write" env MEM_DB=/work/.kb-selftest/mem.db MEM_CORE=/work/.kb-selftest/core.md mem put selftest_probe --kind fact --scope global --title "Selftest probe" --body "selftest probe record"
        check "kb search" bash -c 'MEM_DB=/work/.kb-selftest/mem.db mem search probe | grep -q selftest_probe'
        rm -rf /work/.kb-selftest
        check "camoufox open" timeout 180 camoufox-cli --session selftest open https://example.com
        check "camoufox title" bash -c 'timeout 60 camoufox-cli --raw --session selftest eval "document.title" | grep -q "Example Domain"'
        check "camoufox snapshot" bash -c 'timeout 60 camoufox-cli --session selftest snapshot | grep -q "ref=e"'
        timeout 60 camoufox-cli --session selftest close >/dev/null 2>&1 || true
      } >/work/selftest.txt 2>&1
    '';
  };

  dig = pkgs.writeShellApplication {
    name = "digger-rethink";
    runtimeInputs = packages;
    text = ''
      cd /work
      MODEL=
      CTX=
      TOOL_SEARCH=
      MODE=
      BASE_PORT=${toString localPorts.gateway}
      # shellcheck source=/dev/null
      . /work/run.env

      stateDir=/work/.rethink
      mkdir -p "$stateDir/skills" /work/files /work/leads
      ln -sfn ${./skill} "$stateDir/skills/dig"
      ln -sfn ${pkgs.${namespace}.camoufox-cli}/share/camoufox-cli/skills/camoufox "$stateDir/skills/camoufox"

      profile=dig
      if [[ $TOOL_SEARCH == true ]]; then
        profile=dig-re
        mkdir -p /work/.rea/ghidra-checkpoints
        ln -sfn ${rea.skill} "$stateDir/skills/reverse-engineer-anything"
      else
        rm -f "$stateDir/skills/reverse-engineer-anything"
      fi

      cat >"$stateDir/config.toml" <<EOF
      default_profile = "$profile"
      defer_mcp_tools = true
      instruction_files = [".digger-no-instructions"]
      system_prompt_file = "${./DIGGER.md}"
      skill_dirs = ["$stateDir/skills"]

      [providers.gateway]
      protocol = "anthropic"
      base_url = "http://127.0.0.1:$BASE_PORT"
      model_default = "$MODEL"
      max_concurrency = 1
      ctx_size = $CTX
      max_output_tokens = 32768
      effort = "max"
      response_header_timeout = "3600s"

      [providers.gateway.extra_headers]
      Authorization = "Bearer local"

      [aliases]
      main = ["gateway/$MODEL"]

      [web_search]
      searxng_url = "http://127.0.0.1:${toString localPorts.searxng}"
      camoufox_bin = "${getExe pkgs.${namespace}.camoufox-cli}"
      disable_rerank = true

      [mcp.rea]
      command = "${getExe rea}"
      args = ["mcp"]

      [mcp.rea.env]
      REA_GHIDRA_CHECKPOINT_DIR = "/work/.rea/ghidra-checkpoints"

      [profiles.dig]
      tools_deny = ["mcp:*"]

      [profiles.dig-re]
      mcp_servers = ["rea"]

      [agents.reverser]
      enabled = false

      [agents.strategist]
      enabled = false

      [agents.verifier]
      enabled = false

      [agents.lead]
      description = "Works one lead of a dig to the end and reports verified candidates. Use only for leads already written in /work/notes.md."
      alias = "main"
      max_turns = 24
      read_only = false
      sandbox_profile = "off"
      allow_net = "on"
      system_prompt_file = "${./lead.md}"

      [sandbox]
      default_profile = "off"
      allow_net = "on"
      deny_paths = []

      [plugins.herdr]
      type = "builtin"
      enabled = false

      [plugins.guard]
      type = "builtin"
      enabled = false

      [plugins.sandbox]
      type = "builtin"
      enabled = false

      [plugins.plan]
      type = "builtin"
      enabled = false

      [plugins.board]
      type = "builtin"
      enabled = false

      [plugins.goal]
      type = "builtin"
      enabled = false

      [plugins.reflect]
      type = "builtin"
      enabled = false

      [plugins.mem]
      type = "oneshot"
      command = "${getExe pkgs.mem}"
      args = ["hook", "rethink", "--no-usage", "--budget", "3s"]
      events = ["session.start", "prompt.submit", "tool.pre", "subagent.spawn"]
      EOF

      args=(
        --config "$stateDir/config.toml"
        --state-dir "$stateDir"
        --sandbox-profile off
        --profile "$profile"
        --event-log /work/agent.jsonl
      )
      if [[ -f followup.md ]]; then
        prompt=$(cat followup.md)
        mkdir -p followups
        mv followup.md "followups/$(date -u +%Y%m%dT%H%M%SZ).md"
        args+=(--resume last)
      else
        prompt=$(cat prompt.md)
      fi

      if [[ $MODE == batch ]]; then
        printf '%s\n' "$prompt" |
          rethink "''${args[@]}" -p - >/dev/null 2>>agent.err
      elif [[ -n $prompt ]]; then
        exec rethink "''${args[@]}" --prompt "$prompt"
      else
        exec rethink "''${args[@]}"
      fi
    '';
  };

  agent = pkgs.writeShellApplication {
    name = "digger-agent";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.tmux
    ];
    text = ''
      cd /work
      if [[ -f selftest ]]; then
        exec ${getExe selftest}
      fi
      if grep -qx 'MODE=batch' run.env; then
        exec ${getExe dig}
      fi
      tmux -S /tmp/digger.tmux new-session -d -s dig -x 200 -y 50 -c /work ${getExe dig}
      while tmux -S /tmp/digger.tmux has-session -t dig 2>/dev/null; do
        sleep 2
      done
    '';
  };
in
{
  system.stateVersion = stateVersion;
  networking.hostName = "digger";
  nixpkgs.overlays = lib.mkForce [ ];
  boot.kernelPackages = kernelPackages;

  microvm = {
    hypervisor = "cloud-hypervisor";
    kernel = strippedKernel;
    inherit (cfg) vcpu;
    mem = cfg.memory;
    registerClosure = false;
    shares = [
      {
        tag = "ro-store";
        proto = "virtiofs";
        source = "/nix/store";
        socket = "store.sock";
        mountPoint = "/nix/.ro-store";
      }
      {
        tag = "work";
        proto = "virtiofs";
        source = "work";
        socket = "work.sock";
        mountPoint = "/work";
      }
    ];
  };

  nix.enable = false;

  networking = {
    useDHCP = false;
    nameservers = [
      "1.1.1.1"
      "9.9.9.9"
    ];
  };
  services.resolved.enable = false;

  users.users.digger = {
    isNormalUser = true;
    uid = guestUid;
  };

  microvm.vsock.ssh.enable = true;
  services.openssh = {
    openFirewall = false;
    listenAddresses = [
      {
        addr = "127.0.0.1";
        port = 22;
      }
    ];
    authorizedKeysFiles = [ "/work/.digger/authorized_keys" ];
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AllowUsers = [ "digger" ];
      X11Forwarding = false;
      AllowAgentForwarding = false;
      AllowTcpForwarding = false;
      AllowStreamLocalForwarding = false;
    };
  };

  programs.tmux = {
    enable = true;
    escapeTime = 0;
    historyLimit = 100000;
    terminal = "tmux-256color";
    extraConfig = ''
      set -as terminal-features ",*:RGB"
      set -g status off
      set -g set-clipboard off
      set -g allow-passthrough off
    '';
  };

  environment.enableAllTerminfo = true;
  environment.systemPackages = packages;

  systemd.services = {
    digger-net = {
      wantedBy = [ "network-online.target" ];
      before = [ "network-online.target" ];
      path = with pkgs; [
        coreutils
        iproute2
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for _ in $(seq 300); do
          for dev in /sys/class/net/*; do
            name=''${dev##*/}
            [ "$name" = lo ] && continue
            mac=$(cat "$dev/address")
            slot=$((16#''${mac##*:}))
            ip link set "$name" up
            ip addr add ${subnet}.$slot.2/24 dev "$name"
            ip route add default via ${subnet}.$slot.1
            exit 0
          done
          sleep 0.1
        done
        echo "digger-net: no network interface" >&2
        exit 1
      '';
    };

    digger-agent = {
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ] ++ map (b: "digger-vsock-${b.name}.service") bridges;
      unitConfig = {
        RequiresMountsFor = "/work";
        SuccessAction = "poweroff";
        FailureAction = "poweroff";
      };
      environment = {
        HOME = "/home/digger";
        GATEWAY_URL = "http://127.0.0.1:${toString localPorts.gateway}";
        SEARXNG_URL = "http://127.0.0.1:${toString localPorts.searxng}";
        MEM_DB = "/work/.kb/mem.db";
        MEM_CORE = "/work/.kb/core.md";
        COLORTERM = "truecolor";
      };
      serviceConfig = {
        Type = "exec";
        User = "digger";
        StandardError = "journal+console";
        WorkingDirectory = "/work";
        ExecStart = getExe agent;
      };
    };
  }
  // lib.listToAttrs (
    map (
      b:
      lib.nameValuePair "digger-vsock-${b.name}" {
        wantedBy = [ "multi-user.target" ];
        before = [ "digger-agent.service" ];
        serviceConfig = {
          ExecStart = "${getExe pkgs.socat} TCP-LISTEN:${toString b.guestPort},bind=127.0.0.1,reuseaddr,fork VSOCK-CONNECT:2:${toString b.vsock}";
          DynamicUser = true;
          Restart = "always";
        };
      }
    ) bridges
  );
}
