# stark — Dell Inspiron 24 3477 All-in-One Dux (DMS on niri) desktop with Steam.
{
  config,
  self,
  pkgs,
  user,
  ...
}: let
  wifiProfile = {
    connection = {
      id = "Obi LAN Kenobi";
      uuid = "c51367c5-20df-4a81-8d79-bc9ede3fb118";
      type = "wifi";
      interface-name = "wlp3s0";
      autoconnect = "true";
      autoconnect-priority = "100";
    };
    wifi = {
      ssid = "$WIFI_SSID";
      mode = "infrastructure";
      bssid = "D8:A4:91:F2:4C:9C";
    };
    wifi-security = {
      key-mgmt = "wpa-psk";
      psk = "$WIFI_PSK";
    };
    ipv4.method = "auto";
    ipv6 = {
      method = "auto";
      addr-gen-mode = "default";
    };
  };
in {
  imports = [
    ./hardware-configuration.nix
    ./nvidia-mx110.nix
    self.modules."profiles.steam"
    self.modules."profiles.base-desktop-environment"
    self.modules."profiles.base-node"
    self.modules."profiles.dns-client"
    self.modules."services.fleet-sentinel"
    self.modules."profiles.sentinel-push"
  ];

  # --- Desktop: Dux (DMS on niri, greetd) ---
  # The xs-notify toaster was rewritten to a Telegram lane on delphi
  # (ea0e6766): this host's toast flag went with it.
  #
  # Boot lands in niri with DMS; the DMS greeter is the fallback after the
  # session exits. Steam is a Dux app, and `deck-session-switch gamescope`
  # still hands it the gamescope session on demand — no kiosk autologin.
  services.displayManager.autoLogin = {
    enable = true;
    user = user.name;
  };
  services.displayManager.defaultSession = "niri";

  ssh.ca.enableClient = false;

  profiles.dnsClient.enable = true;

  networking.networkmanager.ensureProfiles = {
    environmentFiles = [config.sops.templates."network-manager.env".path];
    profiles."Obi LAN Kenobi" = wifiProfile;
  };

  sops.secrets."wifi-ssid" = {key = "gokrazy/gok/wifi_ssid";};
  sops.secrets."wifi-psk" = {key = "gokrazy/gok/wifi_psk";};
  sops.templates."network-manager.env".content = ''
    WIFI_SSID=${config.sops.placeholder."wifi-ssid"}
    WIFI_PSK=${config.sops.placeholder."wifi-psk"}
  '';

  # --- Steam under gamescope ---
  # Steam is a Dux app; programs.steam.gamescopeSession (steam.nix) plus this
  # keep the on-demand gamescope session that `deck-session-switch gamescope`
  # starts. It renders on the HD 620 iGPU (primary DRM device); individual
  # games opt into the MX110 via nvidia-offload/prime-run (see header).
  programs.gamescope.enable = true;

  # Thermald — 15 W Kaby Lake-U in a sealed AIO chassis.
  services.thermald.enable = true;

  # --- Hardware Video Acceleration (Intel HD 620 QuickSync) ---
  # Enables VAAPI hardware decode/encode for H.264, HEVC 8/10-bit, and VP9.
  # Keeps video decode overhead off the 15 W dual-core CPU in Steam CEF and browsers.
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      intel-media-driver # iHD driver for Kaby Lake Gen9 QuickSync
      intel-vaapi-driver # i965 fallback
      libva-vdpau-driver
    ];
  };

  environment.sessionVariables = {
    LIBVA_DRIVER_NAME = "iHD";
  };

  # --- Shader Cache on SSD ---
  # With 16 GB RAM, stark avoids eisen's 16 GB tmpfs RAM disk. However,
  # keeping shader caches on the 5400 RPM HDD (/mnt/steam) introduces
  # severe random-read latency during game launches and level loads.
  # Instead, shaders live on the SK hynix SATA SSD root filesystem.
  systemd.tmpfiles.rules = [
    "d ${user.home}/.local/share/Steam/steamapps/shadercache 0755 devji users - -"
  ];

  # --- Btrfs auto-scrub (monthly) ---
  # The SSD root and the 1 TB Steam library are both btrfs. Monthly
  # scrub detects and repairs bit rot using checksums.
  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [
      "/"
      "/mnt/steam"
    ];
  };

  environment.systemPackages = with pkgs; [
    btop # system monitor
    libva-utils # vainfo — check HD 620 VAAPI decode surfaces
  ];

  services.fleetSentinel = {
    enable = true;
    watchUnits = [
      {unit = "nixos-upgrade.service";}
      {unit = "tailscaled.service";}
    ];
  };

  system.stateVersion = "26.05";
}
