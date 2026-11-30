{
  config,
  options,
  inputs,
  namespace,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    concatStringsSep
    getExe
    length
    mkEnableOption
    mkForce
    mkIf
    mkMerge
    mkOption
    optional
    optionalAttrs
    types
    ;
  cfg = config.${namespace}.services.roj;
  ports = config.${namespace}.ports;
  netns = config.vpnNamespaces.airvpn;
  stores = [ "clickhouse.service" ] ++ optional cfg.web.engine "manticore.service";
  afterStores = {
    wants = stores;
    after = stores;
  };
  hasDomain = cfg.web.enable && cfg.web.domain != null;

  trustedDeviceType = types.submodule {
    options = {
      endpointId = mkOption {
        type = types.str;
        description = "Hex-encoded iroh EndpointId of the trusted device.";
      };
      name = mkOption {
        type = types.str;
        description = "Display label for the trusted device.";
      };
      role = mkOption {
        type = types.enum [
          "user"
          "admin"
        ];
        default = "user";
        description = "Role granted to the trusted device.";
      };
    };
  };

  serverEndpointId = inputs.clan-core.clanLib.getPublicValue {
    flake = config.clan.core.settings.directory;
    machine = config.networking.hostName;
    generator = "roj-iroh";
    file = "endpoint-id";
    default = "";
  };

  grateBridgeId = inputs.clan-core.clanLib.getPublicValue {
    flake = config.clan.core.settings.directory;
    machine = "GRATE";
    generator = "roj-bridge-GRATE";
    file = "endpoint-id";
    default = null;
  };

  rojConfig = (pkgs.formats.json { }).generate "roj-config.json" {
    endpointId = serverEndpointId;
    relayUrl = "https://${cfg.web.domain}";
  };

  rojPublicDist = pkgs.runCommand "roj-public-dist" { } ''
    mkdir -p $out
    cp -r ${pkgs.roj-spa-public}/. $out/
    chmod u+w $out
    install -m 0644 ${rojConfig} $out/config.json
  '';
in
{
  imports = [ inputs.roj.nixosModules.default ];

  options.${namespace}.services.roj = {
    enable = mkEnableOption "the roj DHT crawler";
    retain = mkEnableOption "backing up its data while the service is off" // {
      default = options.${namespace}.services.roj.enable.highestPrio < 1500;
      defaultText = "Whether this host sets `enable` at all, even to false.";
    };
    autostart = mkEnableOption "the roj DHT crawler at boot";
    web = {
      enable = mkEnableOption "the roj search pages";
      domain = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Public domain serving the roj bootstrap shell and embedded iroh relay.";
      };
      trustedDevices = mkOption {
        type = types.listOf trustedDeviceType;
        default = [ ];
        description = "Declaratively pre-authorized devices such as roj-bridge instances.";
      };
      posters = mkEnableOption "posters and descriptions from TMDB on the roj search pages";
      catalogue = mkOption {
        type = types.nullOr types.str;
        default = "daily";
        description = "When to refresh the title catalogue and rebuild the search table, as a systemd calendar expression.";
      };
      classifier = mkEnableOption "scoring the new torrents before each refresh, with the model files put into /var/lib/private/roj-classifier";
      neuralModel = mkOption {
        type = types.nullOr types.str;
        default = "%S/roj-classifier/mmbert";
        description = "Directory with OpenVINO model.xml, model.bin, and tokenizer.json passed as -neural to roj-index.";
      };
      neuralThreads = mkOption {
        type = types.ints.positive;
        default = 4;
        description = "OpenVINO CPU inference threads for roj-index.";
      };
      retrain = mkOption {
        type = types.nullOr types.str;
        default = "weekly";
        description = "When to retrain and publish the linear classifier model, as a systemd calendar expression.";
      };
      engine = mkEnableOption "full-text search of the roj pages in a local Manticore Search server";
      reindexMemory = mkOption {
        type = types.ints.positive;
        default = 15000000000;
        description = "Bytes a rebuild of the search table may hold in memory before it spills to the disk.";
      };
    };
    forwardedPort = mkOption {
      type = types.nullOr types.port;
      default = null;
      description = "Port the VPN provider forwards, used for the DHT and for incoming peers.";
    };
    scalingFactor = mkOption {
      type = types.ints.positive;
      default = 50;
      description = "Concurrency multiplier of the crawler pipeline.";
    };
  };

  config = mkMerge [
    (mkIf (cfg.enable || cfg.retain) {
      ${namespace} = {
        services.kopia.backup = optional (cfg.web.domain != null) {
          path = "/roj/auth";
          fileName = "roj-auth.sql";
          command = "${getExe pkgs.sqlite} -readonly /var/lib/private/roj-web/auth.db .dump";
        };
        system.impermanence.directories = [
          {
            directory = "/var/lib/private/roj-crawler";
            user = "nobody";
            group = "nogroup";
            mode = "0700";
          }
        ]
        ++ optional cfg.web.classifier {
          directory = "/var/lib/private/roj-classifier";
          user = "nobody";
          group = "nogroup";
          mode = "0700";
        }
        ++ optional (cfg.web.domain != null) {
          directory = "/var/lib/private/roj-web";
          user = "nobody";
          group = "nogroup";
          mode = "0700";
        };
      };
    })
    (mkIf cfg.enable {
      ${namespace} = {
        ports = {
          roj-metrics = 3340;
        }
        // optionalAttrs hasDomain { roj-relay = 8482; }
        // optionalAttrs (cfg.forwardedPort != null) { roj-dht = cfg.forwardedPort; };
        services = {
          clickhouse = {
            enable = true;
            allowedNetworks = [ netns.namespaceAddress ];
          };
          manticore.enable = mkIf (cfg.web.enable && cfg.web.engine) true;
          monitoring.agent.targets.roj = {
            host = netns.namespaceAddress;
            port = ports.roj-metrics;
          };
        };
        system.networking.routes.confine.roj-crawler = "airvpn";
      };

      environment.systemPackages = mkIf hasDomain [ pkgs.roj-web ];

      networking.firewall.interfaces."airvpn-br".allowedTCPPorts = [ ports.clickhouse-native ];

      clan.core.vars.generators = {
        roj-tmdb = mkIf (cfg.web.enable && cfg.web.posters) {
          prompts.token = {
            description = "TMDB API read access token from https://www.themoviedb.org/settings/api";
            type = "hidden";
            persist = true;
          };
        };

        roj-iroh = mkIf hasDomain {
          share = false;
          files."secret-key".secret = true;
          files."endpoint-id".secret = false;
          runtimeInputs = [
            pkgs.roj-web
            pkgs.coreutils
          ];
          script = ''
            roj-web keygen --out "$out/secret-key" | tr -d '\n' > "$out/endpoint-id"
          '';
        };
      };

      services = {
        caddy.virtualHosts = mkIf hasDomain {
          ${cfg.web.domain}.extraConfig = ''
            header X-Robots-Tag "noindex, nofollow"
            header Content-Security-Policy "default-src 'self'; script-src 'self' 'wasm-unsafe-eval' blob:; style-src 'self' blob: 'unsafe-inline'; img-src 'self' blob: data:; font-src 'self' blob: data:; connect-src 'self' wss://${cfg.web.domain}; object-src 'none'; base-uri 'none'; frame-ancestors 'none'"

            handle /robots.txt {
              header Content-Type text/plain
              respond <<TXT
                User-agent: *
                Disallow: /
                TXT
            }

            @relay path /relay /ping /generate_204
            handle @relay {
              reverse_proxy 127.0.0.1:${toString ports.roj-relay} {
                flush_interval -1
                header_down -Strict-Transport-Security
                header_down -Content-Security-Policy
              }
            }

            handle {
              root * ${rojPublicDist}
              @config path /config.json
              header @config Cache-Control no-cache
              @assets path /assets/*
              header @assets Cache-Control "public, max-age=31536000, immutable"
              try_files {path} /index.html
              file_server
            }
          '';
        };

        roj-crawler = {
          enable = true;
          package = pkgs.roj-crawler;
          metricsAddr = ":${toString ports.roj-metrics}";
          geoipDatabase = "${pkgs.dbip-country-lite}/share/dbip/dbip-country-lite.mmdb";
          clickhouse.addr = "${netns.bridgeAddress}:${toString ports.clickhouse-native}";
          environment = {
            GOMEMLIMIT = "3500MiB";
            DHT_CRAWLER_SCALING_FACTOR = toString cfg.scalingFactor;
            DHT_CRAWLER_SAVE_FILES_THRESHOLD = "1000000";
            ROJ_SAMPLE_CONCURRENCY = "4000";
            ROJ_SAMPLE_SCHEDULE = "on";
            ROJ_SAMPLE_PROBE_SECONDS = "900";
            ROJ_FAILED_TTL_HOURS = "2";
            ROJ_FAILED_SMOOTH = "on";
            ROJ_TRACKER_POLICY = "off";
            ROJ_UTP = "off";
            ROJ_RESCRAPE = "on";
            ROJ_DHT_REFUSE_SILENT = "on";
            ROJ_DHT_IGNORE_IDS = "d9d0b383eebeaf16e1cfb9f7a1adc197fa1a9f8d,181f8a8b9398a7a8abb1b7bac3cbd7dae6eaf3fe";
            ROJ_DHT_DETECT_ENFORCE = "family,storm,scanner";
            ROJ_COVERAGE = "on";
          }
          // optionalAttrs (cfg.forwardedPort != null) {
            DHT_SERVER_PORT = toString cfg.forwardedPort;
            ROJ_INBOUND_PEERS = "on";
            ROJ_INBOUND_DHT = "on";
            ROJ_INBOUND_GET_PEERS = "on";
            ROJ_INBOUND_DHT_PPS = "200";
            ROJ_INBOUND_DHT_WORKERS = "160";
            ROJ_INBOUND_MAX_CONNS = "15000";
            ROJ_INBOUND_UNKNOWN = "on";
            ROJ_INBOUND_UNKNOWN_SCRAPE = "on";
            ROJ_INBOUND_BARREN = "on";
            ROJ_INBOUND_MSE_REFUSE_PERCENT = "100";
            ROJ_INBOUND_HANDSHAKE_MS = "2000";
            ROJ_INBOUND_FETCH_SECONDS = "60";
            ROJ_INBOUND_BUDGET_MB = "1024";
            ROJ_INBOUND_GIVE_UP = "3";
            ROJ_INBOUND_RESUME = "on";
            ROJ_INBOUND_DIALECT = "on";
            ROJ_DIAL_DIALECT = "on";
            ROJ_INBOUND_SIGHTINGS = "on";
            ROJ_INBOUND_DELAYED_ACK = "on";
            ROJ_INBOUND_RESET = "on";
          }
          // optionalAttrs (length netns.interfaces > 1) {
            ROJ_DHT_INTERFACES = concatStringsSep "," netns.interfaces;
          };
        };

        roj-web = mkIf hasDomain {
          enable = true;
          package = pkgs.roj-web;
          appPackage = pkgs.roj-spa-private;
          labelPackage = pkgs.roj-label;
          relayListen = "127.0.0.1:${toString ports.roj-relay}";
          publicUrl = "https://${cfg.web.domain}";
          secretKeyFile = config.clan.core.vars.generators.roj-iroh.files."secret-key".path;
          clickhouse = {
            addr = "127.0.0.1:${toString ports.clickhouse-native}";
            httpUrl = "http://127.0.0.1:${toString ports.clickhouse-http}";
          };
          manticore = mkIf cfg.web.engine "127.0.0.1:${toString ports.manticore-mysql}";
          tmdbTokenFile = mkIf cfg.web.posters config.clan.core.vars.generators.roj-tmdb.files.token.path;
          trustedDevices =
            cfg.web.trustedDevices
            ++ optional (grateBridgeId != null && grateBridgeId != "") {
              endpointId = grateBridgeId;
              name = "grate-bridge";
              role = "user";
            };
          neuralModel = mkIf cfg.web.classifier cfg.web.neuralModel;
          retrain = mkIf cfg.web.classifier cfg.web.retrain;
          inherit (cfg.web)
            catalogue
            classifier
            neuralThreads
            reindexMemory
            ;
        };
      };

      systemd.services = {
        roj-crawler = {
          wantedBy = mkIf (!cfg.autostart) (mkForce [ ]);
          wants = [ "clickhouse.service" ];
          after = [ "clickhouse.service" ];
          serviceConfig.CPUWeight = 20;
        };
        roj-web = mkIf hasDomain afterStores;
        roj-web-reindex = mkIf hasDomain afterStores;
        roj-catalogue = mkIf hasDomain afterStores;
        roj-index = mkIf (hasDomain && cfg.web.classifier) (
          afterStores // { serviceConfig.CPUWeight = 20; }
        );
        roj-retrain = mkIf (hasDomain && cfg.web.classifier && cfg.web.retrain != null) afterStores;
        roj-web-mirror = mkIf (hasDomain && cfg.web.engine) afterStores;
      };

      vpnNamespaces.airvpn = {
        allowedEgress = [ "${netns.bridgeAddress}/32" ];
        portMappings = [
          {
            from = ports.roj-metrics;
            to = ports.roj-metrics;
          }
        ];
        openVPNPorts = mkIf (cfg.forwardedPort != null) [
          {
            port = cfg.forwardedPort;
            protocol = "both";
          }
        ];
        extraRuleset = mkIf (cfg.forwardedPort != null) (
          let
            syn = "tcp dport ${toString cfg.forwardedPort} tcp flags & (syn | ack) == syn";
            # a BitTorrent handshake with the peer id -BM0001-
            crawler = "tcp dport ${toString cfg.forwardedPort} @ih,0,64 0x13426974546f7272 @ih,384,64 0x2d424d303030312d";
          in
          ''
            table inet roj {
              set crawlers4 {
                type ipv4_addr
                flags dynamic,timeout
                timeout 30m
                size 262144
              }
              set crawlers6 {
                type ipv6_addr
                flags dynamic,timeout
                timeout 30m
                size 262144
              }
              chain peers {
                type filter hook prerouting priority raw - 10; policy accept;
                ${syn} ip saddr @crawlers4 drop
                ${syn} ip6 saddr @crawlers6 drop
                ${crawler} update @crawlers4 { ip saddr }
                ${crawler} update @crawlers6 { ip6 saddr }
              }
            }
          ''
        );
      };
    })
  ];
}
