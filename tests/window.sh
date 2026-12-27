#!/bin/bash
set -eu

# Each run must exit on its own before the next launch.
for appearance in Aqua DarkAqua; do
    echo "Window case $appearance"
    VEIN_TEST_APPEARANCE=$appearance bash tests/support/run-app.sh "$1" tests/Window.m
done
echo 'Window case fixture'
VEIN_TEST_START_PAGE=tests/fixtures/window.html bash tests/support/run-app.sh "$1" tests/Window.m
