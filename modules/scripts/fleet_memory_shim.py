#!/usr/bin/env python3
"""Windowed xs event reader shared by fleet-memory.py and fleet-memory-hygiene.py.

The shim caps unfiltered /v1/events at maxLimit=200 but scans maxScan=2000
frames when `repo=` or `source=` is present. We union the newest page with
bounded repo/source windows, cache for XS_TTL (300 s) locally, and refuse
stale cache when the shim token is unavailable. No secret values are written.
"""
import collections, concurrent.futures, json, os, time, urllib.parse, urllib.request

XS_CACHE = os.path.expanduser("~/.local/state/fleet-memory/xs-window.json")
XS_TTL = int(os.environ.get("XS_TTL", "300"))


def windowed_events(xs_url, token, force=False):
    if len(token) < 32:
        return []
    cache = {"ts": 0, "events": []}
    if os.path.exists(XS_CACHE) and not force:
        try:
            cache = json.load(open(XS_CACHE))
        except (ValueError, OSError):
            pass
    if time.time() - cache.get("ts", 0) < XS_TTL:
        return cache["events"]

    def fetch(q):
        req = urllib.request.Request(xs_url + "/v1/events?" + q,
                                     headers={"Authorization": "Bearer " + token})
        for _ in range(2):
            try:
                with urllib.request.urlopen(req, timeout=15) as r:
                    return json.load(r).get("events", [])
            except Exception:
                time.sleep(0.2)
        return []

    found = {e["id"]: e for e in fetch("limit=200") if e.get("id")}
    base = list(found.values())
    repos = collections.Counter(e["subject"].split(":")[0] for e in base if ":" in e.get("subject", ""))
    srcs = collections.Counter(e.get("source", "") for e in base if e.get("source"))
    queries = ["repo=" + urllib.parse.quote(r) + "&limit=200" for r, _ in repos.most_common(6)]
    queries += ["source=" + urllib.parse.quote(s) + "&limit=200" for s, _ in srcs.most_common(6)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        for group in pool.map(fetch, queries):
            for e in group:
                if e.get("id"):
                    found.setdefault(e["id"], e)
    events = list(found.values())
    os.makedirs(os.path.dirname(XS_CACHE), exist_ok=True)
    json.dump({"ts": time.time(), "events": events}, open(XS_CACHE, "w"))
    return events
