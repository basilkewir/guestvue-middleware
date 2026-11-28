#!/usr/bin/env bash
# Prevent stalled HLS segment requests from exhausting PHP-FPM.
set -euo pipefail

POOL=${PHP_FPM_POOL:-/etc/php/8.1/fpm/pool.d/www.conf}
FPM_BIN=${PHP_FPM_BIN:-php-fpm8.1}

if [[ ! -f "$POOL" ]]; then
  echo "PHP-FPM pool not found: $POOL" >&2
  exit 1
fi

if [[ ! -f "$POOL.guestvue.bak" ]]; then
  cp -a "$POOL" "$POOL.guestvue.bak"
fi

sed -i \
  -e 's#^pm.max_children = .*#pm.max_children = 20#' \
  -e 's#^pm.start_servers = .*#pm.start_servers = 4#' \
  -e 's#^pm.min_spare_servers = .*#pm.min_spare_servers = 2#' \
  -e 's#^pm.max_spare_servers = .*#pm.max_spare_servers = 8#' \
  "$POOL"

if grep -q '^request_terminate_timeout' "$POOL"; then
  sed -i 's#^request_terminate_timeout.*#request_terminate_timeout = 60s#' "$POOL"
else
  echo 'request_terminate_timeout = 60s' >> "$POOL"
fi

"$FPM_BIN" -t
systemctl restart php8.1-fpm
echo 'PHP-FPM tuning applied.'
