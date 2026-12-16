#!/bin/bash
# Tries a real update on this Mac, from one made-up version to the next:
#
#   Scripts/update-trial.sh build     both versions, the feed and a throwaway key
#   Scripts/update-trial.sh serve     the feed, to this Mac only, until Ctrl-C
#   Scripts/update-trial.sh corrupt   one byte of the update changed
#   Scripts/update-trial.sh forge     the feed changed after it was signed
#   Scripts/update-trial.sh restore   both as they were, and 1.0 in place again
#
# Then open build/trial/installed/WavelaneTrial.app.
#
# The trial app has a name, an identifier and a folder of its own, so an
# update of it cannot reach a Wavelane that is running; and it is built to
# show made-up data only (SAMPLE_DATA_ONLY), since an app that has updated
# itself is opened again without launch flags. Otherwise it is made as a
# release is: Release configuration, Developer ID, hardened runtime.
set -euo pipefail
cd "$(dirname "$0")/.."

TOOLS=build/SourcePackages/artifacts/sparkle/Sparkle/bin
NAME=WavelaneTrial
PORT=8917

build_version() {  # version, build number, public key
    echo "▶ $NAME $1 (build $2)"
    rm -rf build/trial/work
    mkdir -p build/trial/work
    xcodebuild archive -project Wavelane.xcodeproj -scheme App -configuration Release -derivedDataPath build/trial/derived \
        -clonedSourcePackagesDirPath build/SourcePackages -destination "generic/platform=macOS" \
        -archivePath build/trial/work/App.xcarchive \
        CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Developer ID Application" "DEVELOPMENT_TEAM=$APPLE_TEAM_ID" \
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG SAMPLE_DATA_ONLY" \
        "SC_PRODUCT_NAME=$NAME" SC_BUNDLE_ID_PREFIX=dev.wavelane.trial \
        "MARKETING_VERSION=$1" "CURRENT_PROJECT_VERSION=$2" \
        "SC_UPDATE_PUBLIC_KEY=$3" "SC_UPDATE_FEED=http://localhost:$PORT/appcast.xml" > build/trial/build.log 2>&1 \
        || { grep "error:" build/trial/build.log | sort -u >&2; exit 1; }
    printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>method</key><string>developer-id</string><key>signingStyle</key><string>manual</string><key>signingCertificate</key><string>Developer ID Application</string></dict></plist>' > build/trial/work/export.plist
    plutil -insert teamID -string "$APPLE_TEAM_ID" build/trial/work/export.plist
    xcodebuild -exportArchive -archivePath build/trial/work/App.xcarchive -exportPath build/trial/work/export \
        -exportOptionsPlist build/trial/work/export.plist >> build/trial/build.log 2>&1 \
        || { tail -5 build/trial/build.log >&2; exit 1; }
}

case "${1:-}" in
    build)
        xcodegen generate >/dev/null
        rm -rf build/trial/installed build/trial/feed build/trial/good build/trial/first
        mkdir -p build/trial/installed build/trial/feed build/trial/good
        # A key for this trial only: it is never in the Keychain.
        KEY=$(swift - <<'SWIFT'
import CryptoKit
import Foundation
// Without //, which an .xcconfig and xcodebuild would take for a comment.
var key = Curve25519.Signing.PrivateKey()
while key.publicKey.rawRepresentation.base64EncodedString().contains("//") { key = .init() }
try! Data(key.rawRepresentation.base64EncodedString().utf8).write(to: URL(filePath: "build/trial/throwaway.key"))
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
)
        build_version 1.0 1 "$KEY"
        ditto "build/trial/work/export/$NAME.app" "build/trial/installed/$NAME.app"
        build_version 1.1 2 "$KEY"
        mkdir build/trial/work/dmg
        ditto "build/trial/work/export/$NAME.app" "build/trial/work/dmg/$NAME.app"
        hdiutil create -quiet -volname "$NAME" -srcfolder build/trial/work/dmg -fs APFS -format ULFO "build/trial/feed/$NAME-1.1.dmg"
        printf '## What is new\n\n- This is a **trial** of updating.\n- Nothing else has changed.\n' > "build/trial/feed/$NAME-1.1.md"
        "$TOOLS/generate_appcast" --ed-key-file build/trial/throwaway.key --embed-release-notes --maximum-deltas 0 \
            --download-url-prefix "http://localhost:$PORT/" build/trial/feed
        cp build/trial/feed/* build/trial/good/
        ditto "build/trial/installed/$NAME.app" "build/trial/first/$NAME.app"
        echo "✓ build/trial/installed/$NAME.app is 1.0; the feed offers 1.1" ;;
    serve)
        cd build/trial/feed
        exec /usr/bin/python3 -I -m http.server "$PORT" --bind localhost ;;
    corrupt)
        /usr/bin/python3 -I - "build/trial/feed/$NAME-1.1.dmg" <<'PY'
import sys
data = bytearray(open(sys.argv[1], "rb").read())
data[len(data) // 2] ^= 0xFF
open(sys.argv[1], "wb").write(data)
PY
        echo "✓ one byte of the update is changed, its length is not" ;;
    forge)
        sed -i '' 's/Nothing else has changed/Send us your password/' build/trial/feed/appcast.xml
        echo "✓ the release notes are changed, the feed's signature is not" ;;
    restore)
        cp build/trial/good/* build/trial/feed/
        rm -rf build/trial/installed
        ditto build/trial/first build/trial/installed
        echo "✓ the update, the feed and version 1.0 are as they were" ;;
    *) sed -n '4,8p' "$0" | sed 's/^# *//' >&2; exit 64 ;;
esac
