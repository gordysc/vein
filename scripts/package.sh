#!/bin/bash
set +x
set -euo pipefail

fail() { echo "$1" >&2; exit 1; }
usage() { fail 'usage: scripts/package.sh vMAJOR.MINOR.PATCH [--release]'; }

# Use the same numeric version for both macOS bundle fields.
tag=${1-}
[[ $tag =~ ^v[1-9][0-9]{0,3}\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$ ]] || usage
version=${tag#v}
name=Vein-$version-macos-arm64
release=false
if [[ $# == 1 ]]; then
    name=$name-local
elif [[ $# == 2 && $2 == --release ]]; then
    release=true
else
    usage
fi

revision=$(git rev-parse HEAD)
tree=$(git rev-parse "$revision^{tree}")
tagged=$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}") || fail 'tag must point to HEAD'
[[ $tagged == "$revision" ]] || fail 'tag must point to HEAD'
changes=$(git status --porcelain --untracked-files=all)
[[ -z $changes ]] || fail 'packaging requires a clean checkout'

identity=${VEIN_SIGNING_IDENTITY-}
profile=${VEIN_NOTARY_PROFILE-}
unset VEIN_SIGNING_IDENTITY VEIN_NOTARY_PROFILE
if $release; then
    [[ -n $identity && $identity != - && -n $profile ]] || fail 'release requires Keychain signing identity and notary profile'
fi

# Build only the committed tree, away from ignored files and previous outputs.
root=$PWD
work=$(mktemp -d /tmp/vein-package.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work/source"
git archive "$revision" | tar -xf - -C "$work/source"
cd "$work/source"
# Require the compiler on PATH to match the notices beside it.
unset BLOOD_TOOLCHAIN
export BLOOD_TOOLCHAIN_AUTO=0
[[ $(blood --version) == "blood 0.0.25 "* ]] || fail 'Blood 0.0.25 required'
compiler=$(realpath "$(command -v blood)")
toolchain=$(dirname "$compiler")
BLOOD_CPU=generic make build

app=build/Vein.app
contents=$app/Contents
exe=$contents/MacOS/Vein
plist=$contents/Info.plist
[[ $(lipo -archs "$exe") == arm64 ]] || fail 'expected arm64 executable'
[[ $(xcrun vtool -show-build "$exe" | awk '$1 == "minos" {print $2}') == 15.0 ]] || fail 'expected macOS 15.0 executable'
[[ $(plutil -extract LSMinimumSystemVersion raw "$plist") == 15.0 ]] || fail 'expected macOS 15.0 bundle'
otool -L "$exe" | awk 'NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// {exit 1}' || fail 'unexpected runtime dependency'

plutil -replace CFBundleVersion -string "$version" "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -insert VeinSourceRevision -string "$revision" "$plist"
plutil -insert VeinSourceTree -string "$tree" "$plist"
cp LICENSE "$contents/Resources/"
mkdir "$contents/Resources/Blood"
cp "$toolchain"/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt} "$contents/Resources/Blood/"

if $release; then
    signing=(--force --sign "$identity" --timestamp --options runtime)
    if [[ -f native/Permissions.m ]]; then
        for key in NSCameraUsageDescription NSMicrophoneUsageDescription; do
            purpose=$(plutil -extract "$key" raw -expect string "$plist") || fail "missing $key"
            [[ $purpose =~ [^[:space:]] ]] || fail "empty $key"
        done
        signing+=(--entitlements scripts/capture.entitlements)
    fi
    # Avoid printing identity, profile and Apple service responses in build logs.
    codesign "${signing[@]}" "$app" >/dev/null 2>&1 || fail 'signing failed'
    # Apple Developer ID intermediate and Developer ID Application leaf.
    requirement='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
    codesign --verify --strict -R="$requirement" "$app" >/dev/null 2>&1 || fail 'Developer ID Application signature required'
    ditto -c -k --norsrc --noextattr --keepParent "$app" "$work/submission.zip"
    xcrun notarytool submit "$work/submission.zip" --keychain-profile "$profile" --wait --output-format plist \
        >"$work/result.plist" 2>/dev/null || fail 'notarization failed'
    [[ $(plutil -extract status raw "$work/result.plist") == Accepted ]] || fail 'notarization was not accepted'
    xcrun stapler staple "$app" >/dev/null 2>&1 || fail 'stapling failed'
else
    codesign --force --sign - "$app"
fi

# Verify the exact payload the recipient will extract, including the ticket.
ditto -c -k --norsrc --noextattr --keepParent "$app" "$work/$name.zip"
cd "$work"
ditto -x -k "$name.zip" verify
codesign --verify --deep --strict verify/Vein.app
if $release; then
    xcrun stapler validate verify/Vein.app >/dev/null 2>&1 || fail 'missing or invalid ticket'
    syspolicy_check distribution verify/Vein.app >/dev/null 2>&1 || fail 'distribution assessment failed'
fi
shasum -a 256 "$name.zip" > "$name.zip.sha256"
mkdir -p "$root/build"
mv "$name.zip" "$name.zip.sha256" "$root/build/"
echo "Created build/$name.zip and build/$name.zip.sha256"
