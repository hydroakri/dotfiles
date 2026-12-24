{
  config,
  lib,
  ...
}:

{
  options.modules.router = {
    enable = lib.mkEnableOption "router functionality";

    wan = {
      interface = lib.mkOption {
        type = lib.types.str;
        description = "WAN interface";
      };
      vlanId = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        description = "VLAN ID for WAN";
      };
      mtu = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        description = "MTU for WAN interface";
      };
      useDHCP = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use DHCP on WAN interface";
      };
    };

    lan = {
      interfaces = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "LAN interfaces";
      };
      ipv4Address = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "192.168.10.1";
        description = "LAN IPv4 address";
      };
      ipv4PrefixLength = lib.mkOption {
        type = lib.types.int;
        default = 24;
        description = "LAN IPv4 prefix length";
      };
    };

    dhcp = {
      enable = lib.mkEnableOption "DHCP server (dnsmasq)";
      range = lib.mkOption {
        type = lib.types.str;
        default =
          let
            parts = lib.splitString "." config.modules.router.lan.ipv4Address;
            prefix = lib.concatStringsSep "." (lib.take 3 parts);
          in
          "${prefix}.10,${prefix}.100,24h";
        description = "DHCP range";
      };
    };

    nat = {
      enable = lib.mkEnableOption "NAT routing";
    };

    mssClamping = {
      enable = lib.mkEnableOption "MSS clamping";
      mss = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null; # null means clamp-mss-to-pmtu
      };
    };
  };

  config = lib.mkIf config.modules.router.enable (
    let
      # Use a helper to determine the actual WAN interface (VLAN or raw)
      extInterface =
        if (config.modules.router.wan.vlanId != null) then
          "vlan${toString config.modules.router.wan.vlanId}"
        else
          config.modules.router.wan.interface;
      # Primary LAN interface for DNS/DHCP binding
      lanPrimaryInterface =
        if (config.modules.router.lan.interfaces != [ ]) then
          builtins.head config.modules.router.lan.interfaces
        else
          null;

      inherit (config.modules.router) mssClamping;
      # An explicit MSS is an IPv4 value (the IPv6 header is 20 bytes larger); clamping to the path MTU fits both.
      mssTables = if mssClamping.mss != null then "iptables" else "ip46tables";
      mssRule = "POSTROUTING -o ${extInterface} -p tcp --tcp-flags SYN,RST SYN -j TCPMSS ${
        if mssClamping.mss != null then "--set-mss ${toString mssClamping.mss}" else "--clamp-mss-to-pmtu"
      }";
      # Also runs before the rule is added: a firewall reload must not stack a second copy.
      removeMssRule = "${mssTables} -t mangle -D ${mssRule} 2>/dev/null || true\n";
    in
    {
      assertions = [
        {
          assertion = config.modules.router.dhcp.enable -> lanPrimaryInterface != null;
          message = "modules.router.lan.interfaces must not be empty when DHCP is enabled.";
        }
        {
          assertion = config.modules.router.nat.enable -> lanPrimaryInterface != null;
          message = "modules.router.lan.interfaces must not be empty when NAT is enabled.";
        }
      ];

      # mkOverride 900: wins over server.nix's mkDefault "throughput-performance" by
      # default when both are imported, but still yields to modules.server.tunedProfile.
      environment.etc."tuned/active_profile".text = lib.mkOverride 900 "network-latency";
      boot.kernel.sysctl = {
        "net.ipv4.ip_forward" = lib.mkOverride 950 1;
        "net.ipv6.conf.all.forwarding" = lib.mkOverride 950 1;
        "net.ipv6.conf.default.forwarding" = lib.mkOverride 950 1;
      }
      // lib.optionalAttrs (lanPrimaryInterface != null) {
        # Accepting its own RAs would pin the advertised lifetime to a countdown.
        "net.ipv6.conf.${lanPrimaryInterface}.accept_ra" = lib.mkOverride 950 0;
      };

      networking.vlans = lib.mkIf (config.modules.router.wan.vlanId != null) {
        ${extInterface} = {
          id = config.modules.router.wan.vlanId;
          interface = config.modules.router.wan.interface;
        };
      };

      networking.interfaces = {
        # Configure WAN physical interface
        ${config.modules.router.wan.interface} = lib.mkMerge [
          (lib.mkIf (config.modules.router.wan.vlanId != null) { useDHCP = false; })
          (lib.mkIf (config.modules.router.wan.vlanId == null) {
            useDHCP = config.modules.router.wan.useDHCP;
          })
          (lib.mkIf (config.modules.router.wan.mtu != null) { mtu = config.modules.router.wan.mtu; })
        ];
      }
      // lib.optionalAttrs (config.modules.router.wan.vlanId != null) {
        # Configure WAN VLAN interface
        ${extInterface} = {
          useDHCP = config.modules.router.wan.useDHCP;
        };
      }
      // (lib.listToAttrs (
        lib.imap0 (
          i: iface:
          lib.nameValuePair iface {
            useDHCP = false;
            ipv4.addresses = lib.mkIf (config.modules.router.lan.ipv4Address != null && i == 0) (
              lib.mkDefault [
                {
                  address = config.modules.router.lan.ipv4Address;
                  prefixLength = config.modules.router.lan.ipv4PrefixLength;
                }
              ]
            );
          }
        ) config.modules.router.lan.interfaces
      ));

      services.resolved.enable = lib.mkIf config.modules.router.dhcp.enable (lib.mkDefault false);
      services.dnsmasq = lib.mkIf config.modules.router.dhcp.enable {
        enable = lib.mkDefault true;
        resolveLocalQueries = lib.mkDefault false;
        settings = {
          interface = lanPrimaryInterface;
          bind-dynamic = lib.mkDefault true;
          dhcp-authoritative = lib.mkDefault true;
          enable-ra = lib.mkDefault true;
          # RA lifetimes follow the delegated lease, which can be shorter than the default RA interval.
          ra-param = lib.mkDefault "${lanPrimaryInterface},60,1800";
          dhcp-range = [
            config.modules.router.dhcp.range
            "::,constructor:${lanPrimaryInterface},ra-stateless"
          ];
          port = lib.mkDefault 0;
          # port=0 stops dnsmasq advertising itself as DNS server, so announce the LAN address (the host's resolver) explicitly.
          dhcp-option = lib.optional (
            config.modules.router.lan.ipv4Address != null
          ) "option:dns-server,${config.modules.router.lan.ipv4Address}";
        };
      };

      systemd.services.dnsmasq = lib.mkIf config.modules.router.dhcp.enable {
        unitConfig.StartLimitIntervalSec = 0;
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = "5s";
        };
        after = [ "network.target" ];
      };

      networking.firewall = {
        trustedInterfaces = config.modules.router.lan.interfaces;
        checkReversePath = lib.mkDefault false;
        extraStopCommands = lib.mkIf mssClamping.enable removeMssRule;
        extraCommands = lib.mkIf mssClamping.enable (
          removeMssRule + "${mssTables} -t mangle -A ${mssRule}\n"
        );
      };

      networking.nat = lib.mkIf config.modules.router.nat.enable {
        enable = lib.mkDefault true;
        externalInterface = extInterface;
        internalInterfaces = config.modules.router.lan.interfaces;
      };
    }
  );
}
