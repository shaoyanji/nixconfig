# iventoy — PXE boot server for the /Volumes/data/isos collection.
{
  pkgs,
  lib,
  ...
}: let
  inherit (pkgs) iventoy;

  # Refresh program files from the store on every start while preserving the
  # runtime state (data/ holds the persisted web-UI config; log/ is history).
  # The ISO dir is a symlink — upstream-recommended so ISOs are never
  # duplicated and the collection stays on the data drive.
  syncScript = pkgs.writeShellScript "iventoy-sync" ''
    set -euo pipefail
    SRC=${iventoy}/share/iventoy
    DST=/srv/iventoy

    mkdir -p "$DST"
    for d in lib user doc; do
      rm -rf "$DST/$d"
      cp -a "$SRC/$d" "$DST/"
    done
    install -m 0755 "$SRC/iventoy.sh" "$DST/iventoy.sh"

    if [ ! -e "$DST/data/iventoy.dat" ] || ! ${pkgs.diffutils}/bin/cmp -s "$SRC/version.txt" "$DST/version.txt"; then
      cp -a "$SRC/data" "$SRC/driver" "$DST/"
      install -m 0644 "$SRC/version.txt" "$DST/version.txt"
    fi
    # iventoy writes runtime state into data/ (config changes, a fallback
    # sysfs tree) and hard-requires a writable log/ dir — it exits 255
    # silently when it cannot open log/log.txt.
    chmod -R u+w "$DST/data" || true
    mkdir -p "$DST/log/client" "$DST/repo"
    if [ ! -e "$DST/iso" ]; then
      ln -s /Volumes/data/isos "$DST/iso"
    fi
  '';
in {
  systemd.services.iventoy = {
    description = "iVentoy PXE boot server (ProxyDHCP for /Volumes/data/isos)";
    after = ["network.target"];
    wantedBy = ["multi-user.target"];

    environment = {
      # Bundled libs resolve transitive deps (libglib -> bundled libiconv).
      LD_LIBRARY_PATH = "${iventoy}/share/iventoy/lib/lin64";
    };

    # iventoy.sh start daemonizes and exits; -R replays the saved PXE config
    # (no-op until the one-time web-UI setup above has been done).
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      WorkingDirectory = "/srv/iventoy";
      ExecStart = "${pkgs.bash}/bin/bash /srv/iventoy/iventoy.sh -R start";
      ExecStop = "${pkgs.bash}/bin/bash /srv/iventoy/iventoy.sh stop";
      ExecStartPre = syncScript;

      # The unpatched iventoy binary expects /lib64/ld-linux-x86-64.so.2
      # (NixOS ships a non-functional stub there). Bind the real glibc lib64
      # over it in this unit's private mount namespace only.
      BindReadOnlyPaths = [
        "${pkgs.stdenv.cc.libc}/lib64:/lib64"
      ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/iventoy 0755 root root -"
  ];

  networking.firewall.allowedUDPPorts = [
    67 # DHCP proxy (ProxyNet mode)
    69 # TFTP
    4011 # ProxyDHCP
  ];
  networking.firewall.allowedTCPPorts = [
    16000 # PXE HTTP streaming
    26000 # Web management UI
  ];
}
