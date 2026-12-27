#!/bin/bash
set -eu
# Optionally pass a V1 executable second to check the restored copy in V1.
python3 -B tests/profile.py "$@"
