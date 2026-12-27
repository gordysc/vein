#!/bin/bash
set -eu
python3 -B tests/transfers.py bash tests/support/run-app.sh "$1" tests/Transfers.m
python3 -B tests/transfers.py bash tests/support/run-app.sh "$1" tests/DownloadClose.m
