# Shrink-only census; classifier `lib/nix-comments.nix`, gate `flake/policies.nix#nix-comments-are-pointers`.
{
  lib,
  paths,
}: let
  ceiling = 5956;
  datedCeiling = 128;
in
  (import ../lib/nix-comments.nix {inherit lib paths;})
  // {
    inherit ceiling datedCeiling;
  }
