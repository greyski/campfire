#!/bin/zsh
# Builds the 21 demo, opens the host on this Mac (auto-dealing), and seats one
# player per simulator. The first player is yours; the rest play basic strategy
# on their own (AUTO_ALL=1 makes everyone auto-play). Usage: ./run.sh [count, default 3]
set -euo pipefail
cd "${0:A:h}"

count=${1:-3}
# A fresh code each run, so runs never share a room on the shared relay.
alphabet=ABCDEFGHJKMNPQRSTUVWXYZ23456789
code=$(for _ in {1..6}; do printf '%s' "${alphabet:$((RANDOM % 31)):1}"; done)
room="21 Table"
names=(Ann Ben Cat Dot Eve Fay)
# The room also opens on the shared relay; RELAY=ws://127.0.0.1:8787 uses a local one
# (`npx wrangler dev --local` in relay/), RELAY=off turns it off.
# REMOTE=1 makes the simulators join by code through the relay instead of the local network.
relay_args=(${RELAY:+-RelayURL} ${RELAY:+$RELAY})
build=build

xcodegen generate --quiet
xcodebuild -project TwentyOne.xcodeproj -scheme TwentyOneHost -configuration Debug \
  -derivedDataPath $build -destination 'platform=macOS' -quiet build
xcodebuild -project TwentyOne.xcodeproj -scheme TwentyOnePlayer -configuration Debug \
  -derivedDataPath $build -destination 'generic/platform=iOS Simulator' -quiet build

pkill -f "21 Host.app/Contents/MacOS" || true
open -n "$build/Build/Products/Debug/21 Host.app" --args -RoomName "$room" -RoomCode $code -AutoDeal YES $relay_args

app="$build/Build/Products/Debug-iphonesimulator/21.app"
bundle=io.github.greyski.campfire.twentyone.player
sims=(${(f)"$(xcrun simctl list devices available | grep -E '^\s+iPhone' | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/' | head -$count)"})
(( ${#sims} < count )) && { echo "Only ${#sims} iPhone simulators available."; }
open -a Simulator
for i in {1..${#sims}}; do
  udid=${sims[$i]}
  xcrun simctl boot $udid 2>/dev/null || true
  xcrun simctl bootstatus $udid -b >/dev/null
  xcrun simctl install $udid "$app"
  xcrun simctl terminate $udid $bundle 2>/dev/null || true
  auto=$([[ $i -eq 1 && -z "${AUTO_ALL:-}" ]] && echo NO || echo YES)
  join=(-JoinRoom "$room"); [[ -n "${REMOTE:-}" ]] && join=()
  xcrun simctl launch $udid $bundle -PlayerName ${names[$i]} $join -JoinCode $code -AutoPlay $auto $relay_args >/dev/null
  echo "Seated ${names[$i]} on $udid"
done
echo "Room \"$room\", code $code"
