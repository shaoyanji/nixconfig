# The user environment: packages, shell integration and XDG files shared by every HM host.
{
  self,
  pkgs,
  lib,
  # Per-host leaf list (`hmBase` in flake/host-inventory.nix). The default
  # imports the constants file directly — the `user` module arg resolves
  # through `_module.args`/`config`, which `imports` may not force.
  hmBaseFeatures ? (import self.modules."global.user").hmBaseFeatures,
  ...
}: let
  # `#` starts a comment, whole-line or trailing, so a curated list can carry
  # the reason next to the name (lib/pkg-list.nix).
  pkgList = import self.nixFiles.lib."pkg-list.nix" {inherit lib;};
  readPkgList = path: pkgList.resolve {inherit pkgs path;};
  baseFeatures = {
    scripts = [self.modules."scripts"];
    lf = [self.modules."lf"];
    env = [self.modules."env"];
    shell = [self.modules."shell"];
    sops = [self.modules."sops"];
    helix = [self.modules."helix"];
    lynx = [self.modules."lynx"];
    ssh-fleet = [self.modules."user.ssh-fleet"];
  };
in {
  imports = lib.concatMap (f: baseFeatures.${f} or []) hmBaseFeatures;

  home = {
    stateVersion = "25.05";
    packages = with pkgs;
      readPkgList ../../pkgs.txt
      ++ [
        # ── Sysadmin Resource & Performance Monitoring ──
        duf # Disk usage/free space viewer
        procs # Modern ps replacement

        # ── File & Remote Data Transfer ──
        aria2 # Multi-protocol download utility
        rclone # Cloud/remote storage sync
        rsync # Fast incremental remote file copy

        # ── Network Diagnostics & Infrastructure ──
        bandwhich # Terminal bandwidth monitor
        dnsutils # DNS utilities (dig, nslookup)
        gping # Graphical interactive ping
        iftop # Network bandwidth monitor
        ipcalc # IPv4/IPv6 subnet calculator
        iperf3 # Network throughput tester
        ldns # Fast DNS resolver & drill tool
        mtr # Combined traceroute & ping diagnostic
        nmap # Network port scanner & security audit
        socat # Multipurpose bidirectional relay

        # ── Secrets, Encryption & Security ──
        age # Modern simple file encryption
        cloak # Command-line TOTP / 2FA secrets generator

        # ── Archive & Compression Formats ──
        lz4 # Extremely fast compression
        p7zip # 7-Zip archiver
        unzip # Standard ZIP extractor
        zip # Standard ZIP archiver
        zstd # Modern real-time compression (Zstandard)

        # ── Automation, Task Runners & Scripting ──
        go-task # Taskfile runner (task)
        gum # Modern shell eye-candy / interactive TUI (used by fleet task scripts)
        just # Modern command runner
        nix-output-monitor # Enhanced nix-build progress output (nom)
        sd # Intuitive regex search & replace
        yq-go # YAML/JSON processor

        # ── Core Unix Administration Utilities ──
        entr # Event-driven command execution on file change
        file # File type inspection
        gawk # GNU pattern scanning language
        gnused # GNU stream editor
        gnutar # GNU tar tape archiver
        tree # Hierarchical directory visualizer
        which # Path discovery for binaries

        # ── Databases & Persistent Stores ──
        sqlite # Embedded relational database engine
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [
        # ── Linux System Diagnostics & Hardware ──
        lsof # List open files & network sockets
        pass # Standard Unix password manager
        pciutils # PCI bus inspection (lspci)
        strace # Kernel system call tracer
        sysstat # System performance & accounting (sar, iostat)
        usbutils # USB bus inspection (lsusb)
      ]
      ++ lib.optionals stdenv.hostPlatform.isDarwin [];

    sessionVariables = {
      EDITOR = "hx";
      GUM_CHOOSE_SELECTED_FOREGROUND = 50;
      GUM_CHOOSE_CURSOR_FOREGROUND = 50;
      GUM_CHOOSE_HEADER_FOREGROUND = 30;
    };
  };

  programs = {
    btop = {
      enable = true;
      settings = {
        color_theme = "tokyo-storm.theme";
        theme_background = false;
        vim_keys = true;
      };
    };

    fastfetch.enable = true;

    ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings."*" = {
        ServerAliveInterval = 60;
        ServerAliveCountMax = 3;
        ControlMaster = "auto";
        ControlPersist = "10m";
      };
    };

    tealdeer = {
      enable = true;
      settings = {
        updates = {
          auto_update = true;
        };
      };
    };
  };

  # No `~/.config/nixpkgs/config.nix`. It existed to make `pkgs.nur` visible, so
  # browser extensions could be named out of NUR — but the extensions come from
  # the `firefox-addons` flake input (modules/zen.nix), and nothing in this repo
  # ever referenced `pkgs.nur`. What it did do was worse than nothing: nixpkgs reads
  # that file during an impure `import nixpkgs {}`, so every flake evaluation on a
  # machine whose user had it applied a network `fetchTarball` of NUR `main` and
  # could differ from CI on the same commit.
  xdg.configFile = {
    "elvish/rc.elv".source =
      (import self.nixFiles.lib."fetches-extra.nix" {inherit pkgs;}).fetch "elvish-rc";
    # rbw vault client config — docs/rbw-agent-secrets.md
    "rbw/config.json".text = builtins.toJSON {
      email = "jisifu@gmail.com";
      base_url = "https://vault.frieren.lan";
      lock_timeout = 3600;
      sync_interval = 3600;
      pinentry = "pinentry";
    };
  };
}
