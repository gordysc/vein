#!/bin/bash
set -eu

# Run the CI entry point against failing targets without breaking the real suite.
check="$PWD/.github/workflows/check.sh"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"

cat >Makefile <<'MAKE'
test:
	@echo 'Contexts check failed at line 19' >&2
	@echo 'Running tests/contexts.sh'
	@echo 'Contexts check failed at line 327' >&2
	@echo 'Contexts check failed at line 327: /private/example' >&2
	@echo 'Contexts check failed at line 12345' >&2
	@echo 'Contexts check failed at line private' >&2
	@echo 'Running tests/errors.sh'
	@echo 'Contexts check failed at line 99' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Contexts check failed at line 327' log
test "$(grep -c '^Contexts check' log)" -eq 1
if grep -q 'private' log; then exit 1; fi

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
	@echo 'Running tests/bookmarks.sh'
	@echo 'Bookmark stage reopen'
	@echo 'Bookmark timeout at line 124' >&2
	@echo 'Bookmark check failed at line 93' >&2
	@echo 'Bookmark stage private'
	@echo 'Bookmark stage save /private/example'
	@echo 'Bookmark timeout at line 125 /private/example' >&2
	@echo 'Bookmark check failed at line 123456789' >&2
	@echo 'Running tests/window.sh'
	@echo 'Bookmark stage deleted'
	@echo 'Bookmark check failed at line 81' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Bookmark stage reopen' log
grep -Fxq 'Bookmark timeout at line 124' log
grep -Fxq 'Bookmark check failed at line 93' log
test "$(grep -c '^Bookmark ' log)" -eq 3
if grep -q 'private' log; then exit 1; fi

cat >Makefile <<'MAKE'
test:
	@echo 'Menu timeout at line 43' >&2
	@echo 'Running tests/menus.sh'
	@echo 'Menu check failed at line 248' >&2
	@echo 'Menu timeout at line 7' >&2
	@echo 'Menu check failed at line 24 from line 314' >&2
	@echo 'Menu timeout at line 35 from line 149' >&2
	@echo 'Menu check failed at line 19: /private/example' >&2
	@echo 'Menu timeout at line 35 from line 149 /private/example' >&2
	@echo 'Menu timeout at line 1234' >&2
	@echo 'Menu timeout at line 35 from line 1234' >&2
	@echo 'Menu timeout at line 0' >&2
	@echo 'Menu check failed at line 24 from line private' >&2
	@echo 'Running tests/navigation.sh'
	@echo 'Menu check failed at line 23' >&2
	@exit 1
MAKE

if bash "$check" >log 2>&1; then exit 1; fi
grep -Fxq 'Menu check failed at line 248' log
grep -Fxq 'Menu timeout at line 7' log
grep -Fxq 'Menu check failed at line 24 from line 314' log
grep -Fxq 'Menu timeout at line 35 from line 149' log
test "$(grep -c '^Menu ' log)" -eq 4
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
