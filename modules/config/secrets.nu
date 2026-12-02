# modules/config/secrets.nu
# Sane, high-performance secrets loader and CLI for Nushell.
#
# Design invariants:
# 1. Zero shell-startup lag: Caches decrypted secrets in user tmpfs RAM (/run/user/<uid>/nushell-secrets.json).
#    Subsequent shell opens load secrets in ~200 µs without spawning sops or hitting TPM/disk.
# 2. Hardware-aware: Detects TPM 2.0 identity (tpm-identity.txt) vs software key (keys.txt).
# 3. Dynamic path resolution: Finds apikeys.yaml across standard repo locations ($env.NIXCONFIG_DIR, ~/Documents/nixconfig, etc.).
# 4. Fallback to sops-nix in-memory secrets (~/.config/sops-nix/secrets/) if apikeys.yaml is absent.
# 5. Zero network requests on shell launch. No blocking Bitwarden calls on startup.
# 6. Interactive commands: `secrets status`, `secrets list`, `secrets get`, `secrets reload`, `secrets edit`, `secrets clear`, `reload-secrets`.

# GitHub deliberately has no shell variable: sops already renders the
# credential into gh's hosts.yml and nix's access-tokens (modules/sops.nix),
# and a second copy in the environment shadowed those files for anything
# that reads a token first. One owner, not two.
const _SECRETS_YAML_MAP = {
  POP_FROM:                      "POP.FROM"
  POP_SIGNATURE:                 "POP.SIGNATURE"
  POP_SMTP_USERNAME:             "POP.SMTP.USERNAME"
  TODOIST_API_TOKEN:             "TODOIST.API.TOKEN"
  RESEND_API_KEY:                "RESEND.API.KEY"
  SUPERMEMORY_API_KEY:           "SUPERMEMORY.API.KEY"
  NVIDIA_API_KEY:                "NVIDIA.API.KEY"
  GROQ_API_KEY:                  "GROQ.API.KEY"
  OPENROUTER_API_KEY:            "OPENROUTER.API.KEY"
  GEMINI_API_KEY:                "GEMINI.API.KEY"
  INFRON_API_KEY:                "INFRON.API.KEY"
  CROWLLM_API_KEY:               "CROWLLM.API.KEY"
  CONTEXT_API_KEY:               "CONTEXT.API.KEY"
  COHERE_API_KEY:                "COHERE.API.KEY"
  OPENCODE_API_KEY:              "OPENCODE.API.KEY"
  AIHUBMIX_API_KEY:              "AIHUBMIX.API.KEY"
  BRAVE_API_KEY:                 "BRAVE.API.KEY"
  NOTION_API_KEY:                "NOTION.API.KEY"
  PANTRY_API_KEY:                "PANTRY.API.KEY"
  PYTHONANYWHERE_MYSQL_PASSWORD: "PYTHONANYWHERE.MYSQL.PASSWORD"
  PYTHONANYWHERE_API_TOKEN:      "PYTHONANYWHERE.API.TOKEN"
  TWITTER_BEARER_TOKEN:          "TWITTER.BEARER.TOKEN"
  MATAROA_BEARER_TOKEN:          "MATAROA.BEARER.TOKEN"
  IMPROVMX_API_KEY:              "IMPROVMX.API.KEY"
  IMPROVMX_DOMAIN:               "IMPROVMX.DOMAIN"
  NOIP_USERNAMES:                "NOIP.HOSTNAMES"
  NOIP_USERNAME:                 "NOIP.USERNAME"
  NOIP_PASSWORD:                 "NOIP.PASSWORD"
  CLOUDINARY_API_KEY:            "CLOUDINARY.API.KEY"
  CLOUDINARY_API_SECRET:         "CLOUDINARY.API.SECRET"
  CLOUDINARY_NAME:               "CLOUDINARY.NAME"
  TYPESAFE_API_KEY:              "TYPESAFE.API.KEY"
}

const _SOPS_NIX_REL_MAP = {
  GEMINI_API_KEY:        "gemini/api/key"
  OPENMETEO_API_KEY:     "openmeteo/api/key"
  NEOCITIES_API_KEY:     "neocities"
  AWS_ACCESS_KEY_ID:     "aws/access/key/id"
  AWS_SECRET_ACCESS_KEY: "aws/secret/access/key"
}

def _secrets_runtime_dir [] {
  let xdg = ($env.XDG_RUNTIME_DIR? | default "")
  if $xdg != "" {
    $xdg
  } else {
    $"/run/user/(^id -u | str trim)"
  }
}

def _secrets_cache_file [] {
  $"(_secrets_runtime_dir)/nushell-secrets.json"
}

def _secrets_key_file [] {
  let existing = ($env.SOPS_AGE_KEY_FILE? | default "")
  if $existing != "" {
    return $existing
  }
  [
    $"($env.HOME)/.config/sops/age/tpm-identity.txt"
    $"($env.HOME)/.config/sops/age/keys.txt"
  ]
  | where {|k| $k | path exists }
  | get -o 0
}

def _secrets_sops_path [] {
  let repo_env = ($env.NIXCONFIG_DIR? | default "")
  [
    ($env.SOPS_APIKEYS_PATH? | default "")
    (if $repo_env != "" { $"($repo_env)/modules/secrets/apikeys.yaml" } else { "" })
    $"($env.HOME)/Documents/nixconfig/modules/secrets/apikeys.yaml"
    $"($env.HOME)/nixconfig/modules/secrets/apikeys.yaml"
    $"($env.HOME)/repos/nixconfig/modules/secrets/apikeys.yaml"
    $"($env.HOME)/code/nixconfig/modules/secrets/apikeys.yaml"
    "/Volumes/data/projects/nixconfig/modules/secrets/apikeys.yaml"
    "/srv/data/projects/nixconfig/modules/secrets/apikeys.yaml"
  ]
  | where {|p| ($p != "") and ($p | path exists) }
  | get -o 0
}

# `stat` matches modules/shell/default.nix: GNU `-c` first, BSD `-f` on macOS.
def _secrets_stat_stamp [file: string] {
  if not ($file | path exists) {
    return ""
  }
  let gnu = (^stat -c "%Y-%s" $file | complete)
  if $gnu.exit_code == 0 {
    $gnu.stdout | str trim
  } else {
    let bsd = (^stat -f "%m-%z" $file | complete)
    if $bsd.exit_code == 0 { $bsd.stdout | str trim } else { "" }
  }
}

# Epoch mtime via `stat` (never `ls`, which is aliased to `eza` in config.nu).
def _secrets_mtime [file: string] {
  let gnu = (^stat -c "%Y" $file | complete)
  if $gnu.exit_code == 0 {
    $gnu.stdout | str trim | into int
  } else {
    let bsd = (^stat -f "%m" $file | complete)
    if $bsd.exit_code == 0 { $bsd.stdout | str trim | into int } else { 0 }
  }
}

def _secrets_get_nested [record, path: string] {
  let parts = ($path | split row ".")
  mut val = $record
  for $part in $parts {
    $val = ($val | get -o $part)
    if $val == null { return null }
  }
  $val
}

def --env _load_all_secrets [force_refresh: bool = false] {
  # 1. Ensure SOPS_AGE_KEY_FILE is set in environment if not already present
  let key_file = (_secrets_key_file)
  if ($env.SOPS_AGE_KEY_FILE? | default "") == "" and $key_file != null {
    load-env { SOPS_AGE_KEY_FILE: $key_file }
  }

  let cache_file = (_secrets_cache_file)

  # 2. Skip only when this process has already loaded THIS cache.
  # The stamp is the cache's identity (epoch seconds + size), matching
  # modules/shell/default.nix so bash and nushell agree on freshness.
  let stamp = (try { _secrets_stat_stamp $cache_file } catch { "" })
  if (not $force_refresh) and ($env.NU_SECRETS_LOADED? == "1") and ($stamp != "") and (($env.NU_SECRETS_STAMP? | default "") == $stamp) {
    return
  }

  let sops_path = (_secrets_sops_path)

  # 3. Fast-path: Check if RAM cache exists and is fresh
  if (not $force_refresh) and ($cache_file | path exists) {
    let cache_fresh = if ($sops_path != null) {
      try {
        (_secrets_mtime $cache_file) > (_secrets_mtime $sops_path)
      } catch { true }
    } else {
      true
    }

    if $cache_fresh {
      try {
        let secrets = (open $cache_file)
        load-env $secrets
        load-env {NU_SECRETS_LOADED: "1", NU_SECRETS_STAMP: $stamp}
        return
      } catch {
        # Corrupt cache, fall through to regenerate
      }
    }
  }

  # 4. Extract secrets from apikeys.yaml if available and sops is installed
  let has_sops = try {
    let found = (which sops | where path != "" | get -o 0)
    if $found == null { false } else { ($found.path | path exists) }
  } catch { false }

  mut collected = {}

  if ($sops_path != null and $has_sops) {
    let dec = (^sops -d $sops_path | complete)
    if $dec.exit_code == 0 {
      try {
        let yaml = ($dec.stdout | from yaml)
        for $k in ($_SECRETS_YAML_MAP | columns) {
          let dotted = ($_SECRETS_YAML_MAP | get $k)
          let v = (_secrets_get_nested $yaml $dotted)
          if $v != null {
            $collected = ($collected | merge {($k): $v})
          }
        }
      } catch {|err|
        if ($env.DEBUG_SECRETS? == "1") {
          print -e $"(ansi yellow)secrets.nu: failed to parse decrypted yaml: ($err.msg)(ansi reset)"
        }
      }
    } else if ($env.DEBUG_SECRETS? == "1") {
      print -e $"(ansi yellow)secrets.nu: sops decrypt failed: ($dec.stderr | str trim)(ansi reset)"
    }
  }

  # 5. Fallback/Augment from sops-nix in-memory secrets (~/.config/sops-nix/secrets)
  let sops_nix_dir = $"($env.HOME)/.config/sops-nix/secrets"
  if ($sops_nix_dir | path exists) {
    for $k in ($_SOPS_NIX_REL_MAP | columns) {
      if ($collected | get -o $k) == null {
        let path = $"($sops_nix_dir)/($_SOPS_NIX_REL_MAP | get $k)"
        if ($path | path exists) {
          try {
            let secret_val = (open --raw $path | str trim)
            if ($secret_val != "") {
              $collected = ($collected | merge {($k): $secret_val})
            }
          } catch {}
        }
      }
    }
  }

  # 6. If any secrets were collected, write to tmpfs cache (0600) and load
  if ($collected | is-not-empty) {
    let cache_dir = ($cache_file | path dirname)
    if ($cache_dir | path exists) {
      try {
        ^install -m 600 /dev/null $cache_file
        $collected | to json | save -f $cache_file
      } catch {}
    }
    let written = (try { _secrets_stat_stamp $cache_file } catch { "" })
    load-env $collected
    load-env {NU_SECRETS_LOADED: "1", NU_SECRETS_STAMP: $written}
  }
}

def --env _secrets_unset_all [] {
  let all_keys = (($_SECRETS_YAML_MAP | columns) ++ ($_SOPS_NIX_REL_MAP | columns) | uniq)
  for k in $all_keys {
    hide-env --ignore-errors $k
  }
  hide-env --ignore-errors NU_SECRETS_LOADED
  hide-env --ignore-errors NU_SECRETS_STAMP
}

# Invalidate tmpfs cache and reload secrets into the current shell
export def --env reload-secrets [] {
  let cache_file = (_secrets_cache_file)
  if ($cache_file | path exists) {
    try { rm -f $cache_file }
  }
  _secrets_unset_all
  _load_all_secrets true
}

# Invalidate tmpfs cache and reload secrets (namespaced alias for reload-secrets)
export def --env "secrets reload" [] {
  reload-secrets
}

# Show secrets backend status without printing any secret values
export def "secrets status" [] {
  let cache_file = (_secrets_cache_file)
  let all_keys = (($_SECRETS_YAML_MAP | columns) ++ ($_SOPS_NIX_REL_MAP | columns) | uniq)
  let loaded = ($all_keys | where {|k| not ($env | get -o $k | is-empty) } | length)
  {
    key_file: (_secrets_key_file | default "-")
    sops_path: (_secrets_sops_path | default "-")
    cache_file: $cache_file
    cache_exists: ($cache_file | path exists)
    stamp: ($env.NU_SECRETS_STAMP? | default "")
    loaded: $loaded
    tracked: ($all_keys | length)
  }
}

# List every tracked secret and whether it is loaded (never prints values)
export def "secrets list" [] {
  let yaml_rows = (
    $_SECRETS_YAML_MAP
    | columns
    | each {|k|
      {
        name: $k
        source: "apikeys.yaml"
        set: (not ($env | get -o $k | is-empty))
      }
    }
  )
  let sops_nix_only = (
    $_SOPS_NIX_REL_MAP
    | columns
    | where {|k| not ($k in ($_SECRETS_YAML_MAP | columns)) }
    | each {|k|
      {
        name: $k
        source: "sops-nix"
        set: (not ($env | get -o $k | is-empty))
      }
    }
  )
  $yaml_rows ++ $sops_nix_only | sort-by name
}

# Safely read a single secret from the environment (fails cleanly if missing)
export def "secrets get" [name: string] {
  let val = ($env | get -o $name)
  if ($val | is-empty) {
    error make { msg: $"Secret ($name) is not set — run 'secrets status' or 'secrets reload'" }
  }
  $val
}

# Edit apikeys.yaml in sops and reload the updated secrets into this shell
export def --env "secrets edit" [] {
  let sops_path = (_secrets_sops_path)
  if $sops_path == null {
    error make { msg: "Could not locate modules/secrets/apikeys.yaml (set NIXCONFIG_DIR or SOPS_APIKEYS_PATH)" }
  }
  let key_file = (_secrets_key_file)
  if $key_file != null and ($env.SOPS_AGE_KEY_FILE? | default "") == "" {
    load-env { SOPS_AGE_KEY_FILE: $key_file }
  }
  ^sops $sops_path
  reload-secrets
}

# Remove the tmpfs secrets cache and unset tracked secrets in this shell
export def --env "secrets clear" [] {
  let cache_file = (_secrets_cache_file)
  if ($cache_file | path exists) {
    rm -f $cache_file
  }
  _secrets_unset_all
}

export-env {
  _load_all_secrets false
}
