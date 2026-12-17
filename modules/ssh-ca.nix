# `ssh.ca`: the fleet's SSH user CA, signing and public trust.
{
  config,
  lib,
  pkgs,
  user,
  systemdJobs,
  ...
}:
with lib; let
  cfg = config.ssh.ca;
  caPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMhAN2tuJ4f8kCbCWehJL+fp5VYrTUQpn2ZWK9RC7XM1 SSH User CA @ aristotle 20260706";

  # Timer-driven renewal: signs a fresh 90-day cert for the primary user
  # (devji-only principals — the old alice/root principals came from an
  # unknown one-off signing and are deliberately dropped; root logins use
  # authorized_keys). Weekly cadence keeps it fresh unattended; signing is
  # idempotent (ssh-keygen -s overwrites the cert in place, non-interactive).
  renewSshCert = pkgs.writeShellScriptBin "renew-ssh-cert" ''
    set -euo pipefail
    CA_KEY="$HOME/.ssh/user_ca_key"
    if (( $# > 1 )); then
      echo "Usage: rotate-ssh-cert [client-public-key.pub]" >&2
      exit 2
    fi
    public_key="''${1:-$HOME/.ssh/id_ed25519.pub}"

    if [ ! -f "$CA_KEY" ]; then
      echo "ERROR: CA private key not found at $CA_KEY." >&2
      echo "Run 'sops decrypt' or rebuild with sops-nix first." >&2
      exit 1
    fi
    if [ ! -f "$public_key" ]; then
      echo "ERROR: User public key not found at $public_key" >&2
      exit 1
    fi

    args=(
      -s "$CA_KEY"
      -I "${user.name}@$(${pkgs.coreutils}/bin/cat /etc/hostname 2>/dev/null || echo ''${HOSTNAME:-frieren})-$(date +%Y%m%d)"
      -n "${user.name}"
      -V "+90d"
      --
      "$public_key"
    )
    ${pkgs.openssh}/bin/ssh-keygen "''${args[@]}"
    echo "Certificate signed: ''${public_key%.pub}-cert.pub (valid 90 days)"
  '';
  renewSshCertJob = systemdJobs.mkTimerJob {} {
    description = "Renew the ${user.name} SSH user certificate (90-day validity)";
    unitConfig = {
      # A condition belongs in [Unit]; under [Service] systemd logs
      # "Unknown key 'ConditionUser'" on every daemon-reload.
      ConditionUser = user.name;
    };
    serviceConfig = {
      Type = "oneshot";
      Environment = [
        "HOME=${user.home}"
        "PATH=${pkgs.coreutils}/bin"
      ];
      ExecStart = "${renewSshCert}/bin/renew-ssh-cert";
      StandardOutput = "journal";
      StandardError = "journal";
    };
    timerDescription = "Renew the SSH user certificate weekly";
    onCalendar = "Mon *-*-* 04:30:00";
    randomizedDelaySec = "30m";
  };
in {
  options.ssh.ca = {
    enable = mkEnableOption "SSH CA trust — accept certificates signed by the user CA";

    enableClient = mkEnableOption "SSH client certificate config — use cert automatically";

    enableSigner = mkEnableOption "SSH user certificate signing on a CA host";

    revokedKeysFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = "Path to a revoked keys file for sshd";
    };
  };

  config = mkMerge [
    (mkIf cfg.enable {
      services.openssh.settings = {
        TrustedUserCAKeys = "${pkgs.writeText "trusted-user-ca" caPublicKey}";
        RevokedKeys = mkIf (cfg.revokedKeysFile != null) cfg.revokedKeysFile;
      };
    })

    (mkIf cfg.enableClient {
      programs.ssh.extraConfig = ''
        CertificateFile ~/.ssh/id_ed25519-cert.pub
      '';
    })

    (mkIf cfg.enableSigner {
      assertions = [
        {
          assertion = builtins.elem config.networking.hostName ["frieren" "delphi"];
          message = "Only frieren and delphi may sign fleet SSH user certificates.";
        }
      ];

      environment.systemPackages = with pkgs; [
        renewSshCert
        (writeShellScriptBin "rotate-ssh-cert" ''
          # Manual alias for renew-ssh-cert (kept for muscle memory).
          exec ${renewSshCert}/bin/renew-ssh-cert "$@"
        '')
      ];

      # Unattended renewal (weekly, catches up after downtime via
      # Persistent). Linger must be on for the timer to fire without a
      # login session — devji is lingered on frieren.
      systemd.user.services.renew-ssh-cert = mkIf cfg.enableClient renewSshCertJob.service;

      systemd.user.timers.renew-ssh-cert = mkIf cfg.enableClient renewSshCertJob.timer;
    })
  ];
}
