# stark — Dell Inspiron 24 3477 All-in-One Steam desktop.
{
  self,
  pkgs,
  user,
  ...
}: {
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

  # --- Desktop (eisen-style): niri compositor + DankMaterialShell greeter ---
  # The xs-notify toaster was rewritten to a Telegram lane on delphi
  # (ea0e6766): this host's toast flag went with it.

  # Autologin: boot straight into Steam Big Picture under
  # gamescope-session so the AIO behaves like a console with zero
  # interaction after power-on. The DMS greeter module runs the
  # resolved session via initial_session; if it exits, greetd falls
  # back to the DMS greeter login screen (niri session selectable).
  services.displayManager.autoLogin = {
    enable = true;
    user = user.name;
  };
  services.displayManager.defaultSession = "steam";

  ssh.ca.enableClient = false;

  profiles.dnsClient.enable = true;

  # --- Steam under gamescope ---
  # steam.nix enables programs.steam.gamescopeSession, so greetd/DMS can
  # launch the upstream gamescope-session script directly. The session
  # renders on the HD 620 iGPU (primary DRM device); individual games
  # opt into the MX110 via nvidia-offload/prime-run (see header).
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
