#!/bin/bash
# Makes a release of Wavelane. Nothing here is ever public: even `draft`
# only leaves a draft on GitHub, which the owner reads and publishes there.
#
#   Scripts/release.sh                     what is ready and what is missing
#   Scripts/release.sh --set-version 1.1   the next version, and its build number
#                                          (1.1-beta.1 for a version to try first)
#   Scripts/release.sh practice            everything that needs no one else:
#                                          build, sign, disk image, feed
#   Scripts/release.sh build               the same, and Apple's notarization
#   Scripts/release.sh draft               what `build` made, as a GitHub draft
#
# See docs/releasing.md.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=Config/Product.xcconfig
TOOLS=build/SourcePackages/artifacts/sparkle/Sparkle/bin
KEY_ACCOUNT=dev.wavelane.app

say()  { printf '\n\033[1m%s\033[0m\n' "$1"; }
good() { printf '  ✓ %s\n' "$1"; }
die()  { printf '  ✗ %s\n' "$1" >&2; exit 1; }
# A setting, with the /$()/ that keeps // from being a comment undone.
config() { sed -n "s/^$1 *= *//p" "$CONFIG" | sed -e 's/ *$//' -e 's#/\$()/#//#g'; }
plist()  { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }

VERSION=$(config MARKETING_VERSION)
BUILD=$(config CURRENT_PROJECT_VERSION)
REPOSITORY=$(config SC_GITHUB_REPOSITORY)
PUBLIC_KEY=$(config SC_UPDATE_PUBLIC_KEY)
NAME=$(config SC_PRODUCT_NAME)
BUNDLE_ID=$(config SC_BUNDLE_ID_PREFIX).app
NOTES="docs/releases/$VERSION.md"
DMG="$NAME-$VERSION.dmg"

# ── The next version ─────────────────────────────────────────────────────

set_version() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?(-beta\.[0-9]+)?$ ]] || die "a version looks like 1.1, 1.1.2 or 1.1-beta.2"
    sed -i '' -e "s/^MARKETING_VERSION = .*/MARKETING_VERSION = $1/" \
        -e "s/^CURRENT_PROJECT_VERSION = .*/CURRENT_PROJECT_VERSION = $((BUILD + 1))/" "$CONFIG"
    good "$1, build $((BUILD + 1)). Next: write docs/releases/$1.md and commit both"
}

# ── What can be known before minutes are spent ───────────────────────────

MISSING=0
need() {  # what is checked, what to do about it, then the command that checks
    local what="$1" otherwise="$2"; shift 2
    if "$@" >/dev/null 2>&1; then good "$what"; else printf '  ✗ %s: %s\n' "$what" "$otherwise"; MISSING=$((MISSING + 1)); fi
}
notes_written() { [ -s "$NOTES" ] && ! grep -q TODO "$NOTES"; }
is_committed()  { [ -z "$(git status --porcelain)" ]; }
is_new()        { ! git rev-parse -q --verify "refs/tags/v$VERSION"; }
is_higher() {   # than the build number of the last version that was tagged
    local last; last=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null) || return 0
    [ "$BUILD" -gt "$(git show "$last:$CONFIG" | sed -n 's/^CURRENT_PROJECT_VERSION *= *//p')" ]
}
has_identity()  { security find-identity -v -p codesigning | grep "Developer ID Application" | grep -q "$APPLE_TEAM_ID"; }
has_key()       { [ "$("$TOOLS/generate_keys" --account "$KEY_ACCOUNT" -p)" = "$PUBLIC_KEY" ]; }
has_apple_key() { [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -f "${ASC_KEY_PATH:-}" ]; }

check_tools() {
    need "Apple team" "set APPLE_TEAM_ID in ~/.zshrc" test -n "${APPLE_TEAM_ID:-}"
    need "Developer ID certificate" "make one in Xcode, Settings, Accounts" has_identity
    need "Sparkle's tools" "build the app once" test -x "$TOOLS/generate_appcast"
    need "update-signing key" "it is not in this Mac's Keychain, or not the one in $CONFIG" has_key
}
check_release() {
    need "GitHub repository" "fill in SC_GITHUB_REPOSITORY in $CONFIG" test -n "$REPOSITORY"
    need "release notes" "write $NOTES" notes_written
    need "everything is committed" "commit first, so that the release can be made again" is_committed
    need "version $VERSION is new" "Scripts/release.sh --set-version" is_new
    need "build $BUILD is higher than the last" "Scripts/release.sh --set-version" is_higher
    need "key for Apple's notarization" "set ASC_KEY_ID, ASC_KEY_PATH and ASC_ISSUER_ID" has_apple_key
}
stop_if_missing() { [ "$MISSING" -eq 0 ] || die "$MISSING missing"; }

# ── The app ──────────────────────────────────────────────────────────────

build_app() {
    say "Building $NAME $VERSION (build $BUILD)"
    rm -rf build/release
    mkdir -p build/release
    xcodegen generate >/dev/null
    local sign=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Developer ID Application" "DEVELOPMENT_TEAM=$APPLE_TEAM_ID")
    xcodebuild archive -project Wavelane.xcodeproj -scheme App -configuration Release -derivedDataPath build \
        -destination "generic/platform=macOS" -archivePath build/release/App.xcarchive \
        "${sign[@]}" "SC_GITHUB_REPOSITORY=$REPOSITORY" > build/release/build.log 2>&1 \
        || { grep -E "error:" build/release/build.log | sort -u >&2; die "see build/release/build.log"; }
    cat > build/release/export.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Developer ID Application</string>
<key>teamID</key><string>$APPLE_TEAM_ID</string>
</dict></plist>
PLIST
    # Exporting also signs Sparkle's helpers with our certificate, each with
    # its own entitlements. `codesign --deep` would hand them the app's.
    xcodebuild -exportArchive -archivePath build/release/App.xcarchive -exportPath build/release/export \
        -exportOptionsPlist build/release/export.plist >> build/release/build.log 2>&1 \
        || { tail -20 build/release/build.log >&2; die "see build/release/build.log"; }
    APP="build/release/export/$NAME.app"
}

check_app() {
    say "Checking the app"
    [ "$(plist "$APP" CFBundleIdentifier)" = "$BUNDLE_ID" ] || die "wrong bundle identifier"
    [ "$(plist "$APP" CFBundleShortVersionString) $(plist "$APP" CFBundleVersion)" = "$VERSION $BUILD" ] || die "wrong version"
    [ "$(plist "$APP" SUPublicEDKey)" = "$PUBLIC_KEY" ] || die "wrong update key"
    [ "$(plist "$APP" SUFeedURL)" = "https://github.com/$REPOSITORY/releases/latest/download/appcast.xml" ] || die "wrong update address"
    [ -s "$APP/Contents/Resources/$(plist "$APP" CFBundleIconFile).icns" ] || die "the app has no icon"
    [ -x "$APP/Contents/Resources/WavelaneAudio.driver/Contents/MacOS/WavelaneAudio" ] || die "the audio driver is not inside"
    good "name, version, icon, driver, update key and update address"

    codesign --verify --deep --strict "$APP" || die "the signature does not hold"
    local file programs=0 recorders=0 about entitlements
    while IFS= read -r -d '' file; do
        file -b "$file" | grep -q "Mach-O" || continue
        programs=$((programs + 1))
        about=$(codesign -dvv "$file" 2>&1)
        grep -q "TeamIdentifier=$APPLE_TEAM_ID" <<<"$about" || die "not signed by us: $file"
        grep -q "Authority=Developer ID Application" <<<"$about" || die "not signed for distribution: $file"
        grep -qE "flags=.*runtime" <<<"$about" || die "no hardened runtime: $file"
        grep -q "^Timestamp=" <<<"$about" || die "no timestamp: $file"
        entitlements=$(codesign -d --entitlements - "$file" 2>/dev/null)
        if grep -q "get-task-allow" <<<"$entitlements"; then die "open to debuggers: $file"; fi
        if grep -q "audio-input" <<<"$entitlements"; then recorders=$((recorders + 1)); fi
    done < <(find "$APP" -type f -print0)
    [ "$programs" -ge 5 ] || die "Sparkle's helpers are missing"
    [ "$recorders" -eq 1 ] || die "$recorders programs may record sound; only the app itself should"
    good "$programs programs, all signed by us with the hardened runtime"
    # Assembled, or grep would leave the pipe early and end the script.
    [ "$(strings "$APP/Contents/MacOS/$NAME" | grep -c -- "--sample-data")" -eq 0 ] || die "this is a development build"
    good "no development aids inside"
}

notarize() {  # a file Apple takes: zip or dmg
    xcrun notarytool submit "$1" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait \
        | tee build/release/notary.log
    grep -q "status: Accepted" build/release/notary.log || die "Apple did not accept it: xcrun notarytool log <id>"
}

# ── What people download ─────────────────────────────────────────────────

make_dmg() {
    say "Disk image"
    mkdir -p build/release/dmg build/release/out
    ditto "$APP" "build/release/dmg/$NAME.app"
    ln -s /Applications build/release/dmg/Applications
    hdiutil create -quiet -volname "$NAME" -srcfolder build/release/dmg -fs APFS -format ULFO "build/release/out/$DMG"
    codesign --sign "Developer ID Application" --timestamp "build/release/out/$DMG"
    good "$DMG, $(du -Ah "build/release/out/$DMG" | cut -f1 | tr -d ' ')"
}

# The feed is a file in every release, next to the disk image, and the app
# asks for the one in the latest. It holds that one version, with its notes.
make_feed() {
    say "Update feed"
    if notes_written; then cp "$NOTES" "build/release/out/${DMG%.dmg}.md"
    else echo "Practice." > "build/release/out/${DMG%.dmg}.md"; fi
    "$TOOLS/generate_appcast" --account "$KEY_ACCOUNT" --embed-release-notes --maximum-deltas 0 \
        --download-url-prefix "https://github.com/$REPOSITORY/releases/download/v$VERSION/" \
        --link "https://github.com/$REPOSITORY" build/release/out
    check_feed
}

check_feed() {
    local feed=build/release/out/appcast.xml signature
    for expected in "<sparkle:version>$BUILD</sparkle:version>" \
        "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" \
        "https://github.com/$REPOSITORY/releases/download/v$VERSION/$DMG" \
        "<sparkle:bundleIdentifier>$BUNDLE_ID</sparkle:bundleIdentifier>"; do
        grep -qF "$expected" "$feed" || die "the feed does not say $expected"
    done
    signature=$(sed -n 's/.*<enclosure.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$feed")
    "$TOOLS/sign_update" --account "$KEY_ACCOUNT" --verify "build/release/out/$DMG" "$signature" || die "the disk image's signature is wrong"
    "$TOOLS/sign_update" --account "$KEY_ACCOUNT" --verify "$feed" || die "the feed's signature is wrong"
    good "version, address and both signatures"
}

finish() {  # the folder under dist/
    mkdir -p dist
    case "$1" in
        practice) rm -rf dist/practice ;;
        release)  rm -rf dist/release ;;
    esac
    mv build/release/out "dist/$1"
    git rev-parse HEAD > "dist/$1/commit"
}

# ── A draft on GitHub ────────────────────────────────────────────────────

draft() {
    say "Draft release on GitHub"
    [ -f "dist/release/$DMG" ] && [ -f dist/release/appcast.xml ] || die "run Scripts/release.sh build first"
    [ "$(cat dist/release/commit)" = "$(git rev-parse HEAD)" ] || die "commits were added since; build again"
    gh release create "v$VERSION" --repo "$REPOSITORY" --draft --target "$(cat dist/release/commit)" \
        --title "$NAME $VERSION" --notes-file "$NOTES" "dist/release/$DMG" dist/release/appcast.xml
    echo "  It is a draft: nobody sees it. Read it on GitHub and press Publish when it is right;"
    echo "  from that moment every Wavelane finds it within a day."
}

# ─────────────────────────────────────────────────────────────────────────

case "${1:-check}" in
    --set-version)
        [ $# -eq 2 ] || die "Scripts/release.sh --set-version 1.1"
        set_version "$2" ;;
    check)
        say "$NAME $VERSION (build $BUILD)"
        check_tools; check_release
        [ "$MISSING" -eq 0 ] && echo "  Ready: Scripts/release.sh build" || echo "  $MISSING missing" ;;
    practice)
        say "Practice: $NAME $VERSION (build $BUILD), for this Mac only"
        check_tools; stop_if_missing
        [ -n "$REPOSITORY" ] || REPOSITORY=example/example
        build_app; check_app; make_dmg; make_feed; finish practice
        say "In dist/practice. Not notarized, not for anyone else." ;;
    build)
        say "$NAME $VERSION (build $BUILD)"
        check_tools; check_release; stop_if_missing
        build_app; check_app
        say "Apple's notarization, the app"
        ditto -c -k --keepParent "$APP" build/release/app.zip
        notarize build/release/app.zip
        xcrun stapler staple -q "$APP"
        make_dmg
        say "Apple's notarization, the disk image"
        notarize "build/release/out/$DMG"
        xcrun stapler staple -q "build/release/out/$DMG"
        spctl -a -t exec "$APP" || die "macOS would not open the app"
        spctl -a -t open --context context:primary-signature "build/release/out/$DMG" || die "macOS would not open the disk image"
        # Last: stapling changes the disk image, and the feed signs its bytes.
        make_feed; finish release
        say "In dist/release. Nothing is public yet. Try it, then: Scripts/release.sh draft" ;;
    draft) draft ;;
    *) sed -n '5,12p' "$0" | sed 's/^# *//' >&2; exit 64 ;;
esac
