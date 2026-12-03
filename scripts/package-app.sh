#!/bin/bash
# Build and verify a credential-free macOS ZIP. Run from a clean Git checkout.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != Darwin ]]; then
  echo "Packaging requires macOS 26 and Xcode/Swift 6 (see README)." >&2
  exit 1
fi
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
  echo "Commit or remove local source changes before packaging; provenance requires a clean checkout." >&2
  exit 1
fi

SOURCE_COMMIT=$(git rev-parse HEAD)
ARCH=$(uname -m)
APP=build/GmailGTD.app
OUT="build/distribution/$SOURCE_COMMIT"
ZIP="GmailGTD-macos-$ARCH-$SOURCE_COMMIT.zip"
mkdir -p "$OUT"

# Reuse the existing release builder, including its generated icon and ad-hoc signature.
./scripts/make-app.sh release
INFO="$APP/Contents/Resources/BuildInfo.txt"
BINARY_ARCH=$(lipo -archs "$APP/Contents/MacOS/GmailGTD")
MINIMUM_MACOS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")
{
  printf 'Repository: https://github.com/denwilliams/gmail-gtd\n'
  printf 'Source commit: %s\n' "$SOURCE_COMMIT"
  printf 'Architecture: %s\n' "$BINARY_ARCH"
  printf 'Minimum macOS: %s\n' "$MINIMUM_MACOS"
  printf 'Signing: ad-hoc (no Developer ID); not notarised\n'
  if [[ -n "${GITHUB_RUN_ID:-}" ]]; then
    printf 'Actions run: %s/%s/actions/runs/%s\n' "$GITHUB_SERVER_URL" "$GITHUB_REPOSITORY" "$GITHUB_RUN_ID"
    printf 'Run attempt: %s\n' "$GITHUB_RUN_ATTEMPT"
  fi
  swift --version
  xcodebuild -version
  sw_vers
} > "$INFO"
# Adding provenance changes the sealed resources, so apply the same credential-free signature again.
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
test -x "$APP/Contents/MacOS/GmailGTD"
test -s "$APP/Contents/Resources/AppIcon.icns"

# Archive the bundle, not its contents. ditto preserves the executable mode and macOS metadata.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$ZIP"
VERIFY=$(mktemp -d "${TMPDIR:-/tmp}/gmail-gtd-package.XXXXXX")
trap 'rm -rf "$VERIFY"' EXIT
ditto -x -k "$OUT/$ZIP" "$VERIFY"
EXTRACTED="$VERIFY/GmailGTD.app"
test -x "$EXTRACTED/Contents/MacOS/GmailGTD"
test -s "$EXTRACTED/Contents/Resources/AppIcon.icns"
plutil -lint "$EXTRACTED/Contents/Info.plist"
cmp "$APP/Contents/MacOS/GmailGTD" "$EXTRACTED/Contents/MacOS/GmailGTD"
cmp "$INFO" "$EXTRACTED/Contents/Resources/BuildInfo.txt"
codesign --verify --deep --strict "$EXTRACTED"

cp "$INFO" "$OUT/BuildInfo.txt"
(cd "$OUT" && shasum -a 256 "$ZIP" > "$ZIP.sha256")
printf 'Verified ZIP: %s/%s\n' "$OUT" "$ZIP"
