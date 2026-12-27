#!/bin/bash
set -euo pipefail

# Keep all commits, tags, builds and install destinations in an offline fixture.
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
scripts/package.sh v1.2.3
archive=Vein-1.2.3-macos-arm64-local.zip
(cd build && shasum -a 256 -c "$archive.sha256")
install="$sandbox/Applications"
ditto -x -k "build/$archive" "$install"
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
