#!/bin/bash
set -eu

cmp native/Find.js "$(dirname "$(dirname "$1")")/Resources/Find.js"
python3 -B tests/tabs.py "$1" tests/Find.m
