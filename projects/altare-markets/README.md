# Altare Markets

Read-only dashboard + JSON API + screener for the stock-quote data produced by the
Altare overflow worker on `nl-ams04.altare.global` (a 1.25 vCPU / 4 GiB / 15 GB
Debian 13 container). It consumes the worker's output — it never writes to the data
dir and never fetches anything itself. Pure Python 3 stdlib; no build step, no deps.

## Data it reads (default `/root/work/stocks/data`)

- `ticker.json` → `{"updated_at": <iso>, "quotes": [ {symbol, companyName,
  regularMarketPrice, previousClose, regularMarketChange, regularMarketChangePercent, ...}, ... ]}`
  (preferred — carries `updated_at`).
- `quotes-YYYY-MM-DD.csv` (and `prices-…`) → CSV with a header row (Yahoo fields).
  Used when `ticker.json` is absent/newer-missing. Newest `quotes-*.csv` wins.
- The worker writes these hourly (quote) / on demand (full, disabled). If the dir is
  empty the API reports `count: 0` and `/healthz` returns 503.

## Run locally

```sh
python3 app.py --port 8765 --data-dir /path/to/data
# env fallbacks: PORT, DATA_DIR, HOST
```

## Endpoints

| Route | Returns |
|---|---|
| `GET /` | self-contained HTML dashboard (inline CSS/JS, auto-refresh 60s) |
| `GET /api/data` | `{"source","updated_at","count","quotes":[…]}` (200 even when empty) |
| `GET /api/screener?sort=change\|changePercent\|last\|name&n=20` | top movers sorted desc (name asc) |
| `GET /healthz` | `200 {"ok":true,"count",…}` with data, else `503 {"ok":false}` |

Missing/malformed rows and non-numeric values are skipped; never a 500 on empty data.
Values are normalized with key fallbacks (`symbol`/`ticker`, `regularMarketPrice`/`price`/…,
`previousClose`/…, etc.) so both the JSON snapshot and the CSVs work.

## Deploy / stop (remote container)

```sh
./deploy.sh                 # -> root@nl-ams04.altare.global:27201, :8765, data /root/work/stocks/data
REMOTE=user@host SSH_PORT=22 PORT=8080 ./deploy.sh
./stop.sh
```

`deploy.sh` copies `app.py` to `/opt/altare-markets` and starts it under `setsid nohup`
(read-only on the worker's data). The container is ephemeral — if it is recreated, re-run
`deploy.sh`; the source of truth is this directory in the repo.

## Test

```sh
./test.sh    # py_compile + smoke: ticker.json source, CSV source, empty (503), 404, screener sort
```