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
        igpu_desiredgov = "powersave";
        igpu_power_threshold = 0.3;
        softrealtime = "off";
        inhibit_screensaver = 1;
        disable_splitlock = 1;
      };
      supervisor.require_supervisor = 0;
      # GameMode has no platform-profile key; the unit below holds one through power-profiles-daemon.
      custom = lib.mkIf config.services.power-profiles-daemon.enable {
        start = "${config.systemd.package}/bin/systemctl --user start gamemode-power-profile.service";
        end = "${config.systemd.package}/bin/systemctl --user stop gamemode-power-profile.service";
      };
    };
  };
  environment.sessionVariables.WINEFSYNC = lib.mkDefault "1";
  # A hold, not `set`: power-profiles-daemon restores the previous profile when the unit stops.
  systemd.user.services.gamemode-power-profile =
    lib.mkIf config.services.power-profiles-daemon.enable
      {
        description = "Hold the performance power profile while GameMode is active";
        serviceConfig.ExecStart = "${config.services.power-profiles-daemon.package}/bin/powerprofilesctl launch -p performance -r GameMode ${pkgs.coreutils}/bin/sleep infinity";
      };
  users.groups.gamemode = { };

  services.scx-loader = {
    enable = lib.mkOverride 900 true;
    config = {
      default_sched = lib.mkOverride 900 "scx_lavd";
      # Loader's Auto default is --autopilot, which conflicts with --autopower. The list replaces the whole default,
      # so its other flag is repeated: 500us slices (not 5ms) on a CPU that also runs pinned tasks.
      scheds.scx_lavd.auto_mode = [
        "--autopower"
        "--pinned-slice-us"
        "500"
      ];
    };
  };

  # Game servers are hosted on this machine; 27036 and 27037 are Steam Remote Play, 27040 its local transfers,
  # 53317 LocalSend. Steam runs as a Flatpak, so programs.steam.*.openFirewall above opens nothing.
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
