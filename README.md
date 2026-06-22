# TR-143 Test Server + Dashboard

A self-contained **TR-143 (CWMP IPPing/Download/Upload diagnostics) test server** for
broadband CPE, plus a live metrics **dashboard**. It is a thin, auditable layer on top of
stock **nginx** + **Python 3** — no database, no app server.

| Endpoint | Method | Purpose |
|---|---|---|
| `http://<server>/download/testfile_<size>.bin` | `GET` | **DownloadDiagnostics** — pre-sized files (10M/100M/1G) |
| `http://<server>/upload/<anyname>` | `PUT` | **UploadDiagnostics** — accepts the body, then auto-purges it |
| `http://<server>/dashboard/` | `GET` | Traffic dashboard (downloads, uploads, volume, top IPs, allow/deny) |

Access to `/download/` and `/upload/` is restricted to an **IP allowlist** so only your
CPE/test subnets can drive the server.

---

## How it works

```
            ┌──────────────────────── nginx (:80) ────────────────────────┐
   CPE ───► │ /download/  → static test files   (allowlisted, no-cache)    │
   CPE ───► │ /upload/    → WebDAV PUT sink      (allowlisted)              │
 browser ─► │ /dashboard/ → static SPA (index.html + data.json)            │
 browser ─► │ /dashboard/regen → proxy to 127.0.0.1:8089 (rate-limited)    │
            └─────────────────────────────────────────────────────────────┘
                       │ writes access log              ▲ reads log, writes data.json
                       ▼                                │
            /var/log/nginx/tr143_access.log    tr143-metrics.py (systemd timer, 1/min)
                                                        │
            tr143-regen-server.py (:8089, localhost) ───┘  ← "Refresh" button trigger
            tr143-upload-clean.timer  → systemd-tmpfiles purges /upload every 15 min
```

- **`tr143-metrics.py`** parses the nginx access log into `dashboard/data.json`
  (totals, status mix, per-hour timeseries, top files, top source IPs with allow/deny).
- **`tr143-metrics.timer`** runs it every minute; the dashboard also auto-reloads `data.json` every 15 s.
- **`tr143-regen-server.py`** is a localhost-only helper so the dashboard's **Refresh**
  button can force an immediate re-parse (exposed only via the rate-limited `/dashboard/regen` proxy).
- **`tr143-upload-clean.timer`** removes uploaded blobs ~10 min after a test run — the
  upload sink keeps nothing.

---

## Quick start (new server)

Requirements: a fresh **Debian/Ubuntu** box with systemd. The installer pulls in the
stock `nginx` package (which includes `http_dav_module`, required for upload PUT) and `python3`.

```bash
git clone https://github.com/<you>/tr143-server.git
cd tr143-server
sudo ./install.sh
```

Then **set your allowlist** (the installer ships a safe `deny all` default):

```bash
sudo nano /etc/nginx/tr143-access.conf      # add: allow 203.0.113.0/24;  etc.
sudo systemctl reload nginx
```

Open `http://<server>/dashboard/` and point your CPE's DownloadDiagnostics /
UploadDiagnostics at the URLs in the table above.

### Install options

All optional, via environment variables:

```bash
# Custom dashboard host label + only generate two file sizes:
sudo TR143_HOST=tr143.example.net TR143_SIZES="10M 100M" ./install.sh
```

| Variable | Default | Meaning |
|---|---|---|
| `TR143_HOST` | auto-detected public IP / hostname | Label shown in the dashboard sidebar |
| `TR143_SIZES` | `10M 100M 1G` | Download test files to generate |
| `TR143_WEBROOT` | `/var/www/tr143` | Web root |

The installer is **idempotent** — re-run it to upgrade. It never overwrites an existing
`/etc/nginx/tr143-access.conf` or already-generated test files.

> **Why aren't the `.bin` test files in the repo?** They're large (the 1G file alone
> exceeds GitHub's file-size limit) and trivially regenerated, so `install.sh` creates
> them locally with `fallocate`. They're `.gitignore`d.

---

## Verifying a deployment

```bash
# download test (from an allowlisted client)
curl -o /dev/null -w '%{speed_download} B/s\n' http://<server>/download/testfile_100M.bin

# upload test
head -c 50M /dev/urandom | curl -T - http://<server>/upload/test.bin

# a non-allowlisted client should get 403:
curl -s -o /dev/null -w '%{http_code}\n' http://<server>/download/testfile_10M.bin
```

Service health:

```bash
systemctl status tr143-regen.service
systemctl list-timers 'tr143-*'
tail -f /var/log/nginx/tr143_access.log
```

---

## Uninstall

```bash
sudo ./uninstall.sh            # removes service, keeps /var/www/tr143
sudo ./uninstall.sh --purge    # also deletes the web root and test files
```

---

## Repository layout

```
install.sh                         one-shot installer (idempotent)
uninstall.sh                       remover (--purge to wipe web root)
bin/
  tr143-metrics.py                 nginx-log → data.json parser
  tr143-regen-server.py            localhost :8089 refresh helper
config/
  nginx/sites-available/tr143      the server block (download/upload/dashboard)
  nginx/conf.d/tr143-regen-limit.conf   rate limit for /dashboard/regen
  nginx/tr143-access.conf.example  allowlist template (copied if none exists)
  systemd/                         regen service + metrics & upload-clean timers
  tmpfiles.d/tr143-upload.conf     upload auto-purge rule
web/dashboard/
  index.html                       the dashboard (Tailwind CDN, vanilla JS)
  OpenTest_logo_fixed_white.png    logo
```

## Notes & hardening

- **Allowlist is the only access control.** Keep `deny all` last in
  `tr143-access.conf`. The dashboard itself is *not* IP-restricted by default — put it
  behind your management network / VPN, or add an `allow`/`deny` block to the
  `location /dashboard/` stanza if it must not be public.
- **No TLS by default** (TR-143 diagnostics are typically plain HTTP throughput tests).
  To serve the dashboard over HTTPS, add a `certbot`/443 server block separately.
- The upload sink discards data; do not rely on it for storage.

## License

MIT — see [LICENSE](LICENSE).
