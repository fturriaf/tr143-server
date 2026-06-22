#!/usr/bin/env bash
#
# Remove the TR-143 test server. Leaves nginx itself installed.
# By default the web root (test files, logs-derived data) is kept;
# pass --purge to delete it too.
#
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Please run as root." >&2; exit 1; }

WEBROOT="${TR143_WEBROOT:-/var/www/tr143}"
PURGE=0
[ "${1:-}" = "--purge" ] && PURGE=1

echo "==> Stopping and disabling services…"
for u in tr143-upload-clean.timer tr143-metrics.timer tr143-regen.service; do
  systemctl disable --now "$u" 2>/dev/null || true
done

echo "==> Removing systemd units, scripts, nginx config…"
rm -f /etc/systemd/system/tr143-regen.service \
      /etc/systemd/system/tr143-metrics.service /etc/systemd/system/tr143-metrics.timer \
      /etc/systemd/system/tr143-upload-clean.service /etc/systemd/system/tr143-upload-clean.timer
rm -f /etc/tmpfiles.d/tr143-upload.conf
rm -f /usr/local/bin/tr143-metrics.py /usr/local/bin/tr143-regen-server.py
rm -f /etc/nginx/sites-enabled/tr143 /etc/nginx/sites-available/tr143 \
      /etc/nginx/conf.d/tr143-regen-limit.conf /etc/nginx/tr143-access.conf
systemctl daemon-reload

if [ "$PURGE" -eq 1 ]; then
  echo "==> Purging web root $WEBROOT…"
  rm -rf "$WEBROOT"
else
  echo "==> Keeping web root $WEBROOT (use --purge to remove)."
fi

nginx -t && systemctl reload nginx || true
echo "==> Done."
