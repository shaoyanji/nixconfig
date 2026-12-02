def _mataroa_headers [] {
  let tok = ($env.MATAROA_BEARER_TOKEN? | default "")
  if $tok == "" {
    error make { msg: "MATAROA_BEARER_TOKEN is not set (run `secrets status` or `secrets reload`)" }
  }
  { Authorization: $"Bearer ($tok)" }
}

export def mget [] {
  let url = "https://mataroa.blog/api/posts/"
  let blob = (http get -H (_mataroa_headers) $url)
  let choice = ($blob | get post_list | get slug | input list -f)
  if $choice == null { return }
  http get -H (_mataroa_headers) $"($url)($choice)/"
}

export def mpost [] {
  let url = "https://mataroa.blog/api/posts/"
  let title = (input "title> ")
  if ($title | str trim | is-empty) { return }
  let body = (^gum write)
  {title: $title, body: $body}
  | to json
  | http post -t application/json -H (_mataroa_headers) $url
}

export def mpublish [] {
  let url = "https://mataroa.blog/api/posts/"
  let blob = (http get -H (_mataroa_headers) $url)
  let drafts = ($blob | get post_list | where published_at == null | get slug)
  if ($drafts | is-empty) {
    print "No unpublished drafts."
    return
  }
  let choice = ($drafts | input list -f)
  if $choice == null { return }
  let publish = (date now | format date "%Y-%m-%d")
  {published_at: $publish}
  | to json
  | http patch -t application/json -H (_mataroa_headers) $"($url)($choice)/"
}

export def medit [] {
  let url = "https://mataroa.blog/api/posts/"
  let blob = (http get -H (_mataroa_headers) $url)
  let posts = ($blob | get post_list)
  let choice = ($posts | get slug | input list -f)
  if $choice == null { return }
  let selection = ($posts | where slug == $choice | first)
  let title = (input -d ($selection | get -o title | default "") "title> ")
  let body = (^gum write --value ($selection | get -o body | default ""))
  {title: $title, body: $body}
  | to json
  | http patch -t application/json -H (_mataroa_headers) $"($url)($choice)/"
}
