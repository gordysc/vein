# Local build and browser checks

**GitHub Actions is disabled for this repository.** Run tests locally only.
Do not start or rerun hosted checks.

## Before merging

The full `make test` suite must pass on the proposed merge tree.
The suite opens windows and can enter full screen. Use a local, headless
macOS VM with a disposable, logged-in desktop isolated from your own.
Keep the VM offline except for loopback during tests.

### Verify the source

Before taking a snapshot, start with a fresh checkout on the host.
Use the reviewed branch tip if it already includes the current base.
Otherwise, check out a local test merge of the base and the reviewed tip.

```sh
git status --porcelain
git show -s --format='%H%n%P%n%T' HEAD
```

Check that the status is empty. The second command prints the commit SHA,
its parent SHAs and the tree ID on separate lines. Check the commit SHA
against the reviewed tip. For a local test merge, compare its two parents
with the base and tip instead.
The tree ID identifies the exact files to test. GitHub can create a
different merge commit with the same tree.

### Run the suite

Import only the verified tree into a fresh directory in the VM. A snapshot
can have a Git index without commit history. Use the host's identifiers
in that case. If the VM has a full checkout instead, you can run the same
Git checks there and compare the tree ID with the proposed result.

Prepare the [build prerequisites](../README.md#build-and-run) and Python 3
in the VM. Check `blood --version` for 0.0.25 and `python3 --version`.
Run the suite from the project root in the VM.

```sh
make test
```

The [Makefile](../Makefile) builds and signs the app locally, runs Blood
tests without cached verdicts and runs each `tests/*.sh` script.
When reporting the result, use the source commit IDs and the tested tree
ID from the host. Include any untested steps in the pull request.
An interrupted run is incomplete. If the proposed tree changes, repeat
the full suite on the new tree before merging.

## Reproduce a failure

Use the same isolated desktop and revision. Keep test data synthetic and
remove private details before sharing any output.

- For a named Blood failure, use the rerun command in the local output.
- For a script failure, find the last `Running tests/…` line in the local
  output. After `make build`, rerun that script with the app executable.
  For example, run `bash tests/fixtures.sh build/Vein.app/Contents/MacOS/Vein`.

## Controlled pages

Use disposable browser state and loopback pages for integration tests.
Run a command against a fixed HTML page with a temporary port like this.

```sh
python3 tests/fixtures/serve.py sh -c 'curl -qfsS --noproxy "*" "$VEIN_FIXTURE_URL"'
```

The fixture server sets `VEIN_FIXTURE_URL` only for the command. It closes the
listener on success or failure and propagates a failing exit status. A Python
test under `tests/` can use `from fixtures.serve import serve` and
`with serve(Handler) as url:` for a custom `BaseHTTPRequestHandler`. Each
context binds its own port on `127.0.0.1`. Use `python3 -B` to avoid bytecode
files in the checkout.

## Desktop checks

Keep manual checks on the isolated desktop. Use `make run` there to check
[keyboard focus and VoiceOver](keyboard.md), resizing, display scales,
and closing and reopening the app. Leave personal profiles and the system
default browser unchanged. Record any checks you cannot perform as pending.

## Checked-in workflow

If enabled, the [CI workflow](../.github/workflows/ci.yml) would run on
pull requests and pushes to `main` on the Apple silicon `macos-15` image.
The job has read-only repository access. It would download Blood 0.0.25
and verify the archive's SHA-256 before extraction. It would use Xcode,
Python 3 and system WebKit. Its [log filter](../.github/workflows/check.sh)
reports test stages, failure names and selected diagnostics from `make test`.
The workflow has no artifact upload step.
