#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
output="$root/dist"
sign_identity="${PASTENICK_SIGN_IDENTITY:-}"
if [[ -z "$sign_identity" && -r "$root/.pastenick-signing-identity" ]]; then
    IFS= read -r sign_identity < "$root/.pastenick-signing-identity" || true
fi
sign_identity="${sign_identity:--}"
mkdir -p "$output"
staging="$(mktemp -d "$output/.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

swift build --configuration release --product pasteNick
bin="$(swift build --configuration release --show-bin-path)"

app="$staging/PasteNick.app"
destination="$output/PasteNick.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/pasteNick" "$app/Contents/MacOS/pasteNick"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"

iconset="$staging/AppIcon.iconset"
mkdir "$iconset"
swift scripts/make-icon.swift "$staging/app-icon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$staging/app-icon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$staging/app-icon.png" \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

codesign --force --sign "$sign_identity" "$app"
codesign --verify --strict "$app"
previous="$destination"
if [[ ! -d "$previous" && -d "$output/pasteNick.app" ]]; then
    previous="$output/pasteNick.app"
fi
if [[ -d "$previous" ]]; then
    mv "$previous" "$staging/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$previous"
    fi
    exit 1
fi
printf '%s\n' "$destination"
