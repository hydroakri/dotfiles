# Stalwart 0.16 on oci. Replaces nixpkgs' services.stalwart, which only renders the 0.15 TOML config.
# 0.16 reads a datastore-only config.json; domains, accounts, listeners, certificates, routes live in the
# database and are set with stalwart-cli plans. Procedure: hosts/oci/README.md, "Stalwart 0.16 cutover".
# mail.* is DNS-only to the public IP (SMTP/IMAP cannot go through Cloudflare Tunnel); 25/465/587/993 are exposed directly,
# the web admin (127.0.0.1:8080) is proxied by nginx at stalwart.hydroakri.cc.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Only true for a host whose data is already migrated to 0.16: a normal start of 0.16 on 0.15 data is not a migration.
  autostart = true;

  stalwart = pkgs.stalwart_0_16;
  dataDir = "/var/lib/stalwart-mail";
  # stateVersion 25.11 < 26.05 names the user and state dir "stalwart-mail"; kept so ownership, backups and the acme group stay valid.
  identifier = "stalwart-mail";
  acmeDir = config.security.acme.certs."hydroakri.cc".directory;

  configFile = pkgs.writeText "stalwart-config.json" (
    builtins.toJSON {
      "@type" = "RocksDb";
      path = "${dataDir}/db";
    }
  );

  listener = name: bind: protocol: useTls: tlsImplicit: {
    inherit
      name
      protocol
      useTls
      tlsImplicit
      ;
    bind.${bind} = true;
  };

  # Field names and value shapes were accepted by stalwart 0.16.27 in a rehearsal on a restored copy.
  # The relay credentials, the admin account and the migrated accounts are not here: they carry secrets and are applied once at cutover.
  plan = [
    {
      "@type" = "upsert";
      object = "NetworkListener";
      matchOn = [ "name" ];
      value = {
        smtp = listener "smtp" "0.0.0.0:25" "smtp" true false;
        submission = listener "submission" "0.0.0.0:587" "smtp" true false;
        submissions = listener "submissions" "0.0.0.0:465" "smtp" true true;
        imaps = listener "imaps" "0.0.0.0:993" "imap" true true;
        http = listener "http" "127.0.0.1:8080" "http" false false;
      };
    }
    {
      # The official migration script does not carry the 0.15 catch-all address (@hydroakri.cc) over; without it any
      # recipient other than me@ is rejected with 550.
      "@type" = "upsert";
      object = "Domain";
      matchOn = [ "name" ];
      value.hydroakri = {
        name = "hydroakri.cc";
        catchAllAddress = "me@hydroakri.cc";
      };
    }
    {
      "@type" = "create"; # Certificate has no natural key, so this is not idempotent: apply once
      object = "Certificate";
      value.default = {
        certificate = {
          "@type" = "File";
          filePath = "${acmeDir}/fullchain.pem";
        };
        privateKey = {
          "@type" = "File";
          filePath = "${acmeDir}/key.pem";
        };
      };
    }
    {
      "@type" = "upsert";
      object = "MtaRoute";
      matchOn = [ "name" ];
      value.oci = {
        "@type" = "Relay";
        name = "oci-email-delivery";
        address = "smtp.email.ap-singapore-2.oci.oraclecloud.com";
        port = 587;
        protocol = "smtp";
        implicitTls = false;
        allowInvalidCerts = false;
      };
    }
    {
      "@type" = "update";
      object = "MtaOutboundStrategy";
      value.route = {
        match."0" = {
          "if" = "is_local_domain(rcpt_domain)";
          "then" = "'local'";
        };
        "else" = "'oci-email-delivery'";
      };
    }
  ];
  planFile = pkgs.writeText "stalwart-plan.ndjson" (
    lib.concatMapStringsSep "\n" builtins.toJSON plan + "\n"
  );
in
{
  environment.etc."stalwart/plan.ndjson".source = planFile;
  environment.systemPackages = [
    pkgs.stalwart-cli
    (pkgs.writeShellApplication {
      name = "stalwart-cutover-secrets";
      runtimeInputs = [ pkgs.jq ];
      text = builtins.readFile ./stalwart-cutover-secrets.sh;
    })
  ];

  users.groups.${identifier} = { };
  users.users.${identifier} = {
    isSystemUser = true;
    group = identifier;
    extraGroups = [ "acme" ]; # reads the existing *.hydroakri.cc certificate, no separate ACME client
  };
  systemd.tmpfiles.rules = [ "d ${dataDir} - ${identifier} ${identifier} - -" ];

  networking.firewall.allowedTCPPorts = [
    25
    465
    587
    993
  ];

  systemd.services.stalwart = {
    description = "Stalwart Server";
    wantedBy = lib.optional autostart "multi-user.target";
    after = [
      "local-fs.target"
      "network.target"
    ];
    unitConfig.ConditionPathExists = [ "${configFile}" ];
    serviceConfig = {
      Type = "simple";
      LimitNOFILE = 65536;
      KillMode = "process";
      KillSignal = "SIGINT";
      Restart = "on-failure";
      RestartSec = 5;
      SyslogIdentifier = identifier;
      ExecStartPre = "${lib.getExe' pkgs.coreutils "mkdir"} -p ${dataDir}/db";
      ExecStart = "${lib.getExe stalwart} --config=${configFile}";
      # 0.16 links unprefixed jemalloc, which crashes under the global hardened_malloc preload; this unit only sees an empty preload file.
      BindReadOnlyPaths = [ "/dev/null:/etc/ld-nix.so.preload" ];

      ReadWritePaths = [ dataDir ];
      CacheDirectory = identifier;
      StateDirectory = identifier;
      User = identifier;
      Group = identifier;

      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];

      DeviceAllow = [ "" ];
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      PrivateDevices = true;
      PrivateUsers = false; # incompatible with CAP_NET_BIND_SERVICE
      ProcSubset = "pid";
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectProc = "invisible";
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
      ];
      UMask = "0077";
    };
  };
}
