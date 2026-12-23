{
  config,
  lib,
  pkgs,
  ...
}:
let
  sndHdaBattery = pkgs.writeShellScript "snd-hda-battery" ''
    echo 1 > /sys/module/snd_hda_intel/parameters/power_save
  '';

  sndHdaAc = pkgs.writeShellScript "snd-hda-ac" ''
    echo 0 > /sys/module/snd_hda_intel/parameters/power_save
  '';

  sndHdaInit = pkgs.writeShellScript "snd-hda-init" ''
    shopt -s nullglob
    for supply in /sys/class/power_supply/*; do
      if [ "$(< "$supply/type")" = Mains ] && [ "$(< "$supply/online")" = 1 ]; then
        exec ${sndHdaAc}
      fi
    done
  '';

  aspmBattery = pkgs.writeShellScript "aspm-battery" ''
    echo powersupersave > /sys/module/pcie_aspm/parameters/policy
  '';

  aspmAc = pkgs.writeShellScript "aspm-ac" ''
    echo powersave > /sys/module/pcie_aspm/parameters/policy
  '';

  amdgpuBattery = pkgs.writeShellScript "amdgpu-battery" ''
    shopt -s nullglob
    for dev in /sys/class/drm/card*/device; do
      driver_path="$dev/driver"
      if [ -L "$driver_path" ] && [ "$(basename "$(readlink "$driver_path")")" = "amdgpu" ]; then
        echo low > "$dev/power_dpm_force_performance_level" 2>/dev/null || true
        echo 3 > "$dev/pp_power_profile_mode" 2>/dev/null || true
      fi
    done
  '';

  amdgpuAc = pkgs.writeShellScript "amdgpu-ac" ''
    shopt -s nullglob
    for dev in /sys/class/drm/card*/device; do
      driver_path="$dev/driver"
      if [ -L "$driver_path" ] && [ "$(basename "$(readlink "$driver_path")")" = "amdgpu" ]; then
        echo auto > "$dev/power_dpm_force_performance_level" 2>/dev/null || true
        echo 1 > "$dev/pp_power_profile_mode" 2>/dev/null || true
      fi
    done
  '';
in
{
  options.modules.powersave = {
    enable = lib.mkEnableOption "powersave mode: battery-optimized kernel parameters, aggressive PCIe ASPM, and reduced wakeup sources for max s2idle efficiency";

    wakeOnLan.interfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "eno1" ];
      description = "Ethernet interfaces to disable Wake-on-LAN on for power saving (Wi-Fi WoWLAN is not an ethtool setting)";
    };
  };

  config = lib.mkIf config.modules.powersave.enable {
    boot.kernelModules = [ "rtc_cmos" ];
    boot.extraModprobeConfig = ''
      # Enable U-APSD for iwlwifi (deeper WiFi sleep)
      options iwlwifi uapsd_disable=0
    '';
    boot.kernelParams = [
      "nowatchdog"
      "nmi_watchdog=0"
      "iwlwifi.power_save=1"
      "pcie_aspm=force" # close when there is issue with idle
      "pcie_port_pm=force" # close when there is issue with idle
      "nvme_core.default_ps_max_latency_us=25000"
      # PSR (Panel Self Refresh) disabled: amdgpu DMCUB firmware crashes on Cezanne with PSR enabled, causing display freeze
      # "amdgpu.dcfeaturemask=0x8"
      # Timer Events Oriented governor: better idle prediction for modern CPUs
      "cpuidle.governor=teo"
    ]
    ++ lib.optionals pkgs.stdenv.hostPlatform.isx86_64 [
      "mem_sleep_default=s2idle"
      "rtc_cmos.use_acpi_alarm=1"
    ];
    boot.kernel.sysctl = {
      "kernel.nmi_watchdog" = lib.mkOverride 950 0;
      # 硬件 lockup watchdog 总开关；nmi_watchdog 只关 NMI 子类型，这个更彻底
      "kernel.watchdog" = lib.mkOverride 950 0;
    };
    services.udev.extraRules = ''
      SUBSYSTEM=="pci", ATTR{power/control}="auto"

      # TYPE=="Mains": USB-C ports and wireless mice also report POWER_SUPPLY_ONLINE.
      # Disables snd-hda-intel power saving on AC (prevents audio crackling).
      # Restores it on battery.
      SUBSYSTEM=="power_supply", ENV{POWER_SUPPLY_TYPE}=="Mains", ENV{POWER_SUPPLY_ONLINE}=="0", TEST=="/sys/module/snd_hda_intel", \
          RUN+="${sndHdaBattery}"
      SUBSYSTEM=="power_supply", ENV{POWER_SUPPLY_TYPE}=="Mains", ENV{POWER_SUPPLY_ONLINE}=="1", TEST=="/sys/module/snd_hda_intel", \
          RUN+="${sndHdaAc}"
      # The adapter can appear before the sound driver is loaded; check again when the card does.
      ACTION=="add", SUBSYSTEM=="sound", KERNEL=="card*", DRIVERS=="snd_hda_intel", RUN+="${sndHdaInit}"

      # Dynamic PCIe ASPM policy: deepest L1.2 on battery, balanced L0s/L1 on AC.
      SUBSYSTEM=="power_supply", ENV{POWER_SUPPLY_TYPE}=="Mains", ENV{POWER_SUPPLY_ONLINE}=="0", \
          TEST=="/sys/module/pcie_aspm/parameters/policy", \
          RUN+="${aspmBattery}"
      SUBSYSTEM=="power_supply", ENV{POWER_SUPPLY_TYPE}=="Mains", ENV{POWER_SUPPLY_ONLINE}=="1", \
          TEST=="/sys/module/pcie_aspm/parameters/policy", \
          RUN+="${aspmAc}"

      # Dynamic AMD iGPU power state: low power on battery, auto on AC.
      SUBSYSTEM=="power_supply", ENV{POWER_SUPPLY_TYPE}=="Mains", ENV{POWER_SUPPLY_ONLINE}=="0", \
          RUN+="${amdgpuBattery}"
      SUBSYSTEM=="power_supply", ENV{POWER_SUPPLY_TYPE}=="Mains", ENV{POWER_SUPPLY_ONLINE}=="1", \
          RUN+="${amdgpuAc}"
    '';
    services.power-profiles-daemon.enable = lib.mkDefault true;
    services.irqbalance.enable = lib.mkDefault true;

    # networking.interfaces.<n>.wakeOnLan.enable = false only omits the setting; an explicit "off" needs a link unit.
    systemd.network.links = lib.listToAttrs (
      map (
        iface:
        lib.nameValuePair "40-${iface}" {
          matchConfig.OriginalName = iface;
          linkConfig.WakeOnLan = lib.mkDefault "off";
        }
      ) config.modules.powersave.wakeOnLan.interfaces
    );
    networking.networkmanager.wifi.powersave = lib.mkDefault true;
  };
}
