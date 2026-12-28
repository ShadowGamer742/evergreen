#!/bin/bash
# Opens the simulator build and photographs each tab. Nothing may wait forever.
mkdir -p shots; exec > shots/log.txt 2>&1
t() { local s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; local c=$?; [ $c = 142 ] && echo "TIMED OUT: $*"; return $c; }
APP=out/sim/LiveContainer.app
t 60 codesign -f -s - --deep "$APP"
BID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist"); echo "id $BID"
t 120 xcrun simctl list devices available -j > devices.json
ID=$(python3 -c "
import json
d = json.load(open('devices.json'))['devices']
print([x['udid'] for k in sorted(d) if 'iOS' in k for x in d[k] if x['name'].startswith('iPhone')][-1])"); echo "device $ID"
t 60 xcrun simctl boot "$ID"
t 420 xcrun simctl bootstatus "$ID" -b > /dev/null; echo "booted: $?"
t 90 xcrun simctl install "$ID" "$APP"; echo "install: $?"
shot() {
  NAME=$1; shift
  t 20 xcrun simctl terminate "$ID" $BID 2>/dev/null
  t 45 xcrun simctl launch "$ID" $BID "$@"; echo "$NAME launch: $?"; sleep 9
  P=$(pgrep -x LiveContainer | head -1); [ -n "$P" ] && echo "$NAME: running $P" || echo "$NAME: NOT RUNNING"
  [ "$NAME" = warmup ] && [ -n "$P" ] && t 25 sample "$P" 2 -file shots/sample.txt > /dev/null
  t 30 xcrun simctl io "$ID" screenshot --type=png "shots/$NAME.png"
}
shot warmup -demo full; sleep 12
shot shadow -demo full -LCStartupTab shadow
shot library -demo full -LCStartupTab apps
shot setup -demo full -LCStartupTab setup
shot settings -demo full -LCStartupTab settings
shot new -demo empty -LCStartupTab shadow
t 60 xcrun simctl spawn "$ID" log show --last 4m --predicate 'process == "LiveContainer"' --style compact 2>/dev/null \
  | grep -i "\[shadow\]\|fatal\|exception\|dlopen" | tail -30 | cut -c1-400
cp ~/Library/Logs/DiagnosticReports/LiveContainer* shots/ 2>/dev/null
exit 0
