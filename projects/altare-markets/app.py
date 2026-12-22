#!/usr/bin/env python3
"""Altare Markets — read-only dashboard / JSON API / screener for overflow-worker stock quotes.

Stdlib only (Python 3.8+). Serves the data the Altare overflow worker writes to
DATA_DIR (default /root/work/stocks/data): ticker.json {"updated_at","quotes"} or
quotes-YYYY-MM-DD.csv / prices-YYYY-MM-DD.csv. Never writes to the data dir.

Endpoints:
  GET /              self-contained HTML dashboard (auto-refresh 60s)
  GET /api/data      {"source","updated_at","count","quotes":[...]}
  GET /api/screener?sort=change|changePercent|last|name&n=20
  GET /healthz       200 when data present, 503 when empty
"""
import argparse
import csv
import glob
import json
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

CACHE_TTL = 5.0
_cache = {}
_cache_lock = threading.Lock()
DATA_DIR = "/root/work/stocks/data"


def _pick(row, keys, default=None):
    for k in keys:
        v = row.get(k)
        if v is not None and v != "":
            return v
    return default


def _num(v):
    if v is None or v == "":
        return None
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def normalize(row):
    """Map a Yahoo-ish quote dict/CSV row onto a canonical dict with fallbacks."""
    ticker = str(_pick(row, ("symbol", "ticker", "identifier", "underlying", "actSymbol"), "") or "")
    name = _pick(row, ("companyName", "shortName", "longName", "name", "displayName"), "") or ""
    last = _num(_pick(row, ("regularMarketPrice", "price", "last", "lastPrice", "close", "adjclose"), None))
    prev = _num(_pick(row, ("previousClose", "previousClosePrice", "previousclose"), None))
    change = _num(_pick(row, ("regularMarketChange", "change", "changeAmount"), None))
    chg_pct = _num(_pick(row, ("regularMarketChangePercent", "changePercent", "percentChange",
                             "changePercentFromPreviousClose"), None))
    if change is None and last is not None and prev is not None:
        change = round(last - prev, 6)
    if chg_pct is None and change is not None and prev:
        chg_pct = round(change / prev * 100.0, 6)
    return {"ticker": ticker, "name": str(name), "last": last, "previous": prev,
            "change": change, "changePercent": chg_pct}


def load(data_dir):
    tj = os.path.join(data_dir, "ticker.json")
    if os.path.isfile(tj):
        try:
            with open(tj, encoding="utf-8") as f:
                j = json.load(f)
            rows = [normalize(q) for q in (j.get("quotes") or []) if isinstance(q, dict)]
            rows = [r for r in rows if r["ticker"]]
            return {"source": "ticker.json", "updated_at": j.get("updated_at"), "quotes": rows}
        except (OSError, ValueError):
            pass  # fall through to CSV
    files = sorted(glob.glob(os.path.join(data_dir, "quotes-*.csv")), key=os.path.getmtime)
    if files:
        try:
            with open(files[-1], newline="", encoding="utf-8") as f:
                rows = [normalize(r) for r in csv.DictReader(f)]
            rows = [r for r in rows if r["ticker"]]
            return {"source": "csv:" + os.path.basename(files[-1]),
                    "updated_at": os.path.basename(files[-1]), "quotes": rows}
        except OSError:
            pass
    return {"source": None, "updated_at": None, "quotes": []}


def get_data(data_dir):
    now = time.time()
    with _cache_lock:
        c = _cache.get(data_dir)
        if c and (now - c["at"]) < CACHE_TTL:
            return c["data"]
    d = load(data_dir)
    with _cache_lock:
        _cache[data_dir] = {"at": now, "data": d}
    return d


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Altare Markets</title>
<style>
 :root{color-scheme:dark}
 body{font:14px/1.4 ui-sans-serif,system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;margin:0;background:#0b0f14;color:#e6edf3}
 header{padding:18px 22px;border-bottom:1px solid #1d2530;display:flex;gap:12px;align-items:baseline;flex-wrap:wrap}
 h1{font-size:16px;margin:0}
 .meta{color:#7d8590;font-size:12px}
 main{padding:18px 22px}
 table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
 th,td{padding:7px 10px;text-align:right;border-bottom:1px solid #161b22}
 th:first-child,td:first-child{text-align:left}
 th{color:#7d8590;font-weight:500;position:sticky;top:0;background:#0b0f14}
 .name{text-align:left;color:#9aa7b4;max-width:34ch;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
 .up{color:#2ea043}.down{color:#f85149}.flat{color:#7d8590}
 .empty{color:#7d8590;padding:40px 0;text-align:center}
 .err{color:#f85149;padding:12px 0}
</style></head><body>
<header><h1>Altare Markets</h1><span class="meta" id="meta">loading&hellip;</span></header>
<main>
 <div id="empty" class="empty" hidden>waiting for first quote &mdash; the overflow worker writes <code>ticker.json</code> / <code>quotes-*.csv</code> hourly.</div>
 <table><thead><tr><th>Ticker</th><th class="name">Name</th><th>Last</th><th>Change</th><th>Chg&nbsp;%</th></tr></thead>
 <tbody id="rows"></tbody></table>
 <div id="err" class="err" hidden></div>
</main>
<script>
const tb=document.getElementById('rows'),meta=document.getElementById('meta'),
      empty=document.getElementById('empty'),err=document.getElementById('err');
const fmt=(n,d=2)=>n==null?'&mdash;':n.toLocaleString(undefined,{minimumFractionDigits:d,maximumFractionDigits:d});
const cls=v=>v==null?'flat':v>0?'up':v<0?'down':'flat';
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
async function refresh(){
 try{
  const r=await fetch('/api/data',{cache:'no-store'}); const j=await r.json();
  err.hidden=true;
  if(!j.count){empty.hidden=false;tb.innerHTML='';meta.textContent='no data yet';return;}
  empty.hidden=true;
  meta.textContent=j.count+' quotes \\u00b7 '+(j.updated_at||'')+' \\u00b7 '+(j.source||'')+' \\u00b7 60s refresh';
  tb.innerHTML=j.quotes.map(q=>'<tr><td>'+esc(q.ticker)+'</td>'+
    '<td class="name" title="'+esc(q.name||'')+'">'+esc(q.name||'')+'</td>'+
    '<td>'+fmt(q.last)+'</td>'+
    '<td class="'+cls(q.change)+'">'+(q.change==null?'&mdash;':(q.change>0?'+':'')+fmt(q.change,4))+'</td>'+
    '<td class="'+cls(q.changePercent)+'">'+(q.changePercent==null?'&mdash;':(q.changePercent>0?'+':'')+fmt(q.changePercent,2)+'%')+'</td></tr>').join('');
 }catch(e){err.hidden=false;err.textContent='fetch failed: '+e;}
}
refresh(); setInterval(refresh, 60000);
</script>
</body></html>"""


class Handler(BaseHTTPRequestHandler):
    server_version = "AltareMarkets/1.0"

    def _send(self, code, body, ctype="application/json; charset=utf-8"):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        u = urlparse(self.path)
        path, q = u.path, parse_qs(u.query)
        if path == "/healthz":
            d = get_data(DATA_DIR)
            n = len(d["quotes"])
            if n:
                self._send(200, json.dumps({"ok": True, "count": n,
                                           "updated_at": d["updated_at"], "source": d["source"]}))
            else:
                self._send(503, json.dumps({"ok": False, "count": 0, "updated_at": None}))
        elif path == "/api/data":
            d = get_data(DATA_DIR)
            self._send(200, json.dumps({"source": d["source"], "updated_at": d["updated_at"],
                                       "count": len(d["quotes"]), "quotes": d["quotes"]}))
        elif path == "/api/screener":
            sort = (q.get("sort") or ["change"])[0]
            try:
                n = int((q.get("n") or ["20"])[0])
            except ValueError:
                n = 20
            n = max(0, min(n, 500))
            rows = get_data(DATA_DIR)["quotes"]
            key = {"change": "change", "changePercent": "changePercent",
                   "last": "last", "name": "ticker"}.get(sort, "change")
            if key in ("change", "changePercent", "last"):
                pool = [r for r in rows if r.get(key) is not None]
                pool.sort(key=lambda r: r[key], reverse=True)
            else:
                pool = [r for r in rows if r.get(key)]
                pool.sort(key=lambda r: str(r[key]).lower())
            self._send(200, json.dumps({"sort": sort, "count": len(pool),
                                       "n": min(n, len(pool)), "quotes": pool[:n]}))
        elif path == "/":
            self._send(200, PAGE, "text/html; charset=utf-8")
        else:
            self._send(404, json.dumps({"error": "not found"}))

    def log_message(self, fmt, *a):  # quiet unless ALTARE_MARKETS_LOG=1
        if os.environ.get("ALTARE_MARKETS_LOG"):
            super().log_message(fmt, *a)


def main():
    global DATA_DIR
    ap = argparse.ArgumentParser(description="Altare Markets read-only quote dashboard/API/screener")
    ap.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8765")))
    ap.add_argument("--data-dir", default=os.environ.get("DATA_DIR", "/root/work/stocks/data"))
    ap.add_argument("--host", default=os.environ.get("HOST", "0.0.0.0"))
    a = ap.parse_args()
    DATA_DIR = a.data_dir
    srv = ThreadingHTTPServer((a.host, a.port), Handler)
    print(f"altare-markets on http://{a.host}:{a.port} (data-dir={DATA_DIR})", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()