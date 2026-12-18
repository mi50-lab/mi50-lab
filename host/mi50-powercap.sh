#!/bin/sh
# Sets the board power limit of every MI50 (PCI 1002:66a1). Run as root at boot.
# Watts: first argument, else CAP_W from /etc/default/mi50-powercap, else 150.
# --status only shows the limit of each card and sets nothing (a sleeping card is woken for it, as below).
#   Exit status 0 only if every card has CAP_W.
# Expects CARDS cards (default 2, same file). Any problem gives an error message and an exit status other than 0.
# A value outside the card's own limits is an error. It is never changed silently.
# A card asleep in runtime PM answers EBUSY, so it is woken first and put back afterwards, also after an error.
# For tests: SYS is a copy of /sys, LOCK the lock file.
[ -r /etc/default/mi50-powercap ] && . /etc/default/mi50-powercap
status=
if [ "${1-}" = --status ]; then status=1; shift; fi
CAP_W=${1-${CAP_W-150}}
CARDS=${CARDS:-2}
SYS=${SYS:-/sys}
if [ "$SYS" = /sys ]; then LOCK=${LOCK:-/run/mi50-io.lock}; else LOCK=${LOCK:-$SYS/mi50-io.lock}; fi

# Check the numbers before anything touches a card: whole numbers, no leading zero, at most three digits for the watts.
case "$CAP_W" in ''|0*|*[!0-9]*|????*) echo "power limit must be a whole number of watts, not '$CAP_W'" >&2; exit 2 ;; esac
case "$CARDS" in ''|0*|*[!0-9]*) echo "CARDS must be a whole number, not '$CARDS'" >&2; exit 2 ;; esac
want=$((CAP_W * 1000000))                                  # the driver counts in microwatts

is_number() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }

set_cap() (                                                # one card, in a subshell of its own
  dev=$1; name=$(basename "$dev"); h=""
  fail() { echo "$name: $1" >&2; exit 1; }
  for x in "$dev"/hwmon/hwmon*; do if [ -d "$x" ]; then h=$x; break; fi; done
  [ -n "$h" ] || fail "no hwmon, is the driver loaded?"
  prev=$(cat "$dev/power/control" 2>/dev/null)
  case "$prev" in on|auto) ;; *) fail "cannot read power/control" ;; esac
  trap 'echo "$prev" > "$dev/power/control" || exit 1' EXIT
  trap 'exit 1' HUP INT TERM
  echo on > "$dev/power/control" || fail "cannot wake the card"
  sleep 1
  max=$(cat "$h/power1_cap_max" 2>/dev/null); is_number "$max" || fail "cannot read the highest allowed limit"
  min=0
  if [ -e "$h/power1_cap_min" ]; then
    min=$(cat "$h/power1_cap_min") && is_number "$min" || fail "invalid minimum cap"
  fi
  [ "$want" -le "$max" ] || fail "$CAP_W W is more than the card allows ($((max / 1000000)) W), nothing changed"
  [ "$want" -ge "$min" ] || fail "$CAP_W W is less than the card allows ($((min / 1000000)) W), nothing changed"
  echo "$want" > "$h/power1_cap" || fail "cannot write the limit"
  now=$(cat "$h/power1_cap" 2>/dev/null)
  [ "$now" = "$want" ] || fail "the card did not take the limit, it reports '$now' instead of $want"
  echo "$name: cap $CAP_W W (max $((max / 1000000)) W)"
)

show_cap() (                                               # --status: one card, read only
  dev=$1; name=$(basename "$dev"); h=""
  fail() { echo "$name: $1" >&2; exit 1; }
  for x in "$dev"/hwmon/hwmon*; do if [ -d "$x" ]; then h=$x; break; fi; done
  [ -n "$h" ] || fail "no hwmon, is the driver loaded?"
  prev=$(cat "$dev/power/control" 2>/dev/null)
  case "$prev" in on|auto) ;; *) fail "cannot read power/control" ;; esac
  trap 'echo "$prev" > "$dev/power/control" || exit 1' EXIT
  trap 'exit 1' HUP INT TERM
  echo on > "$dev/power/control" || fail "cannot wake the card"
  sleep 1
  now=$(cat "$h/power1_cap" 2>/dev/null); is_number "$now" || fail "cannot read the limit"
  if [ "$((now % 1000000))" = 0 ]; then
    echo "$name: cap $((now / 1000000)) W"
  else
    printf '%s: cap %d.%06d W\n' "$name" "$((now / 1000000))" "$((now % 1000000))"
  fi
  [ "$now" = "$want" ]
)

exec 9>"$LOCK" || exit 1                                   # shared with mi50-sensors.py and mi50-guard.sh
flock -w 10 9 || { echo "another program is using the cards (lock $LOCK)" >&2; exit 1; }
set --
for dev in "$SYS"/bus/pci/devices/*; do
  [ "$(cat "$dev/vendor" 2>/dev/null)" = 0x1002 ] && [ "$(cat "$dev/device" 2>/dev/null)" = 0x66a1 ] || continue
  set -- "$@" "$dev"
done
[ "$#" -eq "$CARDS" ] || { echo "found $# MI50, expected $CARDS" >&2; exit 1; }
if [ -n "${EXPECTED_BDFS:-}" ]; then
  for dev do
    case " $EXPECTED_BDFS " in
      *" ${dev##*/} "*) ;;
      *) echo "unexpected device $dev" >&2; exit 1 ;;
    esac
  done
fi
rc=0
if [ -n "$status" ]; then
  for dev do
    show_cap "$dev" || rc=1
  done
  if [ "$rc" = 0 ]; then echo "all cards at $CAP_W W"; else echo "NOT all cards at $CAP_W W" >&2; fi
  exit $rc
fi
for dev do
  set_cap "$dev" || rc=1
done
exit $rc
