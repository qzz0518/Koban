#!/usr/bin/env bash
# Fast, secret-free checks for the release metadata that ties Sparkle, the
# sandbox and the app bundle together. This belongs in normal CI; signing and
# notarization remain explicit release-only operations.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INFO="$ROOT/Resources/Info.plist"
ENTITLEMENTS="$ROOT/Resources/Koban.entitlements"
DMG_BACKGROUND="$ROOT/Resources/DMG/background.png"

plutil -lint "$INFO" "$ENTITLEMENTS" >/dev/null
shopt -s nullglob
STRINGS=("$ROOT"/Resources/Localizations/*/*.strings)
shopt -u nullglob
if [ "${#STRINGS[@]}" -gt 0 ]; then
	plutil -lint "${STRINGS[@]}" >/dev/null
fi

read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }

BUNDLE_ID="$(read_plist "$INFO" CFBundleIdentifier)"

# 1. Sparkle. A feed that is not HTTPS, a key that is not 32 bytes, or a build
#    that does not insist on a signed feed each turn "update" into a way of
#    running somebody else's code as Koban. The installer launcher service is
#    what lets a sandboxed app install an update at all.
FEED_URL="$(read_plist "$INFO" SUFeedURL)"
case "$FEED_URL" in
	https://*) ;;
	*) echo "SUFeedURL must use HTTPS: $FEED_URL" >&2; exit 1 ;;
esac
KEY_BYTES="$(read_plist "$INFO" SUPublicEDKey | base64 --decode 2>/dev/null | wc -c | tr -d ' ')"
if [ "$KEY_BYTES" != "32" ]; then
	echo "SUPublicEDKey must decode to a 32-byte Ed25519 public key" >&2
	exit 1
fi
for BOOLEAN_KEY in SUEnableAutomaticChecks SUEnableInstallerLauncherService SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
	if [ "$(read_plist "$INFO" "$BOOLEAN_KEY")" != "true" ]; then
		echo "$BOOLEAN_KEY must be enabled" >&2
		exit 1
	fi
done
if ! grep -Fq '.package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.0")' "$ROOT/Package.swift"; then
	echo "Sparkle must remain pinned to reviewed version 2.10.0" >&2
	exit 1
fi

# 2. The sandbox, and nothing beyond what Koban uses: market data and the
#    update feed (network.client), the loopback OAuth callback for the optional
#    TradingView sign-in (network.server), reading a watchlist export the user
#    picks, and Sparkle's two Mach services.
ENTITLEMENT_KEYS="$(plutil -convert json -o - "$ENTITLEMENTS" | /usr/bin/python3 -c 'import json, sys; print(" ".join(sorted(json.load(sys.stdin))))')"
EXPECTED_KEYS="com.apple.security.app-sandbox com.apple.security.files.user-selected.read-only com.apple.security.network.client com.apple.security.network.server com.apple.security.temporary-exception.mach-lookup.global-name"
if [ "$ENTITLEMENT_KEYS" != "$EXPECTED_KEYS" ]; then
	echo "Koban.entitlements must hold exactly: $EXPECTED_KEYS" >&2
	echo "it holds: $ENTITLEMENT_KEYS" >&2
	exit 1
fi
for KEY in com.apple.security.app-sandbox com.apple.security.network.client com.apple.security.network.server com.apple.security.files.user-selected.read-only; do
	if [ "$(read_plist "$ENTITLEMENTS" "$KEY")" != "true" ]; then
		echo "$KEY must be true in Koban.entitlements" >&2
		exit 1
	fi
done
MACH_KEY='com.apple.security.temporary-exception.mach-lookup.global-name'
ACTUAL_SERVICES="$(for INDEX in 0 1; do read_plist "$ENTITLEMENTS" "$MACH_KEY:$INDEX"; done | sort | tr '\n' ' ')"
EXPECTED_SERVICES="$(printf '%s\n' "$BUNDLE_ID-spki" "$BUNDLE_ID-spks" | sort | tr '\n' ' ')"
if [ "$ACTUAL_SERVICES" != "$EXPECTED_SERVICES" ] || read_plist "$ENTITLEMENTS" "$MACH_KEY:2" >/dev/null 2>&1; then
	echo "Sparkle Mach service entitlements do not match $BUNDLE_ID" >&2
	exit 1
fi

# 3. A menu bar app that loses LSUIElement grows a Dock tile and an app menu.
if [ "$(read_plist "$INFO" LSUIElement)" != "true" ]; then
	echo "Info.plist must keep LSUIElement enabled" >&2
	exit 1
fi

# 4. What the bundle and the DMG carry beside the code.
for SCRIPT in make-app.sh make-dmg.sh release.sh update-tap.sh; do
	if [ ! -x "$ROOT/Scripts/$SCRIPT" ]; then
		echo "Scripts/$SCRIPT must be executable" >&2
		exit 1
	fi
done
for REQUIRED in "$ROOT/LICENSE" "$ROOT/THIRD-PARTY-NOTICES.md" "$ROOT/Resources/Licenses/Sparkle-LICENSE.txt" "$ROOT/Resources/AppIcon.icns"; do
	if [ ! -s "$REQUIRED" ]; then
		echo "missing required distribution resource: $REQUIRED" >&2
		exit 1
	fi
done
if [ ! -f "$DMG_BACKGROUND" ]; then
	echo "missing Finder background: $DMG_BACKGROUND" >&2
	exit 1
fi
DMG_WIDTH="$(sips -g pixelWidth "$DMG_BACKGROUND" 2>/dev/null | awk '/pixelWidth:/ {print $2}')"
DMG_HEIGHT="$(sips -g pixelHeight "$DMG_BACKGROUND" 2>/dev/null | awk '/pixelHeight:/ {print $2}')"
DMG_DPI="$(sips -g dpiWidth "$DMG_BACKGROUND" 2>/dev/null | awk '/dpiWidth:/ {print $2}')"
# A 2x asset: Finder reads the point size from the DPI, and a 1x sheet is
# visibly soft on every Retina display.
if [ "$DMG_WIDTH" != "1320" ] || [ "$DMG_HEIGHT" != "800" ] || [ "${DMG_DPI%.*}" != "144" ]; then
	echo "DMG background must be 1320x800 pixels at 144 dpi (660x400 pt), got ${DMG_WIDTH}x${DMG_HEIGHT} @ ${DMG_DPI:-?} dpi" >&2
	exit 1
fi

if git -C "$ROOT" ls-files 2>/dev/null | grep -qE '\.(p12|pem|key|cer|p8)$'; then
	echo "signing material must not be tracked by Git" >&2
	exit 1
fi

echo "Release configuration validation passed: $BUNDLE_ID, sandboxed, Sparkle 2.10.0 on a signed HTTPS feed."
