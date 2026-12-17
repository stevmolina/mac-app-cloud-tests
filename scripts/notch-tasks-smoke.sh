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

shot 00-desktop-before
open "$APP"
step "launched"
sleep 8
pgrep -fl Vorssaint >> "$LOG" || step "Vorssaint NOT running"
shot 01-first-run-setup

# ---- recording: start now so it shows setup, capsule and panel ------------------
REC="$OUT/recording.mov"
( screencapture -v -C -k -V 45 -x "$REC" >> "$OUT/recording.log" 2>&1 ) &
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
defaults write "$BUNDLE_ID" featureAvailable.notch -bool true
defaults write "$BUNDLE_ID" notchEnabled -bool true
defaults write "$BUNDLE_ID" featureAvailable.clipboardHistory -bool true
defaults write "$BUNDLE_ID" clipboardHistoryEnabled -bool true
open "$APP"
step "relaunched with island + clipboard history (setup via UI=$ONBOARD_UI)"
sleep 6
printf 'cloud test clipboard item %s' "$(date)" | pbcopy
sleep 2
shot 03-desktop-with-capsule
screencapture -x -R 0,0,1920,60 "$OUT/04-menu-bar.png" 2>>"$LOG"

# ---- AX inventory of the menu bar extra ------------------------------------------
step "status items: $(osa 'tell application "System Events" to tell process "Vorssaint" to get {description, position, size} of every menu bar item of menu bar 2')"
step "windows: $(dump_windows)"

# ---- click the menu bar icon -----------------------------------------------------
r=$(osa 'tell application "System Events" to tell process "Vorssaint" to click menu bar item 1 of menu bar 2')
step "click status item via AX: $r"
sleep 3
shot 05-menu-panel
step "windows after click: $(dump_windows)"

# Fallback: physical click at the item position with cliclick.
if ! command -v cliclick >/dev/null; then brew install -q cliclick >/dev/null 2>&1; fi
x=1800; y=12
pos=$(osa'tell application "System Events" to tell process "Vorssaint" to get position of menu bar item 1 of menu bar 2' | tr -d ' ')
if [[ "$pos" =~ ^[0-9]+,[0-9]+$ ]]; then
  x=$(( ${pos%,*} + 12 )); y=$(( ${pos#*,} + 10 ))
  osa 'tell application "System Events" to key code 53' >/dev/null; sleep 1
  cliclick "c:$x,$y" >> "$LOG" 2>&1; step "cliclick at $x,$y"
  sleep 3; shot 06-menu-panel-cliclick
fi

# ---- open the capsule (hover/click its centre) -----------------------------------
osa 'tell application "System Events" to key code 53' >/dev/null; sleep 1
cliclick "m:960,15" >> "$LOG" 2>&1; sleep 2; shot 07-capsule-hover
cliclick "c:960,15" >> "$LOG" 2>&1; sleep 3; shot 08-capsule-open
osa 'tell application "System Events" to key code 53' >/dev/null

# ---- clipboard history panel (default shortcut, if any) via the panel ------------
cliclick "c:$x,$y" >> "$LOG" 2>&1; sleep 2
for name in "System" "Utilities" "Clipboard"; do
  r=$(osa "tell application \"System Events\" to tell process \"Vorssaint\" to click (first button of entire contents of window 1 whose description contains \"$name\" or name contains \"$name\")")
  step "click '$name': $r"; sleep 2; shot "09-panel-$name"
done

wait $REC_PID 2>/dev/null
[[ -s "$REC" ]] && step "recording saved $(du -h "$REC" | cut -f1)" || step "recording EMPTY/FAILED: $(cat "$OUT/recording.log" 2>/dev/null)"

# ---- diagnostics ------------------------------------------------------------------
defaults read "$BUNDLE_ID" > "$OUT/defaults.txt" 2>&1
log show --last 10m --style compact --predicate 'process == "Vorssaint" OR (process == "tccd" AND eventMessage CONTAINS "vorssaint")' 2>/dev/null | tail -400 > "$OUT/app-and-tcc.log"
osascript -e 'tell application "Vorssaint" to quit' >/dev/null 2>&1; pkill -x Vorssaint
step "done in $(( $(date +%s) - t0 ))s"
exit 0
