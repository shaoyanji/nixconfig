# BurgerNAS cold vault (Synology DS220j) as an automount: `retry=0` plus a mount
# timeout, so a probe of a powered-off peer fails in seconds instead of holding
# systemd for 90 s. Options and measurements: docs/nix-patterns.md (sleeping peer).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.profiles.burgernas-client;
  sshTarget = "${cfg.user}@${cfg.host}";
in {
  options.profiles.burgernas-client = {
    enable = lib.mkEnableOption "the BurgerNAS cold-vault export as an automount";

    host = lib.mkOption {
      type = lib.types.str;
      default = "192.168.3.92";
      description = "BurgerNAS LAN address. An automount's `What=` is fixed, so this cannot be a tailnet name.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "devji";
      description = ''
        SSH user for the readiness probe and the sftp transport. Kept apart from
        `host`: the NFS `device` and the WoL broadcast are built from the bare
        address, and a user in either would break both.
      '';
    };

    export = lib.mkOption {
      type = lib.types.str;
      default = "/volume1/peachcable";
      description = "Exported path on the NAS. It exports nothing else (see the burgernas skill).";
    };

    mountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/burgernas/peachcable";
      description = "Where the export appears. Parent directories are created by tmpfiles.";
    };

    idleTimeout = lib.mkOption {
      type = lib.types.str;
      default = "10min";
      description = "Unmount after this long without access, so the NAS can go back to sleep.";
    };

    wakeMac = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "90:09:D0:06:C1:EE";
      description = ''
        MAC to wake with WoL, or null to send no packet. The default is this
        profile's own device: it is normally powered off, so a 02:30 job wakes it
        instead of trusting the DSM 03:25 self-wake.
      '';
    };

    sshKey = lib.mkOption {
      type = lib.types.str;
      default = "/root/.ssh/id_ed25519";
      description = "Key for the readiness probe and the sftp transport.";
    };

    sftpServer = lib.mkOption {
      type = lib.types.str;
      default = "/usr/local/bin/sftp-server";
      description = ''
        Remote sftp-server binary the transport execs. It lives on a volume, so it
        is absent until `/volume1` mounts: auth alone is not a usable channel.
      '';
    };

    sftpCommand = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "`sftp.command` for restic's sftp backend: ssh, then `sftpServer` on the NAS.";
    };

    readyScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = ''
        Bounded wait for a usable vault — WoL, port 22, publickey auth, then
        `sftpServer` answering. A scheduler runs it before its first restic call.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    fileSystems.${cfg.mountPoint} = {
      device = "${cfg.host}:${cfg.export}";
      fsType = "nfs4";
      options = [
        # DSM's kernel has no NFSv4.2 (it answers "Protocol not supported"), so
        # 4.1 is pinned rather than negotiated.
        "vers=4.1"
        # `soft` + short data-path retries: a read against a NAS that vanished
        # mid-transfer returns an error instead of hanging the caller for minutes.
        "soft"
        "timeo=100"
        "retrans=2"
        # The two options this profile exists for — see the header.
        "retry=0"
        "x-systemd.mount-timeout=10s"
        # Nothing mounts at boot, and a dead NAS never blocks the boot either.
        "noauto"
        "nofail"
        "_netdev"
      ];
    };

    # `x-systemd.mount-timeout` bounds the mount(8) call, not the unit: on
    # 2026-10-28 `mnt-burgernas-peachcable.mount` sat in `activating` for 30 min
    # 1.47 s before failing. The timeout is declared on the unit itself.
    # Note: in a mount unit, timeouts belong in `[Mount]` (mountConfig), not `[Unit]`.
    systemd.mounts = [
      {
        what = "${cfg.host}:${cfg.export}";
        where = cfg.mountPoint;
        overrideStrategy = "asDropin";
        mountConfig = {
          TimeoutSec = "10s";
        };
      }
    ];

    # NixOS does not translate `x-systemd.automount` in fileSystems options into an
    # automount unit (tasks/filesystems.nix only reads autoResize/autoFormat), so the
    # unit is declared here: nothing mounts at boot, and the first access wakes the
    # NAS instead of blocking local-fs.target behind it.
    systemd.automounts = [
      {
        where = cfg.mountPoint;
        wantedBy = ["multi-user.target"];
        automountConfig.TimeoutIdleSec = cfg.idleTimeout;
      }
    ];

    systemd.tmpfiles.rules = [
      "d ${dirOf cfg.mountPoint} 0755 root root -"
    ];

    profiles.burgernas-client.sftpCommand = pkgs.writeShellScript "burgernas-sftp" ''
      exec ${pkgs.openssh}/bin/ssh -i ${lib.escapeShellArg cfg.sshKey} \
        -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
        ${sshTarget} ${lib.escapeShellArg cfg.sftpServer} "$@"
    '';

    profiles.burgernas-client.readyScript = pkgs.writeShellScript "burgernas-ready" ''
      set -u
      NAS=${lib.escapeShellArg cfg.host}
      TARGET=${lib.escapeShellArg sshTarget}
      KEY=${lib.escapeShellArg cfg.sshKey}
      SFTP_SERVER=${lib.escapeShellArg cfg.sftpServer}
      SSH="${pkgs.openssh}/bin/ssh -i $KEY -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5"

      port_open() {
        ${pkgs.coreutils}/bin/timeout 3 ${pkgs.bash}/bin/bash -c "cat < /dev/null > /dev/tcp/$NAS/22" 2>/dev/null
      }

      # DSM answers `devji` only: an ssh with no user tries root and is refused,
      # which reads as "auth never ready". The timeout keeps a stalled sshd a
      # retry rather than a hang.
      auth_ok() {
        ${pkgs.coreutils}/bin/timeout 10 $SSH $TARGET true 2>/dev/null
      }

      # docs/ops/frieren-system-audit.md — auth passed, the binary was absent.
      sftp_ok() {
        ${pkgs.coreutils}/bin/timeout 15 $SSH $TARGET "test -x $SFTP_SERVER" 2>/dev/null
      }

      wait_for() {
        what=$1
        tries=$2
        interval=$3
        probe=$4
        i=0
        while [ "$i" -lt "$tries" ]; do
          i=$((i + 1))
          if "$probe"; then
            echo "burgernas: $what after $((i * interval))s."
            return 0
          fi
          ${pkgs.coreutils}/bin/sleep "$interval"
        done
        echo "burgernas: $what never happened in $((tries * interval))s." >&2
        return 1
      }

      ${lib.optionalString (cfg.wakeMac != null) ''
        ${pkgs.wakeonlan}/bin/wakeonlan -i ${lib.concatStringsSep "." (lib.init (lib.splitString "." cfg.host) ++ ["255"])} ${cfg.wakeMac} 2>/dev/null \
          || ${pkgs.wakeonlan}/bin/wakeonlan ${cfg.wakeMac} 2>/dev/null \
          || echo "burgernas: WoL send failed; waiting anyway" >&2
      ''}

      wait_for "SSH port 22 open" 150 2 port_open || exit 1
      wait_for "publickey auth on $TARGET" 30 5 auth_ok || exit 1
      wait_for "$SFTP_SERVER present" 30 5 sftp_ok || {
        echo "ERROR: BurgerNAS auths but $SFTP_SERVER never appeared — restic would die at the sftp handshake." >&2
        exit 1
      }
    '';
  };
}
