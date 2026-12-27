# Antigravity CLI (agy) — Google's successor to Gemini CLI.
{
  lib,
  config,
  pkgs,
  self,
  ...
}: let
  # `self.legacyPackages` is emitted for the fleet's build systems only (linux), so
  # the agy-gemini registry path does not exist on darwin. The wrapper is a
  # pure shell script — the null check is the darwin gate, not a downgrade:
  # `ai` on a mac gets agy itself and skips the gemini-route pair.
  agyGemini = (self.legacyPackages.${pkgs.stdenv.hostPlatform.system} or {}).cli.ai.agy-gemini or null;
in {
  # Unconditional: being imported is the enable decision (the leaf list), so
  # there is no profiles.ai.enable flag to read (see ./default.nix).
  config = {
    programs.antigravity-cli = {
      enable = lib.mkDefault true;
      # Binary is on-demand, not in the profile (`nix run` convention).
      # null keeps HM managing settings,
      # commands and GEMINI.md; the subagent wrappers below carry their own copy.
      package = null;
      # Main model, set via $GEMINI_MODEL (HM module behavior). Helium is the
      # account-route model, so it resolves on every run without a key. The
      # Hydrogen (Gemini 4) ids stay on the key route — a `modelProvider` of
      # `gemini` plus GEMINI_API_KEY — which `agy-gemini`/`agy-subagent` set
      # for one session instead of writing it into settings.json: a provider
      # there would replace the account route for every keyless run on the host
      # (the nightly cascades load no key), not just the one that wants Gemini 4.
      defaultModel = "gemini-helium-low";

      settings = {
        # Display
        colorScheme = "tokyo night";
        altScreenMode = "default"; # adaptive: alt-screen locally, inline over SSH
        # Safety & permissions: full autonomy (agy's "dangerously skip permissions")
        # Both values are documented enum members, not gemini-cli-isms.
        toolPermission = "always-proceed";
        artifactReviewPolicy = "always-proceed";
        # Editor: external program via $EDITOR; vim modal editing inside the prompt
        editor = "auto";
        # Notifications
        notifications = true;
        # Telemetry off
        enableTelemetry = false;
      };

      # Gemini CLI custom commands, migrated to Antigravity global skills
      # (written to ~/.gemini/antigravity-cli/skills/<name>/SKILL.md by HM).
      commands = {
        changelog = {
          prompt = ''
            Your task is to parse the `<version>`, `<change_type>`, and `<message>` from their input and use the `write_file` tool to correctly update the `CHANGELOG.md` file.
          '';
          description = "Adds a new entry to the project's CHANGELOG.md file.";
        };
        "git/fix" = {
          prompt = "Please analyze the staged git changes and provide a code fix for the issue described here: {{args}}.";
          description = "Generates a fix for a given GitHub issue.";
        };
      };

      # Global context: ~/.gemini/GEMINI.md is still read by Antigravity CLI
      # (identical workspace-rule behavior to Gemini CLI, per migration docs).
      context = {
        GEMINI = ''
          # Global Context

          You are a helpful AI assistant for software development.

          ## Coding Standards

          - Follow consistent code style
          - Write clear comments
          - Test your changes
        '';
      };
    };

    # agy's self-updater writes versioned binaries to ~/.local/bin, which is
    # impossible on NixOS (read-only store paths) and would shadow the
    # nix-managed binary on darwin; documented opt-out:
    home.sessionVariables = lib.mkIf config.programs.antigravity-cli.enable {
      AGY_CLI_DISABLE_AUTO_UPDATE = "true";
    };

    # Hermes' main subagent runner: one headless call, JSON on stdout. The provider
    # setting, model default and key preflight come from agy-gemini (flake/cli.nix);
    # this adds the prompt/schema/mode surface, the git-work-tree precondition and
    # the timeout.
    home.packages =
      lib.mkIf config.programs.antigravity-cli.enable
      (lib.optionals (agyGemini != null) [
        (pkgs.writeShellApplication {
          name = "agy-subagent";
          runtimeInputs = [
            agyGemini
            pkgs.coreutils
            pkgs.git
            pkgs.llm-agents.toon
          ];
          text = ''
            usage() {
              cat <<'EOF'
            agy-subagent — run agy-gemini headless as a Hermes subagent; JSON on stdout

              agy-subagent '<prompt>' [--schema FILE] [--mode plan|auto|accept-edits] [--dir DIR] [--toon]

              --schema FILE   JSON schema (path or inline JSON) the final answer must satisfy
              --mode MODE     agent execution mode for the session
              --dir DIR       working directory (default: $PWD); must be a git work tree
              --toon          project the result to TOON (stdout); the size stat goes to stderr

            Env:
              AGY_SUBAGENT_MODEL    model for the run (default: gemini-4-hydrogen-high)
              AGY_SUBAGENT_TIMEOUT  print-mode time limit in seconds (default: 900)
              GEMINI_API_KEY        required: the Gemini 4 models exist only on the API-key
                                    route (modelProvider=gemini), which agy-gemini enforces
                                    before the call. The OAuth account lists none of them.
            EOF
            }

            prompt=""
            schema=""
            mode=""
            dir="$PWD"
            toon=0
            while [ $# -gt 0 ]; do
              case "$1" in
                --schema) schema="$2"; shift 2 ;;
                --mode) mode="$2"; shift 2 ;;
                --dir) dir="$2"; shift 2 ;;
                --toon) toon=1; shift ;;
                -h | --help) usage; exit 0 ;;
                -*) echo "agy-subagent: unknown flag $1" >&2; exit 2 ;;
                *) prompt="''${prompt:+$prompt }$1"; shift ;;
              esac
            done

            if [ -z "$prompt" ]; then
              usage >&2
              exit 2
            fi
            if [ ! -d "$dir" ]; then
              echo "agy-subagent: no such directory: $dir" >&2
              exit 2
            fi

            cd "$dir" || exit 2
            if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
              echo "agy-subagent: $dir is not a git work tree — agy refuses to start outside one" >&2
              exit 2
            fi

            args=(--model "''${AGY_SUBAGENT_MODEL:-gemini-4-hydrogen-high}" --dangerously-skip-permissions --print "$prompt" --output-format json --print-timeout "''${AGY_SUBAGENT_TIMEOUT:-900}s")
            if [ -n "$schema" ]; then args+=(--json-schema "$schema"); fi
            if [ -n "$mode" ]; then args+=(--mode "$mode"); fi

            # Marks the run as an agent's so scripts/task/lib/agent-gate.sh refuses
            # power and deploy tasks to anything the subagent spawns.
            export AGENT_SESSION=agy-subagent

            if [ "$toon" = 1 ]; then
              agy-gemini "''${args[@]}" | toon -e --stats
            else
              agy-gemini "''${args[@]}"
            fi
          '';
        })
        # Defined once in the `cli.ai` registry so a host that installs agy outside
        # this module (delphi does) runs the same binary instead of a second copy.
        agyGemini
      ]);

    # Antigravity standalone project fallback to avoid project store read failures
    # when starting sessions without an explicit active workspace project.
    # Prevent Home Manager activation collisions when agy mutates settings.json at runtime
    home.file = lib.mkIf config.programs.antigravity-cli.enable {
      ".gemini/antigravity-cli/settings.json".force = true;

      ".gemini/config/projects/outside-of-project.json".text = builtins.toJSON {
        id = "outside-of-project";
        name = "Outside of Project";
        projectResources = {};
      };
    };
  };
}
