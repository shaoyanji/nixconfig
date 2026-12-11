# The shell baseline: aliases and the bash+tmux layer every host gets before zsh/nu.
{
  self,
  pkgs,
  lib,
  ...
}: let
  myAliases = {
    l = "${pkgs.eza}/bin/eza -lahF --color=auto --icons --sort=size --group-directories-first";
    lss = "${pkgs.eza}/bin/eza -hF --color=auto --icons --sort=size --group-directories-first";
    la = "${pkgs.eza}/bin/eza -ahF --color=auto --icons --sort=size --group-directories-first";
    ls = "${pkgs.eza}/bin/eza -lhF --color=auto --icons --sort=Name --group-directories-first";
    lst = "${pkgs.eza}/bin/eza -lahFT --color=auto --icons --sort=size --group-directories-first";
    lt = "${pkgs.eza}/bin/eza -aT --icons --group-directories-first --color=auto --sort=size";
    cat = "${pkgs.bat}/bin/bat -p";
    grep = "${pkgs.ripgrep}/bin/rg";
    tb = "nc termbin.com 9999";
    ll = "ls -alF";
  };
in {
  # The shell, in one file. `shell/base.nix` was a second name for the same
  # concept — bash + tmux — and every consumer that wanted only that half
  # imported a file whose whole body was two imports.
  imports = [
    self.modules."shell.starship"
    self.modules."shell.nushell"
    self.modules."shell.atuin"
    self.modules."shell.home-not-a-repo"
    self.modules."shell.zsh"
  ];
  programs = {
    zsh.shellAliases = myAliases;
    bash = {
      enable = true;
      shellAliases = myAliases;
      bashrcExtra = ''
        # Autodetect Wayland and X11 display socket if unset (e.g. SSH / tmux sessions)
        if [ -z "''${WAYLAND_DISPLAY:-}" ] && [ -n "''${XDG_RUNTIME_DIR:-}" ]; then
          for sock in "$XDG_RUNTIME_DIR"/wayland-*; do
            if [ -S "$sock" ]; then
              export WAYLAND_DISPLAY="''${sock##*/}"
              break
            fi
          done
        fi
        if [ -z "''${DISPLAY:-}" ] && [ -S "/tmp/.X11-unix/X0" ]; then
          export DISPLAY=":0"
        fi

        # Ensure NixOS setuid wrapper path (/run/wrappers/bin) is present in PATH
        # so sudo / su work seamlessly in non-login subshells and automated agent environments.
        if [ -d /run/wrappers/bin ] && [[ ":$PATH:" != *":/run/wrappers/bin:"* ]]; then
          export PATH="/run/wrappers/bin:$PATH"
        fi

        # Load in-memory secrets (shared with Nushell) unless this exact cache is already in the env
        _sec_cache="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/nushell-secrets.json"
        _sec_stamp="$(stat -c '%Y-%s' "$_sec_cache" 2>/dev/null || stat -f '%m-%z' "$_sec_cache" 2>/dev/null)"
        if [ -n "$_sec_stamp" ] && [ "''${NU_SECRETS_STAMP:-}" != "$_sec_stamp" ] && command -v jq >/dev/null 2>&1; then
          eval "$(jq -r 'to_entries | .[] | "export " + .key + "=" + (.value | @sh)' "$_sec_cache" 2>/dev/null)" && export NU_SECRETS_LOADED=1 NU_SECRETS_STAMP="$_sec_stamp"
        fi

        # starship: a repo on the NAS answers `git status` in seconds — the
        # automount on a client, and /srv/data on the NAS host itself — and
        # starship has no per-directory module switch. STARSHIP_CONFIG *is*
        # that switch — starship re-reads it on every render — and
        # starship_precmd_user_func runs inside starship's own precmd before it
        # builds PS1, so the prompt after a `cd` already uses the right config
        # (no one-prompt lag, and no PROMPT_COMMAND ordering to get wrong).
        _starship_config_for_pwd() {
          case "$PWD" in
            /Volumes/data | /Volumes/data/* | /srv/data | /srv/data/*)
              STARSHIP_CONFIG="$HOME/.config/starship-no-git.toml" ;;
            *) STARSHIP_CONFIG="$HOME/.config/starship.toml" ;;
          esac
          export STARSHIP_CONFIG
        }
        starship_precmd_user_func=_starship_config_for_pwd

        # task data:clean:caches policy: share fetch caches; build caches stay local. `/proc/mounts` first: offline clients must not trip the automount.
        export GOCACHE="$HOME/.cache/go-build"
        export CARGO_TARGET_DIR="$HOME/.cache/cargo-target"
        _devcache_root=""
        if [ -d /srv/data/devcache ]; then
          _devcache_root=/srv/data/devcache
        elif grep -qs ' /Volumes/data nfs' /proc/mounts && [ -d /Volumes/data/devcache ]; then
          _devcache_root=/Volumes/data/devcache
        fi
        if [ -n "$_devcache_root" ]; then
          export GOMODCACHE="$_devcache_root/go-mod"
          export CARGO_HOME="$_devcache_root/cargo-registry"
        fi
        unset _devcache_root

        if [ -f "$HOME/.bash_aliases" ]; then
          source "$HOME/.bash_aliases"
        fi
      '';
    };

    tmux = {
      enable = true;
      tmuxinator.enable = true;
      shell = "${pkgs.nushell}/bin/nu";
      historyLimit = 100000;
      baseIndex = 1;
      plugins = with pkgs.tmuxPlugins; [
        yank
        resurrect
        continuum
        tmux-fzf
        vim-tmux-navigator
        fzf-tmux-url
        catppuccin
        better-mouse-mode
      ];
      keyMode = "vi";
      mouse = true;

      extraConfig = ''
        bind h select-pane -L
        bind j select-pane -D
        bind k select-pane -U
        bind l select-pane -R
        bind | split-window -h -c "#{pane_current_path}"
        bind - split-window -v -c "#{pane_current_path}"
        bind c new-window -c "#{pane_current_path}"
        set -g extended-keys on
        set -g extended-keys-format csi-u
        set -g @catppuccin_flavours "mocha"
        set -g @continuum-restore "on"
        set -g @continuum-boot "on"
        set -g @resurrect-strategy-nvim "session"
        set -g @resurrect-capture-pane-contents "on"
      '';
    };

    direnv = {
      enable = true;
      nix-direnv.enable = true;
      enableNushellIntegration = true;
      enableBashIntegration = true;
      enableGitIntegration = true;
      stdlib = ''
        # Cap nix print-dev-env at 10s so slow/un-cached builds fall back to the existing devshell
        _nix() {
          local cmd=("''${_nix_direnv_nix:-nix}" --no-warn-dirty --extra-experimental-features "nix-command flakes pipe-operators" "$@")
          if [[ "''${1:-}" == "print-dev-env" ]]; then
            if ! timeout 10s "''${cmd[@]}"; then
              echo "nix-direnv: devShell build exceeded 10s timeout (falling back to prior cached shell)" >&2
              return 1
            fi
          else
            "''${cmd[@]}"
          fi
        }
      '';
    };

    zoxide = {
      enable = true;
      enableBashIntegration = true;
      enableNushellIntegration = true;
      options = [
        "--cmd cd"
      ];
    };

    fzf.enable = true;
    fzf.enableBashIntegration = true;
    # Nushell integration disabled: HM's nushell-fzf-integration.nu uses
    # deprecated `str downcase` (nu 0.114) and spams a warning at every
    # shell start. Re-enable once home-manager ships the fixed script.
    fzf.enableNushellIntegration = false;
    fzf.tmux.enableShellIntegration = true;
    # Ctrl-R belongs to atuin: one history index that syncs, instead of fzf
    # reading whichever host's history file is local. fzf keeps its file and
    # process pickers.
    fzf.historyWidget.command = "";
    ripgrep.enable = true;
    jq.enable = true;
    fd = {
      enable = true;
      hidden = true;
    };
    bat = {
      enable = true;
      config = {
        style = "plain";
      };
    };
    eza = {
      enable = true;
      enableBashIntegration = true;
      enableNushellIntegration = true;
      icons = "auto";
      git = true;
      extraOptions = [
        "--group-directories-first"
      ];
    };
  };

  home.file.".bash_profile" = lib.mkForce {
    text = ''
      [[ -f ~/.profile ]] && . ~/.profile || true
      [[ -f ~/.bashrc ]] && . ~/.bashrc || true
      :
    '';
  };

  home.file.".bash_aliases".text = ''
    0file() { curl -F"file=@$1" https://envs.sh ; }
    0pb() { curl -F"file=@-;" https://envs.sh ; }
    0url() { curl -F"url=$1" https://envs.sh ; }
    0short() { curl -F"shorten=$1" https://envs.sh ; }
    tsup() { curl -F "file=@$1" https://temp.sh/upload; }
    log2() { local n=0; for ((i=$1-1; i>0; i>>=1)); do ((n+=1)); done; echo $n; }
  '';
}
