#!/bin/bash
# Looks inside the two packages without installing them.
#   Scripts/check-installer.sh [folder]
set -euo pipefail
cd "$(dirname "$0")/.."
folder="${1:-build/installer}"
work=$(mktemp -d)
fail() { echo "FAILED: $1" >&2; exit 1; }

pkgutil --expand-full "$folder/Install Wavelane Audio Driver.pkg" "$work/install"
pkgutil --expand-full "$folder/Remove Wavelane Audio Driver.pkg" "$work/remove"

info="$work/install/driver.pkg/PackageInfo"
grep -q 'install-location="/Library/Audio/Plug-Ins/HAL"' "$info" || fail "the driver goes to the wrong place"
grep -q 'auth="root"' "$info" || fail "the driver would not belong to the system"
grep -q '<relocate>' "$info" && fail "the installer may move the driver"
codesign --verify --strict "$work/install/driver.pkg/Payload/WavelaneAudio.driver" || fail "the driver's signature"
[ -z "$(find "$work/install" -name '._*')" ] || fail "stray files would be installed"
[ "$(ls "$work/install/driver.pkg/Payload")" = WavelaneAudio.driver ] || fail "more than the driver is installed"
for part in install/driver.pkg remove/removal.pkg; do
    sh -n "$work/$part/Scripts/postinstall" || fail "a script of $part"
    [ -x "$work/$part/Scripts/postinstall" ] || fail "a script of $part cannot be run"
done
[ -e "$work/remove/removal.pkg/Payload" ] && fail "the remover installs something"
grep -q '/Library/Audio/Plug-Ins/HAL/WavelaneAudio.driver"$' "$work/remove/removal.pkg/Scripts/postinstall" || fail "the remover removes something else"
echo "Both packages are as they should be."
