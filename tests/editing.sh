#!/bin/bash
set -eu

python3 -B tests/tabs.py "$1" tests/EditingTest.m
