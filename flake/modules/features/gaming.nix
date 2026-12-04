{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [ ../options.nix ];

  boot.kernelModules = [ "ntsync" ];
  hardware.steam-hardware.enable = lib.mkDefault true;
  hardware.uinput.enable = lib.mkDefault true;
  users.users.${config.mainUser}.extraGroups = [
    "uinput"
    "gamemode"
  ];
  environment.systemPackages = [
    pkgs.yad # steamtinkerlaunch dependency
    pkgs.ethtool
  ];

  programs.gamescope = {
    enable = lib.mkDefault true;
    capSysNice = lib.mkDefault true;
  };

  programs.steam = {
    enable = lib.mkDefault false;
    remotePlay.openFirewall = lib.mkDefault true;
    dedicatedServer.openFirewall = lib.mkDefault true;
    localNetworkGameTransfers.openFirewall = lib.mkDefault true;
    gamescopeSession.enable = lib.mkDefault true;
    extraCompatPackages = [ pkgs.steamtinkerlaunch ];
  };

  programs.gamemode = {
    enable = lib.mkDefault true;
    enableRenice = true;
    settings = {
      general = {
        renice = 10;
        ioprio = 0;
        reaper_freq = 5;
        desiredgov = "performance";
        desiredprof = "performance";
        igpu_desiredgov = "powersave";
        igpu_power_threshold = 0.3;
        softrealtime = "off";
        inhibit_screensaver = 1;
        disable_splitlock = 1;
      };
      supervisor.require_supervisor = 0;
    };
  };
  environment.sessionVariables.WINEFSYNC = lib.mkDefault "1";
  users.groups.gamemode = { };

  services.scx-loader = {
    enable = lib.mkOverride 900 true;
    config = {
      default_sched = lib.mkOverride 900 "scx_lavd";
      # Loader's Auto default is --autopilot, which conflicts with --autopower.
      scheds.scx_lavd.auto_mode = [ "--autopower" ];
    };
  };

  networking.firewall = {
    allowedTCPPorts = [
      5222
      25565
      27015
      27036
      27037
      27040
      53317
    ];
    allowedUDPPorts = [
      7777
      27015
      27031
      27036
      53317
    ];
    allowedUDPPortRanges = [
      {
        from = 27031;
        to = 27036;
      }
      {
        from = 8000;
        to = 8010;
      }
    ];
  };
}
