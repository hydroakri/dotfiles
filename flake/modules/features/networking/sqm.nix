{
  config,
  pkgs,
  lib,
  utils,
  ...
}:

let
  cfg = config.modules.networking.sqm;

  # One unit per interface, bound to its device unit: it runs whoever manages the interface
  # (NetworkManager, dhcpcd, scripted networking) and again when a USB NIC is re-plugged.
  mkCake =
    {
      iface,
      label,
      bandwidth,
      flags,
    }:
    let
      device = "sys-subsystem-net-devices-${utils.escapeSystemdPath iface}.device";
      # 关闭网卡卸载；Wi-Fi 只有 GRO 可关
      offloads = if lib.hasPrefix "wl" iface then "gro off" else "gro off gso off tso off lro off";
      cakeArgs =
        lib.optional (bandwidth != null) "bandwidth ${bandwidth}"
        ++ [ flags ]
        ++ lib.optional (cfg.overhead > 0) "overhead ${toString cfg.overhead}"
        ++ [ "nat" ];
    in
    {
      description = "CAKE ${label} shaping on ${iface}";
      wantedBy = [ device ];
      bindsTo = [ device ];
      after = [ device ];
      path = [
        pkgs.ethtool
        pkgs.iproute2
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        ethtool -K ${iface} ${offloads} || true
        tc qdisc replace dev ${iface} root cake ${lib.concatStringsSep " " cakeArgs}
      '';
      preStop = "tc qdisc del dev ${iface} root || true";
    };
in
{
  options.modules.networking.sqm = {
    enable = lib.mkEnableOption "SQM (Smart Queue Management) for gaming/networking";
    wanInterface = lib.mkOption {
      type = lib.types.str;
      default = "enp1s0";
      description = "WAN interface (connected to router/internet). Controls UPLOAD.";
    };
    lanInterface = lib.mkOption {
      type = lib.types.str;
      default = "enp1s1";
      description = "LAN interface (connected to devices). Controls DOWNLOAD.";
    };
    uploadBandwidth = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "30mbit";
      description = "Upload bandwidth limit (90-95% of line rate). Leave null to run at interface line rate.";
    };
    downloadBandwidth = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "500mbit";
      description = "Download bandwidth limit (90-95% of line rate). Leave null to run at interface line rate.";
    };
    overhead = lib.mkOption {
      type = lib.types.int;
      default = 0;
      description = "Framing overhead (Set to 0 to disable).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.ethtool
      pkgs.iproute2
    ];

    systemd.services = {
      sqm-wan = mkCake {
        iface = cfg.wanInterface;
        label = "upload";
        bandwidth = cfg.uploadBandwidth;
        flags = "diffserv4 triple-isolate wash ack-filter";
      };
      sqm-lan = lib.mkIf (cfg.lanInterface != cfg.wanInterface) (mkCake {
        iface = cfg.lanInterface;
        label = "download";
        bandwidth = cfg.downloadBandwidth;
        flags = "besteffort triple-isolate wash";
      });
    };
  };
}
