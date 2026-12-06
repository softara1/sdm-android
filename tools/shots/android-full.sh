#!/usr/bin/env bash
# Exhaustive pass over the phone app in an emulator, torrents first: a local tracker and seeder,
# a magnet link, a .torrent file, a web-seed-only torrent, pause / resume / remove; then every
# Settings page, About, the dialogs and the other tabs, in Arabic and English. Every step is
# independent (a failed step is written down, the run goes on). Output: PNGs, uiautomator dumps
# (the controls the screen offers), app log, and results.txt (one line per step).
#   tools/shots/android-full.sh <full debug apk> <out folder> <torrent folder>
set -uo pipefail
APK=$1; OUT=$2; TDIR=$3
mkdir -p "$OUT"
PKG=org.softara.sdm.debug
ACTIVITY=com.misterdownloadmanager.android.MainActivity
TEST=com.misterdownloadmanager.android.TEST_DOWNLOAD
RES="$OUT/results.txt"; : > "$RES"
N=0
note() { echo "$*" | tee -a "$RES"; }
q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
send() { adb shell am start -n "$PKG/$ACTIVITY" --es "$TEST" "$(q "$1")" > /dev/null 2>&1; }
show() { send "show:$1"; sleep "${2:-3}"; }
shot() {
  N=$((N+1)); local name; name=$(printf '%03d-%s' "$N" "$1" | tr ':' '_')
  adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS > /dev/null 2>&1
  sleep 1
  adb exec-out screencap -p > "$OUT/$name.png"
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 && adb exec-out cat /sdcard/ui.xml > "$OUT/$name.xml" 2>/dev/null
  # what the screen offers as controls: clickable nodes with their label
  python3 - "$OUT/$name.xml" > "$OUT/$name.controls.txt" 2>/dev/null <<'PY'
import sys,re
import xml.etree.ElementTree as ET
try:
    for n in ET.parse(sys.argv[1]).iter('node'):
        if n.get('clickable')=='true' or n.get('text') or n.get('content-desc'):
            print((n.get('text') or n.get('content-desc') or n.get('resource-id') or '-'), n.get('bounds'), 'clickable' if n.get('clickable')=='true' else '')
except Exception as e:
    print('no dump', e)
PY
  note "shot $name ($(wc -l < "$OUT/$name.controls.txt") labelled nodes)"
}
back() { adb shell input keyevent KEYCODE_BACK; sleep 2; }
# Tap the first node whose text or description contains $1 (a real tap, as a finger).
tap_text() {
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
  adb exec-out cat /sdcard/ui.xml > "$OUT/.ui.xml" 2>/dev/null
  local xy
  xy=$(python3 - "$OUT/.ui.xml" "$1" <<'PY'
import sys,re
import xml.etree.ElementTree as ET
try:
    for n in ET.parse(sys.argv[1]).iter('node'):
        t=(n.get('text') or '')+' '+(n.get('content-desc') or '')
        if sys.argv[2].lower() in t.lower():
            m=re.findall(r'\d+',n.get('bounds'))
            x1,y1,x2,y2=map(int,m); print((x1+x2)//2,(y1+y2)//2); break
except Exception: pass
PY
)
  if [ -n "$xy" ]; then adb shell input tap $xy; sleep 2; note "tapped '$1' at $xy"; return 0; fi
  note "no control '$1' on screen"; return 1
}
list_state() { adb shell run-as "$PKG" cat files/mdm/downloads.json 2>/dev/null | python3 -c "
import sys,json
try:
    d=json.load(sys.stdin)
    for i in d.get('items',[]): print(i.get('file_name'), i.get('status'), i.get('downloaded'), i.get('size'))
except Exception as e: print('state unreadable', e)"; }
state() { note "-- state after $1:"; list_state | tee -a "$RES"; }

fresh() {
  local lang=$1
  adb shell am start -W -a android.intent.action.MAIN -c android.intent.category.HOME > /dev/null
  sleep 4
  adb shell am force-stop "$PKG"; adb shell pm clear "$PKG" > /dev/null
  adb shell rm -rf /sdcard/Download/SDM
  adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS
  printf '{"next_id":1,"items":[],"settings":{"language":"%s","language_asked":true,"helpers_asked":true,"extension_never_ask":true,"show_progress":false}}' "$lang" > "$OUT/.seed.json"
  adb push "$OUT/.seed.json" /data/local/tmp/mdm-seed.json > /dev/null
  adb shell chmod 644 /data/local/tmp/mdm-seed.json
  adb shell run-as "$PKG" mkdir -p files/mdm
  adb shell run-as "$PKG" cp /data/local/tmp/mdm-seed.json files/mdm/downloads.json
  adb shell am start -W -n "$PKG/$ACTIVITY" > /dev/null
  sleep 12
}

adb install -r "$APK" > /dev/null || note "INSTALL FAILED"
adb shell settings put system accelerometer_rotation 0
adb shell settings put system user_rotation 0
adb shell settings put system font_scale 1.0
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS

# ------------------------------------------------------------------ TORRENTS (English first)
fresh en
show phone-tab:downloads 3
shot en-torrent-00-empty-list

HASH1=$(cat "$TDIR/hash1.txt"); NAME1=$(cat "$TDIR/name1.txt")
MAGNET="magnet:?xt=urn:btih:$HASH1&dn=$NAME1&tr=http%3A%2F%2F10.0.2.2%3A6969%2Fannounce"
note "== T1: magnet link ($NAME1)"
send "$MAGNET"; sleep 8
shot en-torrent-01-magnet-added
sleep 40
shot en-torrent-02-magnet-progress
tap_text "Download now"; sleep 12
shot en-torrent-02b-magnet-after-download-now
sleep 20
shot en-torrent-02c-magnet-list
state "magnet add"
show phone-torrent:overview 4; shot en-torrent-03-details-overview
show phone-torrent:files 3;    shot en-torrent-04-details-files
show phone-torrent:peers 3;    shot en-torrent-05-details-peers
show phone-torrent:trackers 3; shot en-torrent-06-details-trackers
back; sleep 1
show phone-tab:downloads 2
note "== T1b: pause then resume (real taps)"
tap_text "Pause" || tap_text "Stop" ; sleep 3; shot en-torrent-07-after-pause-tap; state "pause tap"
tap_text "Resume" || tap_text "Start" ; sleep 4; shot en-torrent-08-after-resume-tap; state "resume tap"
sleep 25
shot en-torrent-09-progress-later; state "wait"

note "== T2: .torrent file (multi-file folder)"
adb push "$TDIR/multi.torrent" /data/local/tmp/multi.torrent > /dev/null
adb shell chmod 644 /data/local/tmp/multi.torrent
adb shell run-as "$PKG" mkdir -p cache
adb shell run-as "$PKG" cp /data/local/tmp/multi.torrent cache/multi.torrent
send "/data/user/0/$PKG/cache/multi.torrent"; sleep 8
shot en-torrent-10-torrent-file-dialog
tap_text "Download now"; sleep 8
shot en-torrent-11-torrent-file-added
state "torrent file"
sleep 45; shot en-torrent-12-both-running; state "both running"
note "== T2b: details pages and real taps on the multi-file torrent"
show phone-torrent:overview 4; shot en-torrent-12a-multi-overview
show phone-torrent:files 3;    shot en-torrent-12b-multi-files
show phone-torrent:peers 3;    shot en-torrent-12c-multi-peers
show phone-torrent:trackers 3; shot en-torrent-12d-multi-trackers
back; sleep 1; show phone-tab:downloads 2
tap_text "Pause sdm-multi"; sleep 4; shot en-torrent-12e-multi-paused; state "multi paused"
tap_text "Resume sdm-multi" || tap_text "Start sdm-multi"; sleep 20; shot en-torrent-12f-multi-resumed; state "multi resumed"
adb logcat -d 2>/dev/null | grep -iE 'sdm|rqbit|torrent|mdm' | tail -80 > "$OUT/logcat-torrent.txt"

note "== T3: web-seed only torrent (no tracker, like archive.org's)"
adb push "$TDIR/webseed.torrent" /data/local/tmp/webseed.torrent > /dev/null
adb shell chmod 644 /data/local/tmp/webseed.torrent
adb shell run-as "$PKG" cp /data/local/tmp/webseed.torrent cache/webseed.torrent
send "/data/user/0/$PKG/cache/webseed.torrent"; sleep 8
shot en-torrent-13-webseed-dialog
tap_text "Download now"; sleep 15
shot en-torrent-14-webseed-progress; state "webseed"

note "== T4: remove a torrent (real taps), then Settings -> Torrents"
tap_text "Remove sdm-multi" || tap_text "Remove" || tap_text "Delete"; sleep 2; shot en-torrent-15-remove-dialog
tap_text "Remove" || tap_text "Delete" || tap_text "Yes"; sleep 3
shot en-torrent-16-after-remove; state "remove"
show phone-settings:torrents 3; shot en-torrent-17-settings-torrents
show torrent-settings 3; shot en-torrent-18-torrent-settings-window
show add-magnet 3; shot en-torrent-19-add-magnet-dialog
show add-trackers 3; shot en-torrent-20-add-trackers
show torrent-files 3; shot en-torrent-21-torrent-files
show menu:torrent 3; shot en-torrent-22-torrent-menu
adb shell run-as "$PKG" cat files/mdm/logs/mdm.log > "$OUT/en-torrent-app.log" 2>/dev/null

# ------------------------------------------------------------------ EVERY SCREEN, per language
screens() {
  local L=$1
  fresh "$L"
  for u in 3M/annual-report-2026.pdf 6M/podcast-episode-142.mp3; do send "http://10.0.2.2:8090/gen/$u"; done
  sleep 10
  send "http://10.0.2.2:8090/gen/700M/big-buck-bunny.mkv?rate=256K&max_conns=2"; sleep 6
  show phone-tab:downloads 3;  shot "$L-tab-downloads"
  show phone-tab:browser 3;    shot "$L-tab-browser"
  show phone-tab:queues 3;     shot "$L-tab-queues"
  show phone-tab:settings 3;   shot "$L-tab-settings"
  for s in General Downloads Connection Torrents Videos Browser Notifications Appearance About Archives Grabber Proxy Logins Accounts AccountAdd SiteRules SiteRule Certs; do
    show "phone-settings:$s" 3; shot "$L-settings-$s"
    # the first labelled control of each page, tapped, to see its dialog
    back; sleep 1
  done
  show phone-settings:language 3; shot "$L-settings-language"
  for p in sheet choice; do show "phone-parts:$p" 3; shot "$L-parts-$p"; done
  for d in complete limit-notice create-folder group-done needs-7zip delete select:all; do show "$d" 3; shot "$L-dialog-$d"; done
  for d in about speedlimit language shortcuts tell-friend updates setup welcome extension grabber batch addurl find; do show "$d" 3; shot "$L-window-$d"; done
  show progress 4; shot "$L-download-details"
  show video-subs 4; shot "$L-video-page"
  adb shell run-as "$PKG" cat files/mdm/logs/mdm.log > "$OUT/$L-app.log" 2>/dev/null
}
screens en
screens ar
note "DONE"
