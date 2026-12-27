#!/bin/bash
set -eu

plist="$(dirname "$(dirname "$1")")/Info.plist"
type=CFBundleURLTypes.0
test "$(plutil -extract "$type.CFBundleTypeRole" raw "$plist")" = Viewer
test "$(plutil -extract "$type.CFBundleURLSchemes.0" raw "$plist")" = http
test "$(plutil -extract "$type.CFBundleURLSchemes.1" raw "$plist")" = https
test "$(plutil -extract "$type.LSHandlerRank" raw "$plist")" = Alternate

# The macOS browser picker also checks for HTML and XHTML viewers.
type=CFBundleDocumentTypes.0
test "$(plutil -extract "$type.CFBundleTypeRole" raw "$plist")" = Viewer
test "$(plutil -extract "$type.LSItemContentTypes.0" raw "$plist")" = public.html
test "$(plutil -extract "$type.LSItemContentTypes.1" raw "$plist")" = public.xhtml
test "$(plutil -extract "$type.LSHandlerRank" raw "$plist")" = Alternate

python3 -B tests/links.py "$1"
