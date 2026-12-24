{
  lib,
  config,
  ...
}:
{
  options.modules.server.tunedProfile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "tuned profile for /etc/tuned/active_profile; null keeps the module default (router.nix may lower it to network-latency)";
  };

  config = {
    boot.kernelParams = [ "preempt=voluntary" ];
    # 远程机器没有人守控制台：挂载失败时继续启动、保留 SSH，而不是停在 emergency shell
    systemd.enableEmergencyMode = lib.mkDefault false;
    # 服务器无摄像头/Thunderbolt 硬件；桌面（omen15）保留这些驱动，故不放共享黑名单（secureblue server）
    boot.blacklistedKernelModules = [
      "ipu-bridge"
      "ipu3-cio2"
      "ipu3-imgu"
      "intel_ipu6"
      "intel_ipu6_isys"
      "intel_ipu7"
      "intel_ipu7_isys"
      "uvcvideo"
      "thunderbolt"
      "thunderbolt_net"
      "thunderbolt_stream"
    ];
    networking.tempAddresses = lib.mkOverride 900 "disabled";
    boot.kernel.sysctl = {
      # networking.tempAddresses only drives *.default.use_tempaddr; .all isn't
      # covered by that option, so it still needs a direct assignment here.
      "net.ipv6.conf.all.use_tempaddr" = lib.mkOverride 900 0;

      # optimize bufferbloat
      # 下面前 5 行（backlog/rmem_max/wmem_max/tcp_rmem/tcp_wmem）被 performance.nix 的
      # mkOverride 950 压制，从未生效；暂无实测理由证明服务器场景需要更小缓冲区，保留作改动提醒，不提优先级。
      # tcp_mem 与 netdev_budget* 无人覆盖，是实际生效的。
      "net.core.netdev_max_backlog" = lib.mkDefault 2000;
      "net.core.rmem_max" = lib.mkDefault 4194304;
      "net.core.wmem_max" = lib.mkDefault 4194304;
      "net.ipv4.tcp_rmem" = lib.mkDefault "4096 87380 4194304";
      "net.ipv4.tcp_wmem" = lib.mkDefault "4096 87380 4194304";
      "net.ipv4.tcp_mem" = lib.mkDefault "4194304 4194304 4194304";
      "net.core.netdev_budget" = lib.mkDefault 600;
      "net.core.netdev_budget_usecs" = lib.mkDefault 8000;

      # 防半开连接/慢速握手耗尽资源（oci 对外暴露 nginx+多个服务；
      # rpi4-switch/rpi4-side-gateway 同样是 server.nix 角色，一并生效）
      "net.ipv4.tcp_ecn" = lib.mkDefault 0;
      "net.ipv4.tcp_syn_retries" = lib.mkDefault 4;
      "net.ipv4.tcp_synack_retries" = lib.mkDefault 3;
      "net.ipv4.tcp_orphan_retries" = lib.mkDefault 6;
      "net.ipv4.tcp_retries2" = lib.mkDefault 8;

      # 容纳大量/不稳定外部客户端连接（grapheneos-infra 服务器基础设施）；
      # mkOverride 900 高于 performance.nix/security.nix 的 950 基线覆盖；
      # ip_local_port_range 不覆盖——ANSSI 收窄攻击面优先于服务器出站端口容量
      "net.ipv4.tcp_fin_timeout" = lib.mkOverride 900 30;
      "net.ipv4.tcp_notsent_lowat" = lib.mkOverride 900 131072;
      "net.netfilter.nf_conntrack_tcp_timeout_established" = lib.mkOverride 900 1800;
    };
    services.irqbalance.enable = lib.mkDefault true;
    services.fail2ban.enable = lib.mkDefault true;
    services.tuned.enable = lib.mkDefault true;
    environment.etc."tuned/active_profile".text = lib.mkMerge [
      (lib.mkDefault "throughput-performance")
      (lib.mkIf (config.modules.server.tunedProfile != null) config.modules.server.tunedProfile)
    ];
    environment.etc."tuned/profile_mode".text = lib.mkDefault "manual";
  };
}
