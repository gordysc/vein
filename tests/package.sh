#!/bin/bash
set -euo pipefail

# Keep all commits, tags, builds and install destinations in an offline fixture.
built_app="$PWD/build/Vein.app"
sandbox=$(mktemp -d /tmp/vein-package-test.XXXXXXXX)
trap 'rm -rf "$sandbox"' EXIT
mkdir "$sandbox/source"
git ls-files -z | tar -cf - --null -T - | tar -xf - -C "$sandbox/source"
cd "$sandbox/source"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
unset VEIN_SIGNING_IDENTITY VEIN_NOTARY_PROFILE
git init -q --template=
git add .
git config user.email test@example.invalid
git config user.name Test
git commit -qm fixture
git tag v1.0.0
git commit --allow-empty -qm next
git tag -a v1.2.3 -m fixture

reject() {
    expected=$1
    shift
    if scripts/package.sh "$@" >"$sandbox/log" 2>&1; then
        echo "packaging unexpectedly succeeded" >&2
        exit 1
    fi
    grep -Fq "$expected" "$sandbox/log" || { echo "expected $expected" >&2; exit 1; }
}

reject 'usage:' v1.2.3-beta
reject 'usage:' v1.02.3
reject 'tag must point to HEAD' v1.0.0
reject 'tag must point to HEAD' v1.2.4
touch untracked
reject 'clean checkout' v1.2.3
rm untracked
echo changed >> LICENSE
reject 'clean checkout' v1.2.3
git add LICENSE
reject 'clean checkout' v1.2.3
git restore --source=HEAD --staged --worktree LICENSE
reject 'Keychain' v1.2.3 --release
VEIN_SIGNING_IDENTITY=- VEIN_NOTARY_PROFILE=fixture reject 'Keychain' v1.2.3 --release

# A stale ignored build must never be reused.
mkdir -p build/Vein.app/Contents
touch build/Vein.app/Contents/stale
BLOOD_TOOLCHAIN=fixture BLOOD_TOOLCHAIN_AUTO=0 scripts/package.sh v1.2.3
archive=Vein-1.2.3-macos-arm64-local.zip
(cd build && shasum -a 256 -c "$archive.sha256")
install="$sandbox/Applications"
unzip -q "build/$archive" -d "$install"
app="$install/Vein.app"
contents="$app/Contents"
codesign --verify --deep --strict "$app"
test ! -e "$contents/stale"
test -x "$contents/MacOS/Vein"
test "$(lipo -archs "$contents/MacOS/Vein")" = arm64
field() { plutil -extract "$1" raw "$contents/Info.plist"; }
test "$(field CFBundleIdentifier)" = org.gordysc.vein
test "$(field CFBundleShortVersionString)" = 1.2.3
test "$(field CFBundleVersion)" = 1.2.3
test "$(field VeinSourceRevision)" = "$(git rev-parse HEAD)"
test "$(field LSMinimumSystemVersion)" = 15.0
test "$(field CFBundleIconFile)" = vein.icns
resources="$contents/Resources"
cmp assets/icons/vein.icns "$resources/vein.icns"
cmp LICENSE "$resources/LICENSE"
toolchain=$(dirname "$(realpath "$(command -v blood)")")
for notice in LICENSE THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt; do
    cmp "$toolchain/$notice" "$resources/Blood/$notice"
done

# Record the installed fixture without leaking its location or claiming UI passes.
revision=$(git rev-parse HEAD)
record="$sandbox/record"
candidate() { scripts/candidate.sh "$1" "build/$archive" "$app" > "$record"; }
candidate "$revision"
grep -Fq "$revision" "$record"
grep -Fq "$(cut -d ' ' -f 1 "build/$archive.sha256")" "$record"
grep -Fq "$(sw_vers -buildVersion)" "$record"
grep -Fq "$(plutil -extract CFBundleVersion raw /System/Library/Frameworks/WebKit.framework/Resources/Info.plist)" "$record"
grep -Fq 'HOLD' "$record"
if grep -Eq 'Published V1 upgrade|Source tree' "$record"; then exit 1; fi
for check in 'Clean install' 'Quick start' 'Sign-in' Tabs Bookmark Download \
    'Signed camera and microphone checks (site permissions builds)'; do
    grep -Fq "| $check | Pending |" "$record"
done
if grep -Fq "$sandbox" "$record"; then exit 1; fi

reject_record() {
    if candidate "$1" 2>"$sandbox/error" || test -s "$record"; then
        echo "unexpected candidate record for $2" >&2
        exit 1
    fi
    grep -Fq "$2" "$sandbox/error"
}

reject_record "$(git rev-parse HEAD^)" 'revision mismatch'
archive=wrong.zip reject_record "$revision" 'package name'
other=Vein-1.2.4-macos-arm64-local.zip
cp "build/$archive" "build/$other"
(cd build && shasum -a 256 "$other" > "$other.sha256")
archive=$other reject_record "$revision" 'version mismatch'
mkdir "$sandbox/unsupported"
printf '#!/bin/sh\necho 14.0\n' > "$sandbox/unsupported/sw_vers"
chmod +x "$sandbox/unsupported/sw_vers"
PATH="$sandbox/unsupported:$PATH" reject_record "$revision" 'macOS 15+'
chmod -x "$contents/MacOS/Vein"
reject_record "$revision" 'executable'
chmod +x "$contents/MacOS/Vein"
touch "$contents/stale"
reject_record "$revision" 'differs from ZIP'
rm "$contents/stale"
cp "build/$archive.sha256" "$sandbox/original"
sed 's/-local.zip/.zip/' "$sandbox/original" > "build/$archive.sha256"
reject_record "$revision" 'checksum'
cp "$sandbox/original" "build/$archive.sha256"
echo extra >> "build/$archive"
reject_record "$revision" 'checksum'

# Even a matching ZIP and sidecar must fail for a broken seal or the wrong app.
repack() {
    ditto -c -k --norsrc --noextattr --keepParent "$app" "build/$archive"
    (cd build && shasum -a 256 "$archive" > "$archive.sha256")
}
plutil -replace CFBundleIdentifier -string org.example.invalid "$contents/Info.plist"
repack
reject_record "$revision" 'signature failed'
codesign --force --sign - "$app" 2>/dev/null
repack
reject_record "$revision" 'wrong app'

# Reuse make test's unversioned bundle for the offline release scenarios.
ditto "$built_app" "$sandbox/template.app"
printf 'build:\n\t@ditto "%s/template.app" build/Vein.app\n' "$sandbox" > Makefile
git rm -q --ignore-unmatch native/Permissions.m
git add Makefile
git commit -qm 'reuse test build without media permissions'
git tag v1.2.4

# Verify V2 evidence without requiring Git on the installation desktop.
(
    git tag v2.0.0
    scripts/package.sh v2.0.0
    revision=$(git rev-parse HEAD)
    tree=$(git rev-parse 'HEAD^{tree}')
    archive=Vein-2.0.0-macos-arm64-local.zip
    ditto -x -k "build/$archive" "$sandbox/v2"
    app="$sandbox/v2/Vein.app"
    contents="$app/Contents"
    candidate "$revision"
    grep -Fxq -- "- Source tree: $tree" "$record"
    grep -Fq 'HOLD' "$record"
    for check in 'Source tree matches tested tree' 'Published V1 upgrade' \
        'Clean install and upgrade on this macOS version' 'Local suite and browsing journeys' \
        'Performance budgets' 'VoiceOver and keyboard' 'V2 privacy checks' 'V2 switching guide'; do
        grep -Fq "| $check | Pending |" "$record"
    done
    plutil -replace VeinSourceTree -string invalid "$contents/Info.plist"
    codesign --force --sign - "$app" 2>/dev/null
    repack
    reject_record "$revision" 'invalid source tree'
    plutil -remove VeinSourceTree "$contents/Info.plist"
    codesign --force --sign - "$app" 2>/dev/null
    repack
    reject_record "$revision" 'missing source tree'
)

mkdir "$sandbox/bin"
for tool in codesign xcrun syspolicy_check; do
    ln -s "$PWD/tests/support/package-tool.sh" "$sandbox/bin/$tool"
done
export PATH="$sandbox/bin:$PATH"
export VEIN_SIGNING_IDENTITY=fixture-identity VEIN_NOTARY_PROFILE=fixture-profile
release=Vein-1.2.4-macos-arm64.zip
export failure
reject_release() {
    failure=$1
    reject "$2" v1.2.4 --release
    test ! -e "build/$release"
    test ! -e "build/$release.sha256"
    if grep -Eq 'fixture-identity|fixture-profile' "$sandbox/log"; then
        echo 'release printed a Keychain reference' >&2
        exit 1
    fi
}
reject_release signing 'signing failed'
reject_release identity 'Developer ID Application signature required'
reject_release submit 'notarization failed'
reject_release invalid 'notarization was not accepted'
reject_release staple 'stapling failed'
reject_release ticket 'missing or invalid ticket'
reject_release policy 'distribution assessment failed'
failure=none
scripts/package.sh v1.2.4 --release
(cd build && shasum -a 256 -c "$release.sha256")
ditto -x -k "build/$release" "$sandbox/basic"
/usr/bin/codesign -d --entitlements - --xml "$sandbox/basic/Vein.app" > "$sandbox/basic.plist" 2>/dev/null
test ! -s "$sandbox/basic.plist"

# Exercise the opt-in signing path without requesting device access.
touch native/Permissions.m
git add native/Permissions.m
git commit -qm 'enable site media permissions'
git tag v1.2.5
plist="$sandbox/template.app/Contents/Info.plist"
plutil -replace NSCameraUsageDescription -string 'Camera fixture' "$plist"
plutil -replace NSMicrophoneUsageDescription -string '' "$plist"
reject 'NSMicrophoneUsageDescription' v1.2.5 --release
plutil -replace NSMicrophoneUsageDescription -string 'Microphone fixture' "$plist"
plutil -remove NSCameraUsageDescription "$plist"
reject 'NSCameraUsageDescription' v1.2.5 --release
plutil -insert NSCameraUsageDescription -string 'Camera fixture' "$plist"
scripts/package.sh v1.2.5 --release
ditto -x -k build/Vein-1.2.5-macos-arm64.zip "$sandbox/capture"
/usr/bin/codesign -d --entitlements - --xml "$sandbox/capture/Vein.app" 2>/dev/null |
    python3 -c 'import plistlib, sys
sys.exit(plistlib.loads(sys.stdin.buffer.read()) != {
    "com.apple.security.device.camera": True,
    "com.apple.security.device.audio-input": True,
})'
