#!/bin/bash
set -eu
python3 -B tests/contexts.py /bin/bash tests/support/run-app.sh "$1" tests/ContextsTest.m
