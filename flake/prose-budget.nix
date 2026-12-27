# Body lines per page; gate flake/policies.nix#agent-prose-budget, reader .#proseBudget.
{lib}: let
  argueAbove = 200;
  pages = {
    ".agents/skills/agent-browser/SKILL.md" = 192;
    ".agents/skills/atuin/SKILL.md" = 155;
    ".agents/skills/calendar/SKILL.md" = 200;
    ".agents/skills/checks/SKILL.md" = 99;
    ".agents/skills/cpg/SKILL.md" = 199;
    ".agents/skills/google-drive/SKILL.md" = 55;
    ".agents/skills/jevdecide/SKILL.md" = 171;
    ".agents/skills/nix-module-sandboxing/SKILL.md" = 104;
    ".agents/skills/paradrop/SKILL.md" = 72;
    ".agents/skills/router/SKILL.md" = 68;
    ".agents/skills/stt/SKILL.md" = 74;
    ".agents/skills/tmux-panes/SKILL.md" = 112;
    ".agents/skills/voice-loop/SKILL.md" = 71;
    ".agents/skills/xs-turns/SKILL.md" = 128;
    "AGENTS.md" = 86;
    "modules/user/ai/skills/jev-ultrafast/SKILL.md" = 108;
    "modules/user/ai/skills/nix-preflight-editor/SKILL.md" = 50;
    "modules/user/ai/skills/simplex-admin/SKILL.md" = 192;
    "modules/user/ai/skills/system-triage-decision/SKILL.md" = 72;
    "modules/user/ai/skills/wiki-decision-recommend/SKILL.md" = 26;
    "modules/user/ai/skills/wsl-browser-controller/SKILL.md" = 74;
  };
  notes = {};
in {
  inherit argueAbove pages notes;
  total = lib.foldl' (acc: n: acc + n) 0 (builtins.attrValues pages);
}
