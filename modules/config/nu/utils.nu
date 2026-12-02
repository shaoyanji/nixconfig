# =============================================================================
# utils.nu - Personal NuShell utility commands
# Category: General helpers, API clients, system integration
# =============================================================================

# Configuration constants for hardcoded paths and defaults
const CONFIG = {
  volumes: {
    data: "/Volumes/data"
    appimages: "/Volumes/data/appimages"
    audiobooks: "/Volumes/data/audiobooks"
    arr: "/Volumes/data/arr"
  }
  network: {
    microvm_ip: "192.168.83.10"
    microvm_bridge: "brlan"
  }
  gist: {
    movie_list_id: "f54acf4ff3274a96d3287003e7cdc988"
  }
}

def _ensure_json [val: any] {
  if ($val | describe | str starts-with "string") {
    $val | from json
  } else {
    $val
  }
}

def _utils_nixconfig_root [] {
  [
    ($env.NIXCONFIG_DIR? | default "")
    $"($env.HOME)/Documents/nixconfig"
    $"($env.HOME)/nixconfig"
    $"($env.HOME)/repos/nixconfig"
    $"($env.HOME)/code/nixconfig"
    "/Volumes/data/projects/nixconfig"
    "/srv/data/projects/nixconfig"
  ]
  | where {|p| ($p != "") and ($"($p)/flake.nix" | path exists) }
  | get -o 0
}

# =============================================================================
# Section: Network & API
# =============================================================================

# Fetches and displays current xkcd comic in kitty terminal
# Example: xkcd
export def xkcd [] {
  let comic = (_ensure_json (http get https://xkcd.com/info.0.json) | get img)
  with-env {TERM: "kitty"} {
    http get $comic | ^viu -
  }
}

# Interactive anime image search via Nekosia API
# Example: animepic
export def animepic [] {
  let tags = "random, catgirl, foxgirl, wolf-girl, animal-ears, tail, tail-with-ribbon, tail-from-under-skirt, cute, cuteness-is-justice, blue-archive, girl, young-girl, maid, maid-uniform, vtuber, w-sitting, lying-down, hands-forming-a-heart, wink, valentine, headphones, thigh-high-socks, knee-high-socks, white-tights, black-tights, heterochromia, uniform, sailor-uniform, hoodie, ribbon, white-hair, blue-hair, long-hair, blonde, blue-eyes, purple-eyes"
  let selected_tag = ($tags | split row ", " | input list -f)
  if $selected_tag == null { return }
  let api_url = $"https://api.nekosia.cat/api/v1/images/($selected_tag)"
  let image_url = (_ensure_json (http get $api_url) | get image.compressed.url)
  with-env {TERM: "kitty"} {
    http get $image_url | ^viu -
  }
}

# Fetches current weather from wttr.in as JSON
# Example: weather "Berlin"
export def weather [location: string = ""] {
  if ($location | is-empty) {
    http get "https://wttr.in/?format=j1"
  } else {
    http get $"https://wttr.in/($location | url encode)?format=j1"
  }
}

# Searches public APIs from public-api-lists repository
# Example: publicapi
export def "publicapi" [] {
  let url = "https://raw.githubusercontent.com/public-api-lists/public-api-lists/refs/heads/master/README.md"
  let rows = (
    http get $url
    | ^mdq ':-: /API|Description|Auth|HTTPS|CORS/ :-:' -l inline -o json
    | from json
    | get items.table.rows
    | flatten
    | uniq
    | each {|r| {api: ($r | get -o 0 | default ""), description: ($r | get -o 1 | default "")} }
  )
  let selected = ($rows | input list -f -d description)
  if $selected == null { return }
  $selected.api
}

# Uses ddgr to return abstract for a search term
# Example: "some search query" | util ddgr
export def "util ddgr" [] {
  let query = $in
  ^ddgr -n 1 --json --noua $query | from json | first | get abstract
}

# Prompts for search term and returns URL via fuzzy picker
# Example: browse
export def browse [] {
  let search_term = (input 'Search> ')
  if ($search_term | str trim | is-empty) { return }
  let choice = (^ddgr -n 25 --json $search_term | from json | input list -f -d title)
  if $choice == null { return }
  $choice | get url
}

# Returns markdown from a URL and renders in glow
# Example: browse | browsemd
export def "browsemd" [] {
  let url = $in
  let md = (http get $url | ^htmlq body -w -r script | ^html2markdown)
  $md | ^glow -
}

# Returns hyperlink from a URL
# Example: "https://example.com" | browse link
export def "browse link" [] {
  let url = $in
  http get $url | ^htmlq -w -a href a | lines | where {|l| $l != "" } | input list -f
}

# Scrapes markdown links from a URL
# Example: "https://example.com" | scrape md
export def "scrape md" [] {
  let url = $in
  let choice = (
    http get $url
    | ^mdq '#' -o json -l inline
    | from json
    | get items.0
    | flatten --all
    | input list -f
  )
  if $choice == null { return }
  $choice | get paragraph | ^mdq '[]()' -o json -l inline | from json | get items.link.url.0
}

# Returns markdown link from a markdown file URL
# Example: "https://example.com/README.md" | browse mdlink
export def "browse mdlink" [] {
  let url = $in
  let choice = (
    http get $url
    | ^mdq '-' -o json -l inline
    | from json
    | get items.list
    | flatten
    | get item
    | flatten
    | get paragraph
    | input list -f
  )
  if $choice == null { return }
  $choice | parse "{md} {description}" | get md | ^mdq '[]()' -o json | from json | get items.link.url.0
}

# Returns HTML body from a URL
# Example: "https://example.com" | browse html
export def "browse html" [] {
  let url = $in
  http get $url | ^htmlq body -w
}

# Searches and plays YouTube video via mpv + yt-dlp
# Example: ytfzf
export def ytfzf [] {
  let q = (input "YouTube search> ")
  if ($q | str trim | is-empty) { return }
  ^mpv --ytdl-format="bv+ba" $"ytdl://ytsearch1:($q)"
}

# Searches Nixpkgs via Jetify Nixhub API
# Example: nixpkgs ffmpeg
export def nixpkgs [query: string] {
  let url = $"https://search.devbox.sh/v2/search?q=($query | url encode)"
  let results = (_ensure_json (http get $url))
  let packages = ($results | get -o results | default [] | each {|p| {name: $p.name, summary: $p.summary} })
  if ($packages | is-empty) {
    print "No packages found"
  } else {
    $packages
  }
}

# Simple paste bin using envs.sh
# Example: "hello world" | 0file
export def "0file" [] {
  let content = $in
  let response = (http post --content-type multipart/form-data https://envs.sh { file: ($content | into binary) })
  print $response
}

# Proxy through improvmx API - adds email alias
# Requires: IMPROVMX_API_KEY, IMPROVMX_DOMAIN env vars
# Example: improvmx add
export def "improvmx add" [] {
  let api_key = ($env.IMPROVMX_API_KEY? | default "")
  if $api_key == "" {
    error make {msg: "Environment variable IMPROVMX_API_KEY is required (run 'secrets status')"}
  }
  let domain = ($env.IMPROVMX_DOMAIN? | default "")
  if $domain == "" {
    error make {msg: "Environment variable IMPROVMX_DOMAIN is required (run 'secrets status')"}
  }
  let alias = (input "alias (e, for e@domain)> ")
  if ($alias | str trim | is-empty) { return }
  let forward = (input "forwarded to > " --default ($env.POP_SMTP_USERNAME? | default ""))
  let payload = ({alias: $alias, forward: $forward} | to json)
  let headers = { Authorization: $"Basic api:($api_key)" }
  let url = $"https://api.improvmx.com/v3/domains/($domain)/aliases"
  http post -t application/json --headers $headers $url $payload
}

# Proxy through improvmx API - lists all aliases
# Requires: IMPROVMX_API_KEY, IMPROVMX_DOMAIN env vars
# Example: improvmx get
export def "improvmx get" [] {
  let api_key = ($env.IMPROVMX_API_KEY? | default "")
  if $api_key == "" {
    error make {msg: "Environment variable IMPROVMX_API_KEY is required (run 'secrets status')"}
  }
  let domain = ($env.IMPROVMX_DOMAIN? | default "")
  if $domain == "" {
    error make {msg: "Environment variable IMPROVMX_DOMAIN is required (run 'secrets status')"}
  }
  let headers = { Authorization: $"Basic api:($api_key)" }
  let url = $"https://api.improvmx.com/v3/domains/($domain)/aliases"
  _ensure_json (http get --headers $headers $url)
}

# =============================================================================
# Section: GitHub Utilities
# =============================================================================

# Creates a gist from a file in current directory
# Example: gist
export def gist [] {
  let file = (glob * --depth 1 | path basename | sort | input list -f)
  if $file == null { return }
  ^gh gist create $file
}

# Fuzzy selector for gist ID - returns selected gist record
# Output: record with column0 (id) and column1 (filename)
export def "gist id" [n: int = 50] {
  ^gh gist list -L $n
  | from tsv -n
  | input list -f -d column1
}

export def "gist edit" [] {
  let rec = (gist id)
  if $rec == null { return }
  ^gh gist edit $rec.column0
}

export def "gist view" [] {
  let rec = (gist id)
  if $rec == null { return }
  ^gh gist view $rec.column0
}

export def "gist clone" [] {
  let rec = (gist id)
  if $rec == null { return }
  ^gh gist clone $rec.column0
}

export def "gist save" [] {
  let rec = (gist id)
  if $rec == null { return }
  ^gh gist view $rec.column0 | save --force $rec.column1
}

# Compiles all .nu files from gists into a single gist.nu
export def "gist saveall nu" [n: int = 50] {
  let nu_gists = (
    ^gh gist list -L $n
    | from tsv -n
    | where {|el| ($el.column1 | path parse | get extension) == "nu" }
  )
  let urls = ($nu_gists | each {|elt| $"https://gist.githubusercontent.com/shaoyanji/($elt.column0)/raw/($elt.column1)" })
  let contents = ($urls | par-each {|elt| http get $elt })
  $contents | to text | save --force gist.nu
}

# =============================================================================
# Section: Movies & Entertainment
# =============================================================================

# Returns first search abstract for NYTimes top 100 movies
export def "movie abstract" [] {
  let gist_id = $CONFIG.gist.movie_list_id
  let choice = (^gh gist view $gist_id | lines | each { str replace -r '^(?:[1-9][0-9]?|100)\. ' "" } | input list -f)
  if $choice == null { return }
  $choice | util ddgr
}

# Opens movie in terminal browser - selects from NYTimes top 100
export def movie [] {
  let gist_id = $CONFIG.gist.movie_list_id
  let picked = (^gh gist view $gist_id | lines | each { str replace -r '^(?:[1-9][0-9]?|100)\. ' "" } | input list -f)
  if $picked == null { return }
  let results = (^ddgr --json --noua $picked | from json)
  let selected = ($results | input list -f -d title)
  if $selected == null { return }
  ^lynx $selected.url
}

# =============================================================================
# Section: Local Media & Files
# =============================================================================

# Plays audiobooks from local volume
export def audible [] {
  let folder = $CONFIG.volumes.audiobooks
  let books = (
    glob $"($folder)/**/*.m4b"
    | where {|p| not ($p | str contains '._') }
    | each {|p| {name: ($p | path parse | get stem), path: $p} }
  )
  let selected = ($books | input list -f -d name)
  if $selected == null { return }
  ^mpv $selected.path
}

# Reads QR code from PNG files in current directory
export def qrdecode [] {
  let images = (
    glob './**/*.png'
    | where {|p| not ($p | str contains '._') }
    | each {|p| {name: ($p | path parse | get stem), path: $p} }
  )
  let selected = ($images | input list -f -d name)
  if $selected == null { return }
  ^zbarimg $selected.path -q | split row 'QR-Code:' | get 1 | str trim
}

# Parses QR code as URL
# Example: qrdecode | qrdecode url
export def "qrdecode url" [] {
  let qr_content = ($in | str trim)
  $qr_content | url parse
}

# Parses QR code as VCF contact
# Example: qrdecode | qrdecode vcf
export def "qrdecode vcf" [] {
  let qr_content = $in
  $qr_content
  | lines
  | each { parse --regex '(?s)\A(?P<key>.*?):(?P<value>.*?)\z' }
  | flatten
}

# Opens PDF files from local volume
export def readpdf [] {
  let pdfs = (
    glob $"($CONFIG.volumes.arr)/**/*.pdf"
    | each {|p| {name: ($p | path parse | get stem), path: $p} }
  )
  let selected = ($pdfs | input list -f -d name)
  if $selected == null { return }
  start $selected.path
}

# Runs AppImage files from local volume
export def appimage [] {
  let folder = $CONFIG.volumes.appimages
  let apps = (
    glob $"($folder)/*.AppImage"
    | each {|p| {name: ($p | path parse | get stem), path: $p} }
  )
  let selected = ($apps | input list -f -d name)
  if $selected == null { return }
  ^appimage-run $selected.path
}

# =============================================================================
# Section: Email (Himalaya)
# =============================================================================

# Fetches and displays emails via himalaya
export def numail [
  num: int = 50
  w: int = 4
] {
  let cutoff_date = ($"($w) Weeks ago" | date from-human | format date "%Y-%m-%d")
  let envelopes = (^himalaya envelope list -s $num -o json $"after ($cutoff_date)" | from json)
  let selected = ($envelopes | input list -f -d subject)
  if $selected == null { return }
  let message = (^himalaya message -o json read $selected.id | from json | to md)
  $message | ^glow -
}

# Multi-select email deletion via himalaya
export def "numail clean" [] {
  let cutoff_date = ("3 Weeks ago" | date from-human | format date "%Y-%m-%d")
  let envelopes = (^himalaya envelope list -s 500 -o json $"after ($cutoff_date)" | from json)
  let selected = ($envelopes | input list -m -f -d subject)
  if ($selected | is-empty) { return }
  $selected | par-each {|msg| ^himalaya message delete $msg.id }
}

# =============================================================================
# Section: System & Tasks
# =============================================================================

# TOTP code fetcher via cloak
export def totp [] {
  let account = (open $"($env.HOME)/.cloak/accounts" | from toml | columns | input list -f)
  if $account == null { return }
  ^cloak view $account
}

# Todoist task viewer via fuzzy picker
export def todo [] {
  let tasks = (^todoist --csv --header list | from csv)
  $tasks | input list -f
}

# Interactive Taskfile task runner (uses structured `task --list-all --json`)
export def nutask [] {
  let tasks = (^task --list-all --json | from json | get tasks)
  let choice = ($tasks | input list -f -d name)
  if $choice == null { return }
  ^task $choice.name
}

# NixOS rebuild via nixconfig task plane
export def rebuild [] {
  let repo = (_utils_nixconfig_root)
  if $repo == null {
    error make {msg: "Could not locate nixconfig repo (set NIXCONFIG_DIR)"}
  }
  do {
    cd $repo
    ^task infra:rebuild:nixos
  }
}

# MicroVM launcher
export def "launch-microvm" [] {
  touch .agents workspace
  ^sudo ip link set microvm1 master $CONFIG.network.microvm_bridge up
  let known_hosts = $"($env.HOME)/.ssh/known_hosts"
  if ($known_hosts | path exists) {
    ^sed -i $"/($CONFIG.network.microvm_ip)/d" $known_hosts
  }
  ^ssh $CONFIG.network.microvm_ip
}

# =============================================================================
# Section: File Transformation
# =============================================================================

# Builds a PDF from piped string using enscript
export def makepdf [name: string] {
  let content = $in
  $content | ^enscript -B -fHelvetica10 -p - | ^ps2pdf - $"($name).pdf"
  if (which mupdf | is-not-empty) {
    ^mupdf $"($name).pdf"
  }
}

# Builds a graph PDF using graph-easy
export def graphpdf [name: string] {
  let content = $in
  $content | ^graph-easy --as=ps2 | ^ps2pdf - $"($name).pdf"
  if (which mupdf | is-not-empty) {
    ^mupdf $"($name).pdf"
  }
}

# Encrypts a file using age with user's SSH ed25519 public key
export def ageencrypt [name: string] {
  let pub = $"($env.HOME)/.ssh/id_ed25519.pub"
  if not ($pub | path exists) {
    error make {msg: $"SSH public key not found: ($pub)"}
  }
  ^age -R $pub -o $"($name).age" $name
}

# Decrypts a file using age with user's SSH ed25519 private key
export def agedecrypt [name: string] {
  let key = $"($env.HOME)/.ssh/id_ed25519"
  if not ($key | path exists) {
    error make {msg: $"SSH private key not found: ($key)"}
  }
  ^age -i $key -d $name
}

# Prefetches a URL and prints its SRI sha256 hash
export def nixhash [url: string] {
  ^nix store prefetch-file --json $url | from json | select storePath hash
}

# =============================================================================
# Section: Utilities
# =============================================================================

# Notification utility - runs a closure and notifies on completion
export def "notify on done" [
  task: closure
] {
  let start = (date now)
  let result = (do $task)
  let end = (date now)
  let total = ($end - $start | format duration sec)
  let body = $"Task completed in ($total)"
  if (which notify | is-not-empty) {
    ^notify -s "Task Finished" -t $body
  } else {
    print $"[notify] (ansi green)Task Finished(ansi reset) - ($body)"
  }
  $result
}
