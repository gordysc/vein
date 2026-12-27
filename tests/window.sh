#!/bin/bash
set -eu

# Each run must exit on its own before the next launch.
for appearance in Aqua DarkAqua; do
    VEIN_TEST_APPEARANCE=$appearance bash tests/support/run-app.sh "$1" tests/Window.m
done
VEIN_TEST_START_PAGE=tests/fixtures/window.html bash tests/support/run-app.sh "$1" tests/Window.m
