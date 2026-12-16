#!/bin/bash
# Makes the two packages that put the audio driver on a Mac and take it off
# again. It installs nothing.
#
#   Scripts/build-installer.sh [driver [folder]]
#
# driver: a built WavelaneAudio.driver; without one, a release build is made.
# folder: where the packages go (build/installer).
# SC_INSTALLER_IDENTITY: a "Developer ID Installer" certificate to sign with.
# Without it the packages are unsigned and good only on the Mac they were
# made on.
set -euo pipefail
cd "$(dirname "$0")/.."

driver="${1:-}"
out="${2:-build/installer}"
if [ -z "$driver" ]; then
    xcodegen generate --quiet
    xcodebuild -project Wavelane.xcodeproj -scheme Driver -configuration Release -derivedDataPath build build -quiet
    driver=build/Build/Products/Release/WavelaneAudio.driver
fi
codesign --verify --strict "$driver"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$driver/Contents/Info.plist")

work=$(mktemp -d)
mkdir -p "$out" "$work/root" "$work/parts"
ditto "$driver" "$work/root/WavelaneAudio.driver"

# A driver of the same version is put in all the same: a repair is a repair.
pkgbuild --quiet --analyze --root "$work/root" "$work/components.plist"
/usr/libexec/PlistBuddy -c "Set :0:BundleIsVersionChecked false" "$work/components.plist"

pkgbuild --quiet --root "$work/root" --component-plist "$work/components.plist" \
    --install-location /Library/Audio/Plug-Ins/HAL --ownership recommended \
    --scripts Installer/install --identifier dev.wavelane.driver.pkg --version "$version" "$work/parts/driver.pkg"
pkgbuild --quiet --nopayload --scripts Installer/uninstall \
    --identifier dev.wavelane.driver.removal --version "$version" "$work/parts/removal.pkg"

package() {
    if [ -n "${SC_INSTALLER_IDENTITY:-}" ]; then
        productbuild --quiet --distribution "$1" --resources "$2" --package-path "$work/parts" \
            --sign "$SC_INSTALLER_IDENTITY" "$3"
    else
        productbuild --quiet --distribution "$1" --resources "$2" --package-path "$work/parts" "$3"
    fi
}
package Installer/install.xml Installer/text/install "$out/Install Wavelane Audio Driver.pkg"
package Installer/uninstall.xml Installer/text/uninstall "$out/Remove Wavelane Audio Driver.pkg"
echo "Packages of driver $version in $out"
