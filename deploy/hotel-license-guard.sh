#!/usr/bin/env bash
# Stop the licensed HMS/IPTV stacks when either license is no longer valid.
# A renewal marker is left behind; after a valid license is restored the guard
# restarts only the services it previously stopped.
set -euo pipefail

COMPOSE_DIR=/opt/hotel-stack
MARKER="$COMPOSE_DIR/LICENSE_RENEWAL_REQUIRED"
LOG=/var/log/hotel-license-guard.log
SERVICES=(hms middleware-app middleware-nginx middleware-queue middleware-scheduler)

log() {
  printf '%s %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*" | tee -a "$LOG"
}

if [[ ! -f "$COMPOSE_DIR/docker-compose.yml" ]]; then
  log 'compose file missing; guard cannot run'
  exit 1
fi

DB_PASS=$(awk '$1 == "MYSQL_ROOT_PASSWORD:" {print $2; exit}' "$COMPOSE_DIR/docker-compose.yml")
if [[ -z "$DB_PASS" ]]; then
  log 'MySQL root password not found in compose file'
  exit 1
fi

license_state() {
  local database=$1
  local count
  if ! count=$(docker exec hotel-mysql mysql -uroot -p"$DB_PASS" -Nse \
    "SELECT COUNT(*) FROM \`$database\`.licenses WHERE status IN ('active','trial') AND (expires_at IS NULL OR expires_at > UTC_TIMESTAMP());" \
    2>/dev/null); then
    return 2
  fi
  if [[ ! "$count" =~ ^[0-9]+$ ]]; then
    return 2
  fi
  (( count > 0 ))
}

hms_state=0
middleware_state=0
license_state hms_db || hms_state=$?
license_state iptv_middleware || middleware_state=$?

# A database/container startup race is not an expired license. Leave the
# services alone and let the next timer run retry the check.
if (( hms_state == 2 || middleware_state == 2 )); then
  log 'license database unavailable; skipping this guard run'
  exit 0
fi

hms_valid=false
middleware_valid=false
if (( hms_state == 0 )); then hms_valid=true; fi
if (( middleware_state == 0 )); then middleware_valid=true; fi

if [[ "$hms_valid" == true && "$middleware_valid" == true ]]; then
  if [[ -f "$MARKER" ]]; then
    log 'licenses valid again; restarting the licensed stacks'
    docker start "${SERVICES[@]}" >/dev/null 2>&1 || true
    rm -f "$MARKER"
  fi
  exit 0
fi

reasons=()
[[ "$hms_valid" == true ]] || reasons+=('HMS license expired, inactive, or missing')
[[ "$middleware_valid" == true ]] || reasons+=('middleware license expired, inactive, or missing')

if [[ ! -f "$MARKER" ]]; then
  {
    printf 'License renewal required since %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf '%s\n' "${reasons[@]}"
    printf 'Renew the license, then run: sudo systemctl start hotel-license-guard.service\n'
  } > "$MARKER"
fi

log "${reasons[*]}; stopping licensed stacks"
docker stop "${SERVICES[@]}" >/dev/null 2>&1 || true
logger -t hotel-license-guard "${reasons[*]}; renewal required" || true
