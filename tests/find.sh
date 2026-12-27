#!/bin/bash
set -eu

cmp native/Find.js "$(dirname "$(dirname "$1")")/Resources/Find.js"
bash tests/support/run-app.sh "$1" tests/Find.m
