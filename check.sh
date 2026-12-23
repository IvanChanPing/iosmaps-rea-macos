#!/bin/bash
# Same pan path with train lines off and on (A B A B); a system trace per pass.
set -uo pipefail
P=com.iosmaps.rea; E=evidence
geo() { adb emu geo fix -73.9857 40.7484 >/dev/null; }
shot() { adb exec-out screencap -p > "$E/$1.png"; }
ui() { adb shell uiautomator dump /sdcard/u.xml >/dev/null 2>&1; adb exec-out cat /sdcard/u.xml > $E/ui.txt 2>/dev/null; }
tap() { # tap <regex for text or content-desc>
  local i b
  for i in $(seq 1 20); do
    ui; b=$(grep -oE "(text|content-desc)=\"($1)\"[^>]*bounds=\"\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]\"" $E/ui.txt | tail -1 | grep -oE '\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]$|\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]')
    if [ -n "$b" ]; then set -- $(grep -oE '[0-9]+' <<<"$b"); adb shell input tap $((($1+$3)/2)) $((($2+$4)/2)); echo "tapped $b try $i"; return 0; fi
  done
  echo "NOT FOUND: $1"; cp $E/ui.txt "$E/missing-$RANDOM.txt"; shot "missing-$RANDOM"; return 1
}
settle() { # 3 identical shots of the map area, capped
  local last= same=0 h t=$((SECONDS+${1:-60}))
  while (( SECONDS < t )); do geo; h=$(adb exec-out screencap | tail -c +2000000 | head -c 5000000 | md5sum); [ "$h" = "$last" ] && same=$((same+1)) || same=0; last=$h; (( same >= 2 )) && return 0; sleep 2; done; echo "settle cap"
}
X=720; Y=1600
pan() { local i; for i in 1 2 3 4; do
  adb shell "input swipe $((X*8/10)) $((Y*45/100)) $((X*2/10)) $((Y*30/100)) 500; input swipe $((X*2/10)) $((Y*30/100)) $((X*8/10)) $((Y*45/100)) 500; input swipe $((X/2)) $((Y*50/100)) $((X/2)) $((Y*20/100)) 500; input swipe $((X/2)) $((Y*20/100)) $((X/2)) $((Y*50/100)) 500"; done; }
mode() { tap 'Map modes: [A-Za-z]+' && sleep 2 && tap "$1" && sleep 2; ui; grep -q 'content-desc="Close"' $E/ui.txt && tap Close; adb shell input tap $((X/2)) $((Y*20/100)); }
pass() { tap 'Center on your location'; settle 30
  adb shell "input tap $((X/2)) $((Y*40/100)); input swipe $((X/2)) $((Y*40/100)) $((X/2)) $((Y*15/100)) 600"; settle 60; shot "$1-before"
  ui; local m; m=$(grep -oE 'Map modes: [A-Za-z]+' $E/ui.txt | head -1); echo "pass $1 mode=[$m]"
  case "$1" in on*) [ "$m" = "Map modes: Transit" ] || { echo "LINES NOT ON, stopping"; shot "$1-notransit"; exit 1; };; *) [ "$m" = "Map modes: Explore" ] || { echo "NOT EXPLORE, stopping"; exit 1; };; esac
  adb shell 'perfetto --txt -c - -o /data/misc/perfetto-traces/'$1'.pftrace' < trace.cfg > $E/perfetto-$1.txt 2>&1 & local tp=$!
  sleep 3; date +%s.%N; pan; date +%s.%N; wait $tp; shot "$1-after"; adb pull /data/misc/perfetto-traces/$1.pftrace $E/ ; }
adb root; adb wait-for-device; adb shell wm size 720x1600; adb shell wm density 320; adb install -g app.apk; geo
adb logcat -v threadtime > $E/logcat.txt 2>&1 &
adb shell dumpsys package $P | grep -E 'primaryCpuAbi' ; adb shell getprop ro.product.cpu.abilist
for i in 1 2 3 4 5; do geo; sleep 1; done
adb shell am start -W -n $P/.MainActivity; geo
for i in $(seq 1 40); do geo; ui; grep -q 'Map modes' $E/ui.txt && break; grep -q 'aerr_wait' $E/ui.txt && tap Wait; sleep 3; done
settle 90; shot start; cp $E/ui.txt $E/ui-start.txt
echo warm-up; mode 'Public Transport'; settle 60; shot warm; pan; mode Explore
pass off1; mode 'Public Transport'; pass on1; mode Explore; pass off2; mode 'Public Transport'; pass on2
adb shell pidof $P; ls -l $E
