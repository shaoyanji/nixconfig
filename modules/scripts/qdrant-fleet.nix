# design: .agents/skills/qdrant-fleet/SKILL.md
{pkgs, ...}:
pkgs.writeShellApplication {
  name = "qdrant-fleet";
  runtimeInputs = with pkgs; [python3];
  text = ''
    exec python3 ${./qdrant-fleet.py} "$@"
  '';
}
