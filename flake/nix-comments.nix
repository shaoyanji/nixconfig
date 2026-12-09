# Shrink-only census; classifier `lib/nix-comments.nix`, gate `flake/policies.nix#nix-comments-are-pointers`.
{
  lib,
  paths,
}: let
  ceiling = 5929;
  datedCeiling = 125;
in
  (import ../lib/nix-comments.nix {inherit lib paths;})
  // {
    inherit ceiling datedCeiling;
  }
