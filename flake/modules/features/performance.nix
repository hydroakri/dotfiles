{
  config,
  lib,
  pkgs,
  ...
}:
let
  zswapDisable = pkgs.writeShellScript "zswap-disable" ''
    echo N > /sys/module/zswap/parameters/enabled
  '';
in
{
  options.modules.performance.vendor = lib.mkOption {
    type = lib.types.enum [
      "amd"
      "intel"
      "other"
    ];
    default = "other";
    description = "CPU vendor for microcode and pstate kernel params";
  };

  config = {
    boot.kernelParams = [
      # performance
      "zswap.enabled=0"
      "transparent_hugepage=madvise"
      "rcupdate.rcu_normal_after_boot=1"
    ]
    ++ lib.optionals (!((config.modules.powersave or { }).enable or false)) [
      "skew_tick=1"
    ]
    # 当 modules.powersave.enable 开启时，不设置 ignore_ppc (避免忽略固件功耗限制)
    ++
      lib.optionals
        (pkgs.stdenv.hostPlatform.isx86_64 && !((config.modules.powersave or { }).enable or false))
        [
          "processor.ignore_ppc=1"
        ];
    # CPU microcode (vendor-specific via modules.performance.vendor)
    hardware.cpu.amd.updateMicrocode = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
      config.modules.performance.vendor == "amd"
    );
    hardware.cpu.intel.updateMicrocode = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
      config.modules.performance.vendor == "intel"
    );
    boot.kernel.sysctl = {
      # Network (common)
      "net.core.default_qdisc" = lib.mkOverride 950 "cake";
      "net.ipv4.tcp_congestion_control" = lib.mkOverride 950 "bbr";
      # mkOverride 900: intentionally overrides security.nix's mkOverride 950
      # (TCP timestamps traded for performance here).
      "net.ipv4.tcp_timestamps" = lib.mkOverride 900 1;
      "net.ipv4.tcp_fastopen" = lib.mkOverride 950 3;
      "net.core.somaxconn" = lib.mkOverride 950 4096;
      "net.core.netdev_max_backlog" = lib.mkOverride 950 4096;
      "net.core.rmem_max" = lib.mkOverride 950 16777216;
      "net.core.wmem_max" = lib.mkOverride 950 16777216;
      "net.core.optmem_max" = lib.mkOverride 950 65536;
      "net.ipv4.tcp_rmem" = lib.mkOverride 950 "4096 87380 16777216";
      "net.ipv4.tcp_wmem" = lib.mkOverride 950 "4096 65536 16777216";
      "net.ipv4.udp_rmem_min" = lib.mkOverride 950 8192;
      "net.ipv4.udp_wmem_min" = lib.mkOverride 950 8192;
      "net.ipv4.tcp_max_syn_backlog" = lib.mkOverride 950 8192;
      "net.ipv4.tcp_max_tw_buckets" = lib.mkOverride 950 2000000;
      "net.ipv4.tcp_tw_reuse" = lib.mkOverride 950 1;
      "net.ipv4.tcp_fin_timeout" = lib.mkOverride 950 20;
      "net.ipv4.tcp_slow_start_after_idle" = lib.mkOverride 950 0;
      "net.ipv4.tcp_keepalive_time" = lib.mkOverride 950 60;
      "net.ipv4.tcp_keepalive_intvl" = lib.mkOverride 950 10;
      "net.ipv4.tcp_keepalive_probes" = lib.mkOverride 950 6;
      "net.ipv4.tcp_mtu_probing" = lib.mkOverride 950 1;
      "net.ipv4.tcp_sack" = lib.mkOverride 950 1;
      "net.ipv4.tcp_notsent_lowat" = lib.mkDefault 16384;
      # 内存压力下主动收缩接收窗口而非仅停止增长；新内核选项(6.x+)，无明显下行
      "net.ipv4.tcp_shrink_window" = lib.mkDefault 1;
      "net.netfilter.nf_conntrack_max" = lib.mkOverride 950 1048576;
      # RFC 5382 REQ-5 下限（2h4min）；更短会让空闲长连接（IMAP IDLE、WebSocket、SSH）的入站包被防火墙丢弃
      "net.netfilter.nf_conntrack_tcp_timeout_established" = lib.mkOverride 950 7440;

      # VM (common)
      "vm.swappiness" = lib.mkDefault 180;
      "vm.dirty_bytes" = lib.mkDefault 268435456; # 256MB (≈RAM/64, for ~16GB)
      "vm.dirty_background_bytes" = lib.mkDefault 134217728; # 128MB (≈RAM/128)
      "vm.dirty_writeback_centisecs" = lib.mkDefault 1500;
      "vm.dirty_expire_centisecs" = lib.mkDefault 1500;
      "vm.watermark_boost_factor" = lib.mkDefault 0;
      "vm.watermark_scale_factor" = lib.mkDefault 125;
      "vm.compaction_proactiveness" = lib.mkDefault 0;
      "kernel.split_lock_mitigate" = lib.mkDefault 0;
      "vm.page-cluster" = lib.mkDefault 0;
      "vm.nr_hugepages" = lib.mkDefault 0;
      "vm.vfs_cache_pressure" = lib.mkDefault 50;
      "vm.min_free_kbytes" = lib.mkDefault 65536;
      "vm.stat_interval" = lib.mkDefault 10;
      "kernel.hung_task_timeout_secs" = lib.mkDefault 600;
      # Bazzite/Pop!_OS 都默认这个值（几乎 INT_MAX，非游戏专用特例）
      "vm.max_map_count" = lib.mkOverride 900 2147483642;
      "fs.inotify.max_user_instances" = lib.mkOverride 900 8192;
      # CachyOS 默认值
      "fs.file-max" = lib.mkDefault 2097152;
    };
    # 开机预加载：net.netfilter.* 在模块加载后才存在，防火墙加载它时 systemd-sysctl 已经跑完，上面两条会被静默跳过
    boot.kernelModules = [ "nf_conntrack" ];
    services.udev.extraRules = ''
      # NVMe SSD: 自带多队列，不需要软件调度器（CachyOS）
      ACTION=="add|change", KERNEL=="nvme[0-9]*", ENV{DEVTYPE}=="disk", ATTR{queue/scheduler}="none"

      # SATA SSD / eMMC: 设置为 mq-deadline
      ACTION=="add|change", KERNEL=="sd[a-z]*|mmcblk[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="mq-deadline"

      # 旋转硬盘 HDD: 设置为 bfq
      ACTION=="add|change", KERNEL=="sd[a-z]*", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="bfq"

      # 慢盘（可移动盘/HDD/SD/eMMC/USB）脏页上限，防止 sync/umount/休眠卡死（CachyOS）；
      # strict_limit 使上限在全局脏页阈值之前生效，USB 规则须放最后（USB 盘常同时命中前几条）
      ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ATTR{removable}=="1", \
          ATTR{bdi/strict_limit}="1", ATTR{bdi/max_bytes}="268435456"
      ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", KERNEL=="sd[a-z]*", \
          ATTR{queue/rotational}=="1", ATTR{bdi/strict_limit}="1", ATTR{bdi/max_bytes}="268435456"
      ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", KERNEL=="mmcblk[0-9]*", \
          ATTR{bdi/strict_limit}="1", ATTR{bdi/max_bytes}="268435456"
      ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_BUS}=="usb", \
          ATTR{bdi/strict_limit}="1", ATTR{bdi/max_bytes}="16777216"

      # Prevent bumb noise
      DEVPATH=="/devices/virtual/misc/cpu_dma_latency", OWNER="root", GROUP="audio", MODE="0660"

      # HDD Performance Tuning to rotational disks.
      ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", \
      ENV{ID_USB_DRIVER}=="", ENV{ID_BUS}=="ata", RUN+="${pkgs.hdparm}/bin/hdparm -B 254 -S 0 /dev/%k"

      # When used with ZRAM, it is better to prefer page out only anonymous pages
      ACTION=="change", KERNEL=="zram0", ATTR{initstate}=="1", RUN+="${zswapDisable}"

      # 低延迟专业音频计时权限，与上面的 cpu_dma_latency 同一套（CachyOS）
      KERNEL=="rtc0", GROUP="audio"
      KERNEL=="hpet", GROUP="audio"

      # SATA 链路电源管理强制最高性能，禁止 ALPM 节电唤醒延迟（CachyOS）
      ACTION=="add", SUBSYSTEM=="scsi_host", KERNEL=="host*", \
          ATTR{link_power_management_supported}=="1", \
          ATTR{link_power_management_policy}=="*", \
          ATTR{link_power_management_policy}="max_performance"

    '';
    systemd.services.pci-latency = lib.mkIf config.services.displayManager.enable {
      description = "Adjust latency timers for PCI peripherals";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.writeShellScript "pci-latency" ''
          ${pkgs.pciutils}/bin/setpci -v -s '*:*' latency_timer=20
          ${pkgs.pciutils}/bin/setpci -v -s '0:0' latency_timer=0
          ${pkgs.pciutils}/bin/setpci -v -d "*:*:04xx" latency_timer=80
        ''}";
      };
    };
    systemd.services."user@".serviceConfig.Delegate = lib.mkIf config.services.displayManager.enable [
      "cpu"
      "cpuset"
      "io"
      "memory"
      "pids"
    ];
    systemd.services.rtkit-daemon.serviceConfig.LogLevelMax =
      lib.mkIf config.services.displayManager.enable "info";
    boot.tmp.useTmpfs = lib.mkDefault true;
    # THP 细粒度调优，跟 boot.kernelParams 的 transparent_hugepage=madvise 不
    # 重复：那个控制要不要用大页，这两条是分配大页时的行为细化。
    systemd.tmpfiles.rules = [
      "w! /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none - - - - 409"
      "w! /sys/kernel/mm/transparent_hugepage/defrag - - - - defer+madvise"
    ];
    services.zram-generator = {
      enable = lib.mkDefault true;
      settings = {
        "zram0" = {
          # 封顶 16GB，避免大内存机器把过多内存分给 zram
          "zram-size" = "min(ram*3/4, 16384)";
          "compression-algorithm" = "zstd";
        };
      };
    };
    # KSM 只合并 madvise(MADV_MERGEABLE) 的内存，QEMU 之外没有程序用；去重本身是跨客户机侧信道
    hardware.ksm.enable = lib.mkDefault config.virtualisation.libvirtd.enable;
    # LVFS 固件只面向 x86 整机；云主机和树莓派没有可更新的设备
    services.fwupd.enable = lib.mkDefault pkgs.stdenv.hostPlatform.isx86_64;
    services.fstrim = {
      enable = lib.mkDefault true;
      interval = lib.mkDefault "daily";
    };
    systemd.services.fstrim.serviceConfig = {
      CPUSchedulingPolicy = "idle";
      IOSchedulingClass = "idle";
    };
    services.earlyoom = {
      enable = lib.mkDefault true;
      freeMemThreshold = lib.mkDefault 5;
      freeSwapThreshold = lib.mkDefault 100;
      freeSwapKillThreshold = lib.mkDefault 100;
      enableNotifications = lib.mkDefault true;
      extraArgs = [
        "--avoid"
        "(exe|steam|wine|gamescope|mangohud|proton)"
      ];
    };
    systemd.oomd.enable = lib.mkDefault false;
    services.scx-loader = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 {
      enable = lib.mkDefault true;
      config.default_sched = lib.mkDefault "scx_rusty";
    };
    # Process priority optimization (desktop only — cachyos rules target interactive workloads)
    services.ananicy = lib.mkIf config.services.displayManager.enable {
      enable = lib.mkDefault true;
      package = pkgs.ananicy-cpp;
      rulesProvider = pkgs.ananicy-rules-cachyos;
    };
    # 逐键 mkDefault：整个 attrset 用一个 mkDefault 时，任何模块以普通优先级写了其中一个键，其余键全部丢失
    services.journald.settings.Journal = {
      SystemMaxUse = lib.mkDefault "500M";
      ForwardToWall = lib.mkDefault false;
      Storage = lib.mkDefault "persistent";
    };
    # tcp_fastopen_key 不轮换的话内核会在启动时生成一个固定 key 一直用下去
    systemd.services."tcp-fastopen-rotate-key" = {
      description = "Rotate TCP Fast Open cookie-signing key";
      serviceConfig.Type = "oneshot";
      script = ''
        key=$(${pkgs.openssl}/bin/openssl rand -hex 16 | ${pkgs.gnused}/bin/sed -E 's/(.{8})(.{8})(.{8})(.{8})/\1-\2-\3-\4/')
        echo "$key" > /proc/sys/net/ipv4/tcp_fastopen_key
      '';
    };
    systemd.timers."tcp-fastopen-rotate-key" = {
      description = "Daily TCP Fast Open key rotation";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };
    environment.systemPackages = [
      pkgs.hdparm # udev rules require hdparm
    ];
  };
}
