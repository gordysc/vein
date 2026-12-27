#!/bin/bash
set -eu

# Run the CI entry point against failing targets without breaking the real suite.
check="$PWD/.github/workflows/check.sh"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"

cat >Makefile <<'MAKE'
test:
	@printf '\377 /private/example\n' >&2
	@echo 'Running tests/window.sh'
MAKE

LC_ALL=en_US.UTF-8 bash "$check" >log 2>&1
grep -Fxq 'Running tests/window.sh' log
if grep -q 'private' log; then exit 1; fi

cat >Makefile <<'MAKE'
test:
	@echo 'BLOOD_NO_VERDICT_CACHE=1 blood test'
	@echo 'vein.detect failure (depth 0, Direct) native' >&2
	@echo 'vein.refused test (depth 0, Direct) unprepared' >&2
	@echo 'assertion details at /private/example'
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Failed vein.detect failure' log
grep -Fxq 'Failed vein.refused test' log
if grep -q 'private' log; then exit 1; fi

cat >Makefile <<'MAKE'
test:
	@echo 'BLOOD_NO_VERDICT_CACHE=1 blood test'
	@echo 'refused request: syntax error at /private/example' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Blood could not load the tests' log
if grep -q 'private' log; then exit 1; fi

cat >Makefile <<'MAKE'
test:
	@echo 'Running tests/profile.sh'
	@echo 'Profile failure signin second timeout' >&2
	@echo 'Profile failure signin private timeout' >&2
	@echo 'Profile failure signin second timeout /private/example' >&2
	@echo 'Running tests/window.sh'
	@echo 'Profile failure signin first timeout' >&2
	@echo 'http://127.0.0.1:12345/?private' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Profile failure signin second timeout' log
test "$(grep -c '^Profile failure' log)" -eq 1
grep -Fxq 'Running tests/window.sh' log
if grep -q 'private' log; then exit 1; fi

cat >Makefile <<'MAKE'
test:
	@echo 'Running tests/window.sh'
	@echo 'Window case fixture'
	@echo 'Window failure title' >&2
	@echo 'Window case private'
	@echo 'Window failure title /private/example' >&2
	@echo 'Window smoke test failed: private' >&2
	@echo 'Running tests/other.sh'
	@echo 'Window failure layout' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Window case fixture' log
grep -Fxq 'Window failure title' log
test "$(grep -c '^Window ' log)" -eq 2
if grep -q 'private' log; then exit 1; fi

cat >Makefile <<'MAKE'
test:
	@echo 'Running tests/media.sh'
	@echo 'Media failure recovery' >&2
	@echo 'Media failure private' >&2
	@echo 'Media failure recovery /private/example' >&2
	@echo 'Media: private script' >&2
	@echo 'Running tests/other.sh'
	@echo 'Media failure playback' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Media failure recovery' log
test "$(grep -c '^Media' log)" -eq 1
if grep -q 'private' log; then exit 1; fi
