# modules/user/ai/dsh-launcher.shadow.nix — archive of the retired dsh launchers.
# The remote client retired with its shadowed delphi target; the local launcher
# was consumerless and left the live chain in the 2026-11-29 prune. Revive from
# git history as a live module, never by importing this no-op. The `dsh` CLI
# itself stays: scripts/dispatch.sh routes to it.
_: {
  # --- was the dshRemote let binding ----------------------------------------
  # dshRemote = import self.modules."scripts.dsh-remote" {inherit pkgs;};
  # (the script module itself stays — a value library, not a service)

  # --- was in home.packages -------------------------------------------------
  # home.packages = [dshRemote] ++ lib.optional (config.profiles.ai.tier == "full") dshLocal;

  # --- was in home.file alongside the deepseek icon --------------------------
  # ".local/share/applications/dsh-remote.desktop".text = desktop
  #   "DeepSeek Harness (Remote)"
  #   "Open the harness running on the worker"
  #   "dsh-remote"
  #   "ai;agent;dsh;deepseek;remote;browser";
}
