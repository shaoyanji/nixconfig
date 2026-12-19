{
  config,
  pkgs,
  ...
}: let
  # The LAN identity used to live only in an imperative NetworkManager profile
  # nothing declared, and the resolver depends on it. Why:
  # .agents/deploy/hosts/frieren.md §"LAN identity is declared, not imperative".
  lanProfile = {
    connection = {
      id = "frieren-lan";
      uuid = "6f1c9a52-8d3e-4a71-9c0b-2f7d5e14a903";
      type = "ethernet";
      interface-name = "enp1s0";
      autoconnect = "true";
      autoconnect-priority = "100";
    };
    ipv4 = {
      method = "manual";
      address1 = "192.168.3.25/24";
      gateway = "192.168.3.1";
      route-metric = "300";
      dns-search = "~lan;~frieren.lan;";
    };
    ipv6 = {
      method = "auto";
      addr-gen-mode = "default";
      route-metric = "300";
    };
  };

  wifiProfile = {
    connection = {
      id = "Obi LAN Kenobi";
      uuid = "007607d0-338b-4c72-a91c-5d7af6e4447e";
      type = "wifi";
      interface-name = "wlp2s0";
      autoconnect = "true";
      autoconnect-priority = "10";
    };
    wifi = {
      ssid = "$WIFI_SSID";
      mode = "infrastructure";
    };
    wifi-security = {
      key-mgmt = "wpa-psk";
      psk = "$WIFI_PSK";
    };
    ipv4 = {
      method = "manual";
      address1 = "192.168.3.98/24";
      gateway = "192.168.3.1";
      route-metric = "600";
    };
    ipv6 = {
      method = "auto";
      addr-gen-mode = "default";
      route-metric = "600";
    };
  };
in {
  # --- Networking tools ---
  environment.systemPackages = with pkgs; [
    # docker — hosts/frieren/networking.nix (disabled; re-enable with the block below)
    # docker  # hosts/frieren/networking.nix
    ethtool
    networkd-dispatcher
  ];

  # virtualisation.docker = { enable = true; storageDriver = "btrfs";  # hosts/frieren/networking.nix
  #   rootless = { enable = true; setSocketVariable = true; }; };  # hosts/frieren/networking.nix

  # --- Static LAN profiles, owned by Nix ---
  networking.networkmanager.ensureProfiles = {
    environmentFiles = [config.sops.templates."network-manager.env".path];
    profiles = {
      lan = lanProfile;
      wifi = wifiProfile;
    };
  };

  sops.secrets."wifi-ssid" = {key = "gokrazy/gok/wifi_ssid";};
  sops.secrets."wifi-psk" = {key = "gokrazy/gok/wifi_psk";};
  sops.templates."network-manager.env".content = ''
    WIFI_SSID=${config.sops.placeholder."wifi-ssid"}
    WIFI_PSK=${config.sops.placeholder."wifi-psk"}
  '';

  networking.networkmanager.settings."connection-wifi-wlp2s0" = {
    match-device = "interface-name:wlp2s0";
    "wifi.cloned-mac-address" = "stable";
  };

  # --- Stirling PDF: MOVED to delphi (2026-10-21) ---
  # It is stateless, so it was the one service worth moving off this host while
  # paperless and immich stay where their data and their users are. It now runs
  # on delphi behind `tailscale serve` (port 8445) — see
  # `.agents/deploy/hosts/delphi.md`, and AGENTS.nix `open-frieren-offload`.
  # Nothing here listens on 7351 any more, and the firewall does not open it.

  # --- Inbound LAN Failover (enp1s0 -> wlp2s0) ---
  # If the primary wired link drops, float 192.168.3.25 to Wi-Fi with gratuitous ARP,
  # and drop the Wi-Fi copy of any leased VRRP VIP: keepalived owns .50 on enp1s0.
  networking.networkmanager.dispatcherScripts = [
    {
      type = "basic";
      source = pkgs.writeShellScript "lan-failover" ''
        IFACE="''$1"
        ACTION="''$2"
        IP=${pkgs.iproute2}/bin/ip

        log() {
          echo "[lan-failover] ''$2" | ${pkgs.systemd}/bin/systemd-cat -t lan-failover -p "''$1"
        }

        holds() {
          for word in $($IP -4 -o addr show dev "''$1"); do
            case "''$word" in "''$2"/*) return 0 ;; esac
          done
          return 1
        }

        promote() {
          log warning "enp1s0 does not hold 192.168.3.25; promoting it to wlp2s0"
          $IP addr add 192.168.3.25/24 dev wlp2s0 label wlp2s0:vip 2>/dev/null || true
          $IP route add default via 192.168.3.1 dev wlp2s0 metric 600 2>/dev/null || true
          ${pkgs.iputils}/bin/arping -c 3 -U -I wlp2s0 192.168.3.25 2>/dev/null || true
        }

        demote() {
          log notice "enp1s0 is up; restoring 192.168.3.25 to enp1s0"
          $IP addr del 192.168.3.25/24 dev wlp2s0 2>/dev/null || true
          $IP route del default via 192.168.3.1 dev wlp2s0 metric 600 2>/dev/null || true
          ${pkgs.iputils}/bin/arping -c 3 -U -I enp1s0 192.168.3.25 2>/dev/null || true
        }

        # The router can lease the VRRP VIP to the Wi-Fi link. Keepalived owns that
        # address on enp1s0, and a second copy means both answer ARP for it, so the
        # peer can never take it cleanly: the lease is the owner to drop, not the
        # VIP. Re-run on every lease change so a renewal cannot re-add it.
        scrub_vip() {
          for word in $($IP -4 -o addr show dev wlp2s0); do
            case "''$word" in
              192.168.3.50/*)
                $IP addr del "''$word" dev wlp2s0 || true
                $IP route del default via 192.168.3.1 dev wlp2s0 2>/dev/null || true
                log warning "removed leased VIP ''$word from wlp2s0; keepalived owns 192.168.3.50"
                ;;
            esac
          done
        }

        if [ "''$IFACE" = "wlp2s0" ]; then
          case "''$ACTION" in
            up|dhcp4-change)
              for attempt in 0 1 2 3 4; do
                [ "''$attempt" -eq 0 ] || sleep 1
                scrub_vip
              done
              # Boot with the wired link already down never sees a transition.
              if ! holds enp1s0 192.168.3.25; then promote; fi
              ;;
          esac
          exit 0
        fi

        # Only react to link transitions on the primary wired interface (enp1s0)
        [ "''$IFACE" = "enp1s0" ] || exit 0

        case "''$ACTION" in
          down|pre-down) promote ;;
          up) demote ;;
        esac
      '';
    }
  ];
}
