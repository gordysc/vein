#!/bin/bash
# Compile a test against the actual app. No test entry point ships in Vein.
set -eu
# Direct callers (including benchmarks) bypass the Makefile's VM routing.
if ! guest=$(/usr/sbin/sysctl -n kern.hv_vmm_present 2>/dev/null) || [[ "$guest" != 1 ]]; then
    echo 'Refusing to launch a desktop test outside a VM. Use make test/<suite> or ~/.local/bin/vein-vm.' >&2
    exit 1
fi

exe=$1
source_file=$2
shift 2
work=$(mktemp -d "$PWD/build/test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# The snapshot is immutable for the duration of a suite run. Share only the
# compiled drivers, never a signed bundle, home or success marker. Standalone
# invocations (including journeys) build in their own launch directory.
drivers=${VEIN_TEST_DRIVERS:-$work}
flags=(-fobjc-arc -Inative -Itests/support)
if [[ ! -f "$drivers/TestApp.o" ]]; then
    clang "${flags[@]}" -x objective-c-header tests/support/TestApp.h -o "$drivers/TestApp.pch"
    clang "${flags[@]}" -include-pch "$drivers/TestApp.pch" -c tests/support/TestApp.m -o "$drivers/TestApp.o"
fi
# Encode the full source path as a single filename, even for ../ inputs.
key=${source_file//%/%25}
driver="$drivers/${key//\//%2F}.dylib"
if [[ ! -f "$driver" ]]; then
    clang "${flags[@]}" -include-pch "$drivers/TestApp.pch" -dynamiclib -undefined dynamic_lookup \
        -framework AppKit -framework WebKit "$drivers/TestApp.o" "$source_file" -o "$work/new.dylib"
    mv "$work/new.dylib" "$driver"
fi
ln "$driver" "$work/test.dylib"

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
