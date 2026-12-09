{
  config,
  options,
  pkgs,
  lib,
  inputs,
  ...
}:
{
  imports = [
    inputs.nixpak.nixosModules.default
    inputs.trivalent-nix.nixosModules.default
    ./options.nix
  ];

  config = {
    boot = {
      kernel.sysctl = {
        "kernel.printk" = "3 3 3 3";
      };
      consoleLogLevel = lib.mkDefault 3;
      plymouth.enable = true;
      kernelParams = [
        # boot screen
        "quiet"
        "splash"
        "loglevel=3"
        "rd.udev.log_level=3"
        "vt.global_cursor_default=0"
        "rd.systemd.show_status=auto"
        # PREEMPT
        "preempt=full"
        # blank bare VT backlight after 5min idle; wakes on keypress
        "consoleblank=300"
      ];
    };

    services.displayManager = {
      ly.enable = true;
      ly.settings.session_log = "null";
    };
    services.desktopManager = {
      cosmic = {
        enable = false;
        xwayland.enable = true;
      };
      # gnome.enable = true;
      # plasma6.enable = true;
    };

    # vm.swappiness default lives in performance.nix (mkDefault 180) — not
    # redefined here to avoid a duplicate bare-literal definition of the
    # same sysctl key across two modules.
    networking.networkmanager = {
      wifi.backend = lib.mkOverride 900 "iwd";
      settings."connection"."ipv6.ip6-privacy" = lib.mkOverride 900 2;
      # 须写进 NetworkManager.conf(NM 服务的 restartTriggers)才会在 switch 后重载;
      # response 须非空,空串匹配任何回应。详见 features/networking/README.md。
      settings.connectivity = {
        uri = "http://ping.archlinux.org/nm-check.txt";
        response = "NetworkManager is online";
        interval = 180;
      };
    };

    # Chromium 内置解析器遇到 nsswitch 的未知服务(mymachines)会回退 getaddrinfo,不发 HTTPS 查询,系统 DNS 下无 ECH。
    system.nssDatabases.hosts = lib.mkForce [
      "files"
      "myhostname"
      "dns"
    ];

    # AAAA 已放开(core.nix),IPv4 优先交给 glibc 地址排序;IPv6 不通时 getaddrinfo 类应用仍先试 IPv4。
    networking.getaddrinfo.precedence."::ffff:0:0/96" = 100;

    # NM 判定 portal:停 kill switch 和 sing-box、打开登录页;proxy.nix 的 `dns` 下 resolv.conf 是静态 127.0.0.1,
    # sing-box 停止后无人应答,故 portal 态临时写成 DHCP DNS,恢复时 resolvconf -u 还原。取舍见 features/networking/README.md。
    networking.networkmanager.dispatcherScripts = lib.mkIf config.networking.networkmanager.enable [
      {
        source = pkgs.writeShellScript "captive-portal" ''
          [ "$2" = "connectivity-change" ] || exit 0
          SYSTEMCTL="${pkgs.systemd}/bin/systemctl"
          case "$CONNECTIVITY_STATE" in
            PORTAL)
              # kill switch 先撤,否则用户会话打不开登录页;未启用该单元时跳过
              $SYSTEMCTL is-enabled --quiet sing-box-killswitch.service && $SYSTEMCTL stop sing-box-killswitch.service
              $SYSTEMCTL is-active --quiet sing-box.service && $SYSTEMCTL stop sing-box.service
              ${lib.optionalString (config.modules.proxy.singbox.dns or false) ''
                DEV=$(${pkgs.iproute2}/bin/ip -4 route show default | ${pkgs.gawk}/bin/awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
                DNS=$(${pkgs.networkmanager}/bin/nmcli -g IP4.DNS device show "$DEV" | ${pkgs.coreutils}/bin/tr -d '|' | ${pkgs.coreutils}/bin/head -n1)
                [ -n "$DNS" ] && echo "nameserver $DNS" > /etc/resolv.conf
              ''}
              # 浏览器会把 http 升级成 https 绕过拦截,故直接打开 307 的目标页
              PROBE=${config.networking.networkmanager.settings.connectivity.uri}
              # 首个查询可能超时;dispatcher 单脚本上限 15s,故最多 3 次
              for _ in 1 2 3; do
                URL=$(${pkgs.curl}/bin/curl -4 -s -m 3 -o /dev/null -w '%{redirect_url}' "$PROBE")
                [ -n "$URL" ] && break
                ${pkgs.coreutils}/bin/sleep 1
              done
              [ -n "$URL" ] || URL=$PROBE
              # root 无图形环境,经用户会话打开
              for u in $(${pkgs.systemd}/bin/loginctl list-users --no-legend | ${pkgs.gawk}/bin/awk '{print $2}'); do
                ${pkgs.systemd}/bin/systemd-run --user --machine="$u@.host" --collect --quiet \
                  ${pkgs.xdg-utils}/bin/xdg-open "$URL" || true
              done
              ;;
            LIMITED) ;; # 探测失败不等于 portal,不处理
            *)
              # --no-block: 开机时第一个 connectivity-change 就走到这里,阻塞式 start 会等 network-online,而
              # network-online 在等 NM 启动完成(NM 在等这个 dispatcher 返回),死锁到 wait-online 的 60 秒超时。
              # kill switch 先于 sing-box 恢复,两者之间不留直连窗口
              ${lib.optionalString (config.modules.proxy.singbox.dns or false
              ) "${config.networking.resolvconf.package}/bin/resolvconf -u"}
              $SYSTEMCTL is-enabled --quiet sing-box-killswitch.service && $SYSTEMCTL start --no-block sing-box-killswitch.service
              $SYSTEMCTL is-enabled --quiet sing-box.service && $SYSTEMCTL start --no-block sing-box.service
              ;;
          esac
        '';
      }
    ];

    # X Server and input
    services.gpm.enable = true; # mouse support on bare virtual consoles
    services.xserver.enable = lib.mkOverride 900 true;
    services.libinput.enable = lib.mkOverride 900 true;
    services.xserver.xkb = {
      layout = "us";
      variant = "";
    };

    i18n = {
      inputMethod = {
        type = "fcitx5";
        enable = lib.mkOverride 900 true;
        fcitx5 = {
          addons = [
            pkgs.fcitx5-gtk
            (pkgs.fcitx5-rime.override {
              rimeDataPkgs = [ pkgs.rime-ice ];
            })
            pkgs.libsForQt5.fcitx5-qt
            pkgs.qt6Packages.fcitx5-qt
          ];
          waylandFrontend = true;
        };
      };
    };

    # Desktop portal
    xdg.portal = {
      enable = lib.mkOverride 900 true;
      xdgOpenUsePortal = lib.mkOverride 900 true;
      extraPortals = [
        # pkgs.xdg-desktop-portal-cosmic
        pkgs.xdg-desktop-portal-gtk # niri
        pkgs.xdg-desktop-portal-gnome # niri
      ];
    };

    # Polkit (privilege elevation)
    security.polkit.enable = lib.mkOverride 900 true;
    security.pam.services.polkit.enable = lib.mkOverride 900 true;
    systemd.user.services.polkit-agent = lib.mkIf (!config.services.desktopManager.plasma6.enable) {
      description = "polkit-agent";
      wantedBy = [ "graphical-session.target" ];
      wants = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "simple";
        # ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
        ExecStart = "${pkgs.kdePackages.polkit-kde-agent-1}/libexec/polkit-kde-authentication-agent-1";
        Restart = "on-failure";
        RestartSec = 1;
        TimeoutStopSec = 10;
      };
    };

    # computer-use-linux: AT-SPI a11y bus (semantic tree) + wtype text input on Wayland
    services.gnome.at-spi2-core.enable = lib.mkOverride 900 true;
    # niri 的 RemoteDesktop portal 不给输入，press_key/click 只能走 ydotool；per-user 守护进程
    systemd.user.services.ydotoold = {
      description = "ydotoold";
      wantedBy = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.ydotool}/bin/ydotoold --socket-path=%t/.ydotool_socket --socket-own=%U:%G";
        Restart = "on-failure";
      };
    };

    # 只留 gnome-keyring 一个 org.freedesktop.secrets provider，避免跟别的 provider
    # 抢同一个 D-Bus name；自动解锁要挂在 "ly"（实际图形登录用的 PAM service），
    # 不是 "login"（裸终端用的）
    services.gnome.gnome-keyring.enable = lib.mkOverride 900 true;
    security.pam.services.ly.enableGnomeKeyring = lib.mkOverride 900 true;
    services.passSecretService.enable = lib.mkOverride 900 false;
    services.gnome.gcr-ssh-agent.enable = lib.mkOverride 900 false; # disable ssh function managed by gnome-keyring
    services.dbus.packages = [ pkgs.gcr_4 ];

    # For earlyoom and smartd notices
    services.systembus-notify.enable = lib.mkOverride 900 true;
    services.smartd.notifications.systembus-notify.enable = lib.mkOverride 900 true;

    # Printing
    services.printing.enable = lib.mkOverride 900 false;
    services.avahi.enable = lib.mkOverride 900 false;
    networking.modemmanager.enable = lib.mkOverride 900 false;
    services.geoclue2.enable = lib.mkOverride 900 true;

    # Audio (PipeWire)
    security.rtkit.enable = lib.mkOverride 900 true;
    services.pipewire = {
      enable = lib.mkOverride 900 true;
      alsa.enable = lib.mkOverride 900 true;
      alsa.support32Bit = lib.mkOverride 900 true;
      pulse.enable = lib.mkOverride 900 true;
      # ALSA 节点自动挂起,恢复时容易爆音/杂音
      wireplumber.extraConfig."51-disable-suspension" = {
        "monitor.alsa.rules" = [
          {
            matches = [
              { "node.name" = "~alsa_input.*"; }
              { "node.name" = "~alsa_output.*"; }
            ];
            actions.update-props."session.suspend-timeout-seconds" = 0;
          }
        ];
      };
    };
    #I2C
    hardware.i2c.enable = lib.mkOverride 900 true;
    # Bluetooth：保留驱动，收紧守护进程行为——可配对/可发现状态限时，开机不自动开
    # （powerOnBoot 也改 false，否则会跟 AutoEnable=false 冲突：systemd 层上电但
    # bluez policy 不自动启用，行为不一致）
    hardware.bluetooth = {
      enable = lib.mkOverride 900 true;
      powerOnBoot = lib.mkOverride 900 false;
      settings = {
        General = {
          Experimental = true;
          FastConnectable = true;
          PairableTimeout = 30;
          DiscoverableTimeout = 30;
          MaxControllers = 1;
        };
        Policy = {
          AutoEnable = false;
          # network/on：只接受用随机地址（RPA）广播的对端设备，牺牲部分老设备
          # 兼容性换隐私
          Privacy = "network/on";
        };
      };
    };

    # Battery
    services.upower.enable = lib.mkOverride 900 true;

    # Appimage
    programs.appimage = {
      enable = lib.mkOverride 900 true;
      binfmt = lib.mkOverride 900 true;
    };

    # Electron/Chromium runtime libs for AppImages run directly through nix-ld
    programs.nix-ld.libraries =
      options.programs.nix-ld.libraries.default
      ++ (with pkgs; [
        alsa-lib
        at-spi2-atk
        at-spi2-core
        atk
        cairo
        cups
        dbus
        expat
        fontconfig
        glib
        gtk3
        libdrm
        libgbm
        libGL
        libx11
        libxcb
        libxcomposite
        libxdamage
        libxext
        libxfixes
        libxkbcommon
        libxrandr
        nspr
        nss
        pango
        vulkan-loader
      ]);

    programs.niri.enable = lib.mkOverride 900 true;
    programs.kdeconnect.enable = lib.mkOverride 900 true;

    # Graphics support (base configuration)
    hardware.graphics = {
      enable = lib.mkOverride 900 true;
      enable32Bit = lib.mkOverride 900 true;
      extraPackages = [
        ## Scheduling layer
        pkgs.vulkan-loader # Vulkan
        pkgs.libglvnd # OpenGL
        pkgs.ocl-icd # OpenCL

        ## drivers
        # amdvlk

        ## LIBs & Layer driver
        pkgs.libva
        pkgs.libvdpau
        pkgs.libvdpau-va-gl
        pkgs.libva-vdpau-driver
      ];
      extraPackages32 = [
        ## Scheduling layer
        pkgs.vulkan-loader # Vulkan
        pkgs.libglvnd # OpenGL
        pkgs.ocl-icd # OpenCL

        ## drivers
        # driversi686Linux.amdvlk

        ## LIBs & Layer driver
        pkgs.libva
        pkgs.libvdpau
        pkgs.driversi686Linux.libva-vdpau-driver
        pkgs.driversi686Linux.libvdpau-va-gl
      ];
    };
    # Flatpak
    services.flatpak.enable = lib.mkOverride 900 true;

    # Runs as root: polkit refuses system-installation changes from a sessionless user unit
    systemd.timers.flatpak-maintenance = lib.mkIf config.services.flatpak.enable {
      description = "Daily Flatpak update and cleanup timer";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };

    systemd.services.flatpak-maintenance = lib.mkIf config.services.flatpak.enable {
      description = "Flatpak update and cleanup service";
      path = [ pkgs.flatpak ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      script = ''
        flatpak --system update --noninteractive
        flatpak --system uninstall --unused --noninteractive
      '';
      # Retry when a catch-up run at boot starts before the network or proxy is usable
      startLimitIntervalSec = 3600;
      startLimitBurst = 3;
      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = "10min";
        TimeoutStartSec = "1h"; # oneshot has no start timeout by default
      };
    };

    # repair re-reads the whole repo, so it runs weekly
    systemd.timers.flatpak-repair = lib.mkIf config.services.flatpak.enable {
      description = "Weekly Flatpak repair timer";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "weekly";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };

    systemd.services.flatpak-repair = lib.mkIf config.services.flatpak.enable {
      description = "Flatpak repair service";
      path = [ pkgs.flatpak ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "flatpak-maintenance.service"
      ];
      script = "flatpak --system repair";
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "1h";
      };
    };

    environment.plasma6.excludePackages = [
      pkgs.kdePackages.elisa
      pkgs.kdePackages.gwenview
      pkgs.kdePackages.kwrited
      pkgs.kdePackages.khelpcenter
      pkgs.kdePackages.konqueror
      pkgs.kdePackages.oxygen
      pkgs.kdePackages.krdc
      pkgs.kdePackages.krfb
      pkgs.kdePackages.dragon
      pkgs.kdePackages.kcalc
      pkgs.kdePackages.kfind
      pkgs.kdePackages.kcharselect
      pkgs.kdePackages.keditbookmarks
      pkgs.kdePackages.drkonqi
      pkgs.kdePackages.kdebugsettings
      pkgs.kdePackages.kjournald
      pkgs.kdePackages.ksystemlog
      pkgs.kdePackages.kamera
      pkgs.kdePackages.audiocd-kio
      pkgs.kdePackages.ffmpegthumbs
      pkgs.kdePackages.kwallet
      pkgs.kdePackages.kwallet-pam
      pkgs.kdePackages.kwalletmanager
      pkgs.kdePackages.qrca
      pkgs.kdePackages.discover
    ];
    environment.cosmic.excludePackages = [
      pkgs.cosmic-player
      pkgs.cosmic-term
      pkgs.cosmic-edit
    ];
    environment.gnome.excludePackages = [
      pkgs.atomix # puzzle game
      pkgs.cheese # webcam tool
      pkgs.epiphany # web browser
      pkgs.evince # document viewer
      pkgs.geary # email reader
      pkgs.gedit # text editor
      pkgs.gnome-characters
      pkgs.gnome-music
      pkgs.gnome-photos
      pkgs.gnome-terminal
      pkgs.gnome-tour
      pkgs.hitori # sudoku game
      pkgs.iagno # go game
      pkgs.tali # poker game
      pkgs.totem # video player
    ];
    fonts = {
      packages = [
        pkgs.noto-fonts-cjk-sans
        pkgs.noto-fonts-cjk-serif
        pkgs.noto-fonts-color-emoji
        pkgs.nerd-fonts.symbols-only
        pkgs.iosevka # monospace
        pkgs.commit-mono # monospace
        pkgs.source-serif # serif
        pkgs.libertinus # math/latex
        pkgs.inter # sans
      ];
      fontDir = {
        enable = true;
        decompressFonts = true;
      };
      fontconfig.defaultFonts = {
        sansSerif = [ ];
        serif = [ ];
        monospace = [ ];
        emoji = [ "Noto Color Emoji" ];
      };
    };

    programs.thunar = {
      enable = lib.mkOverride 900 true;
      plugins = [
        pkgs.thunar-archive-plugin
        pkgs.thunar-volman
        # file manager
        pkgs.xarchiver
        pkgs.file-roller
      ];
    };
    services.gvfs.enable = lib.mkOverride 900 true;
    services.tumbler.enable = lib.mkOverride 900 true;

    # 深浅主题完全由 darkman 通过 gsettings 管理，这里不写死任何值。
    # 只保证 dconf 服务存在，gsettings 写入才可用。
    programs.dconf.enable = true;

    # gsettings 二进制 + schemas；并把 schema 目录加入会话 XDG_DATA_DIRS，
    # 否则 darkman 脚本里的 gsettings 报 "No schemas installed"。
    environment.systemPackages = [
      #theme
      pkgs.darkly
      pkgs.bibata-cursors
      pkgs.papirus-icon-theme
      pkgs.darkman
      pkgs.adw-gtk3
      pkgs.adwaita-qt
      pkgs.adwaita-qt6
      pkgs.qt6Packages.qt6ct
      pkgs.libsForQt5.qt5ct
      pkgs.glib
      pkgs.gsettings-desktop-schemas
      pkgs.python3 # noctalia's template processor + gtk-refresh script need it in PATH

      # GUI Applications
      pkgs.wezterm
      pkgs.junction

      # clipboard
      pkgs.wl-clipboard
      pkgs.wl-clip-persist
      pkgs.wl-clipboard-x11
      pkgs.cliphist

      # Wayland compositor
      pkgs.xwayland-satellite # niri
      pkgs.wtype # computer-use-linux text input on Wayland
      pkgs.ydotool # computer-use-linux key/pointer input fallback
      pkgs.noctalia
      # pkgs.networkmanagerapplet
      pkgs.brightnessctl
      pkgs.pavucontrol
      pkgs.playerctl
    ]
    ++ lib.optionals config.services.desktopManager.plasma6.enable [
      pkgs.kdePackages.partitionmanager
      pkgs.kdePackages.kpmcore
      pkgs.kdePackages.krohnkite
      pkgs.kdePackages.kate
    ]
    ++ lib.optionals config.services.desktopManager.gnome.enable [
      pkgs.gnome-tweaks
      pkgs.gnomeExtensions.appindicator
      pkgs.gnomeExtensions.user-themes
      pkgs.gnomeExtensions.kimpanel
    ];

    programs.trivalent = {
      enable = true;
      package =
        let
          base = inputs.trivalent-nix.packages.${pkgs.stdenv.hostPlatform.system}.trivalent;
          fontsConf = "${pkgs.mullvad-browser}/share/mullvad-browser/fonts/fonts.conf";
        in
        pkgs.symlinkJoin {
          name = "${base.name}-mullvad-fonts";
          inherit (base)
            pname
            version
            meta
            passthru
            ;
          paths = [ base ];
          nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
          postBuild = ''
            rm "$out/bin/trivalent"
            makeWrapper "${base}/bin/trivalent" "$out/bin/trivalent" \
              --set FONTCONFIG_FILE ${fontsConf}

            if [ -e "$out/share/applications/trivalent.desktop" ]; then
              rm "$out/share/applications/trivalent.desktop"
              substitute "${base}/share/applications/trivalent.desktop" \
                "$out/share/applications/trivalent.desktop" \
                --replace-quiet "${base}/bin/trivalent" "$out/bin/trivalent"
            fi
          '';
        };
    };

    # 让会话内的 gsettings 能找到 desktop schemas（NixOS 不会自动加这个目录）
    environment.sessionVariables.XDG_DATA_DIRS = [
      "${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}"
    ];

    security.nixpak = {
      enable = true;
      defaults = { sloth, ... }: {
        bubblewrap = {
          network = true;
          dieWithParent = true;
          sockets = {
            wayland = true;
            pipewire = true;
          };
          tmpfs = [
            "/tmp"
            "/dev/shm"
          ];
          bind.ro = [
            "/etc/passwd"
            "/etc/group"
            "/etc/nsswitch.conf"
            (sloth.concat' sloth.xdgConfigHome "/user-dirs.dirs")
            (sloth.concat' sloth.xdgDataHome "/mime")
          ];
          bind.rw = [
            (sloth.concat' sloth.runtimeDir "/fcitx5")
            (sloth.concat' sloth.runtimeDir "/fcitx")
            (sloth.concat' sloth.runtimeDir "/doc")
            (sloth.concat' sloth.runtimeDir "/pulse")
          ];
        };
        gpu.enable = true;
        etc.sslCertificates.enable = true;
        locale.enable = true;
      };

      apps = {
        brave.configuration = { pkgs, sloth, ... }: {
          app.package = pkgs.brave;
          flatpak.appId = "com.brave.Browser";
          flatpak.desktopFile = "brave-browser.desktop";
          dbus.policies = {
            "org.freedesktop.DBus" = "talk";
            "ca.desrt.dconf" = "talk";
            "org.freedesktop.portal.*" = "talk";
          };
          timeZone = {
            enable = true;
            provider = "bundle";
          };
          bubblewrap.env = {
            NIXOS_OZONE_WL = "1";
            LANG = "en_US.UTF-8";
            LC_ALL = "en_US.UTF-8";
            FONTCONFIG_FILE = "${pkgs.mullvad-browser}/share/mullvad-browser/fonts/fonts.conf";
            # 单实例 socket 落在 TMPDIR；沙箱私有 /tmp 会让第二次启动找不到首个实例
            TMPDIR = sloth.concat' sloth.runtimeDir "/brave-tmp";
          };
          bubblewrap.bind.ro = [
            "/etc/brave"
            "/etc/dconf"
            (sloth.concat' sloth.xdgConfigHome "/dconf")
            (sloth.concat' sloth.xdgConfigHome "/gtk-3.0")
            (sloth.concat' sloth.xdgConfigHome "/gtk-4.0")
            # Chromium 按 /sys/class/hidraw 枚举设备，不走 /sys/devices；缺这条
            # 绑定的话枚举阶段就找不到任何候选项，WebAuthn 看不到密钥
            "/sys/class/hidraw"
          ];
          bubblewrap.bind.rw = [
            (sloth.mkdir (sloth.concat' sloth.xdgConfigHome "/BraveSoftware"))
            (sloth.mkdir (sloth.concat' sloth.xdgDataHome "/BraveSoftware"))
            (sloth.mkdir (sloth.concat' sloth.xdgCacheHome "/BraveSoftware"))
            (sloth.mkdir (sloth.concat' sloth.runtimeDir "/brave-tmp"))
            (sloth.mkdir sloth.xdgDownloadDir)
          ];
          # 摄像头设备节点不在默认沙箱绑定内 (nixpak bubblewrap.bind.dev 默认空),
          # 否则 getUserMedia 在沙箱里找不到设备
          #
          # WebAuthn/U2F 同理需要 hidraw 节点；编号会随插拔顺序漂移,写死单个路径
          # 不可靠,所以绑一个足够宽的区间；非安全密钥的 hidraw 节点仍是 root:root
          bubblewrap.bind.dev = [
            "/dev/video0"
            "/dev/video1"
            "/dev/media0"
          ]
          ++ builtins.genList (n: "/dev/hidraw${toString n}") 32;
        };

        mullvad-browser.configuration = { pkgs, sloth, ... }: {
          app.package = pkgs.mullvad-browser;
          flatpak.appId = "net.mullvad.MullvadBrowser";
          dbus.policies = {
            "org.freedesktop.DBus" = "talk";
            "org.freedesktop.portal.*" = "talk";
          };
          timeZone = {
            enable = true;
            provider = "bundle";
          };
          bubblewrap.env = {
            LANG = "en_US.UTF-8";
            LC_ALL = "en_US.UTF-8";
          };
          bubblewrap.tmpfs = [ (sloth.concat' sloth.homeDir "/.mullvad") ];
          bubblewrap.bind.rw = [ (sloth.mkdir sloth.xdgDownloadDir) ];
        };

        tor-browser.configuration = { pkgs, sloth, ... }: {
          app.package = pkgs.tor-browser;
          flatpak.appId = "org.torproject.tor-browser";
          dbus.policies = {
            "org.freedesktop.DBus" = "talk";
            "org.freedesktop.portal.*" = "talk";
          };
          timeZone = {
            enable = true;
            provider = "bundle";
          };
          bubblewrap.env = {
            LANG = "en_US.UTF-8";
            LC_ALL = "en_US.UTF-8";
          };
          bubblewrap.tmpfs = [ (sloth.concat' sloth.homeDir "/.tor project") ];
          bubblewrap.bind.rw = [ (sloth.mkdir sloth.xdgDownloadDir) ];
        };
      };
    };

    # GUI User profile
    users.users.${config.mainUser} = {
      extraGroups = [
        "video"
        "i2c"
      ];
    };
  };
}
