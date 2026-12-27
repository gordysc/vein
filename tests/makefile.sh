#!/bin/bash
set -euo pipefail

# Use only the tracked interface, even in a checkout with local make overrides.
menu=$(make -s -f Makefile)
[[ "$menu" == "$(make -s -f Makefile help)" ]]
for group in app test package; do
    usage=$(make -s -f Makefile "$group/help")
    [[ "$usage" == *"$group/help"* ]]
    [[ "$menu" == *"$group/help"* ]]
done
[[ "$menu" == *app/build* && "$menu" == *test/all* && "$menu" == *package/local* ]]
[[ "$(make -s -f Makefile app/help)" != *test/all* ]]
[[ "$(make -s -f Makefile test/help)" == *makefile* ]]

# Compare dry runs so the suite never starts an interactive instance or itself.
for pair in 'build app/build' 'run app/run' 'test test/all'; do
    original=$(make -n -f Makefile "${pair% *}")
    alias=$(make -n -f Makefile "${pair#* }")
    [[ -n "$original" && "$original" == "$alias" ]]
done
focused=$(make -n -f Makefile test/makefile)
[[ "$focused" == *tests/makefile.sh* && "$focused" != *tests/window.sh* ]]
if make -n -f Makefile test/unknown-suite >/dev/null 2>&1; then exit 1; fi

# Run the real Make targets on tiny stand-ins without opening a window.
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cp Makefile "$sandbox"
mkdir -p "$sandbox/tests" "$sandbox/bin"
cp -R tests/support "$sandbox/tests/"
cd "$sandbox"
export PATH="$PWD/bin:$PATH"
git init -q --template=
export TEST_ROOT="$PWD"
cat >>Makefile <<'MAKE'
app/build:
	@mkdir -p build
	@echo build >>steps
MAKE
cat >bin/blood <<'SHIM'
#!/bin/bash
set -eu
test "$1" = test
test "$BLOOD_NO_VERDICT_CACHE" = 1
test "$PWD" != "$TEST_ROOT"
test ! -e build
echo blood >>"$TEST_ROOT/units"
SHIM
# Count driver builds. Stop at bundle copy, before launching anything.
cat >bin/clang <<'SHIM'
#!/bin/bash
set -eu
if [[ " $* " == *" -dynamiclib "* ]]; then echo driver >>steps; fi
touch "${!#}"
SHIM
printf '#!/bin/bash\nexit 17\n' >bin/ditto
chmod +x bin/*
cat >tests/first.sh <<'SUITE'
set -eu
echo first >>steps
test "$1" = build/Vein.app/Contents/MacOS/Vein
for source in tests/Example.m tests/Example.m tests/nested/Example.m; do
    status=0
    /bin/bash tests/support/run-app.sh "$1" "$source" || status=$?
    test "$status" = 17
done
echo "$VEIN_TEST_DRIVERS" >drivers
SUITE
echo 'echo second >>steps; exit 42' >tests/second.sh
echo 'echo third >>steps' >tests/third.sh
git add .
run() { make -s -f Makefile "$@" >log 2>&1; }

if run test/all; then exit 1; fi
test "$(cat units)" = blood
test "$(cat steps)" = $'build\nfirst\ndriver\ndriver\nsecond'
grep -Fxq 'Failed tests/second.sh' log
grep -Eq '^Elapsed tests/second.sh [0-9.]+s$' log
test ! -e "$(cat drivers)"

: >steps
: >units
run test/first
test ! -s units
test "$(cat steps)" = $'build\nfirst\ndriver\ndriver'
grep -Eq '^Elapsed tests/first.sh [0-9.]+s$' log
test ! -e "$(cat drivers)"

# A failure in the concurrent packaging fixture must also stop the run.
echo 'echo package >>packages; exit 23' >tests/package.sh
: >steps
if run test/all; then exit 1; fi
test "$(cat packages)" = package
test "$(cat steps)" = $'build\nfirst\ndriver\ndriver'
grep -Fxq 'Failed tests/package.sh' log
test ! -e "$(cat drivers)"

# A successful build cannot mask a failed unit test.
echo 'exit 24' >>bin/blood
: >steps
if run test/all; then exit 1; fi
test "$(cat steps)" = build
test "$(cat packages)" = package
grep -Fq 'test/blood' log
