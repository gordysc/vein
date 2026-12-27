#!/bin/bash
set -eu
python3 -B tests/errors.py /bin/bash tests/support/run-app.sh "$1" tests/Errors.m
