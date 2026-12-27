#!/bin/bash
set -eu

# Exercise refusal inside the guest without a runtime override in the launcher.
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
sed 's|/usr/sbin/sysctl|./probe|' tests/support/run-app.sh > "$sandbox/runner"
cd "$sandbox"
for probe in 'echo 0' 'echo 1; exit 1' 'echo unknown' 'exit 0'; do
    printf '#!/bin/bash\n%s\n' "$probe" > probe
    chmod +x probe
    # No arguments or build directory. The guard must run before either is used.
    status=0
    message=$(bash runner 2>&1) || status=$?
    [[ $status == 1 && "$message" == "Refusing to launch a desktop test outside a VM."* ]] || exit 1
done
