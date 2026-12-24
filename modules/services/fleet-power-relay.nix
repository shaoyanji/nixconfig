{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.fleetPowerRelay;

  inv = config.fleet.inventory.hosts;

  table = lib.filterAttrs (_: h: h.status == "active" && h.network.mac != "" && h.network.lan_ip != "" && h.network.power_policy != "deny") inv;

  entries = lib.concatStringsSep "\n" (lib.mapAttrsToList (name: h: "    " + ''${lib.escapeShellArg name}: {"mac": "${h.network.mac}", "ip": "${h.network.lan_ip}", "policy": "${h.network.power_policy}"},'') table);

  helper =
    pkgs.writers.writePython3Bin "fleet-power-helper" {
      flakeIgnore = ["E501" "E302" "E305" "E203" "W503"];
    } ''
      import json
      import os
      import re
      import shlex
      import socket
      import subprocess
      import sys

      HOSTS = {
      ${entries}
      }

      def emit(doc, code=0):
          json.dump(doc, sys.stdout)
          sys.stdout.write("\n")
          sys.exit(code)

      def fail(msg):
          emit({"ok": False, "error": msg}, 2)

      if len(sys.argv) > 1:
          argv = sys.argv[1:]
      else:
          try:
              argv = shlex.split(os.environ.get("SSH_ORIGINAL_COMMAND", ""))
          except ValueError:
              fail("invalid SSH_ORIGINAL_COMMAND")
      if len(argv) != 2:
          fail("usage: fleet-power-helper wake|probe|guards|shutdown <host>")
      cmd, host = argv
      if not re.match(r"^[a-z0-9-]+$", cmd) or not re.match(r"^[a-z0-9-]+$", host):
          fail("invalid command or host (allowed: ^[a-z0-9-]+$)")
      if cmd not in ("wake", "probe", "guards", "shutdown"):
          fail("usage: fleet-power-helper wake|probe|guards|shutdown <host>")
      if host not in HOSTS:
          fail("host %r is not in the compiled allowlist" % host)
      h = HOSTS[host]
      if cmd in ("wake", "shutdown") and h["policy"] == "deny":
          fail("%s: inventory power_policy is deny" % host)

      def ssh(ip, remote):
          argv = [
              "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6",
              "-o", "StrictHostKeyChecking=accept-new", "devji@" + ip, remote,
          ]
          return subprocess.run(argv, capture_output=True, text=True, timeout=30)

      def wake():
          mac = bytes.fromhex(h["mac"].replace(":", ""))
          magic = b"\xff" * 6 + mac * 16
          bcast = h["ip"].rsplit(".", 1)[0] + ".255"
          sent = 0
          for port in (9, 7):
              s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
              s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
              for dest in (bcast, "255.255.255.255"):
                  try:
                      s.sendto(magic, (dest, port))
                      sent += 1
                  except OSError:
                      pass
              s.close()
          return {"ok": sent > 0, "sent": sent, "mac": h["mac"], "broadcast": bcast, "host": host}

      def probe():
          try:
              with socket.create_connection((h["ip"], 22), timeout=4):
                  reachable = True
          except OSError:
              reachable = False
          return {"ok": True, "reachable": reachable, "ip": h["ip"], "host": host}

      EISEN_QUERY = (
          "for u in sunshine.service gamescope-session.service steam.service strata.service; do "
          "printf '%s=%s\n' \"$u\" \"$(systemctl is-active $u 2>/dev/null || true)\"; done; "
          "printf 'ssh_sessions=%s\n' \"$(who 2>/dev/null | wc -l)\"; "
          "printf 'load1=%s\n' \"$(cut -d' ' -f1 /proc/loadavg)\""
      )

      def guards():
          g = []
          if host == "eisen":
              r = ssh(h["ip"], EISEN_QUERY)
              if r.returncode != 0:
                  fail("guards: eisen unreachable over ssh (%s)" % (r.stderr.strip()[-120:] or "rc=%d" % r.returncode))
              for line in r.stdout.splitlines():
                  k, _, v = line.partition("=")
                  if k.endswith(".service") and v.strip() == "active":
                      g.append("service:" + k)
                  elif k == "ssh_sessions":
                      try:
                          if int(v.strip() or "0") > 0:
                              g.append("ssh-sessions:" + v.strip())
                      except ValueError:
                          pass
                  elif k == "load1":
                      try:
                          if float(v.strip() or "0") > 4.0:
                              g.append("load1:" + v.strip())
                      except ValueError:
                          pass
          elif host == "burgernas":
              for unit in ("restic-backups-frieren-burgernas.service", "restic-backups-lumi-offsite.service"):
                  r = subprocess.run(["systemctl", "is-active", unit], capture_output=True, text=True, timeout=10)
                  if r.stdout.strip() == "active":
                      g.append("restic-active:" + unit)
          return {"ok": True, "host": host, "active_guards": g}

      def shutdown():
          if host == "burgernas":
              r = ssh(h["ip"], "sudo /usr/syno/sbin/synopoweroff || sudo /sbin/poweroff")
          else:
              r = ssh(h["ip"], "sudo systemctl poweroff")
          return {"ok": r.returncode == 0, "host": host, "rc": r.returncode, "stderr": r.stderr.strip()[-200:]}

      emit({"wake": wake, "probe": probe, "guards": guards, "shutdown": shutdown}[cmd]())
    '';
in {
  options.services.fleetPowerRelay = {
    enable = lib.mkEnableOption "the LAN power relay for fleet-mcp (fleet_wake / fleet_shutdown)";
    user = lib.mkOption {
      type = lib.types.str;
      default = "devji";
      description = "The user whose authorized_keys carries the restricted relay key and who owns the LAN ssh trust. The helper runs as this user; it needs no root.";
    };
    authorizedKey = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Public key allowed to run the helper via command=\"<helper>\",restrict (private half stays on delphi at ~/.config/fleet-mcp/power_key).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [helper];

    users.users.${cfg.user}.openssh.authorizedKeys.keys = lib.mkIf (cfg.authorizedKey != "") [
      ''command="${helper}/bin/fleet-power-helper",restrict ${cfg.authorizedKey}''
    ];
  };
}
