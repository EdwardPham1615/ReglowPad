#!/bin/bash
# The Mac app finds a simulated iPad with Bonjour, proves its key, and gives it back the same display after a drop.
# Adds a display for a few seconds. Usage: wifi.sh <Mac app binary> <fake_ipad>
set -eu
if pgrep -xq ReglowPad; then echo "Quit ReglowPad first: its display and the test's can't exist together"; exit 1; fi
app=$1 fake=$2 port=24471
home=$PWD/build/wifi-test  # stands in for the home folder, so the real pairings are left alone
ipad=$(openssl rand -hex 16) mac=$(openssl rand -hex 16) key=$(openssl rand -hex 32)
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
mkdir -p "$home/Library/Application Support/ReglowPad" "$home/Library/Logs"
cat > "$home/Library/Application Support/ReglowPad/pairs.plist" <<PLIST
<plist version="1.0"><dict><key>mac</key><data>$(xxd -r -p <<<$mac | base64)</data>
<key>ipads</key><dict><key>$ipad</key><data>$(xxd -r -p <<<$key | base64)</data></dict></dict></plist>
PLIST
dns-sd -R "$ipad" _reglowpad._tcp local $port > /dev/null &
CFFIXED_USER_HOME=$home "$app" -noCapture YES > "$home/out" 2>&1 &
"$fake" $port $ipad $mac $key 6 0 | tee "$home/first"
"$fake" $port $ipad $mac $key 3 0 | tee "$home/second"
log="$home/Library/Logs/ReglowPad.log"
grep -q '^text size:1024x768' "$home/first" && grep -q '^ping' "$home/first"
grep -q '^text size:1024x768' "$home/second"
grep -q '^back on the same display' "$log" || { cat "$log" "$home/out"; exit 1; }
if grep -q "$ipad" "$log"; then echo "the iPad's id is in the log"; exit 1; fi
echo "Wi-Fi: ok"
