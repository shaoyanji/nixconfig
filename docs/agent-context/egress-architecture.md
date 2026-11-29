# Tailnet egress for scraping endpoints

Where a scrape leaves the fleet from, which exit is charged for it, and what
proves the wiring. The decision record is the `egress-architecture` note in
`AGENTS.nix` (`task ops:notes show ID=egress-architecture`); this page is the
procedure for an agent standing at a scraping endpoint.

The design follows one rule: **trust and geography belong to the exit, not to
the caller.** A source that bans datacenter ranges is reached from the
residential lease; a source that geo-filters is reached from the US; everything
else goes out of delphi. A scraper that picks its own exit reintroduces the
blocklist hit the design exists to prevent.

## One door

`fetch-broker` runs on delphi. It binds loopback `:8107`
(`services.fetchBroker.port`) and nothing opens that port in a firewall;
`tailscale serve` publishes it tailnet-only at **`:8469`**
(`services.fetchBroker.tailnetPort`) through the servicePortal mount. The mount
is the only way in, so a crawl is charged to the tailnet once and there is no
public vhost to find.

```bash
# from a tailnet host; the certificate comes from SNI, so a bare IP fails
curl -s https://delphi.<tailnet-domain>:8469/healthz        # {"ok":true}
curl -s https://delphi.<tailnet-domain>:8469/               # service, fetch, lanes
```

`POST /v1/fetch` takes one JSON object:

| Field | Values | Default | Note |
| :--- | :--- | :--- | :--- |
| `url` | absolute http(s) | — | normalized, then SHA-256 keyed |
| `lane` | `bulk` · `us` · `local` | `bulk` | lowercased; anything else is `400` |
| `want` | `body` · `text` · `html` · `raw` · `metadata` · `headers` · `render` | `body` | `render` is `local`-only |
| `cache` | bool | `true` | `false` skips the validator and the lane's cache |

The decoder is `DisallowUnknownFields`, so a typo (`{"lnae": …}`) is a `400`, not
a silently ignored field. `-timeout` is `45s` for one upstream fetch including a
retry, and `-max-body-bytes` is 8 MiB; past the cap the body is cut and
`truncated` is `true` rather than the request failing.

The response carries `upstream_lane` (where the bytes actually left from),
`fallback`, `cache_state`, `status`, `body_bytes` and `fetched_at`. **Read
`upstream_lane`, never assume it equals `lane`.**

## Three lanes

`bulk` is delphi's own NIC with no proxy hop. `us` and `local` are tinyproxy
forward proxies on other hosts, each bound to that host's tailnet address.

| Lane | Host | Proxy | AS / why | Clients |
| :--- | :--- | :--- | :--- | ---: |
| `bulk` | delphi | none | AS31898 Oracle Frankfurt, cheapest bytes, may be spent | — |
| `us` | lumi | `:8470` | AS401479 Database Mart KC, US geography | 4 |
| `local` | frieren | `:8471` | AS3320 Deutsche Telekom Waldkirch, residential trust | 16 |

Both proxies are configured identically in shape: `Listen` the address
`tailscale ip -4` reports (retried for up to 30 s while tailscaled comes up),
`Allow 100.64.0.0/10` and nothing else, `ConnectPort 443`, `DisableViaHeader Yes`.
The allow list is the security boundary: neither proxy is reachable from the LAN
or the internet, and neither will reach a non-443 port for the caller.

frieren's is `services.tailnetForwardProxy` (`modules/services/tailnet-forward-proxy.nix`,
port default `8471`, `maxClients` 16, a system unit). lumi's is the **user**
unit `fetch-us-proxy` in `hosts/lumi.nix`: it does not run until that account has
logged in, which is the first thing to check when `us` refuses.

### Address discipline

delphi runs `--accept-dns=false` with `~.` pinned to the fleet resolver, so no
`*.ts.net` name resolves there. Both lane URLs are therefore rendered from
`inventory.toml`:

```nix
usProxy    = "http://${config.fleet.inventory.hosts.lumi.network.tailscale_ip}:8470";
localProxy = "http://${config.fleet.inventory.hosts.frieren.network.tailscale_ip}:8471";
```

`-us-proxy` and `-local-proxy` have **no default**. `newBroker` refuses to start
when either is empty ("a lane with no proxy leaves by this host's own address"),
and `main.go` carries no address for either flag, so a build that loses the Nix
values exits nonzero instead of scraping from delphi.

## Order: validator, then lane

`fetchcache` (shared by the broker and three services) keys by SHA-256 of the
normalized URL and stores body, status, headers, ETag and fetched-at under
`cacheDir/<lane>`, one cache per lane, so a `bulk` hit never satisfies a `local`
request. Revalidation is `If-None-Match`; a `304` is the only zero-byte hit, and
there is no TTL. The broker consults it before a lane is touched, so a repeat
costs no lane bytes and no blocklist budget. `cache: false` bypasses it; use
that when measuring a lane, not when scraping routinely.

## Policy and retry

| Source answers a datacenter? | Lane |
| :--- | :--- |
| yes: RSS, sitemaps, Hugging Face, GitHub, corpora | `bulk` |
| geo-filtered to the US | `us` |
| residential IP only, or `want: render` | `local` |

Retry is **`us` → `bulk` only**, and it is visible: `fallback: true` with
`upstream_lane: "bulk"`. That is a geography claim silently becoming a Frankfurt
claim, so treat `fallback: true` as a signal to re-route the source, not as a
success. `local` is **never** retried: a blocklist hit is a fact about the exit,
and retrying it from delphi is how an IP gets burned twice.

`want: render` is refused with `400` on any lane but `local`. On `local` the
broker POSTs to the render door, `http://127.0.0.1:3002` by default
(`services.fetchBroker.renderDoor`), tried as `/v2/scrape` then `/scrape`. That
request travels through frieren's proxy, which resolves the loopback on frieren,
so firecrawl-local renders the page from the residential lease. Render
anywhere else and the page leaves from the wrong address while looking fine.

## Who actually scrapes, and the gap

There is **no in-repo client of `POST /v1/fetch` today.** Three delphi services
scrape through `fetchcache` directly, each with its own `http.Client` and no
proxy, so every one of them leaves by delphi's NIC without naming a lane:

| Service | Mount | Fetch path |
| :--- | :--- | :--- |
| `job-db-scraper` (job boards) | `:8464` | `modules/services/job-db-scraper/scrape.go:99` |
| `private-deals` (product/price watches) | `:8465` | `modules/services/private-deals/ingest.go:81` |
| `link-vault` (link extraction) | `:8468` | `modules/services/link-vault/extract.go:58` |

That is the `bulk` exit by another name: correct for a board that answers a
datacenter, wrong the moment one of them meets a residential-only source. Routing
any of them through the broker is open work; until then, a source that blocks
delphi is reached by calling `:8469` with the named lane, not by editing the
service.

**The false friend.** `job-db-scraper` has a `lane` column and a `?lane=` query
parameter. Those are *job-skill* lanes (DevOps, SRE, Platform, Cloud, Kubernetes,
NixOS, Linux), a different axis that never touches egress. `GET /api/stats` on
`:8464` returns them as `{"lanes": …}` and `?lane=` filters `GET /api/postings`;
the egress lanes are only ever `bulk`, `us`, `local`, and they exist only on
`:8469`.

## Adding or moving an endpoint

1. Name the lane in policy first. A new exit is a new proxy host, a new
   `*-proxy` flag with an empty default and a refusal that names it, and a line
   in `execArgs`. Never an address compiled into `main.go`.
2. Keep the lane port off every firewall list except a tailnet row
   (`lan = false`, `tailnet = true`), and bind the proxy to `tailscale ip -4`.
3. Address lanes by inventory `tailscale_ip`. A `*.ts.net` name resolves nowhere
   on delphi.
4. If prose changes, update the two pages a reader acts on in the same commit:
   this one and the port rows in [`../delphi-runtime.md`](../delphi-runtime.md).
   `checks:docs:egress` joins them to the modules.

## What proves it

| Check | Proves | Network |
| :--- | :--- | :--- |
| `checks:egress:identity` | the note records AS names, no public address | no |
| `checks:egress:route` | lanes are tailnet IPs, proxies bind the tailnet address, one door | no |
| `checks:egress:flags` | `execArgs` and `main.go` agree; lane flags have no default | no |
| `checks:docs:egress` | this page and the two port tables state the compiled ports, lane hosts and client counts | no |
| `checks:egress:lanes` | both proxies answer a `CONNECT`, with a bulk control | yes |
| `checks:egress:broker` | the door serves and a named lane arrives through it | yes |

`checks:quick` runs the four static ones plus the fixtures for the two live ones
(`:lanes:test`, `:broker:test`); the live probes run on their own because they
need the tailnet.

Read an exit code as well as a message. **`2` means cannot tell**: there is no
`inventory.toml`, or the bulk control could not reach the probe URL, so a lane's
failure says nothing about the lane. `1` means the claim is wrong, and the
message names both numbers. A lane that refuses in ~13 ms is a proxy that was
never started, not a network fault.

Related: [`../frieren-access.md`](../frieren-access.md) (the 8471 row and the
render door), [`../delphi-runtime.md`](../delphi-runtime.md) (the `:8469` mount),
[`../../AGENTS.md`](../../AGENTS.md) (the query surface).
