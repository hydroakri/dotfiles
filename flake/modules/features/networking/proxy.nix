{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
{
  imports = [
    inputs.sops-nix.nixosModules.sops
  ];
  options.modules.proxy = {
    enable = lib.mkEnableOption "Enable customized proxy stack (Sing-box)";

    # dnscrypt-proxy 在 core.nix 配置，这里没有相应选项；singbox.dns 会连同 unbound 一起关掉它。

    singbox = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable sing-box as the proxy backend.";
      };
      tun = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable sing-box tun-in inbound.";
      };
      dns = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Make sing-box the system resolver: resolv.conf is the static 127.0.0.1, served by a `dns-in` inbound on
          port 53 (fakeip, DNS rules); NetworkManager does not touch resolv.conf; unbound (which holds port 53) and
          its forwarder dnscrypt-proxy are disabled. LAN and probe names resolve through the `dhcp` server (`dns-system`). Requires `tun`.
        '';
      };
      killSwitch.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Drop direct egress of normal users (uid 1000-59999) to public addresses while the
          sing-box TUN is down. Requires `tun`. Stop `sing-box-killswitch.service` as well
          to use the network with sing-box stopped.
        '';
      };

      # 扩展点：由按需 import 的文件（如 proxy-nodes.nix）注入节点/endpoint；不 import 即没有这些，不靠布尔开关。
      # internal = 非用户常规选项。
      extraEndpoints = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
        internal = true;
      };
      extraOutbounds = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
        internal = true;
      };
      extraIspOutbounds = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        internal = true;
      };
      extraProxyOutbounds = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        internal = true;
      };
      extraManualOutbounds = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        internal = true;
      };
    };

    # Tor 本地 SOCKS5（127.0.0.1:9050）由 sing-box selector 选取；sing-box→socks 方向不经 tun，
    # tor 自身的对外连接会被 tun 拦截，必须用 exclude_uid_range 放行（见下文）。
    tor = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable a Tor client daemon (services.tor) exposing local SOCKS5 on 127.0.0.1:9050 for sing-box to select.";
      };
      bridges = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = lib.literalExpression ''[ "webtunnel 1.2.3.4:443 <fingerprint> url=https://example.com/somepath ver=0.0.2" ]'';
        description = ''
          Tor bridge lines, one per element, as distributed by BridgeDB (or your
          own bridge operator). `UseBridges = 1` is set automatically whenever
          this list is non-empty.

          These values land in `services.tor.settings`, which renders a plain
          torrc text file: there is no `_secret` substitution like sing-box has.
          If a bridge line has to stay out of your git repo, DON'T use this
          option — leave it empty and override `services.tor.settings` from a
          host-level `sops.templates` instead.
        '';
      };
    };

    # 本地 xray 客户端桥：单进程、仅 VLESS+XHTTP 出站、无路由无 DNS、非 tun；回环 SOCKS5 由 sing-box selector 选取。
    # 自身对外连接必须绕开 tun（exclude_uid_range），uid 必须 <1000：kill switch 丢弃 1000-59999 的直连。
    xrayClient = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run a local xray client exposing SOCKS5 on 127.0.0.1:<port> for sing-box to select.";
      };
      sopsFile = lib.mkOption {
        type = lib.types.path;
        description = "sops binary-format file holding the complete xray client JSON (decrypted to /run/secrets, never into the store).";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 10808;
        description = "Loopback SOCKS5 port; must match the inbound in the client JSON.";
      };
      uid = lib.mkOption {
        type = lib.types.ints.between 100 999;
        default = 961;
        description = "Fixed system uid, referenced by the tun exclusion.";
      };
      warpSopsFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "sops binary-format xray JSON for a MASQUE (WARP) bridge on 127.0.0.1:40001, which then backs `🔒 zerotrust`; needs `enable`.";
      };
    };
  };

  config =
    let
      # base_domain and server_url of the headscale in hosts/oci/oci.nix
      tailnetDomain = "ts.hydroakri.cc";
      headscaleUrl = "https://headscale.hydroakri.cc";
      tailscalePort = 41641; # tailscaled's default; fixed so the firewall can allow direct peer traffic
      xrayWarp =
        config.modules.proxy.xrayClient.enable && config.modules.proxy.xrayClient.warpSopsFile != null;
      startsAfter = [
        "network-online.target"
      ]
      ++ lib.optional config.services.unbound.enable "unbound.service"
      ++ lib.optional config.services.dnscrypt-proxy.enable "dnscrypt-proxy.service"
      ++ lib.optional config.services.tor.enable "tor.service";
      # Only needed while root bypasses the tun (see exclude_uid_range).
      rootProxyEnv =
        lib.optionalAttrs
          (config.modules.proxy.singbox.enable && config.modules.proxy.singbox.dns && !xrayWarp)
          {
            all_proxy = "socks5h://127.0.0.1:1080";
            https_proxy = "socks5h://127.0.0.1:1080";
            no_proxy = "localhost,127.0.0.1";
          };
      # Both xray bridges share the uid (one tun exclusion) and the sandbox.
      mkXrayService = description: secret: {
        inherit description;
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          User = "xray-client";
          Group = "xray-client";
          # xray ≥ 26.11 的 `run` 拒绝无扩展名的常规文件（-format 不能绕过）；凭据名自带 .json。
          LoadCredential = "xray.json:${secret}";
          ExecStart = "${lib.getExe pkgs.xray} run -c %d/xray.json";
          Restart = "always";
          RestartSec = 5;
          StandardOutput = "null";
          StandardError = "null";
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          AmbientCapabilities = "";
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectKernelLogs = true;
          ProtectControlGroups = true;
          ProtectClock = true;
          ProtectHostname = true;
          ProtectProc = "invisible";
          ProcSubset = "pid";
          LockPersonality = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          RestrictNamespaces = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged @resources @mount @debug @cpu-emulation @obsolete"
          ];
          MemoryDenyWriteExecute = true;
          UMask = "0077";
        };
      };
    in
    with lib;
    mkIf config.modules.proxy.enable {
      sops.secrets = {
        zerotrust.sopsFile = ../secrets/proxy-secrets.yaml;
        singbox-api-secret.sopsFile = ../secrets/proxy-secrets.yaml;
        oracle_domain.sopsFile = ../secrets/proxy-secrets.yaml;
        oracle_ip.sopsFile = ../secrets/proxy-secrets.yaml;
        headscale-authkey.sopsFile = ../secrets/proxy-secrets.yaml;
      };
      # 由 systemd LoadCredential 以 root 读取，服务用户不直接接触此文件。
      sops.secrets.xray-client = mkIf config.modules.proxy.xrayClient.enable {
        sopsFile = config.modules.proxy.xrayClient.sopsFile;
        format = "binary";
        mode = "0400";
        restartUnits = [ "xray-client.service" ];
      };
      sops.secrets.xray-warp = mkIf xrayWarp {
        sopsFile = config.modules.proxy.xrayClient.warpSopsFile;
        format = "binary";
        mode = "0400";
        restartUnits = [ "xray-warp.service" ];
      };
      modules.proxy.singbox.extraOutbounds = mkIf config.modules.proxy.xrayClient.enable [
        {
          type = "socks";
          tag = "🛰️ xhttp";
          server = "127.0.0.1";
          server_port = config.modules.proxy.xrayClient.port;
        }
      ];
      modules.proxy.singbox.extraProxyOutbounds = mkIf config.modules.proxy.xrayClient.enable [
        "🛰️ xhttp"
      ];
      modules.proxy.singbox.extraManualOutbounds = mkIf config.modules.proxy.xrayClient.enable [
        "🛰️ xhttp"
      ];

      # 开启透明代理 (TUN/TProxy) 时需放松 rp_filter 以支持非对称路由（如游戏 UDP）
      # mkOverride 900: intentionally overrides security.nix's mkOverride 950.
      boot.kernel.sysctl = mkIf config.modules.proxy.singbox.tun {
        "net.ipv4.conf.all.rp_filter" = mkOverride 900 2;
        "net.ipv4.conf.default.rp_filter" = mkOverride 900 2;
      };

      networking.firewall = lib.mkMerge [
        {
          checkReversePath = mkIf config.modules.proxy.singbox.tun (lib.mkDefault false);
        }
        # Sing-box 的端口规则
        (mkIf config.modules.proxy.singbox.enable {
          allowedUDPPorts = [ tailscalePort ];
        })
        # The dhcp DNS server (dns-system) reads the DHCP reply on UDP 68.
        (mkIf config.modules.proxy.singbox.dns {
          allowedUDPPorts = [ 68 ];
        })
      ];

      # System-wide MagicDNS: tailscale0 serves it at 100.100.100.100. A stub zone is used because
      # core.nix owns the forward-zone list.
      services.unbound.settings =
        mkIf (config.modules.proxy.singbox.enable && config.services.unbound.enable)
          {
            server.domain-insecure = [ "${tailnetDomain}." ];
            stub-zone = [
              {
                name = "${tailnetDomain}.";
                stub-addr = "100.100.100.100";
              }
            ];
          };
      # Bare tailnet host names, as the official client sets up.
      networking.search = mkIf config.modules.proxy.singbox.enable [ tailnetDomain ];
      # sing-box's dns-in owns 127.0.0.1:53, so unbound (0.0.0.0:53) must be off; NM would add the DHCP DNS beside it.
      services.unbound.enable = mkIf config.modules.proxy.singbox.dns false;
      # Only unbound forwards to it. Left running it still probes every listed resolver, outside the tun.
      services.dnscrypt-proxy.enable = mkIf config.modules.proxy.singbox.dns false;
      networking.networkmanager.dns = mkIf config.modules.proxy.singbox.dns "none";
      networking.nameservers = mkIf config.modules.proxy.singbox.dns (mkForce [ "127.0.0.1" ]);

      services.sing-box = mkIf config.modules.proxy.singbox.enable {
        enable = mkDefault true;
        package = inputs.unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.sing-box;
        settings = {
          log = {
            level = "warn";
            timestamp = true;
          };
          http_clients = [
            {
              tag = "spoofed-http";
              detour = "➡️ direct";
              tls = {
                enabled = true;
                utls = {
                  enabled = true;
                  fingerprint = "firefox";
                };
              };
              headers = {
                "User-Agent" = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0";
                "Accept-Language" = "en-US,en;q=0.5";
                "Accept" = "*/*";
                "TE" = "trailers";
                "Sec-Gpc" = "1";
              };
            }
          ];
          dns = {
            servers = [
              {
                type = "fakeip";
                tag = "fakeip";
                inet4_range = "198.18.0.0/15";
                inet6_range = "64:ff9b:1::/48";
              }
              {
                # `local` would read resolv.conf, which is sing-box itself under `dns`.
                type = if config.modules.proxy.singbox.dns then "dhcp" else "local";
                tag = "dns-system";
              }
              {
                type = "mdns";
                tag = "dns-mdns";
              }
              {
                type = "tailscale";
                tag = "dns-ts";
                endpoint = "tailscale-in";
                accept_default_resolvers = false;
                accept_search_domain = true;
              }
              {
                type = "h3";
                tag = "dns-alidns";
                server = "223.6.6.6";
                detour = "🚦 cn";
                tls = {
                  enabled = true;
                  server_name = "dns.alidns.com";
                };
              }
              {
                type = "h3";
                tag = "dns-flymc";
                server = "43.154.154.162";
                detour = "🚦 cn";
                tls = {
                  enabled = true;
                  server_name = "dns.flymc.cc";
                };
              }
              {
                type = "h3";
                tag = "dns-zerotrust";
                server = "172.64.36.2";
                tls = {
                  enabled = true;
                  server_name = {
                    _secret = config.sops.secrets.zerotrust.path;
                  };
                };
              }
              {
                type = "h3";
                tag = "dns-quad9";
                server = "149.112.112.11";
                detour = "🚦 oversea";
                tls = {
                  enabled = true;
                  server_name = "dns11.quad9.net";
                };
              }
            ];
            rules = [
              {
                preferred_by = "dns-ts";
                server = "dns-ts";
              }
              {
                preferred_by = "dns-mdns";
                server = "dns-mdns";
              }
              {
                type = "logical";
                mode = "or";
                rules = [
                  {
                    domain_suffix = [
                      "msftconnecttest.com"
                      "msftncsi.com"
                      "linksys.com"
                      "linksyssmartwifi.com"
                    ];
                  }
                  {
                    domain_suffix = [
                      "wlan"
                      "intranet"
                      "private"
                      "domain"
                      "home"
                      "host"
                      "corp"
                      # NM 探测域名走系统解析,不发 fakeip
                      "ping.archlinux.org"
                    ];
                  }
                  {
                    rule_set = [ "geosite-private" ];
                  }
                ];
                server = "dns-system";
              }
              {
                domain_suffix = [ ".onion" ];
                query_type = [
                  "A"
                  "AAAA"
                ];
                server = "fakeip";
              }
              {
                domain_suffix = [ ".onion" ];
                action = "predefined";
                rcode = "NXDOMAIN";
              }
              {
                # fakeip only answers A/AAAA and errors on other types; keep HTTPS (ECH config) out of it.
                # No optimistic cache: expired answers carry rotated-out ECH keys.
                query_type = [ "HTTPS" ];
                action = "route";
                server = "dns-quad9";
                disable_optimistic_cache = true;
              }
              {
                rule_set = [
                  "fakeip-filter"
                ];
                query_type = [
                  "A"
                  "AAAA"
                ];
                server = "dns-quad9";
              }
              {
                rule_set = [
                  "geosite-tld-cn"
                  "geosite-geolocation-cn"
                  "geosite-cn"
                  "geosite-gfw"
                  "geosite-geolocation-!cn"
                  "geosite-category-ai-chat-!cn"
                  "geosite-category-media"
                  "geosite-category-entertainment"
                  "geosite-category-emby"
                  "geosite-category-social-media-!cn"
                  "geosite-apple@cn"
                  "geosite-category-finance"
                  "geosite-category-cryptocurrency"
                  "geosite-category-ecommerce"
                  "geosite-category-pt"
                  "geosite-category-public-tracker"
                  "geosite-category-game-platforms-download"
                  "geosite-tailscale"
                ];
                query_type = [
                  "A"
                  "AAAA"
                ];
                server = "fakeip";
              }
              {
                query_type = [
                  "A"
                  "AAAA"
                ];
                action = "evaluate";
                server = "dns-zerotrust";
                timeout = "5s";
                disable_optimistic_cache = true;
              }
              {
                rule_set = [ "geoip-cn" ];
                match_response = true;
                server = "dns-flymc";
              }
              {
                match_response = true;
                response_rcode = "NXDOMAIN";
                action = "respond";
              }
              {
                match_response = true;
                response_rcode = "SERVFAIL";
                action = "respond";
              }
              {
                query_type = [
                  "A"
                  "AAAA"
                ];
                server = "fakeip";
              }
            ];
            final = "dns-quad9";
            strategy = "prefer_ipv4";
            cache_capacity = 4096;
            reverse_mapping = false;
            timeout = "10s";
            optimistic = true;
          };

          endpoints = [
            {
              type = "tailscale";
              tag = "tailscale-in";
              auth_key = {
                _secret = config.sops.secrets.headscale-authkey.path;
              };
              control_url = headscaleUrl;
              hostname = config.networking.hostName;
              # auth_key is ignored once state exists, so the state must survive restarts.
              state_directory = "/var/lib/sing-box/tailscale";
              listen_port = tailscalePort;
              # Kernel-visible tailnet like tailscale0 of the official client, so local processes need no proxy.
              system_interface = true;
              system_interface_name = "tailscale0";
              taildrop_directory = "/var/lib/sing-box/Taildrop";
              # Without it the control host lookup goes through the fakeip DNS router.
              domain_resolver = "dns-zerotrust";
            }
          ]
          ++ config.modules.proxy.singbox.extraEndpoints;

          inbounds = [
            {
              type = "mixed";
              tag = "mixed-in";
              listen = "127.0.0.1";
              listen_port = 1080;
            }
          ]
          ++ lib.optional config.modules.proxy.singbox.dns {
            type = "direct";
            tag = "dns-in";
            listen = "127.0.0.1";
            listen_port = 53;
          }
          ++ lib.optional config.modules.proxy.singbox.tun {
            type = "tun";
            tag = "tun-in";
            interface_name = "tun0";
            mtu = 1280;
            address = [
              "172.19.0.1/30"
              "fdfe:dcba:9876::1/126"
            ];
            dns_mode = "hijack";
            auto_route = true;
            auto_redirect = true;
            strict_route = true;
            exclude_mptcp = true;
            exclude_uid_range =
              lib.optional config.services.dnscrypt-proxy.enable "${toString config.users.users.dnscrypt-proxy.uid}:${toString config.users.users.dnscrypt-proxy.uid}"
              # root stays out only for the WARP client (warp-svc); the MASQUE bridge has its own excluded uid.
              ++ (lib.optional (
                !xrayWarp
              ) "${toString config.users.users.root.uid}:${toString config.users.users.root.uid}")
              ++ (lib.optional config.services.unbound.enable "${toString config.users.users.unbound.uid}:${toString config.users.users.unbound.uid}")
              ++ (lib.optional config.modules.proxy.tor.enable "${toString config.users.users.tor.uid}:${toString config.users.users.tor.uid}")
              ++ (lib.optional config.modules.proxy.xrayClient.enable "${toString config.modules.proxy.xrayClient.uid}:${toString config.modules.proxy.xrayClient.uid}");
          };

          outbounds = [
            {
              type = "block";
              tag = "🚫 block";
            }
            {
              type = "direct";
              tag = "➡️ direct";
              udp_fragment = true;
              tcp_multi_path = true;
              tcp_fast_open = true;
              domain_resolver = {
                server = "dns-zerotrust";
                strategy = "prefer_ipv4";
              };
            }
            {
              type = "direct";
              tag = "🇨🇳 direct-cn";
              udp_fragment = true;
              tcp_multi_path = true;
              tcp_fast_open = true;
              domain_resolver = {
                server = "dns-alidns";
                strategy = "prefer_ipv4";
              };
            }
            (
              {
                type = "socks";
                tag = "🔒 zerotrust";
                server = "127.0.0.1";
                server_port = if xrayWarp then 40001 else 40000;
              }
              # WARP 代理模式的本地 SOCKS5 不支持 UDP ASSOCIATE，显式禁掉避免静默丢包。
              // optionalAttrs (!xrayWarp) { network = "tcp"; }
            )
            {
              type = "socks";
              tag = "🧅 tor";
              server = "127.0.0.1";
              server_port = 9050;
              network = "tcp"; # Tor 协议本身不支持 UDP。
            }
            {
              type = "selector";
              tag = "🛡️ adblock";
              outbounds = [
                "🚫 block"
                "🚦 cn"
                "🚦 oversea"
              ];
            }
            {
              type = "selector";
              tag = "🚦 cn";
              outbounds = [
                "🇨🇳 direct-cn"
                "🎯 isp"
                "🎯 proxy"
                "🎯 manual"
                "🚫 block"
              ];
            }
            {
              type = "selector";
              tag = "🚦 oversea";
              default = "🚫 block";
              outbounds = [
                "➡️ direct"
                "🎯 isp"
                "🎯 proxy"
                "🎯 manual"
                "🚫 block"
              ];
            }
            {
              type = "selector";
              tag = "🚦 i18n-service";
              default = "🚫 block";
              outbounds = [
                "➡️ direct"
                "🎯 isp"
                "🎯 manual"
                "🚫 block"
              ];
            }
            {
              type = "selector";
              tag = "🚦 finance";
              outbounds = [
                "➡️ direct"
                "🎯 isp"
                "🎯 proxy"
                "🎯 manual"
                "🚫 block"
              ];
            }
            {
              type = "selector";
              tag = "🚦 webrtc-bt-proxy";
              outbounds = [
                "➡️ direct"
                "🎯 isp"
                "🎯 proxy"
                "🎯 manual"
                "🚫 block"
              ];
            }
            {
              type = "selector";
              tag = "🚦 tailscale-out";
              outbounds = [
                "➡️ direct"
                "🎯 isp"
                "🎯 proxy"
                "🎯 manual"
              ];
            }
            {
              type = "selector";
              tag = "🎯 isp";
              outbounds = [
                "🔒 zerotrust"
              ]
              ++ config.modules.proxy.singbox.extraIspOutbounds;
            }
            {
              type = "selector";
              tag = "🎯 proxy";
              outbounds = [
                "🧅 tor"
                "🔒 zerotrust"
              ]
              ++ config.modules.proxy.singbox.extraProxyOutbounds;
            }
            {
              type = "selector";
              tag = "🎯 manual";
              outbounds = [
                "➡️ direct"
                "🇨🇳 direct-cn"
                "🧅 tor"
                "🔒 zerotrust"
              ]
              ++ config.modules.proxy.singbox.extraManualOutbounds;
            }
          ]
          ++ config.modules.proxy.singbox.extraOutbounds;

          route = {
            rules = [
              {
                # First: the private-IP bypass below would otherwise take loopback DNS. Inert without the dns-in inbound.
                inbound = [ "dns-in" ];
                action = "hijack-dns";
              }
              # The next three rules precede sniff: TCP pre-match stops at sniff, which would turn a later bypass into a userspace route.
              {
                # Peer connections to this node would otherwise fall through to the final outbound.
                inbound = [ "tailscale-in" ];
                outbound = "➡️ direct";
              }
              {
                # Before the private bypass: fd7a:115c:a1e0::/48 lies inside fc00::/7.
                ip_cidr = [
                  "100.64.0.0/10"
                  "fd7a:115c:a1e0::/48"
                ];
                outbound = "tailscale-in";
              }
              {
                ip_is_private = true;
                action = "bypass";
                outbound = "➡️ direct";
              }
              {
                inbound = (lib.optional config.modules.proxy.singbox.tun "tun-in") ++ [ "mixed-in" ];
                action = "sniff";
                timeout = "300ms";
              }
              {
                type = "logical";
                mode = "or";
                rules = [
                  { port = 53; }
                  { protocol = "dns"; }
                ];
                action = "hijack-dns";
              }
              {
                rule_set = "adblock-dns";
                outbound = "🛡️ adblock";
              }
              {
                # MagicDNS names reach the router as domains; the tailnet ip_cidr rule above never sees them.
                preferred_by = [ "tailscale-in" ];
                outbound = "tailscale-in";
              }
            ]
            # NM's plaintext connectivity probe now enters the tun; it must reach the portal unproxied.
            ++ optional xrayWarp {
              domain = [ "ping.archlinux.org" ];
              outbound = "➡️ direct";
            }
            ++ [
              {
                type = "logical";
                mode = "or";
                rules = [
                  { rule_set = [ "geosite-tailscale" ]; }
                  # oracle_ip needs the full CIDR in the secret itself
                  # (e.g. "<ip>/32") — can't be appended in Nix since the value
                  # is only known at activation time.
                  { domain = [ { _secret = config.sops.secrets.oracle_domain.path; } ]; }
                  { ip_cidr = [ { _secret = config.sops.secrets.oracle_ip.path; } ]; }
                ];
                outbound = "🚦 tailscale-out";
              }
              {
                type = "logical";
                mode = "or";
                rules = [
                  {
                    protocol = [
                      "bittorrent"
                      "stun"
                    ];
                  }
                  {
                    rule_set = [
                      "geosite-category-pt"
                      "geosite-category-public-tracker"
                    ];
                  }
                ];
                outbound = "🚦 webrtc-bt-proxy";
              }
              {
                domain_suffix = [ ".onion" ];
                outbound = "🧅 tor";
              }
              {
                rule_set = [ "geosite-category-game-platforms-download" ];
                outbound = "➡️ direct";
              }
              {
                rule_set = [
                  "geosite-category-ai-chat-!cn"
                  "geosite-category-media"
                  "geosite-category-entertainment"
                  "geosite-category-emby"
                  "geosite-category-social-media-!cn"
                  "geosite-apple@cn"
                ];
                outbound = "🚦 i18n-service";
              }
              {
                rule_set = [ "geosite-gfw" ];
                outbound = "🚦 oversea";
              }
              {
                rule_set = [
                  "geosite-category-finance"
                  "geosite-category-cryptocurrency"
                  "geosite-category-ecommerce"
                ];
                outbound = "🚦 finance";
              }
              {
                rule_set = [
                  "geosite-gfw"
                  "geosite-geolocation-!cn"
                ];
                outbound = "🚦 oversea";
              }
              {
                rule_set = [ "geoip-cn" ];
                outbound = "🚦 cn";
              }
              {
                type = "logical";
                mode = "and";
                rules = [
                  { domain_regex = ".*"; }
                  {
                    rule_set = [
                      "geosite-tld-cn"
                      "geosite-geolocation-cn"
                      "geosite-cn"
                    ];
                    invert = true;
                  }
                ];
                outbound = "🚦 oversea";
              }
              {
                rule_set = [
                  "geosite-tld-cn"
                  "geosite-geolocation-cn"
                  "geosite-cn"
                ];
                outbound = "🚦 cn";
              }
            ];
            rule_set = [
              {
                type = "remote";
                tag = "adblock-dns";
                url = "https://cdn.jsdelivr.net/gh/hydroakri/dnscrypt-proxy-blocklist@release/blocklist.srs";
                update_interval = "24h0m0s";
              }
              {
                type = "remote";
                tag = "fakeip-filter";
                url = "https://testingcf.jsdelivr.net/gh/DustinWin/ruleset_geodata@sing-box-ruleset/fakeip-filter.srs";
                update_interval = "24h0m0s";
              }
            ]
            # All public MetaCubeX/meta-rules-dat rule-sets follow
            # .../geo/{geoip|geosite}/{tag-without-that-prefix}.srs, so the URL is
            # derived from the tag rather than hand-repeated 29 times.
            ++ (map
              (
                tag:
                let
                  category = if lib.hasPrefix "geoip-" tag then "geoip" else "geosite";
                  name = lib.removePrefix "${category}-" tag;
                in
                {
                  type = "remote";
                  inherit tag;
                  url = "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/${category}/${name}.srs";
                  update_interval = "24h0m0s";
                }
              )
              [
                "geoip-cn"
                "geosite-private"
                "geosite-apple@cn"
                "geosite-category-game-platforms-download"
                "geosite-category-pt"
                "geosite-category-public-tracker"
                "geosite-category-finance"
                "geosite-category-ecommerce"
                "geosite-gfw"
                "geosite-geolocation-!cn"
                "geosite-tld-cn"
                "geosite-geolocation-cn"
                "geosite-cn"
                "geosite-category-cryptocurrency"
                "geosite-category-ai-chat-!cn"
                "geosite-category-media"
                "geosite-category-entertainment"
                "geosite-category-emby"
                "geosite-category-social-media-!cn"
                "geosite-tailscale"
              ]
            );
            final = "🚦 oversea";
            auto_detect_interface = true;
            default_http_client = "spoofed-http";
            default_domain_resolver = {
              server = "dns-quad9";
              strategy = "prefer_ipv4";
            };
          };

          experimental = {
            cache_file = {
              enabled = true;
              path = "cache.db";
              store_fakeip = true;
              store_dns = true;
            };
            clash_api = {
              external_controller = "127.0.0.1:9090";
              external_ui = "ui";
              access_control_allow_origin = [ "http://127.0.0.1:9090" ];
              secret = {
                _secret = config.sops.secrets.singbox-api-secret.path;
              };
            };
          };
          # gRPC API behind `sing-box api tailscale ...` and the dashboard (Taildrop, endpoint login); loopback.
          # CORS only covers fetch; the gRPC-over-WebSocket transport skips the Origin check, so the secret is what protects it.
          services = [
            {
              type = "api";
              listen = "127.0.0.1";
              listen_port = 9091;
              access_control_allow_origin = [ "http://127.0.0.1:9091" ];
              secret = {
                _secret = config.sops.secrets.singbox-api-secret.path;
              };
              dashboard = {
                enabled = true;
                http_client = "spoofed-http";
              };
            }
          ];
        };
      };

      # Dynamically allocated ids can change between boots and leave the state dir files owned by a stale uid
      # (`open cache.db: permission denied`); core.nix pins unbound and dnscrypt-proxy the same way.
      users.users.sing-box.uid = mkIf config.modules.proxy.singbox.enable (mkDefault 960);
      users.groups.sing-box.gid = mkIf config.modules.proxy.singbox.enable (mkDefault 960);

      # With root in exclude_uid_range it still resolves through dns-in -> fakeip, then dials the fake
      # address directly and times out. socks5h hands the hostname to sing-box instead.
      # Lix socket-activates per-connection `nix-daemon@` instances (Accept=yes); nix-daemon.service never runs.
      systemd.services.nix-daemon.environment = rootProxyEnv;
      systemd.services."nix-daemon@".environment = rootProxyEnv;
      # The root flatpak units need the same proxy path
      systemd.services.flatpak-maintenance = mkIf config.services.flatpak.enable {
        environment = rootProxyEnv;
      };
      systemd.services.flatpak-repair = mkIf config.services.flatpak.enable {
        environment = rootProxyEnv;
      };

      systemd.services.sing-box = mkIf config.modules.proxy.singbox.enable {
        after = startsAfter;
        wants = startsAfter;

        serviceConfig = {
          # sing-box 上游模块未加任何 systemd 沙箱；这里补上。
          # The tailscale endpoint's system_interface creates a TUN device even when the sing-box TUN inbound is off.
          # The leading "" resets the list: the packaged unit grants CAP_DAC_READ_SEARCH, CAP_SYS_PTRACE and
          # CAP_NET_BIND_SERVICE, and systemd merges repeated assignments. NET_RAW stays for ICMP.
          AmbientCapabilities = [
            ""
            "CAP_NET_ADMIN"
            "CAP_NET_RAW"
          ]
          ++ lib.optional config.modules.proxy.singbox.dns "CAP_NET_BIND_SERVICE"; # dns-in on :53, dhcp on :68
          CapabilityBoundingSet = [
            ""
            "CAP_NET_ADMIN"
            "CAP_NET_RAW"
          ]
          ++ lib.optional config.modules.proxy.singbox.dns "CAP_NET_BIND_SERVICE";
          UMask = "0077";
          # DeviceAllow only restricts under DevicePolicy=closed (default auto allows every device node).
          DevicePolicy = "closed";
          DeviceAllow = [ "/dev/net/tun rw" ];
          PrivateDevices = false;
          # Netlink is needed by the network manager and the tailscale endpoint even without TUN.
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
            "AF_NETLINK"
          ];
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ProtectClock = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          PrivateTmp = true;
          LockPersonality = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          MemoryDenyWriteExecute = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
        };
      };

      assertions = [
        {
          assertion = !config.modules.proxy.singbox.dns || config.modules.proxy.singbox.tun;
          message = "modules.proxy.singbox.dns needs modules.proxy.singbox.tun.";
        }
        {
          assertion = lib.hasInfix "\nsingbox-api-secret:" (builtins.readFile ../secrets/proxy-secrets.yaml);
          message = "proxy-secrets.yaml has no singbox-api-secret key: a missing sops key makes sing-box fail to start. Add it with `sops proxy-secrets.yaml`.";
        }
        {
          assertion = !config.modules.proxy.singbox.killSwitch.enable || config.modules.proxy.singbox.tun;
          message = "modules.proxy.singbox.killSwitch needs modules.proxy.singbox.tun (the rules allow egress via tun0 only).";
        }
      ];

      systemd.services.sing-box-killswitch =
        mkIf (config.modules.proxy.singbox.enable && config.modules.proxy.singbox.killSwitch.enable)
          {
            description = "Drop direct egress of normal users while sing-box is down";
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-pre.target" ];
            before = [ "network-pre.target" ];
            after = [ "systemd-modules-load.service" ];
            reloadIfChanged = true;
            serviceConfig =
              let
                rules = pkgs.writeText "sing-box-killswitch.nft" ''
                  add table inet sing-box-killswitch
                  delete table inet sing-box-killswitch
                  table inet sing-box-killswitch {
                    chain post {
                      type filter hook postrouting priority filter; policy accept;
                      oifname { "lo", "tun0", "tailscale0" } accept
                      ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 } accept
                      ip6 daddr { fc00::/7, fe80::/10, ff00::/8 } accept
                      # Replies of inbound connections (SYN-ACK of a user-owned listener) would match skuid and be dropped.
                      ct direction reply accept
                      meta skuid 1000-59999 drop
                    }
                  }
                '';
                nft = "${pkgs.nftables}/bin/nft";
              in
              {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = "${nft} -f ${rules}";
                ExecReload = "${nft} -f ${rules}";
                ExecStop = "-${nft} delete table inet sing-box-killswitch";
              };
          };

      # tun0 宣告 v6 默认路由(表 2022);上行无 v6 时 connect 先被 tun 接住再被 direct 断开,Happy Eyeballs 不回退。
      # main 表无 v6 路由时让 connect 直接 ENETUNREACH;有 v6 上行的网络命中 main,不受影响。
      systemd.services.v6-unreachable-without-uplink =
        mkIf (config.modules.proxy.singbox.enable && config.modules.proxy.singbox.tun)
          {
            description = "Fail IPv6 connects fast while the uplink has no IPv6 route";
            wantedBy = [ "multi-user.target" ];
            path = [ pkgs.iproute2 ];
            script = ''
              ip -6 rule del priority 32767 2>/dev/null || true
              ip -6 rule add priority 32767 unreachable
            '';
            preStop = "ip -6 rule del priority 32767 || true";
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
          };

      # ----------------------------------------------------------------------------
      # 匿名后端：tor 客户端守护进程。只暴露回环 SOCKS5 给 sing-box,
      # 不开防火墙端口。持久化在 preservation.nix 处理（/var/lib/tor）。
      services.tor = mkIf config.modules.proxy.tor.enable {
        enable = mkDefault true;
        # 仅客户端角色：SOCKS 监听 127.0.0.1:9050（上游默认）。不做 relay/exit。
        client.enable = mkDefault true;
        settings = mkIf (config.modules.proxy.tor.bridges != [ ]) {
          UseBridges = true;
          Bridge = config.modules.proxy.tor.bridges;
        };
      };

      # ----------------------------------------------------------------------------
      # 本地 xray 客户端桥（见 options.modules.proxy.xrayClient）。配置是运行时文件，不进 store；日志全部丢弃。
      users.groups.xray-client.gid = mkIf config.modules.proxy.xrayClient.enable config.modules.proxy.xrayClient.uid;
      users.users.xray-client = mkIf config.modules.proxy.xrayClient.enable {
        isSystemUser = true;
        uid = config.modules.proxy.xrayClient.uid;
        group = "xray-client";
      };
      systemd.services.xray-client = mkIf config.modules.proxy.xrayClient.enable (
        mkXrayService "Local SOCKS5 bridge" config.sops.secrets.xray-client.path
      );
      # Separate process: merging into xray-client would need its plaintext, and a later config's routing replaces it.
      systemd.services.xray-warp = mkIf xrayWarp (
        mkXrayService "Local SOCKS5 bridge (MASQUE)" config.sops.secrets.xray-warp.path
      );

      # ProxyChains configuration
      environment.etc."proxychains.conf" = {
        text = ''
          strict_chain
          proxy_dns
          remote_dns_subnet 224
          tcp_read_time_out 15000
          tcp_connect_time_out 8000
          localnet 127.0.0.0/255.0.0.0
          localnet 10.0.0.0/255.0.0.0
          localnet 172.16.0.0/255.240.0.0
          localnet 192.168.0.0/255.255.0.0

          [ProxyList]
          socks5 127.0.0.1 1080
        '';
      };
    };
}
