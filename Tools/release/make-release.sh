#!/bin/bash
# Builds a Release app and packages it as a DMG.
#
# Signing and notarization run when these are set:
#   DEVELOPER_ID     "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE   a keychain profile created with `xcrun notarytool store-credentials`
# Without them the DMG is ad-hoc signed, fine for testing but Gatekeeper will
# warn other people who open it.
set -euo pipefail

cd "$(dirname "$0")/../.."
VERSION=$(grep 'MARKETING_VERSION' project.yml | head -1 | sed 's/.*: *//' | tr -d '"')
NAME=$(grep -m1 'PRODUCT_NAME:' project.yml | sed 's/.*: *//')
# The Xcode project and its scheme keep the project's own name, not the app's.
PROJECT=$(grep -m1 '^name:' project.yml | sed 's/.*: *//')
OUT=build/release
APP="$OUT/Export/$NAME.app"
DMG="$OUT/$NAME-$VERSION.dmg"

rm -rf "$OUT"
mkdir -p "$OUT/Export"
xcodegen generate --quiet

SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual)
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    # No debugging entitlement (get-task-allow): notarization refuses it.
    SIGNING=(CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
fi

if ! xcodebuild -project "$PROJECT.xcodeproj" -scheme "$PROJECT" -configuration Release \
    -derivedDataPath "$OUT/DerivedData" "${SIGNING[@]}" build > "$OUT/build.log" 2>&1; then
    grep -E "error:|BUILD" "$OUT/build.log" || tail -20 "$OUT/build.log"
    echo "The Release build failed (the whole log: $OUT/build.log)." >&2
    exit 1
fi
cp -R "$OUT/DerivedData/Build/Products/Release/$NAME.app" "$APP"

echo "Creating $DMG"
STAGING="$OUT/dmg"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null 2>&1

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    codesign --sign "$DEVELOPER_ID" --timestamp "$DMG"
fi
if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    echo "Notarizing (this takes a few minutes)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    spctl --assess --type open --context context:primary-signature -v "$DMG"
fi

SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
echo "SHA-256: $SHA"

# A Homebrew cask for the GitHub release, ready to submit once the repo is public.
REPO=$(git remote get-url origin 2>/dev/null | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')
TOKEN=$(echo "$NAME" | tr '[:upper:]' '[:lower:]')
cat > "$OUT/$TOKEN.rb" <<CASK
cask "$TOKEN" do
  version "$VERSION"
  sha256 "$SHA"

  url "https://github.com/$REPO/releases/download/v#{version}/$NAME-#{version}.dmg"
  name "$NAME"
  desc "Board-first PCB design with Claude"
  homepage "https://github.com/$REPO"

  depends_on macos: ">= :tahoe"

  app "$NAME.app"

  zap trash: [
    "~/Library/Preferences/org.simplepcb.app.plist",
    "~/Library/Saved Application State/org.simplepcb.app.savedState",
  ]
end
CASK
echo "Cask: $OUT/$TOKEN.rb"
echo "Done: $DMG"
