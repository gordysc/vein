#!/bin/bash
set -eu

home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
VEIN_TEST_HOME="$home" python3 -B tests/private.py "$1"
