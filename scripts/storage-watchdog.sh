#!/usr/bin/env bash
# storage-watchdog.sh - Daily ZFS pool & SMART (SATA/SAS/NVMe) early-warning watchdog
# Checks ZFS pool health, I/O errors, capacity thresholds, and SMART media/sector errors.
# Requires: bash, smartmontools (smartctl); optional: zfsutils (zpool)

set -u

# === Configuration ===
POOL_CAP_WARN="${POOL_CAP_WARN:-80}"        # Warn when ZFS pool reaches >= 80% full
NVME_WEAR_WARN="${NVME_WEAR_WARN:-85}"      # Warn when NVMe Percentage Used >= 85%
LOG_FILE="${LOG_FILE:-/var/log/storage-watchdog.log}"
STATE_DIR="${STATE_DIR:-/tmp}"   # lock, state, and heartbeat files
LOCK_FILE="$STATE_DIR/storage-watchdog.lock"
MODE="${1:-}"                               # --dry-run or --verbose prints full summary

# Alerts. Healthy OK / DRY-RUN lines stay silent. Webhook is optional.
ALERT_STDERR="${ALERT_STDERR:-true}"
WEBHOOK_URL="${WEBHOOK_URL:-}"

# Heartbeat. One "OK: heartbeat" line per interval proves this watchdog still runs.
# A log with no recent heartbeat means cron or the script is broken. 0 disables it.
HEARTBEAT_HOURS="${HEARTBEAT_HOURS:-24}"
HEARTBEAT_FILE="$STATE_DIR/storage-watchdog.heartbeat"

# ZFS scrub freshness. A pool whose last completed scrub is older than SCRUB_MAX_AGE_DAYS
# (or that has none, counted from pool creation) is reported. A scrub that has been running
# or paused for SCRUB_STUCK_DAYS or more is reported as stuck. 0 disables the scrub check.
SCRUB_MAX_AGE_DAYS="${SCRUB_MAX_AGE_DAYS:-35}"
SCRUB_STUCK_DAYS="${SCRUB_STUCK_DAYS:-3}"
SCRUB_IGNORE_POOLS="${SCRUB_IGNORE_POOLS:-}"    # space separated pool names to skip

if command -v flock >/dev/null 2>&1; then
  exec 9>"$LOCK_FILE"
  flock -n 9 || exit 0
fi

json_escape() {
  local s="$1"
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  printf '%s' "$s"
}

notify_alert() {
  local line="$1"
  local host script msg payload
  if [ "$ALERT_STDERR" = "true" ]; then
    echo "$line" >&2
  fi
  [ -n "$WEBHOOK_URL" ] || return 0
  command -v curl >/dev/null 2>&1 || return 0
  host=$(hostname 2>/dev/null || printf '%s' "unknown")
  script=$(basename "$0")
  msg="[${host}] ${script}: ${line}"
  case "$WEBHOOK_URL" in
    *discord.com/api/webhooks/*|*discordapp.com/api/webhooks/*)
      payload=$(printf '{"content":"%s"}' "$(json_escape "$msg")")
      curl -fsS --max-time 10 -H 'Content-Type: application/json' -d "$payload" "$WEBHOOK_URL" >/dev/null 2>&1 || true
      ;;
    *hooks.slack.com/*)
      payload=$(printf '{"text":"%s"}' "$(json_escape "$msg")")
      curl -fsS --max-time 10 -H 'Content-Type: application/json' -d "$payload" "$WEBHOOK_URL" >/dev/null 2>&1 || true
      ;;
    *)
      curl -fsS --max-time 10 -d "$msg" "$WEBHOOK_URL" >/dev/null 2>&1 || true
      ;;
  esac
}

log() {
  local text="$*"
  local line
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
  line="$(date '+%Y-%m-%d %H:%M:%S %Z') ${text}"
  echo "$line" >> "$LOG_FILE"
  if [ "$MODE" = "--dry-run" ] || [ "$MODE" = "--verbose" ]; then
    echo "$text"
  fi
  if [ "$MODE" = "--dry-run" ]; then
    return
  fi
  case "$text" in
    OK:*|DRY-RUN*) return ;;
  esac
  notify_alert "$line"
}

# Writes one "OK: heartbeat (...)" line per HEARTBEAT_HOURS (10 minute grace for cron jitter).
# OK lines are never sent as alerts. In dry-run it only reports that a heartbeat is due.
heartbeat() {
  local detail="$1" now last=0 interval
  [[ "$HEARTBEAT_HOURS" =~ ^[0-9]+$ ]] && [ "$HEARTBEAT_HOURS" -gt 0 ] || return 0
  if [ "$MODE" = "--dry-run" ]; then
    log "DRY-RUN heartbeat (every ${HEARTBEAT_HOURS}h): $detail"
    return 0
  fi
  now=$(date +%s)
  [ -f "$HEARTBEAT_FILE" ] && last=$(stat -c %Y "$HEARTBEAT_FILE" 2>/dev/null || echo 0)
  interval=$((HEARTBEAT_HOURS * 3600 - 600))
  if [ $((now - last)) -ge "$interval" ]; then
    log "OK: heartbeat ($detail)"
    : > "$HEARTBEAT_FILE" 2>/dev/null || true
  fi
}

if [ -f "$LOG_FILE" ] && [ "$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)" -gt 524288 ]; then
  mv -f "$LOG_FILE" "${LOG_FILE}.old"
fi

WARNINGS=()
SUMMARY=()

# Parses the first "scan:" line of 'zpool status' and appends to WARNINGS or SUMMARY.
check_scrub() {
  local pool="$1" scan when="" kind ts now age created
  [[ "$SCRUB_MAX_AGE_DAYS" =~ ^[0-9]+$ ]] && [ "$SCRUB_MAX_AGE_DAYS" -gt 0 ] || return 0
  case " $SCRUB_IGNORE_POOLS " in *" $pool "*) return 0 ;; esac
  scan=$(zpool status "$pool" 2>/dev/null | awk '/^[[:space:]]*scan:/ {sub(/^[[:space:]]*scan:[[:space:]]*/, ""); print; exit}')
  now=$(date +%s)
  case "$scan" in
    *"scrub in progress since "*|*"scrub paused since "*)
      when="${scan#*since }"
      ts=$(date -d "$when" +%s 2>/dev/null || true)
      if [[ "$ts" =~ ^[0-9]+$ ]] && [ $(( (now - ts) / 86400 )) -ge "$SCRUB_STUCK_DAYS" ]; then
        WARNINGS+=("ZFS pool '$pool' scrub has not finished after $(( (now - ts) / 86400 )) days (>=${SCRUB_STUCK_DAYS}); it may be stuck or paused")
      else
        SUMMARY+=("scrub:${pool}=running")
      fi
      return 0
      ;;
    *"scrub repaired "*" on "*) when="${scan##* on }"; kind="completed" ;;
    *"scrub canceled on "*)     when="${scan#*scrub canceled on }"; kind="canceled" ;;
    *)                          kind="never" ;;
  esac
  if [ "$kind" = "never" ]; then
    # No scrub on record (also true after a resilver). Count from pool creation.
    created=$(zfs get -Hp -o value creation "$pool" 2>/dev/null || true)
    if ! [[ "$created" =~ ^[0-9]+$ ]]; then
      SUMMARY+=("scrub:${pool}=unknown")
      return 0
    fi
    age=$(( (now - created) / 86400 ))
    if [ "$age" -ge "$SCRUB_MAX_AGE_DAYS" ]; then
      WARNINGS+=("ZFS pool '$pool' has no completed scrub on record and is $age days old (>=${SCRUB_MAX_AGE_DAYS})")
    else
      SUMMARY+=("scrub:${pool}=none(pool ${age}d old)")
    fi
    return 0
  fi
  ts=$(date -d "$when" +%s 2>/dev/null || true)
  if ! [[ "$ts" =~ ^[0-9]+$ ]]; then
    SUMMARY+=("scrub:${pool}=unparsed")
    return 0
  fi
  age=$(( (now - ts) / 86400 ))
  if [ "$age" -ge "$SCRUB_MAX_AGE_DAYS" ]; then
    WARNINGS+=("ZFS pool '$pool' last scrub $kind $age days ago (>=${SCRUB_MAX_AGE_DAYS}); scrub is overdue")
  else
    SUMMARY+=("scrub:${pool}=${age}d")
  fi
}

if command -v zpool >/dev/null 2>&1; then
  while IFS=$'\t' read -r name cap health; do
    [ -n "$name" ] || continue
    cap_num="${cap%%%}"
    SUMMARY+=("zpool:${name}=${health}(${cap})")
    if [ "$health" != "ONLINE" ]; then
      WARNINGS+=("ZFS pool '$name' health is $health")
    fi
    if [[ "$cap_num" =~ ^[0-9]+$ ]] && [ "$cap_num" -ge "$POOL_CAP_WARN" ]; then
      WARNINGS+=("ZFS pool '$name' is ${cap} full (>=${POOL_CAP_WARN}%)")
    fi
    err_lines=$(zpool status "$name" 2>/dev/null | awk '
      /^\t(NAME|config:)/ {next}
      /ONLINE|DEGRADED|FAULTED|UNAVAIL/ {
        if (($3+0) > 0 || ($4+0) > 0 || ($5+0) > 0) {
          print $1 "(R:"$3" W:"$4" C:"$5")"
        }
      }
    ')
    if [ -n "$err_lines" ]; then
      WARNINGS+=("ZFS pool '$name' I/O errors: $(echo "$err_lines" | tr '\n' ' ')")
    fi
    check_scrub "$name"
  done < <(zpool list -Ho name,cap,health 2>/dev/null)
fi

if ! command -v smartctl >/dev/null 2>&1; then
  WARNINGS+=("smartctl not found; drive SMART checks skipped")
else
  for d in /dev/sd[a-z] /dev/sd[a-z][a-z]; do
    [ -b "$d" ] || continue
    dev=$(basename "$d")
    out=$(smartctl -n standby -H -A "$d" 2>/dev/null)
    rc=$?
    # smartctl exit bit 1 (value 2) means standby with -n standby, but also "could not open the device".
    if [ $((rc & 2)) -ne 0 ]; then
      if echo "$out" | grep -qi 'standby'; then
        SUMMARY+=("${dev}=standby")
      else
        WARNINGS+=("$dev smartctl could not read the device (exit status $rc)")
      fi
      continue
    fi
    health=$(echo "$out" | awk -F: '/SMART overall-health|SMART Health Status/ {gsub(/^[ \t]+/,"",$2); print $2; exit}')
    if [ -n "$health" ] && [[ "$health" != *PASSED* ]] && [[ "$health" != *OK* ]]; then
      WARNINGS+=("$dev SMART health: $health")
    fi
    realloc=$(echo "$out" | awk '/Reallocated_Sector_Ct/ {print $10; exit}')
    pending=$(echo "$out" | awk '/Current_Pending_Sector/ {print $10; exit}')
    uncorr=$(echo "$out" | awk '/Offline_Uncorrectable/ {print $10; exit}')
    reported=$(echo "$out" | awk '/Reported_Uncorrect/ {print $10; exit}')

    bad=()
    [[ "${realloc:-0}" =~ ^[0-9]+$ ]] && [ "${realloc:-0}" -gt 0 ] && bad+=("realloc=$realloc")
    [[ "${pending:-0}" =~ ^[0-9]+$ ]] && [ "${pending:-0}" -gt 0 ] && bad+=("pending=$pending")
    [[ "${uncorr:-0}" =~ ^[0-9]+$ ]] && [ "${uncorr:-0}" -gt 0 ] && bad+=("uncorr=$uncorr")
    [[ "${reported:-0}" =~ ^[0-9]+$ ]] && [ "${reported:-0}" -gt 0 ] && bad+=("reported_uncorr=$reported")

    if [ "${#bad[@]}" -gt 0 ]; then
      WARNINGS+=("$dev SMART errors: ${bad[*]}")
    else
      SUMMARY+=("${dev}=OK")
    fi
  done

  for d in /dev/nvme[0-9]*n[0-9]*; do
    [[ "$d" == *p[0-9]* ]] && continue
    [ -b "$d" ] || continue
    dev=$(basename "$d")
    out=$(smartctl -H -A "$d" 2>/dev/null)
    health=$(echo "$out" | awk -F: '/SMART overall-health/ {gsub(/^[ \t]+/,"",$2); print $2; exit}')
    crit=$(echo "$out" | awk -F: '/Critical Warning:/ {gsub(/^[ \t]+/,"",$2); print $2; exit}')
    media_err=$(echo "$out" | awk -F: '/Media and Data Integrity Errors:/ {gsub(/[^0-9]/,"",$2); print $2; exit}')
    wear=$(echo "$out" | awk -F: '/Percentage Used:/ {gsub(/[^0-9]/,"",$2); print $2; exit}')

    if [ -n "$health" ] && [[ "$health" != *PASSED* ]]; then
      WARNINGS+=("$dev SMART health: $health")
    fi
    # smartctl prints 0x00. Some drives and versions print 0 or 0x0 for the same healthy state.
    crit_norm=$(printf '%s' "$crit" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
    case "$crit_norm" in
      ""|0|0x0|0x00|0x0000) ;;
      *) WARNINGS+=("$dev Critical Warning: $crit") ;;
    esac
    if [[ "${media_err:-0}" =~ ^[0-9]+$ ]] && [ "${media_err:-0}" -gt 0 ]; then
      WARNINGS+=("$dev Media/Data Integrity Errors: $media_err")
    fi
    if [[ "${wear:-0}" =~ ^[0-9]+$ ]] && [ "${wear:-0}" -ge "$NVME_WEAR_WARN" ]; then
      WARNINGS+=("$dev wear at ${wear}% (>=${NVME_WEAR_WARN}%)")
    fi
    SUMMARY+=("${dev}=OK(wear:${wear:-n/a}%)")
  done
fi

if [ "${#WARNINGS[@]}" -gt 0 ]; then
  warn_msg=$(printf '%s; ' "${WARNINGS[@]}")
  log "WARNING: ${warn_msg%; }"
  exit 1
fi
if [ "$MODE" = "--dry-run" ] || [ "$MODE" = "--verbose" ]; then
  log "OK: ${SUMMARY[*]}"
fi
heartbeat "${SUMMARY[*]}"
exit 0
