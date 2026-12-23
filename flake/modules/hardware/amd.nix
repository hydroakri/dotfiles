{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.modules.amd.rocm = lib.mkEnableOption "ROCm OpenCL support for AMD GPUs (required for some video editing and ML workloads)";

  config = lib.mkMerge [
    (lib.mkIf config.modules.amd.rocm {
      hardware.graphics.extraPackages = [ pkgs.rocmPackages.clr.icd ];
    })
    {
      # Overdrive 的默认 ppfeaturemask（0xfffd7fff）同时关掉 GFXOFF 和 stutter 模式，核显进不了最深的空闲态
      hardware.amdgpu.overdrive.enable = lib.mkDefault (
        !((config.modules.powersave or { }).enable or false)
      );
      services.lact = {
        enable = lib.mkDefault true;
      };
    }
  ];
}
