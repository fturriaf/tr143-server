#!/usr/bin/env bash
#
# TR-143 test server + dashboard installer.
# Idempotent: safe to re-run to upgrade an existing install.
#
# Target: Debian/Ubuntu with systemd and the stock `nginx` package
#         (which ships the http_dav_module needed for UploadDiagnostics).
#
# Usage:
#   sudo ./install.sh
#   sudo TR143_HOST=tr143.example.net TR143_SIZES="10M 100M 1G" ./install.sh
#
set -euo pipefail

# ---- tunables (override via environment) ------------------------------------
WEBROOT="${TR143_WEBROOT:-/var/www/tr143}"
SIZES="${TR143_SIZES:-10M 100M 1G}"     # download test files to generate
HOST="${TR143_HOST:-}"                   # dashboard "server" label; auto-detected if empty
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- preflight --------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || { echo "Please run as root (sudo ./install.sh)." >&2; exit 1; }
command -v systemctl >/dev/null || { echo "systemd is required." >&2; exit 1; }

echo "==> Installing dependencies (nginx, python3)…"
if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq nginx python3 curl >/dev/null
else
  echo "    Non-apt system: ensure nginx (with http_dav_module) and python3 are installed." >&2
fi

# Confirm nginx has the DAV module (UploadDiagnostics needs PUT support).
if ! nginx -V 2>&1 | grep -q -- '--with-http_dav_module'; then
  echo "WARNING: this nginx was built without http_dav_module; /upload/ PUT will fail." >&2
  echo "         On Debian/Ubuntu, install the stock 'nginx' package." >&2
fi

# ---- host label for the dashboard -------------------------------------------
if [ -z "$HOST" ]; then
  HOST="$(curl -fsS --max-time 3 https://api.ipify.org 2>/dev/null || true)"
  [ -n "$HOST" ] || HOST="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [ -n "$HOST" ] || HOST="$(hostname -f 2>/dev/null || hostname)"
fi
echo "==> Dashboard host label: $HOST"

# ---- helper scripts ---------------------------------------------------------
echo "==> Installing helper scripts to /usr/local/bin…"
install -m 0755 "$SRC/bin/tr143-metrics.py"       /usr/local/bin/tr143-metrics.py
install -m 0755 "$SRC/bin/tr143-regen-server.py"  /usr/local/bin/tr143-regen-server.py

# ---- web root ---------------------------------------------------------------
echo "==> Creating web root at $WEBROOT…"
mkdir -p "$WEBROOT/dashboard" "$WEBROOT/download" "$WEBROOT/upload/.tmp"
install -m 0644 "$SRC/web/dashboard/index.html"                       "$WEBROOT/dashboard/index.html"
install -m 0644 "$SRC/web/dashboard/OpenTest_logo_fixed_white.png"    "$WEBROOT/dashboard/OpenTest_logo_fixed_white.png"
# stamp the host label into the dashboard
sed -i "s|__TR143_HOST__|${HOST}|g" "$WEBROOT/dashboard/index.html"

# ---- download test files (generated, not shipped) ---------------------------
echo "==> Generating download test files: $SIZES"
for s in $SIZES; do
  f="$WEBROOT/download/testfile_${s}.bin"
  if [ -f "$f" ]; then
    echo "    exists, keeping: $(basename "$f")"
    continue
  fi
  echo "    creating $(basename "$f") ($s)…"
  # fallocate allocates real blocks (best for throughput tests); fall back to truncate.
  fallocate -l "$s" "$f" 2>/dev/null || truncate -s "$s" "$f"
done

# ---- nginx configuration ----------------------------------------------------
echo "==> Installing nginx configuration…"
install -m 0644 "$SRC/config/nginx/sites-available/tr143"      /etc/nginx/sites-available/tr143
install -m 0644 "$SRC/config/nginx/conf.d/tr143-regen-limit.conf" /etc/nginx/conf.d/tr143-regen-limit.conf

# allowlist: never clobber an existing live one
if [ ! -f /etc/nginx/tr143-access.conf ]; then
  install -m 0644 "$SRC/config/nginx/tr143-access.conf.example" /etc/nginx/tr143-access.conf
  echo "    NOTE: /etc/nginx/tr143-access.conf created with a default 'deny all'."
  echo "          Edit it to allow your CPE/test subnets, then reload nginx."
else
  echo "    Keeping existing /etc/nginx/tr143-access.conf"
fi

ln -sf /etc/nginx/sites-available/tr143 /etc/nginx/sites-enabled/tr143
# the tr143 site is 'default_server'; drop Debian's default to avoid a conflict
rm -f /etc/nginx/sites-enabled/default

# ---- systemd units + tmpfiles ----------------------------------------------
echo "==> Installing systemd units and tmpfiles rule…"
install -m 0644 "$SRC/config/systemd/"*.service "$SRC/config/systemd/"*.timer /etc/systemd/system/
install -m 0644 "$SRC/config/tmpfiles.d/tr143-upload.conf" /etc/tmpfiles.d/tr143-upload.conf

# ---- ownership --------------------------------------------------------------
# services run as www-data; it must own upload/ (PUT target) and dashboard/ (data.json writes)
chown -R www-data:www-data "$WEBROOT/upload" "$WEBROOT/dashboard"

# ---- bring it up ------------------------------------------------------------
echo "==> Validating nginx config…"
nginx -t

echo "==> Enabling services…"
systemctl daemon-reload
systemctl enable --now tr143-regen.service
systemctl enable --now tr143-metrics.timer
systemctl enable --now tr143-upload-clean.timer
systemctl reload nginx || systemctl restart nginx

# generate data.json once so the dashboard renders immediately
echo "==> Priming dashboard metrics…"
sudo -u www-data /usr/bin/python3 /usr/local/bin/tr143-metrics.py >/dev/null || true

cat <<EOF

==============================================================
TR-143 server installed.

  Dashboard : http://${HOST}/dashboard/
  Downloads : http://${HOST}/download/testfile_<size>.bin   (GET)
  Uploads   : http://${HOST}/upload/<anyname>               (PUT)

Next steps:
  1. Edit the allowlist:  /etc/nginx/tr143-access.conf
     then:                sudo systemctl reload nginx
  2. Point your CPE DownloadDiagnostics / UploadDiagnostics at the URLs above.

Useful:
  systemctl status tr143-regen.service
  systemctl list-timers 'tr143-*'
  tail -f /var/log/nginx/tr143_access.log
==============================================================
EOF
