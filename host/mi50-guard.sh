#!/bin/sh
# Last line of defence for passively cooled cards. Run as root every 5 seconds (mi50-guard.timer).
# Powers the machine off when
#   - any MI50 sensor (edge, junction, memory) reaches LIMIT_C, even if other sensors are missing, or
#   - the checks stayed incomplete for BLIND_SECONDS in a row (this happens after a crash of the card's firmware).
# A check is complete when CARDS cards each give all three temperatures.
# Losing every card counts too, once a card with a driver was seen since the last boot. Before that (rescue boot, no driver
# at all), there is nothing to protect and nothing is counted.
# Time comes from the clock since boot (/proc/uptime), so setting the system clock changes nothing. If the guard itself did
# not run for more than 120 s (timer stopped, machine asleep), it starts counting again: its own pause says nothing about the
# cards. A temperature of LIMIT_C or more always powers off at once.
#
# Settings, in /etc/default/mi50-guard (mi50-fans.service reads the same file):
#   CARDS=2
#   EXPECTED_BDFS="0000:03:00.0 0000:06:00.0"   optional: these cards must be there, and must match CARDS
#   LIMIT_C=85
#   BLIND_SECONDS=300
#
# While mi50-sensors.service runs, only its file is used, so that one process asks the cards. Without it, this script
# asks them itself. DRY_RUN=1 only prints what it would do: no log entry, no counting, no shutdown.
# It does not replace working fans.
# Use whole numbers without units. An invalid setting is replaced by its default, and the script ends with status 2.
# For tests: SYS is a copy of /sys, FILE the sensor file, COUNT the counter, LOCK the lock file, UPTIME a copy of /proc/uptime.
probe_requested=${DRY_RUN:-0}
[ -r /etc/default/mi50-guard ] && . /etc/default/mi50-guard
[ "$probe_requested" != 1 ] || DRY_RUN=1

number() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }     # value, or the default if it is no number
bad_config=                                                                  # a typing error must not pass as the default
case ${LIMIT_C-85} in ''|*[!0-9]*|0*|???*) LIMIT_C=85; bad_config=1 ;; *) LIMIT_C=${LIMIT_C-85} ;; esac
case ${BLIND_SECONDS-300} in ''|*[!0-9]*|0*|?????*) BLIND_SECONDS=300; bad_config=1 ;; *) BLIND_SECONDS=${BLIND_SECONDS-300} ;; esac
case ${CARDS-2} in 1|2) CARDS=${CARDS-2} ;; *) CARDS=2; bad_config=1 ;; esac
set -f
set -- ${EXPECTED_BDFS:-}
expected_count=$#
set +f
MAX_AGE=20                                                                   # s, oldest sample that still counts
SYS=${SYS:-/sys}
COUNT=${COUNT:-/run/mi50-guard.blind}
FILE=${FILE:-/run/mi50-sensors/current.json}
if [ "$SYS" = /sys ]; then LOCK=${LOCK:-/run/mi50-io.lock}; else LOCK=${LOCK:-$SYS/mi50-io.lock}; fi

off() {
  if [ "$DRY_RUN" = 1 ]; then echo "DRY_RUN: would power off: $1"; return; fi
  logger -p daemon.crit -t mi50-guard "powering off: $1" 2>/dev/null
  if ! systemctl poweroff; then
    echo "POWER OFF FAILED: $1" >&2
    finish 1
  fi
}

finish() {                                                                   # exit status
  [ "$DRY_RUN" = 1 ] || rm -f "$COUNT.running"
  exit "$1"
}

is_mi50() { [ "$(cat "$1/vendor" 2>/dev/null)" = 0x1002 ] && [ "$(cat "$1/device" 2>/dev/null)" = 0x66a1 ]; }

hwmon_of() { for h in "$1"/hwmon/hwmon*; do if [ -d "$h" ]; then echo "$h"; return 0; fi; done; return 1; }

has_driver() { [ -n "$(hwmon_of "$1")" ] || [ "$(basename "$(readlink "$1/driver" 2>/dev/null)" 2>/dev/null)" = amdgpu ]; }

# Both sources print one line per card: address, edge, junction, memory. Whole °C, "-" for a missing value.
from_file() {
  [ -r "$FILE" ] || return 1
  python3 -I - "$FILE" "$MAX_AGE" <<'PY' 2>/dev/null
import json, math, sys, time
with open(sys.argv[1]) as f:
    sample = json.load(f)
try:
    if "boot_s" in sample:                      # seconds since boot: does not jump when the system clock is set
        age = time.clock_gettime(time.CLOCK_BOOTTIME) - float(sample["boot_s"])
    else:                                       # an older sensor service
        age = time.time() - float(sample["ts"])
except (KeyError, TypeError, ValueError):
    age = math.inf
fresh = 0 <= age <= float(sys.argv[2])          # the time inside the file counts, not the date of the file
for key, card in sample["karten"].items():      # "karten" = cards
    card = card if isinstance(card, dict) else {}
    values = []
    for name in ("edge", "junction", "mem"):
        v = card.get(name)
        values.append(str(int(v)) if fresh and type(v) in (int, float) and math.isfinite(v) else "-")
    bdf = card.get("bdf")
    if not isinstance(bdf, str) or not bdf or bdf.split() != [bdf]:
        bdf = "?"
    print(bdf, *values)
PY
}

from_cards() {
  exec 9>"$LOCK"                                                             # shared with mi50-sensors.py and mi50-powercap.sh
  flock -w 10 9 || return 1
  for dev in "$SYS"/bus/pci/devices/*; do
    is_mi50 "$dev" && has_driver "$dev" || continue
    (
      prev=$(cat "$dev/power/control" 2>/dev/null)
      if [ "$prev" = auto ]; then                                            # a sleeping card gives no temperature
        trap 'echo auto > "$dev/power/control"' EXIT
        trap 'exit 1' HUP INT TERM
        echo on > "$dev/power/control"
        sleep 1
      fi
      h=$(hwmon_of "$dev") || exit 1
      card=$(basename "$dev")
      for i in 1 2 3; do                                                     # edge, junction, memory
        v=$(cat "$h/temp${i}_input" 2>/dev/null)
        case "$v" in ''|0*|*[!0-9]*|??????????*) card="$card -"; continue ;; esac
        degrees=$((v / 1000))
        card="$card $degrees"
        if [ "$degrees" -ge "$LIMIT_C" ]; then
          echo "$card"
          exit 85
        fi
      done
      echo "$card"
    ) || { rc=$?; [ "$rc" != 85 ] || return 0; }
  done
}

# Reads such lines and sets: n (cards), readings, max, line (for the output), problem (empty if the check is complete)
judge() {
  n=0; readings=0; max=0; line=""; problem=""; good=""; complete=0
  while read -r bdf edge junction mem rest; do
    [ -n "$bdf" ] || continue
    n=$((n + 1)); ok=1
    [ "$bdf" != "?" ] || ok=0
    for pair in "edge=$edge" "junction=$junction" "mem=$mem"; do
      v=${pair#*=}
      line="$line $bdf:$pair"
      case "${v#-}" in ''|*[!0-9]*) ok=0; continue ;; esac
      if [ "$v" -le 0 ]; then ok=0; continue; fi
      readings=$((readings + 1))
      [ "$v" -le "$max" ] || max=$v
    done
    [ "$ok" = 1 ] || { problem="$problem $bdf gives not all temperatures."; continue; }
    case " $good " in *" $bdf "*) ;; *) good="$good $bdf"; complete=$((complete + 1)) ;; esac
  done <<EOF
$1
EOF
  if [ -n "$EXPECTED_BDFS" ]; then
    [ "$expected_count" = "$CARDS" ] || problem="$problem Check EXPECTED_BDFS."
    set -f
    seen=" "
    for bdf in $EXPECTED_BDFS; do
      case "$seen" in *" $bdf "*) problem="$problem Duplicate BDF." ;; esac
      seen="$seen$bdf "
      case " $good " in *" $bdf "*) ;; *) problem="$problem $bdf is missing or incomplete." ;; esac
    done
    set +f
  fi
  if [ "$complete" -ne "$CARDS" ] || [ "$n" -ne "$CARDS" ]; then
    problem="$problem $complete complete, $n present, $CARDS expected."
  fi
  [ -z "$bad_config" ] || echo "Invalid guard setting, using the default for each invalid field" >&2
}

if [ "$DRY_RUN" != 1 ]; then
  exec 8>"$COUNT.lock" || exit 1
  flock -n 8 || { echo "guard already running" >&2; exit 1; }
fi
# $COUNT: incomplete checks in a row, start of the first of them, start of the last one, and the word "up".
# Times are seconds since boot. Time decides, not the number of checks: a check that hangs on a crashed card takes up to
# 45 s instead of 5. $COUNT.running holds the start of the check that is running, so a check that never ends counts too.
GAP=120
UPTIME=${UPTIME:-/proc/uptime}
uptime_s() { read -r u rest < "$UPTIME" && case "${u%%.*}" in ''|*[!0-9]*) return 1 ;; *) echo "${u%%.*}" ;; esac; }
start=$(uptime_s) || { echo "cannot read $UPTIME" >&2; exit 1; }
blind=0; since=; last=
if [ -r "$COUNT" ]; then
  read -r c1 c2 c3 c4 rest < "$COUNT"
  if [ "$c4" = up ]; then blind=$(number "$c1" 0); since=$(number "$c2" ""); last=$(number "$c3" ""); fi
fi
if [ -n "$last" ] && { [ "$last" -gt "$start" ] || [ $((start - last)) -gt "$GAP" ]; }; then
  echo "the guard did not run between $last and $start s after boot, counting starts again"
  blind=0; since=
fi
count_blind() {                                                              # $1: start of an incomplete check; sets dur
  blind=$((blind + 1))
  if [ -z "$since" ] || [ "$since" -gt "$1" ]; then since=$1; fi
  now=$(uptime_s) || now=$1
  dur=$((now - since))
  [ "$DRY_RUN" = 1 ] || echo "$blind $since $1 up" > "$COUNT"
}
if [ "$DRY_RUN" = 1 ]; then
  [ ! -e "$COUNT.running" ] || echo "note: a check is running or was interrupted. This test only shows the current values." >&2
else
  # A read from a crashed card can hang until systemd stops this script (TimeoutStartSec). That counts as incomplete too.
  if [ -e "$COUNT.running" ]; then
    prev=$(number "$(cat "$COUNT.running" 2>/dev/null)" "")
    if [ -n "$prev" ] && [ "$prev" -le "$start" ] && [ $((start - prev)) -le "$GAP" ]; then
      count_blind "$prev"
      echo "the last check did not finish ($blind in a row, $dur s)"
      if [ "$dur" -ge "$BLIND_SECONDS" ]; then
        off "the check did not finish, incomplete for $dur s ($blind checks in a row)"
        finish 1
      fi
    else
      echo "an old check did not finish, but the guard has not run since then: not counted"
    fi
  fi
  echo "$start" > "$COUNT.running"
fi

case "$(systemctl is-active mi50-sensors.service 2>/dev/null)" in
  active|activating|reloading|deactivating)
    source=$FILE
    sample=$(from_file) || sample=""
    ;;
  inactive|failed|unknown)
    source="the cards"
    sample=$(from_cards 8>&-)
    ;;
  *) source="unknown service state"; sample="" ;;
esac
judge "$sample"
echo "cards=$n readings=$readings max=$max limit=$LIMIT_C$line from $source"

if [ "$max" -ge "$LIMIT_C" ]; then                                           # before anything else that could hang
  off "MI50 $max C >= $LIMIT_C C:$line"
  finish 1
fi
if [ -z "$problem" ]; then
  if [ "$DRY_RUN" != 1 ]; then rm -f "$COUNT"; : > "$COUNT.seen"; fi
  [ -z "$bad_config" ] || finish 2
  finish 0
fi
live=0                                                                       # cards with a driver, from the device tree only
for dev in "$SYS"/bus/pci/devices/*; do
  if is_mi50 "$dev" && has_driver "$dev"; then live=$((live + 1)); fi
done
if [ "$DRY_RUN" != 1 ] && { [ "$live" -gt 0 ] || [ "$n" -gt 0 ]; }; then : > "$COUNT.seen"; fi
if [ "$live" -eq 0 ] && [ "$n" -eq 0 ] && [ ! -e "$COUNT.seen" ]; then
  echo "no card with a driver since the last boot, nothing to check"
  finish 0
fi
count_blind "$start"
echo "incomplete check ($blind in a row, $dur s):$problem"
[ "$dur" -lt "$BLIND_SECONDS" ] || off "incomplete for $dur s ($blind checks in a row):$problem"
finish 1
