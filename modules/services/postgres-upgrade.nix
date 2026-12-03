# Sequence, pins and tooling: docs/ops/postgres-19-upgrade-plan.md · script upgrade-pg-cluster · option services.postgresqlUpgrade
{
  config,
  lib,
  pkgs,
  ...
}: let
  pg = config.services.postgresql;
  cfg = config.services.postgresqlUpgrade;

  targetBase =
    if pg.enableJIT
    then cfg.targetPackage.withJIT
    else cfg.targetPackage;
  newPostgres = targetBase.withPackages pg.extensions;

  # pg_upgrade loads every library the running cluster references while it
  # checks the new one, and vchord refuses to be loaded on demand — it must be
  # preloaded. NixOS only rewrites the new cluster's postgresql.conf on
  # activation, which happens after the pin flip, so the script has to carry the
  # setting into the cluster that pg_upgrade's check reads. Without this the
  # check fails after initdb: "could not load library vchord: ERROR: vchord must
  # be loaded via shared_preload_libraries" (measured on frieren 2026-12-03).
  preloadLibs = let
    s = pg.settings.shared_preload_libraries or [];
  in
    if builtins.isList s
    then lib.concatStringsSep "," s
    else toString s;

  upgradeScript = pkgs.writeScriptBin "upgrade-pg-cluster" ''
    set -euo pipefail

    if [ "$(id -u)" -ne 0 ]; then
      echo "upgrade-pg-cluster: run as root" >&2
      exit 2
    fi

    NEWDATA="/var/lib/postgresql/${newPostgres.psqlSchema}"
    NEWBIN="${newPostgres}/bin"
    OLDDATA="${pg.dataDir}"
    OLDBIN="${pg.finalPackage}/bin"

    echo "old cluster: $OLDDATA (running ${pg.finalPackage.version})"
    echo "new cluster: $NEWDATA (${newPostgres.version})"

    # --- preflight: refuse every shape that ends in a broken or half migration ---
    [ -f "$OLDDATA/PG_VERSION" ] || {
      echo "no old cluster at $OLDDATA — is postgres even migrated off the default?" >&2
      exit 2
    }
    [ ! -e "$NEWDATA" ] || {
      echo "$NEWDATA already exists — either the migration ran already or a stale" >&2
      echo "half-cluster is in the way. Inspect it by hand; this script never clobbers." >&2
      exit 2
    }
    systemctl is-active postgresql >/dev/null 2>&1 || {
      echo "postgresql is not active — the dump chain cannot be verified fresh;" >&2
      echo "refusing to migrate a cluster whose last backup state is unknown." >&2
      exit 2
    }
    need_kb=$(du -sk "$OLDDATA" | cut -f1)
    avail_kb=$(df -k /var/lib/postgresql | tail -1 | awk '{print $4}')
    if [ "$avail_kb" -lt "$need_kb" ]; then
      echo "free space $((avail_kb / 1024)) MiB < old cluster $((need_kb / 1024)) MiB — copy mode needs" >&2
      echo "a full second copy. Free disk first, or pass --link and accept its coupling." >&2
      exit 2
    fi

    echo "stopping postgresql — consumers degrade until the rebuild flips the pin"
    systemctl stop postgresql

    install -d -m 0700 -o postgres -g postgres "$NEWDATA"
    cd "$NEWDATA"
    sudo -u postgres "$NEWBIN/initdb" -D "$NEWDATA" ${lib.escapeShellArgs pg.initdbArgs}

    # initdb wrote a default conf, so the library pg_upgrade's check needs is
    # absent until the pin flips and NixOS rewrites the file.
    if [ -n "${preloadLibs}" ]; then
      printf '\n# carried by upgrade-pg-cluster — see modules/services/postgres-upgrade.nix\nshared_preload_libraries = %s\n' "'${preloadLibs}'" >> "$NEWDATA/postgresql.conf"
    fi

    # Copy mode by default: --link couples the old and new clusters' files, so a
    # corrupt migration takes the only good copy with it. The fleet's clusters
    # are hundreds of MiB, not hundreds of GiB — the copy is minutes and the old
    # cluster stays a clean rollback. --link may still be passed through "$@"
    # on a host where the size math is different; pg_upgrade dedupes flags by
    # taking the last one.
    sudo -u postgres "$NEWBIN/pg_upgrade" \
      --old-datadir "$OLDDATA" --new-datadir "$NEWDATA" \
      --old-bindir "$OLDBIN" --new-bindir "$NEWBIN" \
      --jobs 4 "$@"

    cat <<EOF2

    pg_upgrade finished. The migration is NOT live yet — the service still points
    at the old package. In order:

    1. flip services.postgresql.package to the target in the host config,
       push, and rebuild the host — the new cluster starts against $NEWDATA
    2. sudo -u postgres $NEWBIN/vacuumdb --all --analyze-in-stages
    3. verify every consumer database and the services behind them
    4. only when the new generation is proven: remove $OLDDATA

    EOF2
  '';
in {
  options.services.postgresqlUpgrade = {
    enable = lib.mkEnableOption "the postgres major-version upgrade script";
    targetPackage = lib.mkOption {
      type = lib.types.package;
      example = lib.literalExpression "pkgs.postgresql_19";
      description = ''
        The postgres major this host migrates to. Declared ahead of time so the
        upgrade script exists on the host before the pin flips; the script
        refuses shapes that would clobber or half-migrate, and the pin flip is
        a separate deliberate commit after pg_upgrade has run.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && pg.enable) {
    assertions = [
      {
        assertion = cfg.targetPackage.psqlSchema != pg.package.psqlSchema;
        message = ''
          postgresqlUpgrade.targetPackage is the same major as the running
          cluster (${pg.package.psqlSchema}) — there is nothing to migrate to.
        '';
      }
    ];
    environment.systemPackages = [upgradeScript];
  };
}
