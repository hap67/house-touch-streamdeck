#!/bin/zsh
# Signs, notarizes and packs House Touch for the Stream Deck, on the Mac that has the Developer ID certificate. It needs
# nothing but the folder it came in ("To Sign", made by scripts/build-stream-deck.sh) and Apple's Command Line Tools:
# no repository, no Swift, no Xcode.
#
#     ./sign-stream-deck.sh --notary-profile <name>
#
# <name> is a notary login saved on this Mac. Other options:
#
#     --identity "Developer ID Application: …"    which certificate, where this Mac has more than one
#     --check                                     only looks whether everything is there; signs and sends nothing
#
# Where the certificate and the notary login are on two Macs, it goes in two steps:
#
#     ./sign-stream-deck.sh --sign-only           on the one with the certificate: makes "House Touch signed.zip"
#     ./sign-stream-deck.sh --finish "<that zip>" --notary-key <file.p8> --notary-key-id <id> --notary-issuer <id>
#                                                 on the one with the login, in the same folder "To Sign" there
#
# --notary-key is an App Store Connect key, which does instead of --notary-profile everywhere.
#
# The result is "House Touch.streamDeckPlugin" beside this script: double-click it on the Mac with the Stream Deck.
set -euo pipefail

plugin_id="com.5th-imperium.indigohome.streamdeck"
here="${0:A:h}"
profile="" identity="" check="" only="" finish="" key="" key_id="" issuer=""
while (( $# )); do
    case "$1" in
        --notary-profile) profile="${2:-}"; shift 2 || shift ;;
        --identity) identity="${2:-}"; shift 2 || shift ;;
        --check) check=yes; shift ;;
        --sign-only) only=yes; shift ;;
        --finish) finish="${2:-}"; [[ -f "$finish" ]] || { echo "Stopped: there is no file \"$finish\" to finish." >&2; exit 1; }; finish="${finish:A}"; shift 2 ;;
        --notary-key) key="${2:-}"; shift 2 || shift ;;
        --notary-key-id) key_id="${2:-}"; shift 2 || shift ;;
        --notary-issuer) issuer="${2:-}"; shift 2 || shift ;;
        -h|--help) sed -n '2,/^set -/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        *) echo "What is \"$1\"? See --help." >&2; exit 64 ;;
    esac
done
stop() { echo "Stopped: $1" >&2; exit 1; }
[[ -z "$only" || -z "$finish" ]] || stop "--sign-only and --finish are two steps, for two Macs."
if [[ -n "$key" ]]; then
    [[ -f "$key" && -n "$key_id" && -n "$issuer" ]] || stop "--notary-key needs the key's file, --notary-key-id and --notary-issuer."
    login=(--key "${key:A}" --key-id "$key_id" --issuer "$issuer")
else
    login=(--keychain-profile "$profile")
fi

# What was it given?
source="$here/$plugin_id.sdPlugin"
[[ -d "$source" ]] || stop "the folder $plugin_id.sdPlugin isn't beside this script. Copy the whole folder \"To Sign\"."
[[ -f "$here/checksums.txt" && -f "$here/version.txt" ]] || stop "checksums.txt or version.txt is missing. Copy the whole folder \"To Sign\"."
cd "$here"
shasum -a 256 -c --quiet checksums.txt || stop "a file isn't as it was built (see above). Build and copy again; nothing was signed."
expected="$(cut -c67- checksums.txt | sort)"
# Finder leaves .DS_Store in folders it has shown; nothing else may have come in.
found="$(find "$plugin_id.sdPlugin" \( -type f -o -type l \) ! -name .DS_Store | sort)"
[[ "$expected" == "$found" ]] || stop "there are files that weren't built, or some are missing:
$(diff <(echo "$expected") <(echo "$found") || true)"
app="$plugin_id.sdPlugin/HouseTouch.app"
bundle="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
[[ "$bundle" == "$plugin_id" ]] || stop "this is \"$bundle\", a copy for tests, not $plugin_id. Build without BUNDLE_ID."
version="$(<version.txt)"
built="$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
listed="$(plutil -extract Version raw -o - "$plugin_id.sdPlugin/manifest.json")"
[[ "$version" == "$built" && "$version" == "$listed" ]] || stop "the versions differ: $version, $built in the program, $listed in the manifest."
[[ -x "$app/Contents/MacOS/HouseTouchStreamDeck" ]] || stop "the program has lost its executable mark on the way, so macOS couldn't start it. Copy the folder \"To Sign\" again in a way that keeps it, for example with scp -rp."
kinds="$(lipo -archs "$app/Contents/MacOS/HouseTouchStreamDeck")"
[[ "$kinds" == *arm64* && "$kinds" == *x86_64* ]] || echo "Note: this copy runs only on $kinds."
echo "House Touch $version, as it was built."

# What has this Mac?
for tool in codesign ditto spctl; do command -v "$tool" >/dev/null || stop "$tool is missing."; done
[[ -n "$only" ]] || xcrun --find notarytool >/dev/null 2>&1 || stop "notarytool is missing. Install Apple's Command Line Tools (13 or later): xcode-select --install"
# Not every version of the Command Line Tools has stapler; an Xcode that isn't the active one will do.
stapler="$(xcrun --find stapler 2>/dev/null || true)"
[[ -x "$stapler" ]] || stapler="$(print -rl -- /Applications/Xcode*.app/Contents/Developer/usr/bin/stapler(N.x) | head -1)"
[[ -n "$only" || -x "$stapler" ]] || echo "Note: this Mac has no stapler, so Apple's ticket won't be in the file, and the Mac it goes to must be online the first time."
if [[ -z "$finish" ]]; then
identities="$(security find-identity -v -p codesigning | sed -n 's/^.*"\(Developer ID Application: .*\)"$/\1/p' | sort -u)"
if [[ -z "$identity" ]]; then
    [[ -n "$identities" ]] || stop "this Mac has no valid \"Developer ID Application\" certificate with its private key. It is made on developer.apple.com (Certificates) by the account's owner; an \"Apple Development\" one doesn't do."
    [[ "$(echo "$identities" | wc -l)" -eq 1 ]] || stop "this Mac has more than one Developer ID certificate. Choose one with --identity:
$identities"
    identity="$identities"
else
    echo "$identities" | grep -qxF "$identity" || stop "this Mac has no valid certificate \"$identity\" with its private key. It has: ${identities:-none}"
fi
echo "Certificate: $identity"
# One that was renewed is there twice by the same name: the later one counts.
ends=0 part=""
security find-certificate -a -c "$identity" -p | while IFS= read -r line; do
    part+="$line"$'\n'
    [[ "$line" == "-----END CERTIFICATE-----" ]] || continue
    until="$(echo "$part" | openssl x509 -noout -enddate | cut -d= -f2)"
    this="$(LC_ALL=C date -j -u -f "%b %e %T %Y %Z" "$until" +%s)"
    (( this <= ends )) || ends=$this
    part=""
done
days=$(( (ends - $(date +%s)) / 86400 ))
echo "It ends on $(date -j -r "$ends" "+%B %e, %Y"), in $days days."
(( days >= 30 )) || echo "WARNING: fewer than 30 days. Make a new Developer ID certificate soon. What is signed until then goes on working, because the signature carries Apple's time; only new versions need the new certificate."
fi
if [[ -z "$only" ]]; then
[[ -n "$profile$key" ]] || stop "no notary login. Give the name of one saved on this Mac with --notary-profile <name>, or a key with --notary-key."
xcrun notarytool history "${login[@]}" >/dev/null 2>&1 || stop "the notary login \"${profile:-$key_id}\" doesn't work: there is none by that name in this Mac's keychain, Apple refused it, or this Mac is offline. \"xcrun notarytool history\" with the same login says why."
echo "Notary login: works."
fi
[[ -z "$check" ]] || { echo "Everything is there. Nothing was signed."; exit 0; }

# Sign a copy, so that this can be run again.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
signed="$work/$plugin_id.sdPlugin/HouseTouch.app"
if [[ -n "$finish" ]]; then
    ditto -x -k "$finish" "$work" || stop "\"$finish\" can't be unpacked."
    [[ -d "$signed" ]] || stop "\"$finish\" isn't what --sign-only made."
    # Signing changes the program and its list of files, and nothing else.
    changed='HouseTouch\.app/Contents/(MacOS/HouseTouchStreamDeck|_CodeSignature/CodeResources)$'
    came="$(cd "$work" && find . -mindepth 1 \( -type f -o -type l \) | cut -c3- | sort)"
    [[ "$came" == "$expected" ]] || stop "the signed copy has other files than were built:
$(diff <(echo "$expected") <(echo "$came") || true)"
    grep -vE "$changed" checksums.txt > "$work.sums"
    (cd "$work" && shasum -a 256 -c --quiet "$work.sums") || { rm -f "$work.sums"; stop "the signed copy isn't of this build (see above)."; }
    rm -f "$work.sums"
else
    ditto --norsrc --noextattr "$plugin_id.sdPlugin" "$work/$plugin_id.sdPlugin"
    find "$work" -name .DS_Store -delete
    codesign --force --options runtime --timestamp --sign "$identity" "$signed" || stop "codesign didn't sign (its reason is above). The time comes from Apple, so this Mac must be online."
fi
codesign --verify --strict --verbose=2 "$signed" || stop "the signature doesn't hold."
details="$(codesign --display --verbose=4 "$signed" 2>&1)"
echo "$details" | grep -q "^Timestamp=" || stop "the signature has no secure timestamp, without which it ends with the certificate."
echo "$details" | grep -q "flags=.*runtime" || stop "the signature lacks the hardened runtime, which Apple's notary asks for."
echo "$details" | grep -q "^Authority=Developer ID Application: " || stop "it isn't signed with a Developer ID."
if [[ -n "$only" ]]; then
    file="$here/House Touch signed.zip"
    rm -f "$file"
    ditto -c -k --norsrc --noextattr --keepParent "$work/$plugin_id.sdPlugin" "$file"
    echo "Signed: House Touch $version. It isn't notarized yet, so don't install it."
    shasum -a 256 "$file"
    exit 0
fi

# Notarize: Apple looks it over, usually in a few minutes, and the ticket goes into the program.
ditto -c -k --norsrc --noextattr --keepParent "$signed" "$work/notarize.zip"
answer="$(xcrun notarytool submit "$work/notarize.zip" "${login[@]}" --wait --output-format json)" || true
state="$(echo "$answer" | plutil -extract status raw -o - - 2>/dev/null || true)"
number="$(echo "$answer" | plutil -extract id raw -o - - 2>/dev/null || true)"
if [[ "$state" != "Accepted" ]]; then
    echo "$answer" >&2
    [[ -z "$number" ]] || xcrun notarytool log "$number" "${login[@]}" >&2 || true
    stop "Apple's notary didn't accept it (${state:-no answer})."
fi
echo "Apple's notary: accepted ($number)."
if [[ -x "$stapler" ]]; then
    "$stapler" staple -q "$signed" && "$stapler" validate -q "$signed" || stop "the notary's ticket didn't get into the program."
fi

# As another Mac will see it.
codesign --verify --strict "$signed" || stop "the signature doesn't hold after stapling."
verdict="$(spctl --assess --type execute --verbose=4 "$signed" 2>&1)" || stop "macOS wouldn't open it: $verdict"
[[ "$verdict" == *"Notarized Developer ID"* ]] || stop "macOS doesn't see it as notarized: $verdict"

file="$here/House Touch.streamDeckPlugin"
rm -f "$file"
ditto -c -k --norsrc --noextattr --keepParent "$work/$plugin_id.sdPlugin" "$file"
# And what came out of the file again, as Stream Deck unpacks it.
ditto -x -k "$file" "$work/out"
codesign --verify --strict "$work/out/$plugin_id.sdPlugin/HouseTouch.app" || { rm -f "$file"; stop "the packed copy isn't whole."; }
[[ ! -x "$stapler" ]] || "$stapler" validate -q "$work/out/$plugin_id.sdPlugin/HouseTouch.app" || { rm -f "$file"; stop "the packed copy has lost the notary's ticket."; }
echo "Done: House Touch $version, signed and notarized."
echo "$file"
echo "Double-click it on the Mac with the Stream Deck."
