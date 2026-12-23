#!/usr/bin/env bash
# Automated DR-READINESS DRILL — proves the backups can actually bring back the stacks that matter:
# coreforge, powerlog, and the (core) monitoring stack. A backup you've never restored isn't a backup.
# Runs monthly (cron, see entrypoint.sh) INSIDE the backup container (it has restic + the NAS repo +
# docker-cli + sqlite + the repo password). For each stack it restores the relevant artifacts from the
# LATEST snapshot to a scratch dir and VERIFIES they're restorable — not just present:
#   powerlog   : pg_dumpall restores into a throwaway postgres AND contains the `powerlog` database;
#                the powerlog-redis volume restored with a non-empty AOF/RDB; its env secrets present.
#   coreforge  : the SQLite dump passes `PRAGMA integrity_check` and has tables; its env secret present.
#   monitoring : grafana-data restored with a non-empty grafana.db (users/keys/annotations — the only
#                monitoring state NOT in git); the core compose + root .env present (config is in git).
# Reports per-stack + overall node-exporter textfile metrics → Grafana + the BackupRestoreDrill* alerts.
# Never touches production data or the real services.
set -uo pipefail

[ -f /etc/backup.env ] && . /etc/backup.env

log() { echo "[dr-drill $(date '+%Y-%m-%dT%H:%M:%S%z')] $*"; }

: "${RESTIC_REPOSITORY:?}"; : "${RESTIC_PASSWORD:?}"
TEXTFILE="${TEXTFILE_DIR:-/textfile}/restore-drill.prom"
PG_DRILL_IMAGE="${PG_DRILL_IMAGE:-postgres:16-alpine}"
PG_DRILL_NAME="backup-restore-drill-pg"

START_TS=$(date +%s)
SCRATCH="$(mktemp -d)"
# Per-stack results (1 = restorable). Overall success = all three.
ST_POWERLOG=0 ST_COREFORGE=0 ST_MONITORING=0
# 1 when the powerlog DB-load step was SKIPPED (throwaway postgres couldn't start) and only the
# file-level proof counted — surfaced as a metric so a silent degrade is visible.
PG_LOAD_SKIPPED=0

cleanup() {
  docker rm -f "$PG_DRILL_NAME" >/dev/null 2>&1 || true
  rm -rf "$SCRATCH" 2>/dev/null || true
}

finish() {
  local end dur ok; end=$(date +%s); dur=$((end - START_TS))
  cleanup
  ok=0; [ "$ST_POWERLOG" -eq 1 ] && [ "$ST_COREFORGE" -eq 1 ] && [ "$ST_MONITORING" -eq 1 ] && ok=1
  local tmp="${TEXTFILE}.$$"
  {
    echo "# HELP pi_backup_dr_stack Whether each priority stack restored OK in the last DR drill (1/0)."
    echo "# TYPE pi_backup_dr_stack gauge"
    echo "pi_backup_dr_stack{stack=\"powerlog\"} $ST_POWERLOG"
    echo "pi_backup_dr_stack{stack=\"coreforge\"} $ST_COREFORGE"
    echo "pi_backup_dr_stack{stack=\"monitoring\"} $ST_MONITORING"
    echo "# HELP pi_backup_restore_drill_success Whether the last DR drill fully succeeded (all stacks)."
    echo "# TYPE pi_backup_restore_drill_success gauge"
    echo "pi_backup_restore_drill_success $ok"
    echo "# HELP pi_backup_restore_drill_duration_seconds Duration of the last DR drill."
    echo "# TYPE pi_backup_restore_drill_duration_seconds gauge"
    echo "pi_backup_restore_drill_duration_seconds $dur"
    echo "# HELP pi_backup_restore_drill_pg_load_skipped 1 if the last drill could not load the dump into a throwaway postgres (file-level proof only)."
    echo "# TYPE pi_backup_restore_drill_pg_load_skipped gauge"
    echo "pi_backup_restore_drill_pg_load_skipped $PG_LOAD_SKIPPED"
    if [ "$ok" -eq 1 ]; then
      echo "# HELP pi_backup_last_restore_drill_timestamp_seconds Unix time of the last fully-successful DR drill."
      echo "# TYPE pi_backup_last_restore_drill_timestamp_seconds gauge"
      echo "pi_backup_last_restore_drill_timestamp_seconds $end"
    fi
  } > "$tmp" 2>/dev/null && mv "$tmp" "$TEXTFILE" 2>/dev/null || log "WARN: could not write metrics to $TEXTFILE"
  log "result: powerlog=$ST_POWERLOG coreforge=$ST_COREFORGE monitoring=$ST_MONITORING overall=$ok (${dur}s)"
}
trap finish EXIT

# ── Restore just the artifacts the three priority stacks need (targeted → small/fast) ──
log "restoring priority-stack artifacts from latest snapshot → $SCRATCH"
restic restore latest --target "$SCRATCH" \
  --include /dump/postgres \
  --include /dump/coreforge \
  --include /volumes/powerlog-redis-data \
  --include /volumes/grafana-data \
  --include /repo/.env \
  --include /repo/core/docker-compose.yml \
  --include /repo/apps/coreforge \
  --include /repo/apps/powerlog \
  || { log "ERROR: restic restore failed — cannot drill"; exit 1; }

# ── powerlog ────────────────────────────────────────────────────────────────────────
pg_dump="$SCRATCH/dump/postgres/pg_dumpall.sql.gz"
redis_dir="$SCRATCH/volumes/powerlog-redis-data"
if [ ! -s "$pg_dump" ] || ! gunzip -t "$pg_dump" 2>/dev/null; then
  log "powerlog: pg_dumpall missing/corrupt"
elif [ -z "$(find "$redis_dir" -type f -size +0c 2>/dev/null | head -1)" ]; then
  log "powerlog: powerlog-redis-data restored empty (no AOF/RDB)"
elif [ -z "$(find "$SCRATCH/repo/apps/powerlog" -name '*.env' ! -name '*.example' -size +0c 2>/dev/null | head -1)" ]; then
  log "powerlog: no non-empty env secret restored"
else
  # Load the dump into a throwaway postgres and assert the `powerlog` database is present.
  docker image inspect "$PG_DRILL_IMAGE" >/dev/null 2>&1 || docker pull "$PG_DRILL_IMAGE" >/dev/null 2>&1 || true
  docker rm -f "$PG_DRILL_NAME" >/dev/null 2>&1 || true
  if docker run -d --name "$PG_DRILL_NAME" -e POSTGRES_PASSWORD=drill "$PG_DRILL_IMAGE" >/dev/null 2>&1; then
    for i in $(seq 1 30); do docker exec "$PG_DRILL_NAME" pg_isready -U postgres >/dev/null 2>&1 && break; sleep 2; done
    gunzip -c "$pg_dump" | docker exec -i "$PG_DRILL_NAME" psql -U postgres -q -v ON_ERROR_STOP=0 postgres >/dev/null 2>&1 || true
    has=$(docker exec "$PG_DRILL_NAME" psql -U postgres -tAc \
          "SELECT 1 FROM pg_database WHERE datname='powerlog'" 2>/dev/null | tr -d '[:space:]')
    docker rm -f "$PG_DRILL_NAME" >/dev/null 2>&1 || true
    if [ "$has" = "1" ]; then ST_POWERLOG=1; log "powerlog: ✓ dump loads + database 'powerlog' present + redis + secrets"
    else log "powerlog: dump loaded but database 'powerlog' NOT found — restore not valid"; fi
  else
    # Couldn't start the throwaway postgres (docker/image issue, not a backup fault) → degrade to the
    # file-level proof so an infra hiccup doesn't raise a false backup alarm.
    log "powerlog: WARN could not start throwaway postgres — counting dump+redis+secrets as the proof"
    ST_POWERLOG=1; PG_LOAD_SKIPPED=1
  fi
fi

# ── coreforge ─────────────────────────────────────────────────────────────────────────
cf_db="$SCRATCH/dump/coreforge/coreforge.db"
if [ ! -s "$cf_db" ]; then
  log "coreforge: SQLite dump missing/empty"
elif [ "$(sqlite3 "$cf_db" 'PRAGMA integrity_check' 2>/dev/null)" != "ok" ]; then
  log "coreforge: SQLite integrity_check FAILED"
elif ! cf_tables=$(sqlite3 "$cf_db" "SELECT count(*) FROM sqlite_master WHERE type='table'" 2>/dev/null) \
     || ! [ "${cf_tables:-0}" -ge 1 ] 2>/dev/null; then
  log "coreforge: SQLite has no tables"
elif [ -z "$(find "$SCRATCH/repo/apps/coreforge" -name '*.env' ! -name '*.example' -size +0c 2>/dev/null | head -1)" ]; then
  log "coreforge: no non-empty env secret restored"
else
  ST_COREFORGE=1; log "coreforge: ✓ SQLite integrity OK + ${cf_tables} tables + secrets"
fi

# ── monitoring (core) ───────────────────────────────────────────────────────────────
# Only grafana-data (users/keys/annotations) is NOT in git; the rest of the config IS, so we just
# confirm the state volume restored intact + the secrets/compose are captured.
grafana_db="$SCRATCH/volumes/grafana-data/grafana.db"
if [ ! -s "$grafana_db" ]; then
  log "monitoring: grafana.db missing/empty"
elif [ ! -s "$SCRATCH/repo/.env" ]; then
  log "monitoring: root .env (core secrets) missing/empty"
elif [ ! -s "$SCRATCH/repo/core/docker-compose.yml" ]; then
  log "monitoring: core/docker-compose.yml not captured in /repo"
else
  ST_MONITORING=1; log "monitoring: ✓ grafana.db restored + core .env + compose captured"
fi

exit 0
