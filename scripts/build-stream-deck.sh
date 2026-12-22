#!/bin/zsh
# Builds House Touch for the Stream Deck:
#
#     scripts/build-stream-deck.sh
#
# It makes two things in "build/Stream Deck" (which git leaves out):
#
#   House Touch.streamDeckPlugin    for tests on this Mac only: its signature says nothing to another Mac
#   To Sign/                        everything the Mac with the Developer ID certificate needs: the built plugin, a list
#                                   of its files and checksums, and sign-stream-deck.sh, which makes the file to install
#
# Take the folder "To Sign" to the Mac with the Developer ID certificate and run, in it:
#
#     ./sign-stream-deck.sh --notary-profile <the saved notary login's name>
#
# Every build gets a higher version, from the date, because Stream Deck installs only a higher one; installed over an
# older one it keeps every key and the connection.
#
# For tests: OUTPUT (the folder), BUNDLE_ID (settings of its own), VERSION, ARCHS=arm64 (quicker).
set -euo pipefail

root="${0:A:h}/.."
plugin_id="com.5th-imperium.indigohome.streamdeck"
output="${OUTPUT:-$root/build/Stream Deck}"
# Year and day, then hour and minute, in world time, so it never goes back.
version="${VERSION:-1.0.$(date -u +%y%j).$(( 10#$(date -u +%H%M) ))}"

cd "$root/StreamDeck"
archs=()
for arch in ${=ARCHS:-arm64 x86_64}; do archs+=(--arch "$arch"); done
nice -n 10 swift build -c release "${archs[@]}" --product HouseTouchStreamDeck
nice -n 10 swift build -c release "${archs[@]}" --product MakeIcons
built="$(swift build -c release "${archs[@]}" --show-bin-path)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
folder="$work/$plugin_id.sdPlugin"
app="$folder/HouseTouch.app"
mkdir -p "$folder/images" "$app/Contents/MacOS"
cp -R Plugin/panel Plugin/layouts "$folder/"
"$built/MakeIcons" "$folder"
cp "$built/HouseTouchStreamDeck" "$app/Contents/MacOS/"
cp Plugin/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "${BUNDLE_ID:-$plugin_id}" "$app/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "${version%.*}" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$app/Contents/Info.plist"
/usr/bin/python3 - "$version" "$folder/manifest.json" <<'PY'
import json, sys
manifest = json.load(open("Plugin/manifest.json"))
manifest["Version"] = sys.argv[1]
json.dump(manifest, open(sys.argv[2], "w"), indent=2)
PY
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir -p "$output"
file="$output/House Touch.streamDeckPlugin"
rm -f "$file"
# Without extended attributes: Stream Deck reads an ordinary zip with the .sdPlugin folder in it.
ditto -c -k --norsrc --noextattr --keepParent "$folder" "$file"

sign="$output/To Sign"
rm -rf "$sign"
mkdir -p "$sign"
ditto --norsrc --noextattr "$folder" "$sign/$plugin_id.sdPlugin"
cp Signing/sign-stream-deck.sh "$sign/"
echo "$version" > "$sign/version.txt"
(cd "$sign" && find "$plugin_id.sdPlugin" -type f -print0 | sort -z | xargs -0 shasum -a 256 > checksums.txt)

echo "House Touch $version"
echo "For this Mac only, for tests: $file"
echo "To sign for other Macs:       $sign"
