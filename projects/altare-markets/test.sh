#!/usr/bin/env bash
# Altare Markets — build/self-check. Runs locally with python3 only (no deps).
set -euo pipefail
cd "$(dirname "$0")"

echo "== py_compile =="
python3 -m py_compile app.py

echo "== smoke (ticker.json + csv-only + empty + 404) =="
python3 - <<'PY'
import csv, json, os, socket, subprocess, sys, tempfile, time, urllib.request, urllib.error

APP = os.path.abspath("app.py")

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

def start(data_dir):
    port = free_port()
    p = subprocess.Popen([sys.executable, APP, "--port", str(port), "--data-dir", data_dir],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return p, port

def wait_port(port, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=2); return True
        except urllib.error.HTTPError:
            return True
        except Exception:
            time.sleep(0.1)
    return False

def get(port, path):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=3) as r:
            return r.status, json.load(r)
    except urllib.error.HTTPError as e:
        try:
            body = json.loads(e.read().decode())
        except Exception:
            body = None
        return e.code, body

fails = []
def check(name, cond, detail=""):
    if cond:
        print(f"  ok   {name}")
    else:
        print(f"  FAIL {name}  {detail}"); fails.append(name)

def mk_ticker():
    d = tempfile.mkdtemp()
    quotes = [
        {"symbol":"AAA","companyName":"Alpha","regularMarketPrice":100.0,"previousClose":99.0,
         "regularMarketChange":1.0,"regularMarketChangePercent":1.01},
        {"symbol":"BBB","companyName":"Beta","regularMarketPrice":50.0,"previousClose":52.0,
         "regularMarketChange":-2.0,"regularMarketChangePercent":-3.85},
        {"symbol":"CCC","companyName":"Gamma","regularMarketPrice":75.0,"previousClose":75.0,
         "regularMarketChange":0.0,"regularMarketChangePercent":0.0},
        {"symbol":"DDD","companyName":"Delta","regularMarketPrice":200.0,"previousClose":190.0,
         "regularMarketChange":10.0,"regularMarketChangePercent":5.26},
    ]
    json.dump({"updated_at":"2026-12-22T00:00:00Z","quotes":quotes},
              open(os.path.join(d,"ticker.json"),"w"))
    return d

def mk_csv_only():
    d = tempfile.mkdtemp()
    with open(os.path.join(d,"quotes-2026-12-22.csv"),"w",newline="") as f:
        w=csv.writer(f)
        w.writerow(["symbol","companyName","price","previousClose","change","changePercent"])
        w.writerow(["EEE","Epsilon",10,11,-1,-9.09])
    return d

procs = []
try:
    p1, port1 = start(mk_ticker()); procs.append((p1, port1))
    p2, port2 = start(mk_csv_only()); procs.append((p2, port2))
    p3, port3 = start(tempfile.mkdtemp()); procs.append((p3, port3))
    for _, port in procs:
        if not wait_port(port):
            fails.append(f"server on {port} did not start")

    code, j = get(port1, "/api/data")
    check("/api/data count=4 source=ticker.json",
          code==200 and j.get("count")==4 and j.get("source")=="ticker.json",
          f"{code} src={j.get('source')} n={j.get('count')}")
    code, h = get(port1, "/healthz")
    check("/healthz 200 ok count=4", code==200 and h.get("ok") is True and h.get("count")==4, f"{code} {h}")
    code, s = get(port1, "/api/screener?sort=change&n=1")
    check("/api/screener n=1 top=DDD", code==200 and s.get("quotes") and s["quotes"][0]["ticker"]=="DDD",
          str((s.get("quotes") or [{}])[0].get("ticker")))
    code, s2 = get(port1, "/api/screener?sort=change&n=4")
    tickers = [r["ticker"] for r in s2.get("quotes", [])]
    check("screener sorted desc by change", tickers[:2]==["DDD","AAA"], str(tickers))
    code, j2 = get(port2, "/api/data")
    check("/api/data csv source count=1",
          code==200 and j2.get("count")==1 and str(j2.get("source","")).startswith("csv:"),
          f"{code} src={j2.get('source')} n={j2.get('count')}")
    code, j3 = get(port3, "/api/data")
    check("/api/data empty count=0 (200)", code==200 and j3.get("count")==0, f"{code} n={j3.get('count')}")
    code, h3 = get(port3, "/healthz")
    check("/healthz 503 when empty", code==503 and h3.get("ok") is False, f"{code} {h3}")
    code, _ = get(port1, "/nope")
    check("/nope 404", code==404, str(code))
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port1}/", timeout=3) as _r:
            code, html = _r.status, _r.read().decode()
    except urllib.error.HTTPError as _e:
        code, html = _e.code, _e.read().decode(errors="replace")
    check("/ serves html (200, contains title)", code==200 and "Altare Markets" in html, str(code))
finally:
    for p,_ in procs:
        p.terminate()
        try: p.wait(timeout=3)
        except Exception: p.kill()

if fails:
    print("\nFAILED:", ", ".join(fails)); sys.exit(1)
print("\nPASS — all altare-markets smoke tests green")
PY