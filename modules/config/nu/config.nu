# Stage-2 nushell configuration (UI, history, completions).
#
# This file is the source of truth for these settings; modules/shell/nushell.nix
# only `source`s it plus the interpolated pkgs paths it cannot know about. A
# nushell change is therefore a `.nu` diff that a shell can parse, not a Nix
# string that only the Nix parser sees.
#
# The task surface for the workflow modules lives in dispatch.nu: `nu-run` is
# the entrypoint — bare it lists tasks, `nu-run jobby:coverletter:render` runs
# the space-subcommand form `jobby coverletter render`.

$env.config = ($env.config? | default {} | merge deep {
  show_banner: false
  edit_mode: 'vi'
  history: {
    max_size: 100_000
    sync_on_enter: true
    file_format: "sqlite"
    isolation: false
  }
  completions: {
    case_sensitive: false
    quick: true
    partial: true
    algorithm: "fuzzy"
    external: {
      enable: true
      max_results: 100
    }
  }
})

# starship: a repo on the NAS answers `git status` in seconds — the automount
# on a client, and /srv/data on the NAS host itself — and starship has no
# per-directory module switch. STARSHIP_CONFIG is that switch —
# the prompt re-reads it on every render — so point it at the config without
# `git_status` while the cwd is under the mount. Bash twin:
# modules/shell/default.nix.
#
# A `pre_prompt` hook, not `env_change.PWD`: it runs on every prompt (before
# starship's PROMPT_COMMAND draws) so no `cd` hook has to fire and nothing can go
# stale, and `load-env` inside a hook block is preserved — the direnv integration
# in the generated config uses exactly this hook type and this call.
def _starship_config_for [pwd: string] {
  if $pwd == "/Volumes/data" or ($pwd | str starts-with "/Volumes/data/") or $pwd == "/srv/data" or ($pwd | str starts-with "/srv/data/") {
    $"($env.HOME)/.config/starship-no-git.toml"
  } else {
    $"($env.HOME)/.config/starship.toml"
  }
}

# devcache twin of modules/shell/default.nix: immutable fetch caches may be
# shared through the pool, incremental build caches stay local. The NAS exports
# are read-mostly content-addressed stores; NFS never sees cargo's hardlinked
# target dir or Go's small-file build cache. `/proc/mounts` is checked before
# `/Volumes/data`, because probing an offline automount costs several seconds.
$env.GOCACHE = $"($env.HOME)/.cache/go-build"
$env.CARGO_TARGET_DIR = $"($env.HOME)/.cache/cargo-target"
if ("/srv/data/devcache" | path exists) {
  $env.GOMODCACHE = "/srv/data/devcache/go-mod"
  $env.CARGO_HOME = "/srv/data/devcache/cargo-registry"
} else if ("/proc/mounts" | path exists) and ((open /proc/mounts) | str contains " /Volumes/data nfs") and ("/Volumes/data/devcache" | path exists) {
  $env.GOMODCACHE = "/Volumes/data/devcache/go-mod"
  $env.CARGO_HOME = "/Volumes/data/devcache/cargo-registry"
}

$env.config.hooks = ($env.config.hooks? | default {})
$env.config.hooks.pre_prompt = (
  $env.config.hooks.pre_prompt?
  | default []
  | append {|| load-env {STARSHIP_CONFIG: (_starship_config_for $env.PWD)} }
)
