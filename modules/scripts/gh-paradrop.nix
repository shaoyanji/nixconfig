# gh-paradrop — .agents/skills/paradrop/SKILL.md (private repos gh-paradrop-encrypted / gh-paradrop-keys)
{pkgs}: let
  inherit (pkgs) lib;
in
  pkgs.buildGoModule rec {
    pname = "gh-paradrop";
    version = "0.1.1";

    src = pkgs.fetchFromGitHub {
      owner = "shaoyanji";
      repo = "gh-paradrop";
      tag = "v${version}";
      hash = "sha256-/Dkfm19gB90D4nedNzAadYAgweUnZOxGoCIrSqgloOU=";
    };

    # vendor hash for the go.mod at the repo root; usage in .agents/skills/paradrop/SKILL.md
    vendorHash = "sha256-EVlZ89moWJ/M4axddG19UfkvNN7U82XE/8oaVj26NyE=";

    subPackages = ["."];

    env.CGO_ENABLED = 0;

    ldflags = ["-s" "-w"];

    meta = {
      description = "gh extension: AES-256-GCM encrypted, chunked large-file drops straight to private GitHub repos";
      homepage = "https://github.com/shaoyanji/gh-paradrop";
      mainProgram = "gh-paradrop";
      platforms = lib.platforms.unix;
    };
  }
