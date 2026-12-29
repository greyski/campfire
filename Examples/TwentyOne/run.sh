#!/bin/zsh
# Builds the 21 demo, opens the host on this Mac, and seats one player per
# simulator. Usage: ./run.sh [player count, default 3]
set -euo pipefail
cd "${0:A:h}"

count=${1:-3}
code=K7PX3M
room="21 Table"
names=(Ann Ben Cat Dot Eve Fay)
build=build

xcodegen generate --quiet
xcodebuild -project TwentyOne.xcodeproj -scheme TwentyOneHost -configuration Debug \
  -derivedDataPath $build -destination 'platform=macOS' -quiet build
xcodebuild -project TwentyOne.xcodeproj -scheme TwentyOnePlayer -configuration Debug \
  -derivedDataPath $build -destination 'generic/platform=iOS Simulator' -quiet build

pkill -f "21 Host.app/Contents/MacOS" || true
open -n "$build/Build/Products/Debug/21 Host.app" --args -RoomName "$room" -RoomCode $code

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
  xcrun simctl launch $udid $bundle -PlayerName ${names[$i]} -JoinRoom "$room" -JoinCode $code >/dev/null
  echo "Seated ${names[$i]} on $udid"
done
echo "Room \"$room\", code $code"
