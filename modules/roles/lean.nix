# `role:lean` — the operator's toolbox only: no desktop, AI stack, nixvim or
# sops, so it activates without an age key on a box that is not a fleet host
# (not `role:minimal`, which imports the AI stack). .agents/skills/instabox/SKILL.md
{
  pkgs,
  lib,
  user,
  self,
  ...
}: {
  # The fleet ssh client shape (`ssh lumi`, `ssh vera`, tailnet aliases) rides
  # every lean host too — a lean box is exactly where a remote shell starts.
  imports = [self.modules."user.ssh-fleet"];

  home = {
    # mkDefault: a host whose login account is not `devji` (clanker's is `user`)
    # overrides these two lines instead of redefining the toolbox.
    username = lib.mkDefault user.name;
    homeDirectory = lib.mkDefault user.home;
    stateVersion = "24.11";
    sessionPath = ["$HOME/.local/bin"];
    packages = with pkgs;
      [
        git
        gh
        go-task
        ripgrep
        fd
        jq
        yq-go
        bat
        tmux
        direnv
        nix-direnv
        shellcheck
        shfmt
        rsync # absent from instabox images, and the difference between a job and a hand-copy
        curl
        wget
        openssh
        unzip
        file
        go
        nodejs_22
        python3
      ]
      ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
        htop
        procps
      ];
  };

  programs = {
    home-manager.enable = true;
    git = {
      enable = true;
      # `settings`, not the removed `userName`/`extraConfig` options: this HM
      # release turns the old ones into a failed assertion.
      settings = {
        user = {
          name = user.realName;
          email = user.githubEmail;
        };
        init.defaultBranch = "main";
        pull.rebase = true;
        push.autoSetupRemote = true;
        # gh is the credential broker for https remotes — declared, so a lean
        # host never needs an imperative `gh auth setup-git` to push (lumi's
        # push failed on exactly that, 2026-12-01). Store path: systemd lanes
        # push with a minimal PATH.
        credential."https://github.com".helper = "!${pkgs.gh}/bin/gh auth git-credential";
      };
    };
    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };
    bat.enable = true;
  };
}
