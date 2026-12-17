#!/bin/bash
# Smoke test for notch-tasks (Vorssaint) on a cloud Mac: launch, finish first-run
# setup with the default Essential preset, turn on the Dynamic Island (a floating
# capsule on displays without a notch), open the menu bar panel, capture
# screenshots, a screen recording and diagnostics into $OUT.
# Usage: notch-tasks-smoke.sh <path to Vorssaint.app> <output dir>
set -uo pipefail

APP_SRC="$1"
OUT="$2"
BUNDLE_ID="com.vorssaint.utils"
APP="/Applications/Vorssaint.app"
mkdir -p "$OUT"
LOG="$OUT/steps.log"
t0=$(date +%s)
step() { echo "[$(( $(date +%s) - t0 ))s] $*" | tee -a "$LOG"; }
shot() { screencapture -x "$OUT/$1.png" 2>>"$LOG" && step "screenshot $1" || step "screenshot $1 FAILED"; }
osa() { osascript -e "$1" 2>&1; }

# ---- environment and TCC -------------------------------------------------------
{
  echo "== sw_vers"; sw_vers
  echo "== hardware"; sysctl -n machdep.cpu.brand_string; sysctl -n hw.memsize
  echo "== csrutil"; csrutil status
  echo "== displays"; system_profiler SPDisplaysDataType 2>/dev/null | sed -n '1,40p'
  echo "== whoami"; whoami; id
  for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
    echo "== $db"
    sudo sqlite3 "$db" "select service, client, auth_value from access where service in ('kTCCServiceAccessibility','kTCCServiceScreenCapture','kTCCServicePostEvent','kTCCServiceMicrophone','kTCCServiceAppleEvents') order by service, client;" 2>&1 | head -80
  done
} > "$OUT/environment.txt" 2>&1
step "environment captured"

# ---- install and launch ---------------------------------------------------------
sudo rm -rf "$APP"
ditto "$APP_SRC" "$APP"
codesign -dv "$APP" > "$OUT/codesign.txt" 2>&1
defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true

# Try to grant Vorssaint Accessibility + Screen Recording in the system TCC.db.
# This only takes effect when SIP is off (GitHub images) and the db is writable.
grant() {
  local svc="$1" db="/Library/Application Support/com.apple.TCC/TCC.db"
  sudo sqlite3 "$db" "insert or replace into access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) values ('$svc','$BUNDLE_ID',0,2,4,1,'UNUSED',0);" 2>&1 \
    && echo "granted $svc" || echo "grant $svc failed"
}
if [[ "${GRANT_TCC:-1}" == "1" ]]; then
  { grant kTCCServiceAccessibility; grant kTCCServiceScreenCapture; grant kTCCServicePostEvent; } >> "$LOG" 2>&1
fi

sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "select service, client, auth_value from access where client='$BUNDLE_ID';" >> "$LOG" 2>&1
shot 00-desktop-before
open "$APP"
step "launched"
sleep 8
pgrep -fl Vorssaint >> "$LOG" || step "Vorssaint NOT running"
shot 01-first-run-setup

# ---- recording: start now so it shows setup, capsule and panel ------------------
REC="$OUT/recording.mov"
( screencapture -v -C -k -V 75 -x "$REC" >> "$OUT/recording.log" 2>&1 ) &
REC_PID=$!
sleep 2

# ---- first-run setup: the primary button is the default action (Return) ---------
dump_windows() {
  osa 'tell application "System Events" to tell process "Vorssaint" to get {name, position, size} of every window'
}
step "windows before setup: $(dump_windows)"
for i in 1 2 3 4 5 6; do
  osa 'tell application "System Events" to tell process "Vorssaint" to set frontmost to true' >/dev/null
  r=$(osa 'tell application "System Events" to key code 36')
  step "setup Return #$i ${r}"
  sleep 2
  shot "02-setup-step-$i"
  done_check=$(defaults read "$BUNDLE_ID" hasOnboarded 2>/dev/null || echo 0)
  [[ "$done_check" == "1" ]] && { step "setup finished via UI after $i presses"; break; }
done
ONBOARD_UI=$(defaults read "$BUNDLE_ID" hasOnboarded 2>/dev/null || echo 0)

# ---- turn on the Dynamic Island + clipboard history, relaunch --------------------
osascript -e 'tell application "Vorssaint" to quit' >/dev/null 2>&1; sleep 2; pkill -x Vorssaint; sleep 1
defaults write "$BUNDLE_ID" hasOnboarded -bool true
defaults write "$BUNDLE_ID" autoCheckUpdates -bool false
defaults write "$BUNDLE_ID" featureAvailable.notch -bool true
defaults write "$BUNDLE_ID" notchEnabled -bool true
defaults write "$BUNDLE_ID" notchHoverExpands -bool true
defaults write "$BUNDLE_ID" featureAvailable.clipboardHistory -bool true
defaults write "$BUNDLE_ID" clipboardHistoryEnabled -bool true
defaults write "$BUNDLE_ID" clipboardHistoryShortcutEnabled -bool true
open "$APP"
step "relaunched with island + clipboard history (setup via UI=$ONBOARD_UI)"
sleep 6
for item in "Cloud Mac test: first copied item" "https://github.com/stevmolina/notch-tasks" "Third clipboard entry $(date +%H:%M:%S)"; do
  printf '%s' "$item" | pbcopy; sleep 1.5
done
sleep 1
shot 03-desktop-with-capsule

# ---- screen size, menu bar extra position ----------------------------------------
read -r SW SH < <(osa 'tell application "Finder" to get bounds of window of desktop' | awk -F', ' '{print $3, $4}')
SW=${SW:-1024}; SH=${SH:-768}
step "screen ${SW}x${SH}"
screencapture -x -R "0,0,$SW,40" "$OUT/04-menu-bar.png" 2>>"$LOG"
if ! command -v cliclick >/dev/null; then brew install -q cliclick >/dev/null 2>&1; fi
step "cliclick: $(command -v cliclick || echo missing)"
item=$(osa 'tell application "System Events" to tell process "Vorssaint" to get {position, size} of menu bar item 1 of menu bar 2' | tr -d ' ')
step "status item: $item"
IFS=, read -r ix iy iw ih <<<"$item"
CX=$(( ${ix:-$((SW-270))} + ${iw:-44} / 2 )); TABY=$(( ${iy:-0} + ${ih:-24} + 97 ))
step "windows: $(dump_windows)"

# ---- click the menu bar icon (AX) and screenshot the panel -----------------------
r=$(osa 'tell application "System Events" to tell process "Vorssaint" to click menu bar item 1 of menu bar 2')
step "click status item via AX: $r"
sleep 3
shot 05-menu-panel
# Panel tabs sit in one row below the logo, ~37 pt apart, centred on the icon.
# 0 keep awake, 1 sound, 2 system monitor, 3 network, 4 disks, 5 power, 6 utilities, 7 toggles
offsets=(-132 -95 -57 -20 18 56 93 131)
names=(keep-awake sound system-monitor network disks power utilities toggles)
for i in 2 3 4 5 6 7; do
  cliclick "c:$(( CX + offsets[i] )),$TABY" >> "$LOG" 2>&1
  sleep 2; shot "06-panel-tab-$i-${names[i]}"
done
osa 'tell application "System Events" to key code 53' >/dev/null; sleep 1
# close the panel if it is still open
cliclick "c:$CX,$(( ${iy:-0} + 10 ))" >> "$LOG" 2>&1; sleep 1
osa 'tell application "System Events" to key code 53' >/dev/null; sleep 1

# ---- capsule: hover it (expands on hover), then click it -------------------------
cliclick "m:$(( SW / 2 )),$(( ${iy:-0} + 12 ))" >> "$LOG" 2>&1; sleep 2; shot 07-capsule-hover
cliclick "c:$(( SW / 2 )),$(( ${iy:-0} + 12 ))" >> "$LOG" 2>&1; sleep 3; shot 08-capsule-open
step "windows after capsule click: $(dump_windows)"
cliclick "m:$(( SW / 2 )),$(( SH / 2 ))" >> "$LOG" 2>&1
osa 'tell application "System Events" to key code 53' >/dev/null; sleep 2

# ---- clipboard history: default shortcut Ctrl+Opt+Cmd+V ---------------------------
r=$(osa 'tell application "System Events" to keystroke "v" using {control down, option down, command down}')
step "clipboard shortcut: $r"
sleep 3; shot 09-clipboard-history
step "windows with clipboard: $(dump_windows)"
osa 'tell application "System Events" to key code 53' >/dev/null; sleep 2

wait $REC_PID 2>/dev/null
[[ -s "$REC" ]] && step "recording saved $(du -h "$REC" | cut -f1)" || step "recording EMPTY/FAILED: $(cat "$OUT/recording.log" 2>/dev/null)"

# ---- diagnostics ------------------------------------------------------------------
defaults read "$BUNDLE_ID" > "$OUT/defaults.txt" 2>&1
log show --last 10m --style compact --predicate 'process == "Vorssaint" OR (process == "tccd" AND eventMessage CONTAINS "vorssaint")' 2>/dev/null | tail -400 > "$OUT/app-and-tcc.log"
osascript -e 'tell application "Vorssaint" to quit' >/dev/null 2>&1; pkill -x Vorssaint
step "done in $(( $(date +%s) - t0 ))s"
exit 0
