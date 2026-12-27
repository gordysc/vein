#!/bin/bash
set -eu
python3 -B tests/navigation.py /bin/bash tests/support/run-app.sh "$1" tests/Navigation.m
python3 -B tests/navigation.py /bin/bash tests/support/run-app.sh "$1" tests/NavigationHistory.m
