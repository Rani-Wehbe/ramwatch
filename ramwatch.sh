#!/usr/bin/env bash
# ramwatch - tiny macOS RAM/swap monitor (zero deps)
# polls vm_stat + sysctl vm.swapusage every 5s

set -u

# Resolve script dir (follow symlinks) so config.json is found next to the real script
SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
  DIR="$(cd "$(dirname "$SOURCE")" && pwd)"
  SOURCE="$(readlink "$SOURCE")"
  [[ "$SOURCE" != /* ]] && SOURCE="$DIR/$SOURCE"
done
SCRIPT_DIR="$(cd "$(dirname "$SOURCE")" && pwd)"
CONFIG_FILE="${RAMWATCH_CONFIG:-$SCRIPT_DIR/config.json}"

# defaults
INTERVAL=5
TH1=10
TH2=12
TH3=14
SWAP_GROWTH_MB=0
LOGFILE="$HOME/.ramwatch.log"
NOTIFY=1

# --- tiny flat-JSON config reader (no jq/python) ---
cfg_read() {
  # $1 key, $2 default
  local key="$1" default="$2" val=""
  if [ -f "$CONFIG_FILE" ]; then
    # extract value for "key": value  (number, true/false, or "string")
    val=$(sed -nE "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"?([^\",}]*)\"?.*/\1/p" "$CONFIG_FILE" | head -n 1 | sed 's/[[:space:]]*$//')
  fi
  if [ -z "$val" ]; then
    printf '%s' "$default"
  else
    printf '%s' "$val"
  fi
}

expand_tilde() {
  case "$1" in
    "~/"*) printf '%s' "$HOME/${1#"~/"}" ;;
    "~") printf '%s' "$HOME" ;;
    *) printf '%s' "$1" ;;
  esac
}

load_config() {
  INTERVAL=$(cfg_read "interval_seconds" "$INTERVAL")
  TH1=$(cfg_read "ram_warn_gb" "$TH1")
  TH2=$(cfg_read "ram_high_gb" "$TH2")
  TH3=$(cfg_read "ram_critical_gb" "$TH3")
  SWAP_GROWTH_MB=$(cfg_read "swap_growth_mb" "$SWAP_GROWTH_MB")
  LOGFILE=$(expand_tilde "$(cfg_read "log_file" "$LOGFILE")")
  local n
  n=$(cfg_read "notify" "true")
  case "$n" in
    false|0|no) NOTIFY=0 ;;
    *) NOTIFY=1 ;;
  esac
}

load_config

# Colors (TTY only)
if [ -t 1 ]; then
  C_RED=$'\033[1;31m'
  C_YEL=$'\033[1;33m'
  C_ORG=$'\033[0;33m'
  C_GRN=$'\033[0;32m'
  C_DIM=$'\033[2m'
  C_RST=$'\033[0m'
else
  C_RED='' C_YEL='' C_ORG='' C_GRN='' C_DIM='' C_RST=''
fi

ts() { date '+%Y-%m-%d %H:%M:%S'; }

log_line() {
  # $1 = colored line for stdout, $2 = plain line for log
  printf '%s\n' "$1"
  if [ -n "$LOGFILE" ]; then
    printf '%s\n' "$2" >> "$LOGFILE" 2>/dev/null || true
  fi
}

notify() {
  # macOS Notification Center banner (no sound). Fails silently over headless SSH.
  [ "$NOTIFY" = "1" ] || return 0
  local title="$1" msg="$2"
  /usr/bin/osascript -e "display notification \"$msg\" with title \"$title\"" >/dev/null 2>&1 || true
}

get_mem_gb() {
  # prints "used_gb wired_gb" (two decimals) from vm_stat
  # used = active + wired + compressed (occupied by compressor) — matches common "Memory Used"
  /usr/bin/vm_stat | /usr/bin/awk '
    /page size of/ { gsub(/[^0-9]/,"",$8); ps=$8 }
    /Pages active/ { gsub(/[^0-9]/,"",$3); active=$3 }
    /Pages wired down/ { gsub(/[^0-9]/,"",$4); wired=$4 }
    /Pages occupied by compressor/ { gsub(/[^0-9]/,"",$5); comp=$5 }
    END {
      if (ps == 0) ps=16384
      if (active == "") active=0
      if (wired == "") wired=0
      if (comp == "") comp=0
      used = active + wired + comp
      printf "%.2f %.2f", (used * ps) / 1073741824, (wired * ps) / 1073741824
    }'
}

get_swap_used_mb() {
  # prints swap used in MB from sysctl vm.swapusage
  /usr/sbin/sysctl -n vm.swapusage 2>/dev/null | /usr/bin/awk '{
    for (i=1; i<=NF; i++) {
      if ($i == "used" && $(i+1) == "=") {
        v=$(i+2); gsub(/M/,"",v); print v; exit
      }
    }
  }'
}

fmt_swap() {
  /usr/sbin/sysctl -n vm.swapusage 2>/dev/null | /usr/bin/awk '{
    total=""; used=""; free="";
    for (i=1; i<=NF; i++) {
      if ($i=="total" && $(i+1)=="=") { total=$(i+2) }
      if ($i=="used"  && $(i+1)=="=") { used=$(i+2) }
      if ($i=="free"  && $(i+1)=="=") { free=$(i+2) }
    }
    if (used == "") { print "unavailable"; next }
    printf "used=%s free=%s total=%s", used, free, total
  }'
}

status_once() {
  local used wired swap
  read -r used wired <<< "$(get_mem_gb)"
  swap=$(fmt_swap)
  local plain="[$(ts)] ramwatch status | used=${used}GB wired=${wired}GB | swap ${swap} | thresholds=${TH1}/${TH2}/${TH3}GB | interval=${INTERVAL}s"
  local color="${C_DIM}[$(ts)]${C_RST} ramwatch status | used=${C_GRN}${used}GB${C_RST} wired=${wired}GB | swap ${swap} | thresholds=${TH1}/${TH2}/${TH3}GB | interval=${INTERVAL}s"
  log_line "$color" "$plain"
}

cleanup() {
  local used wired swap
  read -r used wired <<< "$(get_mem_gb 2>/dev/null || echo "? ?")"
  swap=$(fmt_swap 2>/dev/null || echo "?")
  local plain="[$(ts)] ramwatch stopped | used=${used}GB wired=${wired}GB | swap ${swap}"
  local color="${C_DIM}[$(ts)]${C_RST} ramwatch stopped | used=${used}GB wired=${wired}GB | swap ${swap}"
  log_line "$color" "$plain"
  exit 0
}

trap cleanup INT TERM

usage() {
  cat <<EOF
ramwatch - tiny macOS RAM/swap monitor (zero deps)

Usage:
  ramwatch.sh            Start live monitor (poll every ${INTERVAL}s)
  ramwatch.sh --status   Print current RAM used + swap usage and exit
  ramwatch.sh --help     Show this help

Config:
  Reads config.json next to the script (or RAMWATCH_CONFIG=/path/to/config.json)
  Keys: interval_seconds, ram_warn_gb, ram_high_gb, ram_critical_gb,
        swap_growth_mb, log_file, notify

Alerts:
  RAM used (active+wired+compressed) > ${TH1}/${TH2}/${TH3} GB (hysteresis re-arm on drop)
  Swap growth > ${SWAP_GROWTH_MB} MB since last poll (re-arms on drop)

Log:
  ${LOGFILE:-disabled}

Stop with Ctrl-C.
EOF
}

case "${1:-}" in
  --help|-h) usage; exit 0 ;;
  --status|status) status_once; exit 0 ;;
esac

# Live monitor
armed10=1; armed12=1; armed14=1
swap_armed=1
last_swap=""

start_plain="[$(ts)] ramwatch started | interval=${INTERVAL}s | thresholds=${TH1}/${TH2}/${TH3}GB (used) | swap_growth>${SWAP_GROWTH_MB}MB | log=${LOGFILE:-off}"
start_color="${C_DIM}[$(ts)]${C_RST} ramwatch started | interval=${INTERVAL}s | thresholds=${TH1}/${TH2}/${TH3}GB (used) | swap_growth>${SWAP_GROWTH_MB}MB | log=${LOGFILE:-off}"
log_line "$start_color" "$start_plain"
status_once

while true; do
  read -r used wired <<< "$(get_mem_gb)"
  swap_used=$(get_swap_used_mb)
  swap_info=$(fmt_swap)
  now=$(ts)

  # Determine RAM level (based on used = active + wired + compressed)
  level="ok"
  color="$C_GRN"
  ge14=$(awk -v w="$used" -v t="$TH3" 'BEGIN{print (w+0>=t+0)?1:0}')
  ge12=$(awk -v w="$used" -v t="$TH2" 'BEGIN{print (w+0>=t+0)?1:0}')
  ge10=$(awk -v w="$used" -v t="$TH1" 'BEGIN{print (w+0>=t+0)?1:0}')
  lt10=$(awk -v w="$used" -v t="$TH1" 'BEGIN{print (w+0<t+0)?1:0}')
  lt12=$(awk -v w="$used" -v t="$TH2" 'BEGIN{print (w+0<t+0)?1:0}')
  lt14=$(awk -v w="$used" -v t="$TH3" 'BEGIN{print (w+0<t+0)?1:0}')

  if [ "$ge14" = "1" ]; then level="CRITICAL"; color="$C_RED"
  elif [ "$ge12" = "1" ]; then level="HIGH"; color="$C_ORG"
  elif [ "$ge10" = "1" ]; then level="WARN"; color="$C_YEL"
  fi

  plain="[$now] used=${used}GB wired=${wired}GB (${level}) | swap ${swap_info}"
  line="${C_DIM}[$now]${C_RST} used=${color}${used}GB${C_RST} wired=${wired}GB (${level}) | swap ${swap_info}"
  log_line "$line" "$plain"

  # RAM threshold alerts (edge-triggered with hysteresis)
  if [ "$ge14" = "1" ] && [ "$armed14" = "1" ]; then
    msg="[$now] ALERT: RAM used ${used}GB >= ${TH3}GB (CRITICAL)"
    log_line "${C_RED}${msg}${C_RST}" "$msg"
    notify "ramwatch: RAM CRITICAL" "RAM used ${used}GB >= ${TH3}GB"
    armed14=0; armed12=0; armed10=0
  elif [ "$ge12" = "1" ] && [ "$armed12" = "1" ]; then
    msg="[$now] ALERT: RAM used ${used}GB >= ${TH2}GB (HIGH)"
    log_line "${C_ORG}${msg}${C_RST}" "$msg"
    notify "ramwatch: RAM HIGH" "RAM used ${used}GB >= ${TH2}GB"
    armed12=0; armed10=0
  elif [ "$ge10" = "1" ] && [ "$armed10" = "1" ]; then
    msg="[$now] ALERT: RAM used ${used}GB >= ${TH1}GB (WARN)"
    log_line "${C_YEL}${msg}${C_RST}" "$msg"
    notify "ramwatch: RAM WARN" "RAM used ${used}GB >= ${TH1}GB"
    armed10=0
  fi

  # Re-arm when dropping below thresholds
  if [ "$lt10" = "1" ]; then armed10=1; armed12=1; armed14=1; fi
  if [ "$lt12" = "1" ] && [ "$ge10" = "1" ]; then armed12=1; armed14=1; fi
  if [ "$lt14" = "1" ] && [ "$ge12" = "1" ]; then armed14=1; fi

  # Swap growth alert (any growth by default). Baseline on first sample.
  if [ -n "$swap_used" ]; then
    if [ -z "$last_swap" ]; then
      last_swap="$swap_used"
    else
      grew=$(awk -v c="$swap_used" -v l="$last_swap" -v d="$SWAP_GROWTH_MB" 'BEGIN{print (c > (l + d + 0.01))?1:0}')
      shrank=$(awk -v c="$swap_used" -v l="$last_swap" 'BEGIN{print (c + 0.01 < l)?1:0}')
      if [ "$grew" = "1" ] && [ "$swap_armed" = "1" ]; then
        delta=$(awk -v c="$swap_used" -v l="$last_swap" 'BEGIN{printf "%.2f", (c-l)}')
        msg="[$now] *** SWAP GROWING *** +${delta}MB (now ${swap_used}MB, was ${last_swap}MB) | ${swap_info}"
        log_line "${C_RED}${msg}${C_RST}" "$msg"
        notify "ramwatch: SWAP GROWING" "Swap +${delta}MB -> ${swap_used}MB used"
        swap_armed=0
      fi
      if [ "$shrank" = "1" ]; then
        swap_armed=1
      fi
      # Always update baseline to latest so we detect incremental growth
      last_swap="$swap_used"
    fi
  fi

  sleep "$INTERVAL"
done
