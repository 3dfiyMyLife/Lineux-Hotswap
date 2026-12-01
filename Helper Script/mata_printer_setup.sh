#!/bin/bash
# =====================================================================
# Mata v1.5 / Z pin setup for a BTC (Lineux Hotswap) Klipper config
#
# Sets up everything Mata v1.5 needs on the printer:
#   - tools_calibrate.py   (klipper-toolchanger, symlink)
#   - tools_calibrate_z.py (Z-only probing of the Z pin, copy)
#   - tools_calibrate.cfg + tool_offsets.cfg next to btc_variables.cfg
#   - includes in btc_variables.cfg, btc_tubby(_z).cfg includes disabled
#   - "null" in [authorization] cors_domains of moonraker.conf
#
# Run it ON THE PRINTER from a clone of this repository:
#   git clone https://github.com/3dfiyMyLife/Lineux-Hotswap.git
#   bash "Lineux-Hotswap/Helper Script/mata_printer_setup.sh" --dry-run
#   bash "Lineux-Hotswap/Helper Script/mata_printer_setup.sh"
#
# Options:
#   --config-dir DIR   folder with btc_variables.cfg (default: searched
#                      under ~/printer_data/config)
#   --pin PIN          sensor pin for [tools_calibrate] (default: pin of an
#                      existing tools_calibrate.cfg, else of the
#                      btc_tubby_z.cfg / btc_tubby.cfg of the main tree)
#   --no-cors          do not change moonraker.conf
#   --no-restart       do not restart Klipper / Moonraker
#   --dry-run          only show what would be done
#
# Every changed file is backed up as <file>.bak-<date> first.
# Running the script again is safe (already done steps are skipped).
# =====================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_CFG="$REPO_DIR/Klipper"
SRC_PY="$SCRIPT_DIR/tools_calibrate_z.py"

KLIPPER_DIR="$HOME/klipper"
EXTRAS="$KLIPPER_DIR/klippy/extras"
TC_REPO="$HOME/klipper-toolchanger"
TC_URL="https://github.com/viesturz/klipper-toolchanger.git"
PRINTER_CFG_ROOT="$HOME/printer_data/config"
MOONRAKER_CONF="$PRINTER_CFG_ROOT/moonraker.conf"
STAMP="$(date +%Y%m%d-%H%M%S)"

CONFIG_DIR=""
PIN=""
DO_CORS=1
DO_RESTART=1
DRY=0

while [ $# -gt 0 ]; do
  case "$1" in
    --config-dir) CONFIG_DIR="$2"; shift 2 ;;
    --pin)        PIN="$2"; shift 2 ;;
    --no-cors)    DO_CORS=0; shift ;;
    --no-restart) DO_RESTART=0; shift ;;
    --dry-run)    DRY=1; shift ;;
    -h|--help)    sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)"; exit 1 ;;
  esac
done

info() { echo "  $*"; }
step() { echo; echo "== $*"; }
warn() { echo "  WARNING: $*"; }
die()  { echo; echo "ERROR: $*"; exit 1; }
run()  { if [ "$DRY" = 1 ]; then echo "  [dry-run] $*"; else "$@"; fi; }
backup() { [ -f "$1" ] && run cp -p "$1" "$1.bak-$STAMP" && info "backup: $1.bak-$STAMP"; return 0; }

[ "$DRY" = 1 ] && echo "*** DRY RUN - nothing is changed ***"

# ---------------------------------------------------------------------
step "Checks"
[ -f "$SRC_CFG/tools_calibrate.cfg" ] || die "Repository files not found ($SRC_CFG). Run the script from a clone of the repository."
[ -f "$SRC_CFG/tool_offsets.cfg" ]    || die "tool_offsets.cfg not found in $SRC_CFG"
[ -f "$SRC_PY" ]                      || die "tools_calibrate_z.py not found ($SRC_PY)"
[ -d "$EXTRAS" ]                      || die "Klipper not found ($EXTRAS)"

if [ -z "$CONFIG_DIR" ]; then
  found=$(find "$PRINTER_CFG_ROOT" -maxdepth 3 -name btc_variables.cfg -not -path "*/.*" 2>/dev/null || true)
  [ -n "$found" ] || die "btc_variables.cfg not found under $PRINTER_CFG_ROOT - use --config-dir"
  [ "$(echo "$found" | wc -l)" -eq 1 ] || die "Several btc_variables.cfg found - choose one with --config-dir:
$found"
  CONFIG_DIR="$(dirname "$found")"
fi
CONFIG_DIR="$(cd "$CONFIG_DIR" && pwd)"
BTC_VARS="$CONFIG_DIR/btc_variables.cfg"
[ -f "$BTC_VARS" ] || die "$BTC_VARS not found"
info "BTC config folder: $CONFIG_DIR"

state=$(curl -s -m 3 "http://localhost:7125/printer/objects/query?print_stats=state" 2>/dev/null | grep -o '"state": *"[a-z]*"' | grep -o '[a-z]*"$' | tr -d '"' || true)
if [ "$state" = "printing" ] || [ "$state" = "paused" ]; then
  die "The printer is $state - run the script when it is idle."
fi

# Klipper allows only one [save_variables] section. If the config already
# has one (e.g. for Spoolman spool IDs), tool_offsets.cfg uses that one:
# its own section is disabled and the offsets go into the existing file
# (different variable names, no conflict).
other_sv=$(grep -rls --include=*.cfg '^\[save_variables\]' "$PRINTER_CFG_ROOT" 2>/dev/null | grep -v "/tool_offsets.cfg$" || true)
SHARED_SV=0
if [ -n "$other_sv" ]; then
  [ "$(echo "$other_sv" | wc -l)" -eq 1 ] || die "[save_variables] exists in several files (Klipper allows only one):
$other_sv"
  SHARED_SV=1
  info "existing [save_variables] in $other_sv - tool_offsets.cfg will use it"
fi

# Sensor pin, if not given with --pin:
#   1. an existing tools_calibrate.cfg (already set up / updating)
#   2. the Tubby config (btc_tubby_z.cfg / btc_tubby.cfg of the main tree)
if [ -z "$PIN" ] && [ -f "$CONFIG_DIR/tools_calibrate.cfg" ]; then
  PIN=$(awk '/^\[tools_calibrate\]/{s=1;next} /^\[/{s=0} s && /^pin:/{print $2; exit}' "$CONFIG_DIR/tools_calibrate.cfg")
  [ -n "$PIN" ] && info "sensor pin from the existing tools_calibrate.cfg: $PIN"
fi
if [ -z "$PIN" ]; then
  for f in "$CONFIG_DIR/btc_tubby_z.cfg" "$CONFIG_DIR/btc_tubby.cfg"; do
    if [ -f "$f" ]; then
      PIN=$(awk '/^\[gcode_button tubby_sensor_pin\]/{s=1;next} /^\[/{s=0} s && /^pin:/{print $2; exit}' "$f")
      [ -n "$PIN" ] && { info "sensor pin from $(basename "$f"): $PIN"; break; }
    fi
  done
fi
if [ -z "$PIN" ]; then
  PIN=$(awk '/^\[tools_calibrate\]/{s=1;next} /^\[/{s=0} s && /^pin:/{print $2; exit}' "$SRC_CFG/tools_calibrate.cfg")
  warn "no sensor pin found - using $PIN from the sample config. Check it! (--pin to set it)"
fi

# ---------------------------------------------------------------------
step "Klipper module tools_calibrate.py (klipper-toolchanger)"
if [ -d "$TC_REPO/.git" ]; then
  info "$TC_REPO exists - updating"
  run git -C "$TC_REPO" pull --ff-only -q || warn "git pull failed, using the existing version"
else
  run git clone -q "$TC_URL" "$TC_REPO"
fi
run ln -sfn "$TC_REPO/klipper/extras/tools_calibrate.py" "$EXTRAS/tools_calibrate.py"
info "linked $EXTRAS/tools_calibrate.py"

step "Klipper module tools_calibrate_z.py"
if [ -f "$EXTRAS/tools_calibrate_z.py" ] && cmp -s "$SRC_PY" "$EXTRAS/tools_calibrate_z.py"; then
  info "already up to date"
else
  run cp "$SRC_PY" "$EXTRAS/tools_calibrate_z.py"
  info "copied to $EXTRAS"
fi
# Keep Klipper's git status clean (moonraker update manager)
if [ -d "$KLIPPER_DIR/.git" ]; then
  excl="$KLIPPER_DIR/.git/info/exclude"
  for m in klippy/extras/tools_calibrate.py klippy/extras/tools_calibrate_z.py; do
    grep -qxF "$m" "$excl" 2>/dev/null || { run sh -c "echo '$m' >> '$excl'"; info "added $m to $excl"; }
  done
fi

# ---------------------------------------------------------------------
step "Config files"
install_cfg() {   # $1 = file name
  local src="$SRC_CFG/$1" dst="$CONFIG_DIR/$1" tmp
  tmp=$(mktemp)
  cp "$src" "$tmp"
  case "$1" in
    tools_calibrate.cfg)
      # sensor pin
      sed -i "/^\[tools_calibrate\]/,/^\[/ s|^pin: .*|pin: $PIN|" "$tmp" ;;
    tool_offsets.cfg)
      # saved offsets: keep the file of an existing setup, else next to the config
      local fn=""
      [ -f "$dst" ] && fn=$(awk '/^\[save_variables\]/{s=1;next} /^\[/{s=0} s && /^filename:/{print $2; exit}' "$dst")
      [ -n "$fn" ] || fn="$CONFIG_DIR/tool_offsets_saved.cfg"
      sed -i "s|^filename: .*|filename: $fn|" "$tmp"
      if [ "$SHARED_SV" = 1 ]; then
        # use the [save_variables] that already exists in the config
        sed -i -e "s|^\[save_variables\]|# [save_variables]   # disabled by mata_printer_setup.sh - the one in $other_sv is used|" \
               -e "s|^filename: |# filename: |" "$tmp"
      fi ;;
  esac
  if [ -f "$dst" ] && cmp -s "$tmp" "$dst"; then
    info "$1 already up to date"
  else
    backup "$dst"
    run cp "$tmp" "$dst"
    info "installed $dst"
  fi
  rm -f "$tmp"
}
install_cfg tools_calibrate.cfg
install_cfg tool_offsets.cfg
if [ "$SHARED_SV" = 0 ] && [ ! -f "$CONFIG_DIR/tool_offsets_saved.cfg" ]; then
  run touch "$CONFIG_DIR/tool_offsets_saved.cfg"
  info "created empty tool_offsets_saved.cfg"
fi

step "btc_variables.cfg includes"
changed=0
tmp=$(mktemp)
cp "$BTC_VARS" "$tmp"
for inc in tools_calibrate.cfg tool_offsets.cfg; do
  if grep -Eq "^\[include \./$inc\]" "$tmp"; then
    info "[include ./$inc] already active"
  else
    # insert after the last include line (top of the file), else at the top
    awk -v line="[include ./$inc]                # added by mata_printer_setup.sh" '
      { lines[NR] = $0; if ($0 ~ /^#? *\[include /) last = NR }
      END { if (!last) print line
            for (i = 1; i <= NR; i++) { print lines[i]; if (i == last) print line } }' "$tmp" > "$tmp.new"
    mv "$tmp.new" "$tmp"; changed=1
    info "adding [include ./$inc]"
  fi
done
# tools_calibrate uses the same sensor pin as the Tubby macros
for inc in btc_tubby.cfg btc_tubby_z.cfg; do
  if grep -Eq "^\[include \./$inc\]" "$tmp"; then
    sed -i "s|^\[include \./$inc\].*|# [include ./$inc]   # disabled by mata_printer_setup.sh (same pin as tools_calibrate)|" "$tmp"; changed=1
    info "disabling [include ./$inc]"
  fi
done
if [ "$changed" = 1 ]; then backup "$BTC_VARS"; run cp "$tmp" "$BTC_VARS"; fi
rm -f "$tmp"

# ---------------------------------------------------------------------
step "Moonraker: allow Mata as a local file (cors_domains: null)"
if [ "$DO_CORS" = 0 ]; then
  info "skipped (--no-cors)"
elif [ ! -f "$MOONRAKER_CONF" ]; then
  warn "$MOONRAKER_CONF not found - add 'null' to [authorization] cors_domains by hand"
elif awk '/^\[authorization\]/{s=1;next} /^\[/{s=0} s && /^[ \t]+null[ \t]*$/{f=1} END{exit !f}' "$MOONRAKER_CONF"; then
  info "already set"
else
  tmp=$(mktemp)
  if grep -q '^\[authorization\]' "$MOONRAKER_CONF"; then
    if awk '/^\[authorization\]/{s=1;next} /^\[/{s=0} s && /^cors_domains:/{f=1} END{exit !f}' "$MOONRAKER_CONF"; then
      awk '/^\[authorization\]/{s=1} /^\[/ && !/^\[authorization\]/{s=0} {print} s && /^cors_domains:/{print "    null"}' "$MOONRAKER_CONF" > "$tmp"
    else
      awk '{print} /^\[authorization\]/{print "cors_domains:"; print "    null"}' "$MOONRAKER_CONF" > "$tmp"
    fi
  else
    { cat "$MOONRAKER_CONF"; printf '\n[authorization]\ncors_domains:\n    null\n'; } > "$tmp"
    warn "[authorization] was missing - check trusted_clients, otherwise Moonraker asks Mata for a login"
  fi
  backup "$MOONRAKER_CONF"
  run cp "$tmp" "$MOONRAKER_CONF"
  rm -f "$tmp"
  info "added 'null' to cors_domains"
fi

# ---------------------------------------------------------------------
step "Restart"
if [ "$DO_RESTART" = 0 ] || [ "$DRY" = 1 ]; then
  info "skipped - restart by hand: sudo systemctl restart klipper moonraker"
else
  info "restarting Klipper and Moonraker (asks for your password)"
  sudo systemctl restart klipper moonraker
fi

cat <<EOF

Done.
Next steps:
  1. Check the sensor pin in the Klipper console:
       TOOL_CALIBRATE_QUERY_PROBE   -> "open" not pressed, "TRIGGERED" pressed
     If it is the other way round, add/remove "!" in front of the pin in
     $CONFIG_DIR/tools_calibrate.cfg ([tools_calibrate] pin: $PIN)
  2. Open "Helper Script/Mata v1.5.html" on your PC, enter the camera and
     the printer IP. See "Mata v1.5 - Setup.txt" for the workflow.
EOF
