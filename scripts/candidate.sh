#!/bin/bash
set -euo pipefail

fail() { echo "$1" >&2; exit 1; }
[[ $# == 3 ]] || fail 'usage: scripts/candidate.sh EXPECTED_COMMIT ZIP INSTALLED_APP'
revision=$1
zip=$2
app=$3
name=${zip##*/}
[[ $revision =~ ^[0-9a-f]{40}$ ]] || fail 'expected the full Git revision'
[[ $name =~ ^Vein-([0-9]+\.[0-9]+\.[0-9]+)-macos-arm64(-local)?\.zip$ ]] || fail 'unexpected package name'
version=${BASH_REMATCH[1]}

# Compare the exact sidecar line. Never follow a path supplied by the sidecar.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$zip" "$work/package.zip"
digest=$(shasum -a 256 < "$work/package.zip" | cut -d ' ' -f 1)
printf '%s  %s\n' "$digest" "$name" | cmp -s - "$zip.sha256" || fail 'checksum or filename mismatch'

# Use trusted packaging outputs only. Compare before the first launch.
ditto -x -k "$work/package.zip" "$work/unpacked"
[[ -x "$app/Contents/MacOS/Vein" ]] || fail 'installed app executable missing or not executable'
diff -qr "$work/unpacked/Vein.app" "$app" >/dev/null || fail 'installed app differs from ZIP'
codesign --verify --deep --strict "$app" 2>/dev/null || fail 'installed app signature failed'
field() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
[[ $(field CFBundleIdentifier) == org.gordysc.vein ]] || fail 'wrong app'
[[ $(field VeinSourceRevision) == "$revision" ]] || fail 'revision mismatch'
[[ $(field CFBundleShortVersionString) == "$version" && $(field CFBundleVersion) == "$version" ]] || fail 'version mismatch'
tree=
if [[ $version == 2.* ]]; then
    tree=$(plutil -extract VeinSourceTree raw -expect string "$app/Contents/Info.plist") || fail 'missing source tree'
    [[ $tree =~ ^[0-9a-f]{40}$ ]] || fail 'invalid source tree'
fi

os=$(sw_vers -productVersion)
build=$(sw_vers -buildVersion)
arch=$(uname -m)
[[ $arch == arm64 && ${os%%.*} -ge 15 ]] || fail 'requires macOS 15+ on Apple silicon'
webkit=$(plutil -extract CFBundleVersion raw /System/Library/Frameworks/WebKit.framework/Resources/Info.plist)
[[ -n $webkit ]] || fail 'missing WebKit version'

cat <<REPORT
## Vein $version candidate · $(date -u +%Y-%m-%dT%H:%M:%SZ)

- Revision: $revision${tree:+
- Source tree: $tree}
- Package: $name
- SHA-256: $digest
- macOS $os ($build), $arch, system WebKit $webkit
- ZIP checksum, installed file contents, signature integrity and revision verified.
- Desktop (build Mac or clean Mac) — Pending
- Previous version and SHA-256 for upgrade — Pending
- Decision: HOLD. Developer ID and notarization require separate evidence.

| Check | Result | Evidence |
| --- | --- | --- |
| Clean install | Pending | |
| Quick start | Pending | |
| External link | Pending | |
| Search Off | Pending | |
| Explicit provider search | Pending | |
| Sign-in | Pending | |
| Tabs | Pending | |
| Bookmark | Pending | |
| Download | Pending | |
| Restart | Pending | |
| Private windows | Pending | |
| Clear data | Pending | |
| Keyboard only | Pending | |
| Certificate failure | Pending | |
| Crash recovery | Pending | |
| Upgrade from previous build | Pending | |
| Remaining milestone issues and required checks | Pending | |
| Developer ID, notarization and distribution assessment | Pending | |
| Signed camera and microphone checks (site permissions builds) | Pending | |
REPORT
if [[ $version == 2.* ]]; then
    cat <<'REPORT'
| Source tree matches tested tree | Pending | |
| Published V1 upgrade | Pending | |
| Clean install and upgrade on this macOS version | Pending | |
| Local suite and browsing journeys | Pending | |
| Performance budgets | Pending | |
| VoiceOver and keyboard | Pending | |
| V2 privacy checks | Pending | |
| V2 switching guide | Pending | |
REPORT
fi
echo '| Publication and fresh download, checksum and launch | Pending | |'
