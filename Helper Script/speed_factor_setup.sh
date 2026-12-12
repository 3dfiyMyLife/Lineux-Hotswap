#!/bin/bash
# =====================================================================
# Speed factor setup for a BTC (Lineux Hotswap) Klipper config
#
# OrcaSlicer resets the speed factor (Fluidd / Mainsail "Speed") to
# 100 % at every prime tower tool change (M220 S100). This script adds
# what is needed to keep the user's speed factor:
#   - speed_factor.cfg next to btc_variables.cfg (M220 override and
#     _SPEED_RESTORE)
#   - [include ./speed_factor.cfg] in btc_variables.cfg
#   - _SPEED_RESTORE as last line of every T macro (T0, T1, ...) in the
#     .cfg files of the BTC folder
#   - dock moves at 100 %: M220.1 S100 inside the TOOL_PICKUP_STATE /
#     TOOL_DROPOFF_STATE blocks of btc.cfg
#
# Run it ON THE PRINTER from a clone of this repository:
#   git clone https://github.com/3dfiyMyLife/Lineux-Hotswap.git
#   bash "Lineux-Hotswap/Helper Script/speed_factor_setup.sh" --dry-run
#   bash "Lineux-Hotswap/Helper Script/speed_factor_setup.sh"
#
# Options:
#   --config-dir DIR   folder with btc_variables.cfg (default: searched
#                      under ~/printer_data/config)
#   --no-dock          do not change the dock moves in btc.cfg
#   --no-restart       do not restart Klipper at the end
#   --dry-run          only show what would be changed (as diff)
#
# NOT done by the script (add it by hand in the slicer start G-code,
# before PRINT_START):  SPEED_FACTOR_PRINT PRIME_TOWER={enable_prime_tower}
#
# Every changed file is backed up as <file>.bak-<date> first.
# Running the script again is safe (already done steps are skipped).
# No sudo needed: only config files are changed, Klipper is restarted
# with RESTART through Moonraker.
# =====================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_CFG="$REPO_DIR/Klipper/speed_factor.cfg"

PRINTER_CFG_ROOT="$HOME/printer_data/config"
MOONRAKER="http://localhost:7125"
STAMP="$(date +%Y%m%d-%H%M%S)"

CONFIG_DIR=""
DO_DOCK=1
DO_RESTART=1
DRY=0

while [ $# -gt 0 ]; do
  case "$1" in
    --config-dir) CONFIG_DIR="$2"; shift 2 ;;
    --no-dock)    DO_DOCK=0; shift ;;
    --no-restart) DO_RESTART=0; shift ;;
    --dry-run)    DRY=1; shift ;;
    -h|--help)    sed -n '2,34p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)"; exit 1 ;;
  esac
done

info() { echo "  $*"; }
step() { echo; echo "== $*"; }
warn() { echo "  WARNING: $*"; }
die()  { echo; echo "ERROR: $*"; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
CHANGED=0

# apply FILE NEWFILE: show the diff, back up FILE and replace it
apply() {
  local f="$1" new="$2"
  if cmp -s "$f" "$new"; then info "$(basename "$f"): nothing to change"; return 0; fi
  diff -u "$f" "$new" | sed -n '3,$p' | sed 's/^/    /' || true
  CHANGED=1
  if [ "$DRY" = 1 ]; then info "[dry-run] $(basename "$f") would be changed"; return 0; fi
  cp -p "$f" "$f.bak-$STAMP"
  cat "$new" > "$f"
  info "$(basename "$f") changed (backup: $(basename "$f").bak-$STAMP)"
}

[ "$DRY" = 1 ] && echo "*** DRY RUN - nothing is changed ***"

# ---------------------------------------------------------------------
step "Checks"
[ -f "$SRC_CFG" ] || die "speed_factor.cfg not found ($SRC_CFG). Run the script from a clone of the repository."

if [ -z "$CONFIG_DIR" ]; then
  found=$(find "$PRINTER_CFG_ROOT" -maxdepth 3 -name btc_variables.cfg -not -path "*/.*" 2>/dev/null || true)
  [ -n "$found" ] || die "btc_variables.cfg not found under $PRINTER_CFG_ROOT - use --config-dir"
  [ "$(echo "$found" | wc -l)" -eq 1 ] || die "Several btc_variables.cfg found - choose one with --config-dir:
$found"
  CONFIG_DIR="$(dirname "$found")"
fi
CONFIG_DIR="$(cd "$CONFIG_DIR" && pwd)"
BTC_VARS="$CONFIG_DIR/btc_variables.cfg"
BTC_CFG="$CONFIG_DIR/btc.cfg"
[ -f "$BTC_VARS" ] || die "$BTC_VARS not found"
info "BTC config folder: $CONFIG_DIR"

state=$(curl -s -m 3 "$MOONRAKER/printer/objects/query?print_stats=state" 2>/dev/null | grep -o '"state": *"[a-z]*"' | grep -o '[a-z]*"$' | tr -d '"' || true)
if [ "$state" = "printing" ] || [ "$state" = "paused" ]; then
  die "The printer is $state - run the script when it is idle."
fi

# Another M220 macro would conflict with the one in speed_factor.cfg
other=$(grep -rls --include=*.cfg -i '^\[gcode_macro M220\]' "$PRINTER_CFG_ROOT" 2>/dev/null | grep -v "/speed_factor.cfg$" || true)
[ -z "$other" ] || die "[gcode_macro M220] already exists in:
$other
Remove it first (it would conflict with speed_factor.cfg)."

# ---------------------------------------------------------------------
step "speed_factor.cfg"
DST="$CONFIG_DIR/speed_factor.cfg"
if [ -f "$DST" ]; then
  apply "$DST" "$SRC_CFG"
else
  CHANGED=1
  if [ "$DRY" = 1 ]; then info "[dry-run] would copy speed_factor.cfg to $CONFIG_DIR"
  else cp "$SRC_CFG" "$DST"; info "copied to $DST"; fi
fi

# ---------------------------------------------------------------------
step "Include in btc_variables.cfg"
if grep -q '^\[include \./speed_factor\.cfg\]' "$BTC_VARS"; then
  info "already included"
elif grep -q '^#[[:space:]]*\[include \./speed_factor\.cfg\]' "$BTC_VARS"; then
  sed 's|^#[[:space:]]*\(\[include \./speed_factor\.cfg\]\)|\1|' "$BTC_VARS" > "$TMP/vars"
  apply "$BTC_VARS" "$TMP/vars"
else
  # after the last active [include ...] line, else at the top
  awk -v line='[include ./speed_factor.cfg]			# Keeps the speed factor over slicer tool changes (OrcaSlicer M220 S100)' '
    { l[NR] = $0; if ($0 ~ /^\[include /) last = NR }
    END {
      if (last == 0) print line
      for (i = 1; i <= NR; i++) { print l[i]; if (i == last) print line }
    }' "$BTC_VARS" > "$TMP/vars"
  apply "$BTC_VARS" "$TMP/vars"
fi

# ---------------------------------------------------------------------
step "_SPEED_RESTORE in the T macros"
tfiles=$(grep -lE '^\[gcode_macro [Tt][0-9]+\]' "$CONFIG_DIR"/*.cfg 2>/dev/null || true)
[ -n "$tfiles" ] || warn "no [gcode_macro T<n>] found in $CONFIG_DIR - add _SPEED_RESTORE to your T macros by hand"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  # Insert "_SPEED_RESTORE" after the last gcode line of every T macro
  # (same indentation), unless the macro already calls it.
  awk '
    function flush(   i) {
      if (inT && !has && lastcode > 0) {
        for (i = 1; i <= n; i++) { print buf[i]; if (i == lastcode) print indent "_SPEED_RESTORE" cr }
        added++
      } else {
        for (i = 1; i <= n; i++) print buf[i]
      }
      n = 0; inT = 0; ingcode = 0; has = 0; lastcode = 0; seen = 0; indent = ""
    }
    {
      line = $0; cr = ""
      if (line ~ /\r$/) { cr = "\r"; sub(/\r$/, "", line) }
      if (line ~ /^\[/) {
        flush()
        if (line ~ /^\[gcode_macro [Tt][0-9]+\]/) inT = 1
      }
      buf[++n] = $0
      if (!inT) next
      if (line ~ /^gcode[[:space:]]*[:=]/) { ingcode = 1; next }
      if (line ~ /^[^[:space:]#;]/) { ingcode = 0; next }
      if (ingcode && line ~ /^[[:space:]]+[^[:space:]#;]/) {
        lastcode = n
        if (!seen) { match(line, /^[[:space:]]+/); indent = substr(line, 1, RLENGTH); seen = 1 }
        if (line ~ /_SPEED_RESTORE/) has = 1
      }
    }
    END { flush(); if (added) print added " T macro(s)" > "/dev/stderr" }
  ' "$f" > "$TMP/t" 2> "$TMP/t.log"
  [ -s "$TMP/t.log" ] && info "$(basename "$f"): _SPEED_RESTORE added to $(cat "$TMP/t.log")"
  apply "$f" "$TMP/t"
done <<< "$tfiles"

# ---------------------------------------------------------------------
if [ "$DO_DOCK" = 1 ]; then
  step "Dock moves at 100 % (btc.cfg)"
  if [ ! -f "$BTC_CFG" ]; then
    warn "btc.cfg not found in $CONFIG_DIR - skipped"
  else
    awk '
      {
        print
        line = $0; cr = ""
        if (line ~ /\r$/) { cr = "\r"; sub(/\r$/, "", line) }
        if (line ~ /^[[:space:]]*SAVE_GCODE_STATE NAME=TOOL_(PICKUP|DROPOFF)_STATE[[:space:]]*$/) {
          found++
          if ((getline nxt) > 0) {
            if (nxt !~ /M220/) {
              match(line, /^[[:space:]]*/); ind = substr(line, 1, RLENGTH)
              print ind "{% if \"gcode_macro M220\" in printer %}M220.1 S100{% else %}M220 S100{% endif %}   # dock moves always at 100 % speed (speed factor is restored below)" cr
            }
            print nxt
          }
        }
      }
      END { if (found != 2) print "found " found + 0 " of 2 SAVE_GCODE_STATE blocks" > "/dev/stderr" }
    ' "$BTC_CFG" > "$TMP/btc" 2> "$TMP/btc.log"
    [ -s "$TMP/btc.log" ] && warn "btc.cfg: $(cat "$TMP/btc.log") (TOOL_PICKUP_STATE / TOOL_DROPOFF_STATE) - check by hand"
    apply "$BTC_CFG" "$TMP/btc"
  fi
fi

# ---------------------------------------------------------------------
step "Klipper restart"
if [ "$CHANGED" = 0 ]; then
  info "nothing changed - no restart needed"
elif [ "$DRY" = 1 ]; then
  info "[dry-run] would run RESTART"
elif [ "$DO_RESTART" = 0 ]; then
  info "skipped (--no-restart) - run RESTART in the console"
else
  curl -s -m 5 -X POST "$MOONRAKER/printer/gcode/script?script=RESTART" > /dev/null || true
  st=""
  for i in $(seq 20); do
    sleep 1
    st=$(curl -s -m 3 "$MOONRAKER/printer/info" 2>/dev/null | grep -o '"state": *"[a-z]*"' | grep -o '[a-z]*"$' | tr -d '"' || true)
    [ "$st" = "ready" ] && break
  done
  if [ "$st" = "ready" ]; then
    info "Klipper is ready"
  else
    warn "Klipper is not ready (state: ${st:-unknown}) - check the console / klippy.log."
    warn "The backups are <file>.bak-$STAMP"
  fi
fi

echo
echo "Done."
echo
echo "REQUIRED - add by hand in the slicer (the script cannot do it):"
echo "OrcaSlicer: Printer settings > Machine G-code > Machine start G-code,"
echo "as line BEFORE PRINT_START:"
echo "  SPEED_FACTOR_PRINT PRIME_TOWER={enable_prime_tower}"
echo "Example: Klipper/README.md, section \"Slicer start G-code\"."
