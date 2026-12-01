# Interactive environment for the fleet's user: editor, shell, git identity and the
# CLI defaults every host shares (host-specific knobs come from the inventory).
{
  self,
  lib,
  pkgs,
  config,
  user,
  osConfig ? {},
  ...
}: let
  hostName = osConfig.networking.hostName or (config.networking.hostName or "");
  invHost =
    if hostName != ""
    then (osConfig.fleet.inventory.hosts.${hostName} or (config.fleet.inventory.hosts.${hostName} or null))
    else null;
  category = invHost.category or "";
  traits =
    if invHost == null
    then []
    else (invHost.software.traits or []);

  # On laptops and compact screens (e.g. 14" 1600x900 or 1080p), side-by-side diffs
  # compress columns and cause awkward line wrapping. The category covers laptops;
  # `small-screen` covers a workstation in the same position (scratch's 1366x768)
  # without naming it here.
  isLaptop = category == "laptop" || builtins.elem "small-screen" traits;
  defaultSideBySide = !isLaptop;
  geminiApi =
    if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
    then (self.legacyPackages.${pkgs.stdenv.hostPlatform.system} or {}).cli.ai.gemini-api or null
    else null;
in {
  imports = [
    self.modules."nixoshmsymlinks"
    self.modules."himalaya"
    self.modules."calendar"
  ];

  options.profiles.git = {
    deltaSideBySide = lib.mkOption {
      type = lib.types.bool;
      default = defaultSideBySide;
      description = "Enable side-by-side diff display in delta. Defaults to false on laptops to avoid column cramping.";
    };
  };

  config = {
    # `~/.gitconfig` is deliberately NOT deleted on activation: it is where
    # `gh auth setup-git` writes its credential helper, so wiping it made every
    # setup-git run disappear on the next switch. Git config that must be
    # authoritative lives in programs.git.settings (rendered to
    # ~/.config/git/config); ~/.gitconfig is left to the user and to gh.
    programs.delta = {
      enableGitIntegration = true;
      enable = true;
      options = {
        side-by-side = config.profiles.git.deltaSideBySide;
        use-fancy-line-numbers = true;
        highlight-renames = true;
        highlight-old-new-lines = true;
        highlight-new-old-lines = true;
        line-numbers = true;
      };
    };
    programs.gh = {
      enable = true;
      extensions = with pkgs; [
        gh-s
        # gh-i
        gh-f
        gh-eco
        gh-cal
        gh-notify
        gh-markdown-preview
        gh-skyline
      ];
      settings = {
        git_protocol = "ssh";
        editor = "hx";
        prompt = "enabled";
        preferred_editor_prompt = "disabled";
        pager = "bat";
        aliases = {
          co = "pr checkout";
          pv = "pr view";
        };
      };
    };
    programs.git = {
      enable = true;
      settings = {
        # Plain assignments, not mkForce: nothing else in the tree defines these
        # (checked with `rg 'programs\.git'`), so forcing bought no conflict
        # resolution — it only made a future host-level override impossible to
        # express. `init.defaultBranch = "master"` is git's own default anyway.
        user.name = user.realName;
        user.email = user.githubEmail;
        init.defaultBranch = "master";
        pull.rebase = true;
        push.autoSetupRemote = true;
        # No credential.helper line here: `programs.gh` (enabled below) already
        # writes `credential."https://github.com".helper` declaratively through
        # its gitCredentialHelper option — a second string definition collides
        # with its list form and fails the eval.
        # Deliberately OFF. `true` here caused three failures, all measured:
        #   - with `pull.rebase` above, a pull rebased inside `modules/secrets`
        #     and left that checkout on a detached HEAD, so a later commit there
        #     belonged to no branch;
        #   - the recursive fetch ABORTED the whole parent pull on any host
        #     without the private ssh key (exit 1, nothing pulled);
        #   - `git push` died on a refspec the submodule does not have
        #     (`docs/nix-patterns.md`, `scripts/task/git-push.sh`).
        # Submodules are moved by `task dev:git:quick-pull`, which re-attaches
        # the branch afterwards. Plain `git submodule update` still works.
        submodule.recurse = false;
        status.submoduleSummary = true;
        diff.submodule = "log";
        fetch.recurseSubmodules = "on-demand";
        alias = {
          co = "checkout";
          ci = "commit";
          st = "status";
          br = "branch";
          hist = "log --pretty=format:\"%h %ad | %s%d [%an]\" --graph --date=short";
          amend = "commit --amend";
          undo = "reset --soft HEAD~1";
          unstage = "reset HEAD";
          last = "log -1 HEAD";
          last-n = "log -n 1";
          stage = "add";
          stage-all = "add .";
          unstage-all = "reset";
          stash = "stash save";
          pop = "stash pop";
          #   undo-last="reset HEAD~1";
          sbupdate = "submodule update --init --recursive";
          sbforfetch = "submodule foreach git fetch origin";
          sbpull = "pull --no-recurse-submodules";
        };
      };
      includes = [
        {
          path = "~/Documents/work/.gitconfig";
          condition = "gitdir:~/Documents/work";
        }
      ];
    };
    home.packages =
      (with pkgs; [
        lazygit
        #   sops #managed by sops module
        #   yq
        #   yq-go#managed by sops module
        #   pass
        #   gnupg
        #   age
      ])
      ++ lib.optionals (geminiApi != null) [geminiApi];
  };
}
