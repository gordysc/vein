#!/bin/bash
# Offline stand-ins. Only a real ad hoc signature can be created here.
set -eu
case "${0##*/} $*" in
    "codesign --force --sign fixture-identity --timestamp --options runtime build/Vein.app"|\
    "codesign --force --sign fixture-identity --timestamp --options runtime --entitlements scripts/capture.entitlements build/Vein.app")
        echo "$*" >&2
        test "$failure" != signing
        shift 4 # Replace the test identity and timestamp, retain the runtime options.
        exec /usr/bin/codesign --force --sign - "$@" ;;
    "codesign --verify --strict -R="*" build/Vein.app")
        if [[ $failure == identity ]]; then
            # The actual Developer ID requirement must reject our ad hoc signature.
            exec /usr/bin/codesign "$@"
        fi
        exec /usr/bin/codesign --verify --strict build/Vein.app ;;
    "codesign --verify --deep --strict verify/Vein.app")
        exec /usr/bin/codesign "$@" ;;
    "xcrun vtool -show-build "*) exec /usr/bin/xcrun "$@" ;;
    "xcrun notarytool submit "*" --keychain-profile fixture-profile --wait --output-format plist")
        echo "$*" >&2
        test -s "$3"
        test "$failure" != submit
        if [[ $failure == invalid ]]; then
            echo '{status = Invalid;}'
        else
            echo '{status = Accepted;}'
        fi ;;
    "xcrun stapler staple build/Vein.app") test "$failure" != staple ;;
    "xcrun stapler validate verify/Vein.app") test "$failure" != ticket ;;
    "syspolicy_check distribution verify/Vein.app") test "$failure" != policy ;;
    *) exit 1 ;;
esac
