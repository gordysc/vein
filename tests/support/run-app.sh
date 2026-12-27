#!/bin/bash
# Compile a test against the actual app. No test entry point ships in Vein.
set -eu
exe=$1
source_file=$2
shift 2
work=$(mktemp -d "$PWD/build/test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

clang -fobjc-arc -dynamiclib -undefined dynamic_lookup -framework AppKit -framework WebKit \
    -Inative -Itests/support tests/support/TestApp.m "$source_file" -o "$work/test.dylib"

# cfprefsd can ignore home overrides. Give this copy its own preferences
# domain, retaining the exact executable and resources from the build.
app="$work/Vein.app"
ditto "$(dirname "$exe")/../.." "$app"
# Reuse the same identity across launches of one disposable profile.
identity=$(python3 -c 'import os, sys, uuid; print(uuid.uuid5(uuid.NAMESPACE_URL, os.path.realpath(sys.argv[1])))' "${VEIN_TEST_HOME:-$work/home}")
domain="org.gordysc.vein.test.$identity"
plist="$HOME/Library/Preferences/$domain.plist"
if [[ -e "$plist" || -L "$plist" ]] || defaults read "$domain" >/dev/null 2>&1; then
    echo 'Test preferences domain already exists' >&2
    exit 1
fi
cleanup() {
    rm -rf "$work"
    if defaults read "$domain" >/dev/null 2>&1; then
        defaults delete "$domain"
        if [[ -f "$plist" && "$(plutil -convert json -o - "$plist")" == '{}' ]]; then
            rm -f "$plist"
        fi
    fi
}
trap cleanup EXIT
plutil -replace CFBundleIdentifier -string "$domain" "$app/Contents/Info.plist"
if [[ -n "${VEIN_TEST_START_PAGE:-}" ]]; then
    cp "$VEIN_TEST_START_PAGE" "$app/Contents/Resources/start.html"
fi
codesign --force --sign - "$app" 2>/dev/null
exe="$app/Contents/MacOS/Vein"

# Set DYLD_INSERT_LIBRARIES only on the ad hoc signed test target. Wait for
# this exact process, including normal shutdown, and reap it even on timeout.
python3 - "$work" "$exe" "$@" <<'PY'
import os
import subprocess
import sys

work = sys.argv[1]
home = os.path.realpath(os.getenv("VEIN_TEST_HOME", work + "/home"))
if home == os.path.realpath(os.path.expanduser("~")):
    sys.exit("Refusing to test in your home directory")
os.makedirs(home, exist_ok=True)
marker = work + "/passed"
env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home,
           DYLD_INSERT_LIBRARIES=work + "/test.dylib", VEIN_TEST_MARKER=marker)
try:
    result = subprocess.run(sys.argv[2:], env=env, timeout=int(os.getenv("VEIN_TEST_TIMEOUT", "30")))
except subprocess.TimeoutExpired:
    sys.exit("Vein test timed out")
if result.returncode or not os.path.isfile(marker):
    sys.exit(f"Vein test failed (exit {result.returncode})")
PY
