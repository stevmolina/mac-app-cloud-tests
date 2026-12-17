#!/usr/bin/env bash
# Launches Headroom on a clean cloud Mac and proves it works with screenshots and a video.
# Same script on GitHub runners and Namespace devboxes. Output goes to $OUT.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$PWD/out}"
mkdir -p "$OUT"
LOG="$OUT/log.txt"
T0=$(date +%s)
log() { printf '[%4ss] %s\n' "$(( $(date +%s) - T0 ))" "$*" | tee -a "$LOG"; }
mark() { echo "$1=$(( $(date +%s) - T0 ))" >> "$OUT/timings.txt"; }
SUDO=""; sudo -n true 2>/dev/null && SUDO="sudo -n"
NAME=dev.stevmolina.headroom.automation

log "== machine"
{ sw_vers; uname -m; echo "user=$(whoami) sudo=${SUDO:-no}"; csrutil status 2>&1
  system_profiler SPDisplaysDataType 2>/dev/null | grep -E "Resolution|Display Type|Main Display" ; } | tee -a "$LOG"

log "== build helper"
swiftc -O "$HERE/mac.swift" -o "$OUT/../mac" 2>&1 | tail -5 | tee -a "$LOG"
MAC="$(cd "$OUT/.." && pwd)/mac"
mark helper_built
log "permissions before: $("$MAC" trusted)"

log "== TCC (privacy permissions database)"
SYSDB="/Library/Application Support/com.apple.TCC/TCC.db"
USRDB="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
$SUDO sqlite3 "$SYSDB" "select service, client, auth_value from access where service in ('kTCCServiceAccessibility','kTCCServiceScreenCapture','kTCCServicePostEvent')" > "$OUT/tcc-before.txt" 2>&1
log "system TCC rows for Accessibility/ScreenCapture/PostEvent: $(wc -l < "$OUT/tcc-before.txt")"
cols=$($SUDO sqlite3 "$SYSDB" "PRAGMA table_info(access)" 2>/dev/null | wc -l | tr -d ' ')
log "TCC access table columns: $cols"
grant() { # service client
  local now; now=$(date +%s)
  local sql
  if [ "$cols" -ge 17 ]; then
    sql="INSERT OR REPLACE INTO access VALUES('$1','$2',1,2,4,1,NULL,NULL,0,'UNUSED',NULL,0,$now,NULL,NULL,'UNUSED',$now);"
  else
    sql="INSERT OR REPLACE INTO access VALUES('$1','$2',1,2,4,1,NULL,NULL,0,'UNUSED',NULL,0,$now);"
  fi
  if $SUDO sqlite3 "$SYSDB" "$sql" 2>>"$LOG"; then log "granted $1 to $2 (system db)"; else log "FAILED to grant $1 to $2 (system db)"; fi
  sqlite3 "$USRDB" "$sql" 2>/dev/null && log "granted $1 to $2 (user db)" || true
}
for svc in kTCCServiceAccessibility kTCCServiceScreenCapture kTCCServicePostEvent; do
  grant "$svc" "$MAC"
  grant "$svc" /usr/bin/osascript
done
log "permissions after: $("$MAC" trusted)"
mark tcc_done

log "== install released app (README one-liner)"
s=$(date +%s)
curl -fsSL https://raw.githubusercontent.com/stevmolina/headroom/main/install.sh | HEADROOM_NO_OPEN=1 bash 2>&1 | tr '\r' '\n' | grep -v '^#' | tail -5 | tee -a "$LOG"
log "install took $(( $(date +%s) - s ))s"
/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" /Applications/Headroom.app/Contents/Info.plist 2>&1 | sed 's/^/version: /' | tee -a "$LOG"
mark installed

log "== launch with automation hook on"
open --env HEADROOM_AUTOMATION=1 /Applications/Headroom.app 2>>"$LOG" || \
  (HEADROOM_AUTOMATION=1 nohup /Applications/Headroom.app/Contents/MacOS/Headroom >/dev/null 2>&1 &)
item=""
for i in $(seq 1 30); do
  item=$("$MAC" windows Headroom | python3 -c 'import json,sys
w=[x for x in json.load(sys.stdin) if x["layer"]==25]
b=w[0]["bounds"] if w else None
print("%d %d %d %d"%(b["X"],b["Y"],b["Width"],b["Height"]) if b else "")')
  [ -n "$item" ] && break; sleep 1
done
mark first_menubar_item
pgrep -x Headroom >/dev/null && log "Headroom process running (pid $(pgrep -x Headroom))" || log "Headroom NOT running"
log "menu bar item bounds (x y w h): ${item:-not found}"
sleep 4
"$MAC" windows > "$OUT/windows-all.json"

screencapture -x "$OUT/01-desktop.png"; mark first_screenshot
read -r SW SH < <(python3 -c 'from AppKit import NSScreen; f=NSScreen.mainScreen().frame(); print(int(f.size.width), int(f.size.height))' 2>/dev/null || echo "1920 1080")
log "screen ${SW}x${SH}"
screencapture -x -R0,0,"$SW",30 "$OUT/02-menubar.png"
if [ -n "$item" ]; then
  read -r IX IY IW IH <<<"$item"
  screencapture -x -R$((IX-120)),0,$((IW+240)),$((IH+4)) "$OUT/03-menubar-item.png"
fi

panel_bounds() { "$MAC" windows Headroom | python3 -c 'import json,sys
w=[x for x in json.load(sys.stdin) if x["layer"]!=25 and x["bounds"]["Height"]>100]
b=max(w,key=lambda x:x["bounds"]["Height"])["bounds"] if w else None
print("%d,%d,%d,%d"%(b["X"],b["Y"],b["Width"],b["Height"]) if b else "")'; }

log "== start screen video (30 s)"
screencapture -x -v -V 30 "$OUT/flow.mov" >>"$LOG" 2>&1 &
VID=$!
sleep 2

opened=""
how=""
if [ -n "$item" ]; then
  CX=$((IX + IW/2)); CY=$((IY + IH/2))
  log "try 1: synthetic mouse click at $CX,$CY"
  "$MAC" click "$CX" "$CY" | tee -a "$LOG"; sleep 2
  pb=$(panel_bounds); [ -n "$pb" ] && opened=1 && how="mouse click (CGEvent)"
  log "panel after click: ${pb:-none}"
fi
if [ -z "$opened" ]; then
  log "try 2: System Events click on menu bar item"
  osascript -e 'tell application "System Events" to tell process "Headroom" to click menu bar item 1 of menu bar 2' >>"$LOG" 2>&1
  sleep 2; pb=$(panel_bounds); [ -n "$pb" ] && opened=1 && how="System Events (Accessibility)"
  log "panel after System Events: ${pb:-none}"
fi
if [ -z "$opened" ]; then
  log "try 3: app automation hook (distributed notification 'open')"
  "$MAC" post "$NAME" open; sleep 2
  pb=$(panel_bounds); [ -n "$pb" ] && opened=1 && how="automation hook"
  log "panel after hook: ${pb:-none}"
fi
echo "panel_opened_by=${how:-nothing}" >> "$OUT/timings.txt"
log "panel opened by: ${how:-NOTHING}"

n=4
for page in providers spend agents insights; do
  "$MAC" post "$NAME" "page:$page"; sleep 2.5
  pb=$(panel_bounds)
  f=$(printf '%02d-page-%s' $n "$page"); n=$((n+1))
  screencapture -x "$OUT/$f-full.png"
  [ -n "$pb" ] && screencapture -x -R"$pb" "$OUT/$f.png"
  log "page $page: panel ${pb:-none}"
done
"$MAC" post "$NAME" "page:providers"; sleep 1.5

log "== close: click the item again"
[ -n "$item" ] && "$MAC" click "$CX" "$CY" >>"$LOG"; sleep 2
pb=$(panel_bounds)
if [ -n "$pb" ]; then log "still open after click, closing via hook"; "$MAC" post "$NAME" close; sleep 2; pb=$(panel_bounds); fi
screencapture -x "$OUT/09-closed.png"
log "panel after close: ${pb:-closed}"
wait $VID 2>/dev/null
ls -la "$OUT/flow.mov" 2>&1 | tee -a "$LOG"
mark done
$SUDO sqlite3 "$SYSDB" "select service, client, auth_value from access where service in ('kTCCServiceAccessibility','kTCCServiceScreenCapture','kTCCServicePostEvent')" > "$OUT/tcc-after.txt" 2>&1
log "== timings"; cat "$OUT/timings.txt" | tee -a "$LOG"
pkill -x Headroom || true
