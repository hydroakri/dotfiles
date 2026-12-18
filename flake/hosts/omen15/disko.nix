let
  btrfsOptions = [
    "rw"
    "ssd"
    "space_cache=v2"
    "noatime"
    "commit=60"
    "compress=zstd:3"
    "discard=async"
  ];
  hardenedOptions = [
    "nosuid"
    "nodev"
  ];
  subvolume = mountpoint: {
    inherit mountpoint;
    mountOptions = btrfsOptions ++ hardenedOptions;
  };
  # Data disk: no snapper, light compression (game assets are mostly compressed), boot continues if it is absent.
  dataSubvolume = mountpoint: {
    inherit mountpoint;
    mountOptions = [
      "rw"
      "ssd"
      "space_cache=v2"
      "noatime"
      "commit=60"
      "compress=zstd:1"
      "discard=async"
      "nofail"
      "x-systemd.device-timeout=10s"
    ]
    ++ hardenedOptions;
  };
in
{
  disko.devices = {
    # The attr name is part of the on-disk partition labels (disk-samsung-*): do not rename.
    disk.samsung = {
      type = "disk";
      device = "/dev/disk/by-id/nvme-Samsung_SSD_970_EVO_Plus_500GB_S4EVNX0T523196R";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "1G";
            priority = 1;
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [
                "fmask=0077"
                "dmask=0077"
              ];
            };
          };
          root = {
            size = "100%";
            priority = 2;
            content = {
              type = "luks";
              name = "cryptroot";
              enrollFido2 = true;
              # No settings.crypttabExtraOpts: it would replace disko's fido2-device=auto.
              settings = {
                allowDiscards = true;
                bypassWorkqueues = true;
              };
              extraFormatArgs = [
                "--sector-size"
                "4096"
              ];
              content = {
                type = "btrfs";
                subvolumes = {
                  "nix" = subvolume "/nix";
                  "home" = subvolume "/home";
                  "persistent" = subvolume "/persistent";
                  # snapper needs these as nested subvolumes.
                  "home/.snapshots" = { };
                  "persistent/.snapshots" = { };
                };
              };
            };
          };
        };
      };
    };
    # Former system disk. Unlocked after boot with a keyfile on /persistent (see crypttab in omen15.nix).
    disk.hynix = {
      type = "disk";
      device = "/dev/disk/by-id/nvme-SK_hynix_PC711_HFS512GDE9X073N_CJ12N693212102O1U";
      content = {
        type = "gpt";
        partitions.data = {
          size = "100%";
          content = {
            type = "luks";
            name = "cryptdata";
            initrdUnlock = false;
            settings = {
              keyFile = "/persistent/etc/cryptsetup-keys.d/data.key";
              allowDiscards = true;
            };
            extraFormatArgs = [
              "--sector-size"
              "4096"
            ];
            content = {
              type = "btrfs";
              subvolumes = {
                "data" = dataSubvolume "/data";
              };
            };
          };
        };
      };
    };
    nodev."/" = {
      fsType = "tmpfs";
      mountOptions = [
        "size=4G"
        "mode=755"
      ];
    };
  };
}
