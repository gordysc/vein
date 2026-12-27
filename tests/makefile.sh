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
