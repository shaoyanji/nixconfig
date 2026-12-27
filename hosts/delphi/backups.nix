# docs/email-archive.md#backup
{
  self,
  pkgs,
  ...
}: {
  imports = [
    self.modules."services.postgres-backup-drill"
    self.modules."services.postgres-upgrade"
  ];

  # Pin and migration sequence: docs/ops/postgres-19-upgrade-plan.md
  services.postgresql.package = pkgs.postgresql_19;
  # The upgrade script retires with the migration: it refuses the running major; /var/lib/postgresql/19 is live.

  # release-19: parallel index vacuum is the only opt-in — postgresql.org/docs/current/release-19.html
  services.postgresql.settings.autovacuum_max_parallel_workers = 2;

  services.postgresqlBackup = {
    enable = true;
    databases = ["email_archive" "umami" "miniflux" "bountystash"];
    location = "/var/backup/postgresql";
    startAt = "*-*-* 02:00:00"; # first in the 02:00-02:20 producer window — the 02:15 offload push carries these dumps
  };

  services.offloadBridge.sets.delphi-postgres.path = "/var/backup/postgresql";

  # 241 messages carry a 25 MB tree; Drive, the copy it was promised, never ran.
  services.offloadBridge.sets.email-attachments.path = "/var/lib/npgsqlrest/attachments";

  services.postgresBackupDrill = {
    enable = true;
    backupDir = "/var/backup/postgresql";
    databases = ["email_archive" "umami" "miniflux"];
    assertMinimumTables = 14;
    schedule = "Sun *-*-* 05:00:00";
  };
}
