# 小体积、但没有上游可以重建的状态：headscale 节点/用户与 noise 私钥、ntfy 用户与 ACL、Uptime Kuma 监控项、Miniflux 订阅。
# 还原步骤见 README 第 6 节。
{
  config,
  lib,
  pkgs,
  ...
}:
let
  sqlite = "${pkgs.sqlite}/bin/sqlite3";
  sqliteDatabases =
    lib.optionalAttrs config.services.headscale.enable {
      headscale = config.services.headscale.settings.database.sqlite.path;
    }
    // lib.optionalAttrs config.services.ntfy-sh.enable {
      ntfy = config.services.ntfy-sh.settings.auth-file;
    }
    // lib.optionalAttrs config.services.uptime-kuma.enable {
      uptime-kuma = "/var/lib/uptime-kuma/kuma.db";
    };
in
{
  sops.templates."state-backup.env".content = ''
    AWS_ACCESS_KEY_ID=${config.sops.placeholder.r2_access_key_id}
    AWS_SECRET_ACCESS_KEY=${config.sops.placeholder.r2_secret_access_key}
    RESTIC_REPOSITORY=s3:${config.sops.placeholder.r2_endpoint}/${config.sops.placeholder.r2_bucket}/state-backup
  '';

  systemd.services = {
    # .backup 走 SQLite 的在线备份 API，服务不用停；直接复制 WAL 模式的 .db 文件会丢掉还没 checkpoint 的写入
    backup-sqlite-state = {
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = "sqlite-state-backup";
        StateDirectoryMode = "0700";
        UMask = "0077";
        PrivateNetwork = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "full";
        NoNewPrivileges = true;
      };
      script = ''
        failed=0
        snapshot() {
          local new="$STATE_DIRECTORY/$1.db.new"
          if ${sqlite} -readonly "$2" ".timeout 30000" ".backup $new" &&
            [ "$(${sqlite} "$new" 'PRAGMA integrity_check')" = ok ]; then
            mv "$new" "$STATE_DIRECTORY/$1.db"
          else
            echo "$1: snapshot of $2 failed, keeping the previous one" >&2
            failed=1
          fi
        }
        ${lib.concatLines (lib.mapAttrsToList (name: path: "snapshot ${name} ${path}") sqliteDatabases)}
        exit "$failed"
      '';
    };

    backup-miniflux-db = {
      after = [ "postgresql.service" ];
      requires = [ "postgresql.service" ];
      serviceConfig = {
        Type = "oneshot";
        User = "postgres";
        StateDirectory = "miniflux-db-backup";
        StateDirectoryMode = "0700";
        UMask = "0077";
      };
      script = ''
        ${config.services.postgresql.package}/bin/pg_dump miniflux > "$STATE_DIRECTORY/miniflux.sql.new"
        mv "$STATE_DIRECTORY/miniflux.sql.new" "$STATE_DIRECTORY/miniflux.sql"
      '';
    };
  };

  services.restic.backups.state = {
    # || true：一个库导不出来时其余的照常备份，它自己停在上一份快照，失败的 unit 留在 systemctl --failed 里
    backupPrepareCommand = "systemctl start backup-sqlite-state.service backup-miniflux-db.service || true";
    paths = [
      "/var/lib/sqlite-state-backup"
      "/var/lib/miniflux-db-backup"
      config.services.headscale.settings.noise.private_key_path
    ];
    exclude = [ "*.new" ];
    environmentFile = config.sops.templates."state-backup.env".path;
    # 与 synapse 仓库共用密码；每个 restic 仓库各有自己的主密钥，密码只用来解锁它
    passwordFile = config.sops.secrets.restic_synapse_password.path;
    initialize = true;
    timerConfig = {
      OnCalendar = "06:30";
      Persistent = true;
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
  };
}
