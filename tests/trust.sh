#!/bin/bash
set -eu
/usr/bin/python3 tests/trust_sites.py /bin/bash tests/support/run-app.sh "$1" tests/Trust.m
