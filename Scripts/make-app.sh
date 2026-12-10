#!/usr/bin/env bash
# Assemble and sign Koban.app from the SwiftPM product.
#
# Local development stays fast by building the host architecture and signing
# ad-hoc. A distribution build passes both architectures, a Developer ID hash,
# and DISTRIBUTION=1; every nested code item is then signed explicitly with the
# hardened runtime and a secure timestamp.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
CONFIG="${CONFIG:-release}"
IDENTITY="${IDENTITY:--}"
DISTRIBUTION="${DISTRIBUTION:-0}"
ARCHS="${ARCHS:-$(uname -m)}"
APP="${APP_PATH:-$ROOT/dist/Koban.app}"
BUNDLE_BUILD="$BUILD_ROOT/koban-bundle"
SOURCE_INFO="$ROOT/Resources/Info.plist"
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SOURCE_INFO")}"
BUILD_NUMBER="${BUILD_NUMBER:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$SOURCE_INFO")}"

if [ "$DISTRIBUTION" = "1" ] && [ "$IDENTITY" = "-" ]; then
	echo "DISTRIBUTION=1 requires a Developer ID Application identity" >&2
	exit 1
fi

read -r -a ARCH_LIST <<< "$ARCHS"
if [ "${#ARCH_LIST[@]}" -eq 0 ]; then
	echo "ARCHS must contain at least one architecture" >&2
	exit 1
fi

MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$SOURCE_INFO")"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
# The Xcode 27 clang hands the linker the deployment target as the SDK
# version, and ld then stamps Koban as built against macOS 26 instead of the
# macOS 27 SDK it was compiled with. AppKit and SwiftUI key their behaviour on
# that stamp, so the app would run in the older system's compatibility mode.
# Name the real SDK explicitly; ld takes the last -platform_version it is given.
# The same fix as Charker's and Dukou's.
LINK_SDK_FLAGS=(
	-Xlinker -platform_version -Xlinker macos
	-Xlinker "$MIN_MACOS" -Xlinker "$SDK_VERSION"
)

BIN_DIRS=()
BINARIES=()
for ARCH in "${ARCH_LIST[@]}"; do
	case "$ARCH" in
		arm64|x86_64) ;;
		*) echo "unsupported architecture: $ARCH" >&2; exit 1 ;;
	esac
	ARCH_SCRATCH="$BUNDLE_BUILD/$ARCH"
	swift build -c "$CONFIG" \
		--triple "$ARCH-apple-macosx" \
		--scratch-path "$ARCH_SCRATCH" \
		--product Koban \
		"${LINK_SDK_FLAGS[@]}"
	BIN_DIR="$(swift build -c "$CONFIG" \
		--triple "$ARCH-apple-macosx" \
		--scratch-path "$ARCH_SCRATCH" \
		--show-bin-path)"
	BIN="$BIN_DIR/Koban"
	if [ ! -x "$BIN" ]; then
		echo "missing Koban executable for $ARCH: $BIN" >&2
		exit 1
	fi
	if ! lipo -archs "$BIN" | tr ' ' '\n' | grep -Fxq "$ARCH"; then
		echo "Koban executable does not contain requested architecture $ARCH" >&2
		exit 1
	fi
	# The SDK version decides which behaviours macOS gives the app, and a
	# wrong one builds, signs and notarizes without complaint.
	LINKED_SDK="$(otool -l "$BIN" | awk '/LC_BUILD_VERSION/ { found = 1 } found && $1 == "sdk" { print $2; exit }')"
	if [ "$LINKED_SDK" != "$SDK_VERSION" ]; then
		echo "Koban for $ARCH is stamped with SDK ${LINKED_SDK:-none}, not $SDK_VERSION" >&2
		exit 1
	fi
	BIN_DIRS+=("$BIN_DIR")
	BINARIES+=("$BIN")
done

# Sparkle ships as a universal binary framework, so the copy SwiftPM placed
# beside the first architecture's build serves every architecture requested.
SPARKLE_FRAMEWORK="${BIN_DIRS[0]}/Sparkle.framework"
if [ ! -d "$SPARKLE_FRAMEWORK" ]; then
	echo "missing embedded framework: $SPARKLE_FRAMEWORK" >&2
	exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
if [ "${#BINARIES[@]}" -eq 1 ]; then
	cp "${BINARIES[0]}" "$APP/Contents/MacOS/Koban"
else
	lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/Koban"
fi
ditto "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"

cp "$SOURCE_INFO" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Bundle.main must own localisations. SwiftPM's Bundle.module points back into
# the build directory and does not survive a standalone .app distribution.
shopt -s nullglob
for LPROJ in "$ROOT/Resources/Localizations"/*.lproj; do
	ditto "$LPROJ" "$APP/Contents/Resources/$(basename "$LPROJ")"
done
shopt -u nullglob

if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
	cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
ditto "$ROOT/Resources/Licenses" "$APP/Contents/Resources/Licenses"
ditto "$ROOT/Resources/SourceIcons" "$APP/Contents/Resources/SourceIcons"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
cp "$ROOT/THIRD-PARTY-NOTICES.md" "$APP/Contents/Resources/THIRD-PARTY-NOTICES.md"

# SwiftPM links Sparkle through @rpath. A shell-assembled app does not inherit
# Xcode's LD_RUNPATH_SEARCH_PATHS, so add the conventional app framework
# location before any signature is created.
if ! otool -l "$APP/Contents/MacOS/Koban" | grep -Fq '@executable_path/../Frameworks'; then
	install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/Koban"
fi

# Repository fallbacks are useful for `swift run`, but a distributable binary
# must never reveal the builder's absolute checkout path. Keep this as a bundle
# invariant so future resource loaders cannot silently reintroduce it.
if [ "$CONFIG" = "release" ]; then
	# The debug map lists every source and object file by absolute path, and
	# nothing at runtime reads it.
	xcrun strip -S "$APP/Contents/MacOS/Koban"
	# Captured first: under pipefail, `grep -q` quitting early can SIGPIPE
	# `strings` and turn a hit into a pass.
	PATH_HITS="$(strings - "$APP/Contents/MacOS/Koban" | grep -F -e "$ROOT" -e "$HOME" || true)"
	if [ -n "$PATH_HITS" ]; then
		echo "release binary contains an absolute repository or home path" >&2
		exit 1
	fi
fi

for ARCH in "${ARCH_LIST[@]}"; do
	for CODE in \
		"$APP/Contents/MacOS/Koban" \
		"$APP/Contents/Frameworks/Sparkle.framework/Versions/Current/Sparkle"; do
		if ! lipo -archs "$CODE" | tr ' ' '\n' | grep -Fxq "$ARCH"; then
			echo "$(basename "$CODE") is missing requested architecture $ARCH" >&2
			exit 1
		fi
	done
done

SIGN_FLAGS=(--force --sign "$IDENTITY")
if [ "$DISTRIBUTION" = "1" ]; then
	SIGN_FLAGS+=(--options runtime --timestamp)
fi

sign_code() {
	codesign "${SIGN_FLAGS[@]}" "$@"
}

# Sparkle contains executable code several levels below the framework. Signing
# only the outer framework (or using codesign --deep) leaves an unverifiable and
# non-notarisable bundle. Keep Downloader.xpc's upstream entitlement metadata;
# every other item receives a fresh signature from the inside out.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE_VERSION="$SPARKLE/Versions/Current"
sign_code --preserve-metadata=entitlements "$SPARKLE_VERSION/XPCServices/Downloader.xpc"
sign_code "$SPARKLE_VERSION/XPCServices/Installer.xpc"
sign_code "$SPARKLE_VERSION/Autoupdate"
sign_code "$SPARKLE_VERSION/Updater.app"
sign_code "$SPARKLE"
sign_code --entitlements "$ROOT/Resources/Koban.entitlements" "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"

echo "built $APP"
echo "version $VERSION ($BUILD_NUMBER)"
echo "architectures $(lipo -archs "$APP/Contents/MacOS/Koban")"
if [ "$DISTRIBUTION" = "1" ]; then
	echo "signed for Developer ID distribution"
elif [ "$IDENTITY" = "-" ]; then
	echo "signed ad-hoc — after a rebuild macOS asks once more before Koban can read its TradingView sign-in from the keychain"
else
	echo "signed with $IDENTITY"
fi
