# frieren's nginx edge: every *.frieren.lan vhost, the allow-lists and the TLS shape.
# Whys and retirements: note frieren-ops-history; runbook .agents/deploy/hosts/frieren.md.
{
  self,
  lib,
  config,
  pkgs,
  systemdJobs,
  ...
}: let
  # LAN wildcard TLS: private CA (modules/config/tls/frieren-lan-ca.pem, trusted fleet-wide via
  # security.pki) signs *.frieren.lan; the leaf key is sops-rendered at /run/secrets/tls-frieren-wildcard-key.
  # Bitwarden clients refuse plain HTTP, so vault (and HA) must be served over TLS.
  # Direct path (NO toString): the store snapshot must keep its string context so the pem lands in
  # the system closure — with toString the file can be absent at activation and nginx fails with
  # "cannot load certificate".
  tlsCertificate = ../../modules/config/tls/frieren-lan-wildcard.pem;
  tlsCertificateKey = "/run/secrets/tls-frieren-wildcard-key";

  # The tailnet FQDN needs its own certificate: a browser pointed at `frieren.<tailnet>.ts.net`
  # rejects the `*.frieren.lan` wildcard (name mismatch) — why the tailnet URL looked unreachable
  # while the LAN one worked. `tailscale cert` issues a publicly trusted one; the renewal unit below
  # refreshes before the 90-day expiry, the key group-readable for nginx.
  tailnetName = "frieren.cloudforest-kardashev.ts.net";
  tailnetCertDir = "/var/lib/tailscale-certs";
  tailnetCertificate = "${tailnetCertDir}/${tailnetName}.crt";
  tailnetCertificateKey = "${tailnetCertDir}/${tailnetName}.key";

  # Served from a MUTABLE path: a store path in this closure means a markdown edit forces a frieren
  # rebuild. `task dev:site:deploy` renames a temporary sibling into place; the script below settles the link before rooting.
  docsRoot = "/var/lib/fleet-docs-site/current";

  fleetDocsGcRoot = pkgs.writeShellScript "fleet-docs-gc-root" ''
    set -eu
    link=${lib.escapeShellArg docsRoot}
    ${pkgs.coreutils}/bin/sleep 1
    target="$(${pkgs.coreutils}/bin/readlink -f "$link" 2>/dev/null || true)"
    for _ in {1..5}; do
      ${pkgs.coreutils}/bin/sleep 1
      next="$(${pkgs.coreutils}/bin/readlink -f "$link" 2>/dev/null || true)"
      [ "$next" = "$target" ] && break
      target="$next"
    done
    if [ -z "$target" ] || [ ! -d "$target" ]; then
      echo "fleet-docs-gc-root: $link has no readable target; nothing to root"
      exit 0
    fi
    case "$target" in
      /nix/store/*) ;;
      *)
        echo "fleet-docs-gc-root: $target is outside the Nix store; nothing to root"
        exit 0
        ;;
    esac
    rootdir=/nix/var/nix/gcroots/fleet-docs-site
    name="$(${pkgs.coreutils}/bin/basename "$target")"
    root="$rootdir/$name"
    ${pkgs.coreutils}/bin/mkdir -p "$rootdir"
    if [ ! -L "$root" ]; then
      ${config.nix.package}/bin/nix-store --add-root "$root" --indirect --realise "$target" >/dev/null
    fi
    for old in "$rootdir"/*; do
      [ -L "$old" ] || continue
      [ "$old" = "$root" ] || ${pkgs.coreutils}/bin/rm -f "$old"
    done
    echo "fleet-docs-gc-root: rooted $target"
  '';

  fleetDocsGcRootJob = systemdJobs.mkTimerJob {} {
    description = "Root the deployed fleet docs site against garbage collection";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${fleetDocsGcRoot}";
      TimeoutStartSec = "2min";
      Nice = 15;
      IOSchedulingClass = "idle";
    };
    timerDescription = "Keep the deployed fleet docs site out of the garbage collector";
    onCalendar = "hourly";
    randomizedDelaySec = "2min";
  };

  # The cache policy for compiled static trees, shared with the UDS bridge (modules/config/nginx-static-cache.nix) so the two servers cannot disagree.
  staticCache = import ../../modules/config/nginx-static-cache.nix;

  # FTL's admin UI binds loopback only (hosts/frieren/dns.nix). The address reads back from that
  # declaration instead of repeating the port here, so bind and proxy cannot drift apart.
  piholeUi = "http://${lib.head (lib.splitString "," config.services.pihole-web.ports)}";

  # TLS vhost boilerplate as a pipe: `spec |> mkTlsVhost` — the spec carries only what differs
  # (locations, aliases, a custom listen); the wildcard cert pair and addSSL come from here.
  # A spec's `listen` overrides the LAN pair (ha, whose :80 listener the service-exposure registry contributes).
  lanTlsListen = [
    {
      addr = "0.0.0.0";
      port = 80;
    }
    {
      addr = "0.0.0.0";
      port = 443;
      ssl = true;
    }
  ];
  mkTlsVhost = spec:
    {
      addSSL = true;
      listen = lanTlsListen;
      sslCertificate = tlsCertificate;
      sslCertificateKey = tlsCertificateKey;
    }
    // spec;

  # COMPILED from the service registry in `config`, never a hand-kept list: an old list outlives
  # the services it names. Asserted in modules/services/service-portal.nix.
  landingPage = config.services.servicePortal.pages.lan;
  tailscaleCertFrierenJob = systemdJobs.mkTimerJob {} {
    description = "Issue/renew the Tailscale TLS certificate for ${tailnetName}";
    after = [
      "tailscaled.service"
      "network-online.target"
    ];
    wants = [
      "tailscaled.service"
      "network-online.target"
    ];
    before = ["nginx.service"];
    wantedBy = ["multi-user.target"];
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      mkdir -p ${tailnetCertDir}
      # `after=tailscaled.service` is order, not a netmap; this job races the control plane on every boot. .agents/deploy/hosts/frieren.md
      for _ in {1..60}; do
        ${config.services.tailscale.package}/bin/tailscale status --json 2>/dev/null \
          | grep -q '"BackendState": *"Running"' && break
        sleep 2
      done
      ${config.services.tailscale.package}/bin/tailscale cert \
        --cert-file ${tailnetCertificate} \
        --key-file ${tailnetCertificateKey} \
        ${tailnetName}
      chown root:nginx ${tailnetCertificateKey}
      chmod 640 ${tailnetCertificateKey}
      chmod 644 ${tailnetCertificate}
    '';
    onCalendar = "daily";
    randomizedDelaySec = "1h";
  };
in {
  imports = [self.modules."services.service-portal"];

  # The publish path is a symlink, so the directory must exist before nginx reads it; `d` leaves an existing symlink alone.
  systemd.tmpfiles.rules = [
    "d /var/lib/fleet-docs-site 0775 root users -"
  ];

  systemd.services.fleet-docs-gc-root = fleetDocsGcRootJob.service;
  systemd.timers.fleet-docs-gc-root = fleetDocsGcRootJob.timer;
  systemd.paths.fleet-docs-gc-root = {
    description = "Root a newly published fleet docs site";
    wantedBy = ["multi-user.target"];
    pathConfig.PathChanged = "/var/lib/fleet-docs-site";
  };

  # EXP-024: serve the same compiled site the vhost serves, over a UNIX socket. The bridge takes the site as a value, so one eval instantiates it once.
  services.udsStaticBridge = {
    enable = true;
    socketPath = "/run/uds-docs/docs.sock";
    root = docsRoot;
  };

  # --- Service portal: the page, from the registry ----------------------------
  # One entry per card. Keys under `exposed` services are the `profiles.serviceExposure` keys, so
  # address and badge come from the firewall and vhost; the rest name a vhost this file serves.
  # A key matching neither is a card nothing serves: modules/services/service-portal.nix asserts it.
  services.servicePortal = {
    enable = true;
    title = "frieren";
    subtitle = "24/7 primary fleet NAS & core services · 192.168.3.25 / 100.97.61.65";
    groups = [
      "Storage, Media & Documents"
      "Operations & Fleet Infrastructure"
    ];
    entries = {
      # --- exposure rows (address derived from profiles.serviceExposure) ------
      immich = {
        title = "Immich";
        description = "Personal photo & video cloud with facial recognition and semantic AI search.";
        group = "Storage, Media & Documents";
      };
      paperless = {
        title = "Paperless-ngx";
        description = "Document archive, automated OCR indexing, full-text search, and tagging.";
        group = "Storage, Media & Documents";
      };
      jellyfin = {
        title = "Jellyfin";
        description = "Media streaming server for movies, television, audiobooks, and music.";
        group = "Storage, Media & Documents";
      };
      ariang = {
        title = "AriaNg";
        description = "Web frontend for the aria2 network RPC download daemon.";
        group = "Storage, Media & Documents";
      };
      kiwix = {
        title = "Kiwix";
        description = "Offline Wikipedia & ArchWiki reader with full-text search.";
        group = "Storage, Media & Documents";
      };
      home-assistant = {
        title = "Home Assistant";
        description = "Home automation hub, Zigbee/ESPHome control, and server battery telemetry.";
        group = "Operations & Fleet Infrastructure";
        scheme = "https";
      };
      # `status.frieren.lan` (uptime-kuma) and `monitors.frieren.lan` (gatus) are
      # gone as of 2026-11-04: both dashboards were retired from this host. The
      # fleet's checks run on delphi's gatus, whose alert webhook posts back to
      # this host's SimpleX bridge.
      scrutiny = {
        title = "Scrutiny";
        description = "Hard drive S.M.A.R.T. monitoring and drive health analysis dashboard.";
        group = "Operations & Fleet Infrastructure";
      };
      harmonia = {
        title = "Harmonia";
        description = "Local LAN Nix binary cache, serving signed packages at wire speed.";
        group = "Operations & Fleet Infrastructure";
      };

      # --- vhosts this file serves, outside the exposure registry -------------
      audiobookshelf = {
        title = "Audiobookshelf";
        description = "Self-hosted audiobook & podcast streamer with playback sync and mobile apps.";
        group = "Storage, Media & Documents";
        vhost = "audiobooks.frieren.lan";
      };
      transmission = {
        title = "Transmission";
        description = "Leech-only BitTorrent client for ISOs, datasets and open-access papers.";
        group = "Storage, Media & Documents";
        vhost = "torrent.frieren.lan";
      };
      paste = {
        title = "Paste Bin";
        description = "LAN paste bin — upload over SSH with `pb`, 30-day expiry.";
        group = "Storage, Media & Documents";
        vhost = "frieren.lan";
        href = "http://paste.frieren.lan";
      };
      vaultwarden = {
        title = "Vaultwarden";
        description = "Bitwarden-compatible vault for passwords and 2FA TOTP codes.";
        group = "Operations & Fleet Infrastructure";
        vhost = "vault.frieren.lan";
        href = "https://vault.frieren.lan";
      };
      fleet = {
        title = "Fleet Control Plane";
        description = "Aki hypermedia docs, host inventory & Nix closure explorer.";
        group = "Operations & Fleet Infrastructure";
        vhost = "fleet.frieren.lan";
      };
      pihole = {
        title = "Pi-hole DNS";
        description = "Resolver admin: query log, allow/deny lists, blocklist status and per-client stats.";
        group = "Operations & Fleet Infrastructure";
        vhost = "pihole.frieren.lan";
        href = "https://pihole.frieren.lan/";
      };
    };

    # Mount-card links derive the URL in modules/services/service-portal.nix.
    tailnetHost = tailnetName;

    mounts = {
      # Task control plane (modules/services/task-web.nix) — RCE by design, mount = fence.
      task-web = {
        port = 8451;
        upstream = "http://127.0.0.1:${toString config.services.taskWeb.port}";
        title = "Task control";
        description = "The whole Taskfile as a page: fuzzy-find a recipe, run it on frieren, stream the output.";
        group = "Operations & Fleet Infrastructure";
        requires = ["task-web.service"];
      };
    };
  };

  systemd.services.tailscale-cert-frieren = tailscaleCertFrierenJob.service;

  systemd.timers.tailscale-cert-frieren = tailscaleCertFrierenJob.timer;

  # --- eval-time guards for the reverse proxy ---------------------------------
  # Each assertion here is a mistake that was actually made and cost an outage:
  # a TLS listener that handshakes with no certificate, and an unknown Host that
  # lands on whichever service vhost happens to serialise first (2026-10-26:
  # frieren.<tailnet>.ts.net served Audiobookshelf). They fail the evaluation,
  # so the host cannot be built or switched into that state.
  assertions = let
    onTls = v: builtins.any (l: (l.port or 80) == 443) (v.listen or []);
    tlsVhosts = lib.filterAttrs (_: onTls) config.services.nginx.virtualHosts;
    certless = lib.filterAttrs (_: v: v.sslCertificate == null && v.useACMEHost == null) tlsVhosts;
    defaults = lib.filterAttrs (_: v: v.default or false) tlsVhosts;

    # Every server_name is claimed by exactly one vhost per port. nginx answers
    # a duplicate with `[warn] conflicting server name ... ignored` and keeps
    # the block that serialises first, so the loser is silently unreachable by
    # that name and `nginx -t` still passes (2026-10-28: atuin.frieren.lan
    # claimed 192.168.3.25 on :80, which sorted before the portal, and the
    # bare LAN address served atuin's 404 instead of the landing page).
    claims = lib.concatMap (
      vname: let
        v = config.services.nginx.virtualHosts.${vname};
        names = [vname] ++ (v.serverAliases or []);
        ports = map (l: l.port or 80) (v.listen or [{port = 80;}]);
      in
        lib.concatMap (port: map (name: {inherit name port vname;}) names) ports
    ) (config.services.nginx.virtualHosts |> builtins.attrNames);
    byName = lib.groupBy (c: "${toString c.port}:${c.name}") claims;
    contested =
      lib.filterAttrs (
        _: group: lib.length (lib.unique (map (c: c.vname) group)) > 1
      )
      byName;
  in [
    {
      assertion = certless == {};
      message = "nginx: every vhost listening on :443 must declare sslCertificate (or useACMEHost) — a TLS listener without one handshakes with the wrong name. Offenders: ${toString (builtins.attrNames certless)}";
    }
    {
      assertion = defaults != {};
      message = "nginx: no vhost is the default on :443, so a Host that matches nothing (the tailnet FQDN, vault.frieren.lan upgraded to https) is answered by whichever vhost serialises first. Give the portal `default = true`.";
    }
    {
      assertion = contested == {};
      message = "nginx: the same server_name is claimed by two vhosts on one port, so nginx keeps whichever serialises first and the other is unreachable by that name. Offenders (port:name → vhosts): ${
        lib.concatStringsSep ", " (
          lib.mapAttrsToList (
            key: group: "${key} → ${lib.concatStringsSep " + " (lib.unique (map (c: c.vname) group))}"
          )
          contested
        )
      }";
    }
    {
      assertion = (config.services.nginx.virtualHosts.${tailnetName} or null) != null;
      message = "nginx: the tailnet entry point ${tailnetName} is not declared; https://${tailnetName}/ would fall through to the default vhost with a certificate that does not cover it.";
    }
  ];

  services.nginx = {
    enable = true;
    recommendedOptimisation = true;
    recommendedProxySettings = true;
    clientMaxBodySize = "50000M"; # Support multi-gigabyte video uploads to Immich/Paperless

    appendHttpConfig = ''
      proxy_headers_hash_max_size 1024;
      proxy_headers_hash_bucket_size 128;
    '';

    # Fetch/renew the tailnet certificate and hand nginx a readable key. A
    # missing certificate would stop nginx starting at all, so the unit runs
    # before it and is wanted by it.

    virtualHosts = {
      # Default portal / landing page
      "frieren.lan" =
        {
          default = true;
          serverAliases = [
            "nas.frieren.lan"
            "nas.lan"
            "frieren"
            "192.168.3.25"
            "frieren.local"
          ];
          # Both ports, both DEFAULT: an unknown Host lands on the first serialised vhost, and an
          # IPv6 client is refused. Why: .agents/deploy/hosts/frieren.md §"nginx default server".
          listen = [
            {
              addr = "0.0.0.0";
              port = 80;
              extraParameters = ["default_server"];
            }
            {
              addr = "[::]";
              port = 80;
              extraParameters = ["default_server"];
            }
            {
              addr = "0.0.0.0";
              port = 443;
              ssl = true;
              extraParameters = ["default_server"];
            }
            {
              addr = "[::]";
              port = 443;
              ssl = true;
              extraParameters = ["default_server"];
            }
          ];
          # addSSL is what makes the module emit ssl_certificate; the explicit
          # 443 listen above is what carries default_server.
          # Lancache discovery probes `/lancache-heartbeat` with the bare LAN
          # address as `Host:` (not a `*.steamcontent.com` name), so it lands on
          # this default vhost instead of the cache front. SteamPrefill refuses
          # to prefill without a 200 here (measured: LancacheNotFoundException).
          locations."= /lancache-heartbeat" = {
            return = "200 \"OK\"";
            extraConfig = ''
              add_header X-LanCache-Processed-By "frieren" always;
            '';
          };
          locations."/" = {
            root = landingPage;
          };
          # Regex expression enclosed in quotes so nginxfmt does not mistake '{8}' for an nginx block
          locations."~ \"^/([a-z0-9]{8}(\\.[a-zA-Z0-9]+)?)$\"" = {
            root = "/var/lib/paste";
            extraConfig = ''
              default_type text/plain;
            '';
          };
          # fleet-sentinel (modules/services/fleet-sentinel.nix). Served from
          # the default vhost so gatus can probe 127.0.0.1:80 without a
          # Host-header trick or a second listener; the human vhost below maps
          # the same directory at sentinel.frieren.lan.
          locations."/sentinel/" = {
            alias = "/var/lib/fleet-sentinel/www/";
            extraConfig = ''
              autoindex off;
              add_header Cache-Control "no-store";
            '';
          };
          # No `proxy_set_header Host` here: the recommended-headers include
          # already sets it, and a second copy makes nginx send two Host
          # headers, which Go's net/http rejects at parse time with a bare 400
          # before the handler sees the request (every delphi push, 2026-11-29).
          locations."= /sentinel/ingest" = {
            proxyPass = "http://unix:/run/fleet-sentinel/ingest.sock:/";
            extraConfig = ''
              client_max_body_size 64k;
            '';
          };
          locations."/paste/" = {
            alias = "/var/lib/paste/";
            extraConfig = ''
              autoindex off;
              default_type text/plain;
            '';
          };
          locations."/p/" = {
            alias = "/var/lib/paste/";
            extraConfig = ''
              autoindex off;
              default_type text/plain;
            '';
          };
          # Deliberately no route to `frieren-canary`: the guest is a runbook
          # sandbox that exists only while `task vm:canary:run` holds it, and a
          # vhost for a dormant guest is a per-host surface answering 504. A test
          # that needs HTTP runs its own listener inside the guest and reaches it
          # over the host-local bridge.
        }
        |> mkTlsVhost;

      # Vaultwarden moved to delphi 2026-11-02. The name, the TLS cert and the
      # DOMAIN the passkeys were enrolled against all stay here; only the
      # upstream crosses the tailnet. Ports are literal because the service
      # that owned them is no longer in this host's config.
      "vault.frieren.lan" =
        {
          locations."/" = {
            proxyPass = "http://100.123.145.53:8222";
            proxyWebsockets = true;
          };
          # 8222, not 3012: vaultwarden 1.30 removed the separate websocket
          # listener, and this host runs 1.37.4 — the old port refused every
          # /notifications/hub connection, which left live sync dead.
          locations."/notifications/hub" = {
            proxyPass = "http://100.123.145.53:8222";
            proxyWebsockets = true;
          };
          locations."/notifications/hub/negotiate" = {
            proxyPass = "http://100.123.145.53:8222";
          };
        }
        |> mkTlsVhost;

      # Anki sync moved to delphi 2026-11-02. Until it moved, the client URL was
      # `anki.frieren.lan:27701` — a hostname and a hole, no vhost. A vhost is
      # what survives a move, so the URL becomes the name alone.
      "anki.frieren.lan" =
        {
          locations."/" = {
            proxyPass = "http://100.123.145.53:27701";
          };
        }
        |> mkTlsVhost;

      "docs.frieren.lan" =
        {
          listen = [
            {
              addr = "0.0.0.0";
              port = 443;
              ssl = true;
            }
          ];
        }
        |> mkTlsVhost;

      # Home Assistant over TLS (web UI, companion apps and webhooks all want
      # a secure context). The backend binds 0.0.0.0:8123; this vhost is the
      # name-routed front end (raw :8123 stays open on the LAN as well).
      "ha.frieren.lan" =
        {
          # The service-exposure registry contributes the plain-HTTP :80 listener,
          # so the spec's listen overrides mkTlsVhost's pair with TLS-only.
          listen = [
            {
              addr = "0.0.0.0";
              port = 443;
              ssl = true;
            }
          ];
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString config.services.ha-stack.port}";
            proxyWebsockets = true;
          };
        }
        |> mkTlsVhost;

      "fleet.frieren.lan" =
        {
          serverAliases = [
            "control.frieren.lan"
            "explorer.frieren.lan"
          ];
          # addSSL is what emits the cert pair; a bare `listen ... ssl = true` refuses to start.
          # .agents/deploy/hosts/frieren.md §"nginx activations fail after the switch", item 2.
          locations."/" = {
            # The compiled registry and this host's own name are passed in: the site
            # renders the same evaluated data the host enforces, and its status
            # badge is read from the registry instead of being typed into markup.
            root = docsRoot;
            extraConfig = staticCache.html;
          };
          # Eight hex digits, never `{8}`: .agents/deploy/hosts/frieren.md §"nginx location brace trap".
          locations."~* \\.[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]\\.(?:css|js)$" = {
            root = docsRoot;
            extraConfig = staticCache.hashed;
          };
          # Live mainframe telemetry (Gap A)
          locations."= /data/live.json" = {
            alias = "/run/uds-docs/live.json";
            extraConfig = ''
              default_type application/json;
              add_header Cache-Control "no-cache, no-store, must-revalidate" always;
            '';
          };
        }
        |> mkTlsVhost;

      # `monitors.frieren.lan` was retired with this host's gatus on 2026-11-04;
      # the fleet's monitor UI is delphi's (http://100.123.145.53:8181/).

      # Fleet sentinel dashboard (static, reads status.json client-side).
      "sentinel.frieren.lan" =
        {
          serverAliases = ["sentinel"];
          locations."/" = {
            root = "/var/lib/fleet-sentinel/www";
            extraConfig = ''
              add_header Cache-Control "no-store";
            '';
          };
        }
        |> mkTlsVhost;

      # Transmission web UI (leech-only torrent client). RPC binds loopback
      # only (hosts/frieren/transmission.nix); this vhost is the sole path in,
      # so no raw :9091 LAN hole is opened. Same rationale as
      # vault.frieren.lan: not a profiles.serviceExposure entry.
      "torrent.frieren.lan" =
        {
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString config.services.transmission.settings.rpc-port}";
            proxyWebsockets = true;
          };
        }
        |> mkTlsVhost;

      # Pi-hole admin UI (blocklists, query log, per-client stats). FTL binds
      # `127.0.0.1:8080` and the bind is not widened: this vhost is the LAN path
      # in, exactly like torrent.frieren.lan above. The UI stays enabled because
      # `services.pihole-ftl.lists` is loaded through its API — a build assertion
      # refuses the combination of lists with `webserver.port = ""`.
      "pihole.frieren.lan" =
        {
          serverAliases = ["pihole"];
          # FTL 6 serves the UI at `/`: nixpkgs pins webhome to "/" in
          # [webserver.paths] (web-apps/pihole-web.nix assigns it, no option), so
          # `/admin/` is a 404 straight from FTL. `/admin` is still the address
          # docs/frieren-access.md advertises and every Pi-hole bookmark assumes,
          # so the prefix is rewritten away HERE rather than by moving webhome:
          # FTL's own `/` -> `/admin/` redirect would emit an absolute URL and
          # leak the loopback bind (127.0.0.1:8080) to the browser behind this
          # proxy. FTL only ever sees `/` and `/api`, unchanged.
          locations."/" = {
            proxyPass = piholeUi;
            proxyWebsockets = true;
            extraConfig = ''
              # FTL validates the Host header against webserver.domain
              # (pi.hole in pihole.toml): passing the browser's $host
              # (pihole.frieren.lan) is a 403 on every path, measured
              # 2026-12-03 — so the vhost speaks the backend's own name.
              proxy_set_header Host pi.hole;
              # Query-log pages stream a long table; buffering them makes the
              # first paint wait for the whole response.
              proxy_buffering off;
            '';
          };
          # A prefix location, so it also catches deep links: `/admin/queries`
          # reaches `/queries` exactly as the UI would have linked it itself.
          # A path FTL itself does not serve (`/settings` on 6.7.1) still 404s —
          # the rewrite cannot invent a route. `break` keeps the rewritten URI for
          # proxyPass, which carries no path.
          locations."/admin" = {
            proxyPass = piholeUi;
            proxyWebsockets = true;
            extraConfig = ''
              rewrite ^/admin/?$ / break;
              rewrite ^/admin/(.*)$ /$1 break;
              # Same Host validation as `/`: pi.hole, never the browser's name.
              proxy_set_header Host pi.hole;
              proxy_buffering off;
            '';
          };
        }
        |> mkTlsVhost;

      # The tailnet entry point. Same portal, but with the certificate that
      # actually covers this name; proxying to loopback keeps one copy of the
      # portal's locations instead of a second, drifting declaration.
      ${tailnetName} = {
        listen = [
          {
            addr = "0.0.0.0";
            port = 443;
            ssl = true;
          }
          {
            addr = "[::]";
            port = 443;
            ssl = true;
          }
        ];
        # addSSL emits ssl_certificate; the paths alone handshake with no cert.
        addSSL = true;
        sslCertificate = tailnetCertificate;
        sslCertificateKey = tailnetCertificateKey;
        # Task control plane on :443 too (modules/services/task-web.nix); :8451 stays.
        locations."= /task-weather" = {
          return = "301 /task-weather/";
        };
        locations."/task-weather/" = {
          proxyPass = "http://127.0.0.1:${toString config.services.taskWeb.port}/";
          proxyWebsockets = true;
          extraConfig = ''
            # Run output is SSE — no buffer, no 60s chop.
            proxy_buffering off;
            proxy_read_timeout 1h;
          '';
        };
        locations."/" = {
          proxyPass = "http://127.0.0.1:80";
          proxyWebsockets = true;
          # No `proxy_set_header Host`: recommended-headers sets it, and a second is a 400.
          extraConfig = ''
            client_max_body_size 500M;
          '';
        };
      };

      # The appliance's own UI is HTTP-only (gokrazy serves plain HTTP, and
      # `tailscale cert` will not issue a certificate for another node's name),
      # so browsers that insist on HTTPS cannot open it. This vhost gives it an
      # HTTPS address with the LAN wildcard cert, proxying to its tailnet IP.
      "gok.frieren.lan" =
        {
          locations."/" = {
            proxyPass = "http://100.126.186.109:80";
            proxyWebsockets = true;
            extraConfig = ''
              client_max_body_size 1024M;
            '';
          };
        }
        |> mkTlsVhost;

      # Audiobookshelf web UI & streaming API
      "audiobooks.frieren.lan" =
        {
          serverAliases = [
            "audiobookshelf.frieren.lan"
            "books.frieren.lan"
            "audiobooks"
          ];
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString config.services.audiobookshelf.port}";
            proxyWebsockets = true;
            extraConfig = ''
              client_max_body_size 500M;
            '';
          };
        }
        |> mkTlsVhost;
    };
  };

  networking.firewall.allowedTCPPorts = [80 443];
}
