#!/usr/bin/env bash
# Prepare a LOCAL OpenEmu-NX archive, notarized DMG and signed appcast candidate.
# Apple notarization is a network operation; this script never commits, pushes,
# uploads to GitHub/Sentry, edits the production appcast, or changes visibility.
# Usage: NX_DEVELOPMENT_TEAM=... ./Scripts/release.sh VERSION [notes.md] [--repo OWNER/REPO]
# --publish deliberately fails closed until the owned release channel is verified.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
die() { echo "ERROR: $*" >&2; exit 1; }
[ $# -ge 1 ] || die "Usage: $0 VERSION [notes.md] [--repo csilvertooth/OpenEmu-NX]"
VERSION="$1"
shift
NOTES_FILE=""
RELEASE_REPO="csilvertooth/OpenEmu-NX"
while [ $# -gt 0 ]; do
  case "$1" in
    --publish) die "Publishing is disabled pending signed-feed and upgrade verification. Local preparation does not publish anything." ;;
    --repo) [ $# -ge 2 ] || die "--repo needs OWNER/REPO"; RELEASE_REPO="$2"; shift 2 ;;
    --*) die "Unknown option: $1" ;;
    *) [ -z "$NOTES_FILE" ] || die "Only one notes file is accepted"; NOTES_FILE="$1"; shift ;;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Version must use X.Y.Z"
[[ "$RELEASE_REPO" =~ ^csilvertooth/[A-Za-z0-9_.-]+$ ]] || die "Use an owned csilvertooth repository"
[ -z "$NOTES_FILE" ] || [ -f "$NOTES_FILE" ] || die "Release notes not found"
: "${NX_DEVELOPMENT_TEAM:?Set NX_DEVELOPMENT_TEAM to your Apple signing team}"
IDENTITY="${NX_SIGNING_IDENTITY:-Developer ID Application}"
OUTPUT="$REPO_ROOT/Releases/OpenEmu-NX-$VERSION"
[ ! -e "$OUTPUT" ] || die "Output already exists: $OUTPUT; inspect it before preparing another candidate"
PLIST="$REPO_ROOT/OpenEmu/OpenEmu-Info.plist"
BUILD_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$PLIST")
MARKETING_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")
[ "$MARKETING_VERSION" = "$VERSION" ] || die "Version differs from CFBundleShortVersionString ($MARKETING_VERSION)"
SIGN_UPDATE="${NX_SPARKLE_SIGN_UPDATE:-}"
if [ -z "$SIGN_UPDATE" ]; then
  SIGN_UPDATE=$(find "$HOME/Library/Developer/Xcode/DerivedData" "$REPO_ROOT" \
    -path '*/Sparkle/bin/sign_update' -not -path '*/old_dsa_scripts/*' -print -quit 2>/dev/null || true)
fi
[ -x "$SIGN_UPDATE" ] || die "Set NX_SPARKLE_SIGN_UPDATE to Sparkle's sign_update executable"
mkdir -p "$OUTPUT"
ARCHIVE_PATH="$OUTPUT/OpenEmu-NX.xcarchive"
xcodebuild archive \
  -workspace "$REPO_ROOT/OpenEmu-metal.xcworkspace" -scheme OpenEmu \
  -configuration Release -destination generic/platform=macOS \
  -archivePath "$ARCHIVE_PATH" CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$NX_DEVELOPMENT_TEAM" ENABLE_HARDENED_RUNTIME=YES
# Keep the internal executable name while distributing the branded app bundle.
DMG="$OUTPUT/OpenEmu-NX.dmg"
NX_DMG_PATH="$DMG" NX_SIGNING_IDENTITY="$IDENTITY" "$SCRIPT_DIR/notarize.sh" "$ARCHIVE_PATH"
SIGN_OUTPUT=$("$SIGN_UPDATE" "$DMG")
ED_SIG=$(printf '%s' "$SIGN_OUTPUT" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
DMG_LENGTH=$(stat -f %z "$DMG")
[ -n "$ED_SIG" ] || die "Could not read Sparkle signature"
NOTES_ARGS=()
if [ -n "$NOTES_FILE" ]; then NOTES_ARGS+=("$NOTES_FILE"); fi
python3 "$SCRIPT_DIR/update_appcast.py" \
  "$OUTPUT/appcast.xml" "$VERSION" "$BUILD_VERSION" \
  "$(date -u '+%a, %d %b %Y %H:%M:%S +0000')" "$ED_SIG" "$DMG_LENGTH" \
  "${NOTES_ARGS[@]}" --repo "$RELEASE_REPO" --new-feed
printf 'Local candidate: %s\nReview signing, appcast and upgrade behavior before publishing.\n' "$OUTPUT"
