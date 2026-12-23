{
  config,
  lib,
  ...
}:

{
  options.modules.networking.sysfsTuning = {
    enable = lib.mkEnableOption "sysfs network tuning (RPS/XPS)";
    interfaces = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            rps_cpus = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            xps_cpus = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
          };
        }
      );
      default = { };
      description = "Map of interface names to their CPU masks for RPS and XPS.";
    };
  };

  config = lib.mkIf config.modules.networking.sysfsTuning.enable {
    # udev, not boot.kernel.sysfs: a USB NIC may enumerate after the boot-time write and loses the masks on re-plug.
    # "move" is the rename event: at "add" a renamed NIC still carries its kernel name.
    services.udev.extraRules =
      let
        setQueue =
          iface: attr: value:
          lib.optionalString (value != null) ''
            ACTION=="add|move", SUBSYSTEM=="net", KERNEL=="${iface}", ATTR{queues/${attr}}="${value}"
          '';
      in
      lib.concatStrings (
        lib.mapAttrsToList (
          iface: tunings:
          setQueue iface "rx-0/rps_cpus" tunings.rps_cpus + setQueue iface "tx-0/xps_cpus" tunings.xps_cpus
        ) config.modules.networking.sysfsTuning.interfaces
      );
  };
}
