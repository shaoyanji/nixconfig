# lib/chain-spec.nix — the grammar of an inventory `module_chain` string, read by
# `flake/checks.nix` (`inventory-chain-features`) and by nothing else.
{lib}: let
  feature = "^[a-z0-9]+(-[a-z0-9]+)*$";
  isOp = w: w == "+" || w == "-";
  step = acc: w:
    if acc.error != null
    then acc
    else if isOp w
    then
      (
        if acc.pending != null
        then acc // {error = "'${acc.pending} ${w}' — two operators in a row";}
        else acc // {pending = w;}
      )
    else if acc.pending == null
    then acc // {error = "'${w}' — a feature with neither `+` nor `-` in front of it";}
    else if builtins.match feature w == null
    then acc // {error = "'${w}' — not a feature name";}
    else if acc.pending == "+"
    then
      acc
      // {
        pending = null;
        plus = acc.plus ++ [w];
      }
    else
      acc
      // {
        pending = null;
        minus = acc.minus ++ [w];
      };
in {
  # "a - b + c" -> base/minus/plus; no operator means prose, looked up whole (flake/checks.nix).
  parse = text: let
    words = builtins.filter (w: builtins.isString w && w != "") (builtins.split "[[:space:]]+" text);
    withOps = builtins.filter isOp words != [];
    walked =
      builtins.foldl' step {
        pending = null;
        plus = [];
        minus = [];
        error = null;
      }
      (
        if withOps
        then builtins.tail words
        else []
      );
    dangling =
      if walked.pending == null
      then null
      else "the expression ends on '${walked.pending}'";
  in {
    base =
      if withOps
      then builtins.head words
      else lib.trim text;
    inherit (walked) plus minus;
    error =
      if walked.error != null
      then walked.error
      else dangling;
  };
}
