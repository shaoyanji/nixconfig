# lf file manager: intuitive keybindings, interactive cheatsheet, fzf/zoxide/rg
# navigation, rich previews (kitty icat + bat + eza + archives + pdf), and lfcd.
{
  config,
  lib,
  pkgs,
  ...
}: let
  previewer = pkgs.writeShellScriptBin "pv.sh" ''
    file=$1
    w=$2
    h=$3
    x=$4
    y=$5

    if [ -d "$file" ]; then
      exec ${pkgs.eza}/bin/eza --color=always --icons --group-directories-first -la "$file"
    fi

    mime="$(${pkgs.file}/bin/file -Lb --mime-type "$file")"

    # icat paints straight onto the terminal, so it only makes sense inside
    # kitty. Anywhere else (wezterm, tmux without passthrough) fall through
    # to pistol instead of leaving the pane blank behind a failed icat.
    # `exit 1` is lf's signal to skip the preview cache — what a direct-draw
    # preview needs; it is only reached when icat actually succeeded.
    if [[ -n "''${KITTY_WINDOW_ID:-}" && "$mime" =~ ^image/ ]]; then
      if ${pkgs.kitty}/bin/kitty +kitten icat --silent --stdin no \
        --transfer-mode file --place "''${w}x''${h}@''${x}x''${y}" "$file" \
        < /dev/null > /dev/tty; then
        exit 1
      fi
    fi

    case "$file" in
      *.tar.bz2|*.tbz2|*.tar.gz|*.tgz|*.tar.xz|*.txz|*.tar.zst|*.tar)
        exec ${pkgs.gnutar}/bin/tar -tf "$file" | head -n 200
        ;;
      *.zip|*.jar|*.war|*.ear|*.oxt)
        exec ${pkgs.unzip}/bin/unzip -l "$file" | head -n 200
        ;;
      *.7z)
        exec ${pkgs.p7zip}/bin/7z l "$file" | head -n 200
        ;;
      *.pdf)
        exec ${pkgs.poppler-utils}/bin/pdftotext -l 5 -nopgbrk -q "$file" - | head -n 200
        ;;
    esac

    case "$mime" in
      text/*|application/json|application/javascript|application/xml|application/x-shellscript|inode/x-empty)
        exec ${pkgs.bat}/bin/bat --color=always --style=numbers --paging=never \
          --terminal-width="$w" --line-range=:200 --theme=gruvbox "$file"
        ;;
    esac

    exec ${pkgs.pistol}/bin/pistol "$file"
  '';

  cleaner = pkgs.writeShellScriptBin "clean.sh" ''
    # Nothing was drawn outside kitty, and calling kitty there would spray
    # "command not found" over the terminal on every preview change.
    if [[ -n "''${KITTY_WINDOW_ID:-}" ]]; then
      ${pkgs.kitty}/bin/kitty +kitten icat --clear --stdin no --silent \
        --transfer-mode file < /dev/null > /dev/tty
    fi
  '';

  cheatsheet = pkgs.writeText "lf-cheatsheet.txt" ''
    NAVIGATION
      h / j / k / l   Parent dir / Down / Up / Open or enter dir
      gg / G          Jump to top / bottom
      J / K           Half-page down / up
      H / L           Jump back / forward in directory history
      <enter> / o     Smart open (text -> $EDITOR, other -> xdg-open/open)
      e / ee          Open in $EDITOR (hx)
      V               View file in bat (paged)
      .               Toggle hidden files
      S               Drop into $SHELL here (exit to return)
      ?               Show this searchable keybinding cheatsheet
      q               Quit (use `lfcd` to stay in last dir)

    SEARCH & JUMP
      /               Incremental search (n / N for next / prev)
      f / F           Live filter current dir / Clear filter
      <c-f>           Fuzzy jump to file/dir (fd + fzf + bat preview)
      <c-g>           Fuzzy search file contents (ripgrep + fzf)
      z               Zoxide jump (:z <query>)
      Z               Zoxide interactive picker (fzf)
      m<key> / `<key> Set mark / Jump to mark

    FILE OPERATIONS
      a / A (or c)    Create new file / Create new directory
      r / R           Rename current / Bulk rename selected in $EDITOR
      <space> / v / u Toggle select / Invert selection / Unselect all
      <esc>           Unselect and clear copy/cut buffer
      y / dd / p      Copy (yank) / Cut / Paste
      dt / <delete>   Move to trash (safe, recoverable via trash-restore)
      DD              Permanent delete (prompts for confirmation)
      x               Toggle executable bit (+x / -x)
      E               Extract archive (.tar.*, .zip, .7z, .gz, .zst)
      Y / yp          Copy full path to clipboard
      yd / yn         Copy directory path / filename to clipboard

    SORTING & INFO (BUILT-INS)
      sn / ss / st    Sort by name / size / time (sr to reverse)
      se / sc / sa    Sort by extension / change time / access time
      zh / zn / zs    Info: none / size / time

    BOOKMARKS (g = go to)
      gh / g~         Home (~)
      g/              Root (/)
      gd / gD         ~/Downloads / ~/Documents
      gp / gv         ~/Pictures / ~/Videos
      gc              ~/.config
      gr / gR         ~/repos / Git repo root
      gn              ~/repos/nixconfig
      gm              Open Mail Atlas TUI (if installed)
      gt              /tmp
  '';

  copyClip = pkgs.writeShellScript "lf-copy-clip" ''
    text=$1
    if command -v wl-copy >/dev/null 2>&1 && [ -n "''${WAYLAND_DISPLAY:-}" ]; then
      printf '%s' "$text" | wl-copy
    elif command -v pbcopy >/dev/null 2>&1; then
      printf '%s' "$text" | pbcopy
    elif command -v xclip >/dev/null 2>&1 && [ -n "''${DISPLAY:-}" ]; then
      printf '%s' "$text" | xclip -selection clipboard
    else
      # OSC52 fallback for SSH / tmux terminals
      printf '\033]52;c;%s\a' "$(printf '%s' "$text" | base64 | tr -d '\n')" > /dev/tty
    fi
  '';

  opener =
    if pkgs.stdenv.hostPlatform.isDarwin
    then "open"
    else "${pkgs.xdg-utils}/bin/xdg-open";
in {
  # pkgs.fetchurl, not builtins.fetchurl: the builtin fetches during EVAL, so
  # every host whose store lacks this path needs GitHub to evaluate its config,
  # and the result cannot be substituted. A fixed-output derivation moves the
  # fetch to build time and keeps evaluation offline-safe.
  xdg.configFile."lf/icons".source = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/gokcehan/lf/6cabb0e8e43c8a374fcb1e0d4225141f478ce212/etc/icons.example";
    hash = "sha256:12cwy6kfa2wj7nzffaxn5bka21yjqa5sx38nzdhyg1dq0c6jnjkk";
  };

  programs.lf = {
    enable = true;

    commands = {
      mail-atlas = ''
        ${"$"}{{
          if command -v mail-atlas-tui >/dev/null 2>&1; then
            exec mail-atlas-tui
          fi
          echo "Mail Atlas TUI is optional; see docs/mail-atlas.md."
          read -r _
        }}
      '';
      open = ''
        &{{
          case "$(${pkgs.file}/bin/file --mime-type -Lb "$f")" in
            text/*|application/json|application/javascript|application/xml|application/x-shellscript|inode/x-empty)
              lf -remote "send $id \$$EDITOR \"\$fx\""
              ;;
            *)
              for file in $fx; do
                nohup ${opener} "$file" >/dev/null 2>&1 &
              done
              ;;
          esac
        }}
      '';

      editor-open = ''$$EDITOR "$f"'';
      view = "$" + "${pkgs.bat}/bin/bat --paging=always --theme=gruvbox \"$f\"";

      mkdir = ''
        ''${{
          printf "Directory name: "
          read -r dir
          [ -n "$dir" ] || exit 0
          mkdir -p -- "$dir"
          lf -remote "send $id select \"$dir\""
        }}
      '';

      mkfile = ''
        ''${{
          printf "File name: "
          read -r file
          [ -n "$file" ] || exit 0
          parent="$(dirname -- "$file")"
          [ "$parent" = "." ] || mkdir -p -- "$parent"
          touch -- "$file"
          lf -remote "send $id select \"$file\""
        }}
      '';

      trash = ''
        %{{
          ${pkgs.trash-cli}/bin/trash-put -- $fx
          printf 'Trashed %d item(s)\n' "$(printf '%s\n' "$fx" | wc -l)"
        }}
      '';

      delete = ''
        ''${{
          printf '%s\n' "$fx"
          printf "Permanently delete? [y/N] "
          read -r ans
          if [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then
            rm -rf -- $fx
          fi
        }}
      '';

      bulk-rename = ''
        ''${{
          old="$(mktemp)"
          new="$(mktemp)"
          trap 'rm -f "$old" "$new"' EXIT
          if [ -n "$fs" ]; then
            printf '%s\n' "$fs" | xargs -d '\n' -n1 basename > "$old"
          else
            ls -A > "$old"
          fi
          cp "$old" "$new"
          $EDITOR "$new"
          [ "$(wc -l < "$old")" -eq "$(wc -l < "$new")" ] || {
            printf "Line count mismatch; aborting bulk rename.\n"
            read -r _
            exit 1
          }
          paste "$old" "$new" | while IFS=$'\t' read -r src dst; do
            if [ "$src" != "$dst" ] && [ ! -e "$dst" ]; then
              mv -i -- "$src" "$dst"
            fi
          done
          lf -remote "send $id unselect"
          lf -remote "send $id reload"
        }}
      '';

      fzf-jump = ''
        ''${{
          res="$(${pkgs.fd}/bin/fd --hidden --follow --exclude .git | \
            ${pkgs.fzf}/bin/fzf --reverse --header='Jump to file or directory' \
              --preview='${pkgs.bat}/bin/bat --color=always --style=numbers --line-range=:100 {} 2>/dev/null || ${pkgs.eza}/bin/eza --color=always --icons -la {}')"
          [ -n "$res" ] || exit 0
          if [ -d "$res" ]; then
            cmd="cd"
          else
            cmd="select"
          fi
          res="$(printf '%s' "$res" | sed 's/\\/\\\\/g;s/"/\\"/g')"
          lf -remote "send $id $cmd \"$res\""
        }}
      '';

      fzf-rg = ''
        ''${{
          res="$(${pkgs.ripgrep}/bin/rg --color=always --line-number --no-heading --smart-case "" | \
            ${pkgs.fzf}/bin/fzf --ansi --reverse --delimiter=: \
              --header='Search file contents (ripgrep)' \
              --preview='${pkgs.bat}/bin/bat --color=always --style=numbers --highlight-line {2} --line-range=:200 {1}' \
              --preview-window='right:55%:+{2}/2' | \
            cut -d: -f1)"
          [ -n "$res" ] || exit 0
          res="$(printf '%s' "$res" | sed 's/\\/\\\\/g;s/"/\\"/g')"
          lf -remote "send $id select \"$res\""
        }}
      '';

      z = ''
        %{{
          res="$(${pkgs.zoxide}/bin/zoxide query --exclude "$PWD" "$@" 2>/dev/null || true)"
          if [ -n "$res" ]; then
            res="$(printf '%s' "$res" | sed 's/\\/\\\\/g;s/"/\\"/g')"
            lf -remote "send $id cd \"$res\""
          else
            printf 'zoxide: no match for %s\n' "$*"
          fi
        }}
      '';

      zi = ''
        ''${{
          res="$(${pkgs.zoxide}/bin/zoxide query -l | \
            ${pkgs.fzf}/bin/fzf --reverse --header='Zoxide jump' \
              --preview='${pkgs.eza}/bin/eza --color=always --icons -la {}')"
          [ -n "$res" ] || exit 0
          res="$(printf '%s' "$res" | sed 's/\\/\\\\/g;s/"/\\"/g')"
          lf -remote "send $id cd \"$res\""
        }}
      '';

      on-cd = ''
        &{{
          ${pkgs.zoxide}/bin/zoxide add "$PWD" >/dev/null 2>&1 || true
          branch="$(${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
          if [ -n "$branch" ]; then
            lf -remote "send $id set promptfmt \"\033[32;1m%u@%h\033[0m:\033[34;1m%d\033[0m\033[1m%f\033[0m \033[35;1m($branch)\033[0m\""
          else
            lf -remote "send $id set promptfmt \"\033[32;1m%u@%h\033[0m:\033[34;1m%d\033[0m\033[1m%f\033[0m\""
          fi
        }}
      '';

      git-root = ''
        %{{
          root="$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || true)"
          if [ -n "$root" ]; then
            root="$(printf '%s' "$root" | sed 's/\\/\\\\/g;s/"/\\"/g')"
            lf -remote "send $id cd \"$root\""
          else
            printf 'Not inside a git repository\n'
          fi
        }}
      '';

      extract = ''
        ''${{
          case "$f" in
            *.tar.bz2|*.tbz2) ${pkgs.gnutar}/bin/tar xjf "$f" ;;
            *.tar.gz|*.tgz)   ${pkgs.gnutar}/bin/tar xzf "$f" ;;
            *.tar.xz|*.txz)   ${pkgs.gnutar}/bin/tar xJf "$f" ;;
            *.tar.zst)        ${pkgs.gnutar}/bin/tar --use-compress-program=${pkgs.zstd}/bin/unzstd -xf "$f" ;;
            *.tar)            ${pkgs.gnutar}/bin/tar xf "$f" ;;
            *.zip)            ${pkgs.unzip}/bin/unzip "$f" ;;
            *.7z)             ${pkgs.p7zip}/bin/7z x "$f" ;;
            *.gz)             ${pkgs.gzip}/bin/gunzip -k "$f" ;;
            *.bz2)            ${pkgs.bzip2}/bin/bunzip2 -k "$f" ;;
            *.xz)             ${pkgs.xz}/bin/unxz -k "$f" ;;
            *.zst)            ${pkgs.zstd}/bin/unzstd "$f" ;;
            *) printf 'Unsupported archive: %s\n' "$f"; read -r _ ;;
          esac
          lf -remote "send $id reload"
        }}
      '';

      chmodx = ''
        %{{
          for file in $fx; do
            if [ -x "$file" ]; then
              chmod -x -- "$file"
            else
              chmod +x -- "$file"
            fi
          done
          lf -remote "send $id reload"
        }}
      '';

      yank-path = ''
        %{{
          ${copyClip} "$f"
          printf 'Copied path: %s\n' "$f"
        }}
      '';

      yank-dirname = ''
        %{{
          dir="$(dirname -- "$f")"
          ${copyClip} "$dir"
          printf 'Copied dir: %s\n' "$dir"
        }}
      '';

      yank-basename = ''
        %{{
          name="$(basename -- "$f")"
          ${copyClip} "$name"
          printf 'Copied name: %s\n' "$name"
        }}
      '';

      help = ''
        ''${{
          ${pkgs.fzf}/bin/fzf --reverse --no-sort --prompt='lf help > ' \
            --header='Type to filter bindings | Esc or Enter to close' \
            < ${cheatsheet} >/dev/null || true
        }}
      '';
    };

    keybindings = {
      # Unbind unused/conflicting defaults cleanly (null is the documented way).
      "\"" = null;
      d = null;

      # Open & view
      "<enter>" = "open";
      o = "open";
      e = "editor-open";
      ee = "editor-open";
      V = "view";

      # Navigation & UI
      "." = "set hidden!";
      "`" = "mark-load";
      H = "jump-prev";
      L = "jump-next";
      J = "half-down";
      K = "half-up";
      f = "filter";
      F = "setfilter";
      "<c-f>" = "fzf-jump";
      "<c-g>" = "fzf-rg";
      z = "push :z<space>";
      Z = "zi";
      S = "$$SHELL";
      "?" = "help";
      "<esc>" = ":unselect; clear";

      # File operations
      a = "mkfile";
      A = "mkdir";
      c = "mkdir";
      r = "rename";
      R = "bulk-rename";
      dd = "cut";
      dt = "trash";
      "<delete>" = "trash";
      DD = "delete";
      x = "chmodx";
      E = "extract";
      Y = "yank-path";
      yp = "yank-path";
      yd = "yank-dirname";
      yn = "yank-basename";

      # Quick bookmarks (g = go to)
      "g~" = "cd ~";
      gh = "cd ~";
      "g/" = "cd /";
      gd = "cd ~/Downloads";
      gD = "cd ~/Documents";
      gp = "cd ~/Pictures";
      gv = "cd ~/Videos";
      gc = "cd ~/.config";
      gr = "cd ~/repos";
      gR = "git-root";
      gn = "cd ~/repos/nixconfig";
      gm = "mail-atlas";
      gt = "cd /tmp";
    };

    settings = {
      preview = true;
      hidden = true;
      drawbox = true;
      icons = true;
      ignorecase = true;
      smartcase = true;
      incsearch = true;
      incfilter = true;
      dircounts = true;
      wrapscroll = true;
      scrolloff = 5;
      tabstop = 4;
      period = 1;
      info = "size";
      ratios = "1:2:3";
      ifs = "\n";
      shell = "bash";
    };

    extraConfig = ''
      set cleaner ${cleaner}/bin/clean.sh
      set previewer ${previewer}/bin/pv.sh
      on-cd
    '';
  };

  # Shell `lfcd` helpers: quit lf and stay in the last visited directory.
  programs.bash.initExtra =
    lib.mkIf config.programs.bash.enable
    <| lib.mkAfter ''
      lfcd() {
        local dir
        dir="$(command lf -print-last-dir "$@")"
        if [ -n "$dir" ] && [ -d "$dir" ] && [ "$dir" != "$PWD" ]; then
          cd -- "$dir" || return
        fi
      }
    '';

  programs.zsh.initContent =
    lib.mkIf config.programs.zsh.enable
    <| lib.mkAfter ''
      lfcd() {
        local dir
        dir="$(command lf -print-last-dir "$@")"
        if [ -n "$dir" ] && [ -d "$dir" ] && [ "$dir" != "$PWD" ]; then
          cd -- "$dir" || return
        fi
      }
    '';

  programs.nushell.extraConfig =
    lib.mkIf config.programs.nushell.enable
    <| lib.mkAfter ''
      def --env lfcd [...args] {
        let dir = (^lf -print-last-dir ...$args | str trim)
        if ($dir | is-not-empty) and ($dir | path exists) and ($dir != $env.PWD) {
          cd $dir
        }
      }
    '';

  home.packages = with pkgs; [
    file
    bat
    trash-cli
  ];
}
