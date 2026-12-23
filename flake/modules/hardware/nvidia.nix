{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.modules.nvidia = {
    enable = lib.mkEnableOption "NVIDIA GPU support";

    variant = lib.mkOption {
      type = lib.types.enum [
        "nvidia"
        "open"
        "nouveau"
      ];
      default = "open";
      description = ''
        - nvidia: Official closed-source kernel module + userspace
        - open: Open-source kernel module (nvidia-open) + proprietary userspace
        - nouveau: Fully open-source reverse-engineered driver
      '';
    };

    amdgpuBusId = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Bus ID for the AMD iGPU (lspci | grep VGA, format PCI:bus@domain:dev:func); required when enabled";
    };

    nvidiaBusId = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Bus ID for the NVIDIA dGPU (lspci | grep NVIDIA); required when enabled";
    };
  };

  config = lib.mkIf config.modules.nvidia.enable {
    assertions = [
      {
        assertion = config.modules.nvidia.amdgpuBusId != null && config.modules.nvidia.nvidiaBusId != null;
        message = "modules.nvidia.{amdgpuBusId,nvidiaBusId} must be set when modules.nvidia.enable is true.";
      }
    ];

    services.xserver.videoDrivers =
      if config.modules.nvidia.variant == "nouveau" then
        [
          "amdgpu"
          "nouveau"
        ]
      else
        [
          "amdgpu"
          "nvidia"
        ];

    boot.kernelParams = lib.optionals (config.modules.nvidia.variant == "nouveau") [
      "nouveau.modeset=1"
      # One parameter: a repeated nouveau.config= replaces the earlier value.
      "nouveau.config=NvGspRm=1,NvBoost=2"
    ];

    boot.blacklistedKernelModules =
      if config.modules.nvidia.variant == "nouveau" then
        [
          "nvidia"
          "nvidia_modeset"
          "nvidia_uvm"
          "nvidia_drm"
        ]
      else
        [ "nouveau" ];

    # nixpkgs writes modeset, fbdev, DynamicPowerManagement and PreserveVideoMemoryAllocations from the
    # hardware.nvidia options below, after this block; the same keys set here lose.
    boot.extraModprobeConfig = lib.mkIf (config.modules.nvidia.variant != "nouveau") ''
      # 非 S0ix 挂起时显存整块存到这里，必须在磁盘上，不能在 tmpfs
      options nvidia NVreg_TemporaryFilePath=/var/tmp
      # security.nix 的 init_on_alloc=1 已经把页面清零，驱动不必再清一次
      options nvidia NVreg_InitializeSystemMemoryAllocations=0
      options nvidia NVreg_RegistryDwords=RmEnableAggressiveVblank=1
      # omen15 默认走 S0ix modern standby（/sys/power/mem_sleep 实测），补上
      # S0ix 场景的电源管理，和 DynamicPowerManagement 是不同层
      options nvidia NVreg_EnableS0ixPowerManagement=1
    '';

    services.udev.extraRules = lib.mkIf (config.modules.nvidia.variant != "nouveau") ''
      # PCI 运行时电源管理：绑定 nvidia 驱动时开启 auto，解绑时还原为 on（CachyOS）
      ACTION=="add|bind", SUBSYSTEM=="pci", DRIVERS=="nvidia", \
          ATTR{vendor}=="0x10de", ATTR{class}=="0x03[0-9]*", \
          TEST=="power/control", ATTR{power/control}="auto"
      ACTION=="remove|unbind", SUBSYSTEM=="pci", DRIVERS=="nvidia", \
          ATTR{vendor}=="0x10de", ATTR{class}=="0x03[0-9]*", \
          TEST=="power/control", ATTR{power/control}="on"
    '';

    hardware.nvidia-container-toolkit.enable = lib.mkIf (config.modules.nvidia.variant != "nouveau") (
      lib.mkDefault true
    );

    hardware.nvidia = lib.mkIf (config.modules.nvidia.variant != "nouveau") {
      open = config.modules.nvidia.variant == "open";
      modesetting.enable = lib.mkDefault true;
      nvidiaPersistenced = lib.mkDefault false;
      videoAcceleration = lib.mkDefault true;
      dynamicBoost.enable = lib.mkDefault true;
      powerManagement = {
        enable = lib.mkDefault true;
        finegrained = lib.mkDefault true; # conflict with sync
      };
      prime = {
        offload = {
          # mkOverride 900, not mkDefault: nixpkgs' own nvidia.nix sets this via
          # mkDefault false; same-priority mkDefault here would tie with it.
          enable = lib.mkOverride 900 true; # conflict with sync
          enableOffloadCmd = lib.mkOverride 900 true;
        };
        sync.enable = lib.mkDefault false;
        amdgpuBusId = toString config.modules.nvidia.amdgpuBusId;
        nvidiaBusId = toString config.modules.nvidia.nvidiaBusId;
      };
    };

    environment.systemPackages = lib.optionals (config.modules.nvidia.variant != "nouveau") [
      pkgs.cudaPackages.cudatoolkit
      pkgs.nvidia-container-toolkit
    ];

    hardware.graphics = {
      enable = lib.mkDefault true;
      enable32Bit = lib.mkDefault true;
    };
  };
}
