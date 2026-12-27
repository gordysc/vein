#!/bin/bash
set -eu
python3 -B tests/fixtures/serve.py bash tests/support/run-app.sh "$1" tests/Windows.m
