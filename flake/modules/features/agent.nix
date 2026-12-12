{
  config,
  lib,
  pkgs,
  ...
}:

let
  localModelGguf = pkgs.fetchurl {
    url = "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/main/Qwen3.5-9B-IQ4_XS.gguf";
    hash = "sha256-fpGK7KBsUry1KOprBLTslX517owKcxOIVMDfzzcepCk=";
  };
in

{
  options.modules.agent = {
    "llama-cpp".enable = lib.mkEnableOption "local llama.cpp server serving Qwen3.5-9B, standalone";
  };

  config = {
    services.llama-cpp = lib.mkIf config.modules.agent."llama-cpp".enable {
      enable = true;
      package = pkgs.llama-cpp.override { vulkanSupport = true; };
      settings = {
        host = "127.0.0.1";
        port = 8081;
        model = localModelGguf;
        "n-gpu-layers" = 999;
        "ctx-size" = 32768;
        "flash-attn" = "on";
        "cache-type-k" = "q8_0";
        "cache-type-v" = "q8_0";
        "parallel" = 1;
        "temp" = 1.0;
        "top-k" = 20;
        "top-p" = 0.95;
        "min-p" = 0.0;
        "presence-penalty" = 1.5;
        "n-predict" = 4096;
        # Loopback-only; world-readable in the store, so not a secret.
        "api-key" = "184266d6bf1b835243203ccb9afccc7b3d276898a3de560f3e1315ca51564685";
      };
    };

    # $HOME is unset under DynamicUser, so Vulkan's shader cache tries to
    # write to literal "//.cache" and fails (read-only under ProtectSystem).
    systemd.services.llama-cpp.environment = lib.mkIf config.modules.agent."llama-cpp".enable {
      HOME = "/tmp";
    };
  };
}
