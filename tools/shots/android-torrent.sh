#!/usr/bin/env bash
# Real-world torrents in the emulator: an archive.org torrent (web seeds), a Debian torrent (live peers), pause, resume, remove, hash check.
#   tools/shots/android-torrent.sh <full debug apk> <out folder> <torrent folder>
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


# ------------------------------------------------------------------ REAL-WORLD TORRENTS
# Local peers can't be used: the app talks only to addresses on the internet, by design.
fresh en
show phone-tab:downloads 3
shot en-torrent-00-empty-list
adb shell run-as "$PKG" mkdir -p cache

# status line of the first torrent from downloads.json: name status downloaded size
first_state() { list_state | grep -F "$1" | head -1; }
wait_for() { # name, max seconds, label
  local name=$1 max=$2 t=0 line done size
  while [ $t -lt $max ]; do
    line=$(first_state "$name"); done=$(echo "$line" | awk '{print $(NF-1)}'); size=$(echo "$line" | awk '{print $NF}')
    note "   t=${t}s $line"
    if [ -n "$size" ] && [ "$size" != 0 ] && [ "$done" = "$size" ]; then return 0; fi
    sleep 30; t=$((t+30))
  done
  return 1
}
add_torrent() { # file in $TDIR, shot prefix
  adb push "$TDIR/$1" /data/local/tmp/$1 > /dev/null
  adb shell chmod 644 /data/local/tmp/$1
  adb shell run-as "$PKG" cp /data/local/tmp/$1 cache/$1
  send "/data/user/0/$PKG/cache/$1"; sleep 10
  shot "$2-dialog"
  tap_text "Download now"; sleep 15
  shot "$2-added"
}

if [ "${ONLY:-}" != remove ]; then
note "== A: archive.org torrent (web seeds, trackers without peers): Softara-Essentials, 1.6 GB"
add_torrent softara.torrent en-softara
state "softara added"
sleep 40; shot en-softara-progress-1; state "softara +55s"
note "-- pause/resume with real taps while it downloads"
tap_text "Pause softara"; sleep 4; shot en-softara-paused; state "softara paused"
tap_text "Resume softara" || tap_text "Start softara"; sleep 20; shot en-softara-resumed; state "softara resumed"
show phone-torrent:overview 3; shot en-softara-details-overview
show phone-torrent:files 3;    shot en-softara-details-files
show phone-torrent:peers 3;    shot en-softara-details-peers
show phone-torrent:trackers 3; shot en-softara-details-trackers
back; show phone-tab:downloads 2
if wait_for softara-essentials 1500; then note "RESULT A: reached 100%"; else note "RESULT A: did NOT reach 100% in 25 min"; fi
shot en-softara-final; state "softara final"
F=$(adb shell "find /sdcard/Download/SDM -name Softara-Essentials.exe" | tr -d '\r' | head -1)
note "file on the phone: $F"
adb shell ls -l "$F" | tee -a "$RES"
GOT=$(adb shell sha1sum "$F" | awk '{print $1}'); WANT=$(cat "$TDIR/softara.sha1")
note "sha1 on the phone: $GOT"; note "sha1 from archive.org: $WANT"
[ "$GOT" = "$WANT" ] && note "RESULT A hash: MATCH" || note "RESULT A hash: MISMATCH"
show phone-torrent:overview 3; shot en-softara-finished-overview
back; show phone-tab:downloads 2
adb shell run-as "$PKG" cat files/mdm/logs/mdm.log > "$OUT/softara-app.log" 2>/dev/null

fi

note "== B: Debian netinst (public trackers, live peers)"
add_torrent debian.torrent en-debian
sleep 60; shot en-debian-progress-1; state "debian +75s"
if wait_for debian-13 1200; then note "RESULT B: reached 100%"; else note "RESULT B: did NOT reach 100% in 20 min"; fi
shot en-debian-final; state "debian final"
D=$(adb shell "find /sdcard/Download/SDM -name 'debian-*.iso'" | tr -d '\r' | head -1)
GOT=$(adb shell sha256sum "$D" | awk '{print $1}'); WANT=$(cat "$TDIR/debian.sha256")
note "sha256 on the phone: $GOT"; note "sha256 from debian.org: $WANT"
[ "$GOT" = "$WANT" ] && note "RESULT B hash: MATCH" || note "RESULT B hash: MISMATCH"
show phone-torrent:overview 3; shot en-debian-finished-overview
tap_text "Start sharing"; sleep 8; shot en-debian-sharing-started
show phone-torrent:overview 3; shot en-debian-sharing-overview
note "-- sharing state (overview controls):"; grep -iE 'shar|upload' "$OUT"/*en-debian-sharing-overview.controls.txt | tee -a "$RES"
show phone-torrent:peers 3; shot en-debian-finished-peers
back; show phone-tab:downloads 2

note "== C: remove by real tap"
shot en-remove-0-list
adb shell input swipe 400 550 400 550 1500; sleep 2; shot en-remove-1-long-press
tap_text "Delete" || tap_text "Remove"; sleep 3; shot en-remove-2-after-first-tap
tap_text "Delete the file too" || tap_text "Remove from the list only"; sleep 2; shot en-remove-3-choice
tap_text "Delete" || tap_text "Remove" || tap_text "Yes" || tap_text "OK"; sleep 4; shot en-remove-4-after-confirm
state "after remove"
adb shell "ls /sdcard/Download/SDM/Torrents" | tee -a "$RES"
adb shell run-as "$PKG" cat files/mdm/logs/mdm.log > "$OUT/en-torrent-app.log" 2>/dev/null
adb logcat -d 2>/dev/null | grep -iE 'org.softara|rqbit|torrent' | tail -60 > "$OUT/logcat-torrent.txt"
note DONE
