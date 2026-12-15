#!/bin/zsh
# Builds a public release of Chocolate: Developer ID signed, notarized and stapled, zipped as Chocolate.zip, with
# a Sparkle appcast.xml for automatic updates. Uploads both to a DRAFT GitHub release; publishing it is a separate,
# deliberate step (`gh release edit vX.Y.Z --draft=false`). Drafts don't count as "latest", so nobody gets the
# update until then.
#
#   ./release.sh 1.0.0            build, notarize, draft release v1.0.0
#   ./release.sh 1.0.0 --local    build and notarize only; leaves Chocolate.zip in build/release
#
# Needs, on this Mac (see docs/RELEASING.md):
#   - the "Developer ID Application: Chelone Labs, LLC (S6L7V2TJK3)" certificate in the login keychain
#   - the notarytool keychain profile "chelonelabs-notary"
#   - Sparkle's EdDSA private key in the login keychain (generate_keys), matching SPARKLE_PUBLIC_KEY below
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:-}"
LOCAL=0
[[ "${2:-}" == "--local" ]] && LOCAL=1
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "usage: ./release.sh X.Y.Z [--local]" >&2; exit 2; }

TEAM=S6L7V2TJK3
IDENTITY="Developer ID Application: Chelone Labs, LLC ($TEAM)"
NOTARY_PROFILE=chelonelabs-notary
REPO=arizakevin/chocolate
# Keychain account of the Sparkle EdDSA key. One key for all Chelone Labs tools, so there is one key to back up.
SPARKLE_ACCOUNT=chelonelabs
# Public half of the Sparkle signing key. Safe to publish; the private half never leaves the keychain.
SPARKLE_PUBLIC_KEY="$(cat Support/sparkle-public-key.txt)"
OUT=build/release
ARCHIVE="$OUT/Chocolate.xcarchive"
EXPORT="$OUT/export"
ZIP="$OUT/Chocolate.zip"

if (( ! LOCAL )); then
  [[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first: a release is built from a commit." >&2; exit 1; }
  gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1 && { echo "v$VERSION already exists on GitHub." >&2; exit 1; }
fi
security find-identity -v -p codesigning | grep -q "$IDENTITY" || { echo "Missing certificate: $IDENTITY" >&2; exit 1; }

rm -rf "$OUT"; mkdir -p "$OUT"
xcodegen generate >/dev/null
BUILD_NUMBER=$(date +%Y%m%d%H%M%S)

echo "Archiving $VERSION ($BUILD_NUMBER)…"
xcodebuild -project Chocolate.xcodeproj -scheme Chocolate -configuration Release \
  -destination "generic/platform=macOS" -archivePath "$ARCHIVE" archive -quiet \
  CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM="$TEAM" OTHER_CODE_SIGN_FLAGS="--timestamp" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY"

# Exporting for Developer ID re-signs every nested piece (the helper, Sparkle's installer and XPC services)
# with the hardened runtime and a secure timestamp, which notarization requires.
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$TEAM</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" -exportOptionsPlist "$OUT/ExportOptions.plist" -quiet
APP="$EXPORT/Chocolate.app"
codesign --verify --deep --strict "$APP"

echo "Notarizing (usually a few minutes)…"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$OUT/notarize.zip"
SUBMISSION=$(xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --output-format json | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p')
[[ -n "$SUBMISSION" ]] || { echo "Notarization upload failed." >&2; exit 1; }
echo "Submission $SUBMISSION"
# Apple can take from minutes to over half an hour. A dropped connection doesn't cancel the submission, so keep
# waiting on the same one (up to 5 tries) instead of starting over.
for attempt in {1..5}; do
  STATUS=$(xcrun notarytool wait "$SUBMISSION" --keychain-profile "$NOTARY_PROFILE" --timeout 45m --output-format json 2>/dev/null \
    | sed -n 's/.*"status" *: *"\([^"]*\)".*/\1/p') || true
  [[ -n "$STATUS" ]] && break
  echo "Lost the connection while waiting (try $attempt); waiting again…"; sleep 30
done
if [[ "$STATUS" != "Accepted" ]]; then
  echo "Notarization ended with status '${STATUS:-unknown}'. Log: xcrun notarytool log $SUBMISSION --keychain-profile $NOTARY_PROFILE" >&2
  exit 1
fi
xcrun stapler staple "$APP"
spctl --assess --type execute -vv "$APP"
rm "$OUT/notarize.zip"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
# Check the zip the way people open it. With extended attributes in it, Finder leaves stray "._" files inside
# Sparkle.framework and macOS calls the app damaged; ditto -x would hide that, so this uses unzip.
CHECK=$(mktemp -d)
unzip -q "$ZIP" -d "$CHECK"
[[ -z "$(find "$CHECK" -name '._*')" ]] || { echo "The zip contains ._ files." >&2; exit 1; }
codesign --verify --deep --strict "$CHECK/Chocolate.app"
xcrun stapler validate -q "$CHECK/Chocolate.app"
spctl --assess --type execute --verbose=2 "$CHECK/Chocolate.app"
rm -rf "$CHECK"

# Sparkle's tools come with the package Xcode resolved for this project.
SIGN_UPDATE=$(ls -d ~/Library/Developer/Xcode/DerivedData/Chocolate-*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update(N) | head -1)
[[ -x "$SIGN_UPDATE" ]] || { echo "Sparkle's sign_update not found; build the project once in Xcode." >&2; exit 1; }
SIGNATURE_ATTRS=$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$ZIP")   # sparkle:edSignature="…" length="…"
PUB_DATE=$(LC_ALL=en_US.UTF-8 date -u "+%a, %d %b %Y %H:%M:%S +0000")
cat > "$OUT/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Chocolate</title>
    <item>
      <title>Chocolate $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/v$VERSION</sparkle:fullReleaseNotesLink>
      <enclosure url="https://github.com/$REPO/releases/download/v$VERSION/Chocolate.zip" type="application/octet-stream" $SIGNATURE_ATTRS/>
    </item>
  </channel>
</rss>
XML

# Homebrew cask for the tap (github.com/arizakevin/homebrew-tap, Casks/chocolate.rb). Copy it there after
# publishing the release: `brew install --cask arizakevin/tap/chocolate` then installs the app and the
# `chocolate` command. Kept in build/ so it survives the cleanup below.
SHA256=$(shasum -a 256 "$ZIP" | awk '{print $1}')
cat > build/chocolate.rb <<RUBY
cask "chocolate" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/$REPO/releases/download/v#{version}/Chocolate.zip"
  name "Chocolate"
  desc "Keeps the Mac awake, also with the lid closed"
  homepage "https://www.chelonelabs.xyz/tools/chocolate"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: ">= :sonoma"

  app "Chocolate.app"
  binary "#{appdir}/Chocolate.app/Contents/Resources/chocolate"

  uninstall quit: "com.chelonelabs.chocolate"

  zap trash: [
    "~/Library/Application Support/Chocolate",
    "~/Library/Preferences/com.chelonelabs.chocolate.plist",
  ]
end
RUBY

rm -rf "$ARCHIVE" "$EXPORT" "$OUT/ExportOptions.plist"
if (( LOCAL )); then
  echo "Built $ZIP and $OUT/appcast.xml (not uploaded). Delete $OUT when done."
  exit 0
fi

gh release create "v$VERSION" "$ZIP" "$OUT/appcast.xml" -R "$REPO" --draft --title "Chocolate $VERSION" \
  --notes "Download **Chocolate.zip**, unzip it and move Chocolate to Applications. Requires macOS 14 or later."
rm -rf "$OUT"
echo "Draft release v$VERSION created. Check it, then publish: gh release edit v$VERSION -R $REPO --draft=false"
echo "Then copy build/chocolate.rb to the tap's Casks/ folder and push it (see docs/RELEASING.md)."
