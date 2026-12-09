#!/usr/bin/env bash
# Creates a self-signed code-signing identity so a development build of Koban
# keeps its keychain access across rebuilds.
#
# WHY: an ad-hoc signature (`codesign --sign -`) has no stable identity — its code
# requirement is the binary's own cdhash. The keychain item holding the optional
# TradingView sign-in is pinned to that requirement, so after every rebuild macOS
# asks once more whether Koban may read it. Signing with a real certificate, even
# a self-signed one, gives a stable requirement and the answer sticks.
#
# Release builds use the Developer ID identity and need none of this. It adds a
# certificate to YOUR login keychain and will ask for your password.
#
#   Scripts/make-signing-identity.sh            # create it
#   IDENTITY="Koban Dev" Scripts/make-app.sh    # then build with it
set -euo pipefail

NAME="${1:-Koban Dev}"

if security find-identity -v -p codesigning | grep -q "$NAME"; then
	echo "identity '$NAME' already exists"
	echo "build with: IDENTITY=\"$NAME\" Scripts/make-app.sh"
	exit 0
fi

cat <<MSG
This will create a self-signed code-signing certificate named "$NAME" in your
login keychain. Certificate Assistant cannot be driven from a script, so do it
once by hand:

  1. Open Keychain Access
  2. Menu: Keychain Access > Certificate Assistant > Create a Certificate…
  3. Name: $NAME
     Identity Type: Self Signed Root
     Certificate Type: Code Signing
     (leave "Let me override defaults" unchecked)
  4. Create, then Done

Then build with:

  IDENTITY="$NAME" Scripts/make-app.sh

The first launch after that still asks for keychain access once. Every rebuild
afterwards keeps it.
MSG
