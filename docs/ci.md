# Local build and browser checks

**GitHub Actions is off for this repository.** Run tests locally only.
Do not start or rerun hosted checks.

## Before merging

The full `make test` suite must pass on the proposed merge tree.
The suite opens windows and can enter full screen. Use a local, headless
macOS VM with a disposable, logged-in desktop isolated from your own.
Keep the VM offline except for loopback during tests.

### Check the source

Start with a fresh checkout on the host before you take a snapshot.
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

Import only the files from that tree into a fresh directory in the VM.
The snapshot needs a Git index that lists every file in the tree.
The [packaging test](../tests/package.sh) uses `git ls-files` to select the
files to copy. The snapshot needs no commit history.

If the VM has a full checkout, you can repeat the Git checks there.
Compare the tree ID with the one from the host.

Prepare the [build prerequisites](../README.md#build-and-run) and Python 3
in the VM. Check that `blood --version` shows 0.0.25.
Check the Python version with `python3 --version`.
Run the suite from the project root in the VM.

```sh
make test
```

The [Makefile](../Makefile) builds and signs the app locally. It runs Blood
tests without cached verdicts. Then it runs each `tests/*.sh` script.
Packaging uses a separate checkout and runs alongside the first desktop
suite. Both must pass before the next suite starts. All desktop checks run
serially. The guest prints elapsed seconds for compilation, Blood and each
script. See [local test timings](test-timings.md) for the measurement method.
Use the source commit IDs and the tested tree ID from the host in the
test report. Include any untested steps in the pull request.
An interrupted run is incomplete. If the proposed tree changes, repeat
the full suite on the new tree before you merge.

## Reproduce a failure

Use the same isolated desktop and revision. Use synthetic test data.
Remove private details before you share any output.

- For a named Blood failure, use the rerun command in the local output.
- For a script failure, find the `Failed tests/…` line in the local
  output. Rerun just that suite, for example with `make test/fixtures`.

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

Keep manual checks on the isolated desktop. Start the app there with
`make run`. Check [keyboard focus and VoiceOver](keyboard.md). Try different
window sizes and display scales. Quit the app. Open it again. Leave personal
profiles and the system default browser unchanged. Record any checks you
cannot perform as pending.

## Checked-in workflow

If active, the [CI workflow](../.github/workflows/ci.yml) would run on
pull requests and pushes to `main`. It specifies the Apple silicon
`macos-15` image. The job has read-only repository access.
It would download Blood 0.0.25
and check the archive's SHA-256 before extraction. It would use Xcode,
Python 3 and system WebKit. Its [log filter](../.github/workflows/check.sh)
reports test stages, failure names and selected diagnostics from `make test`.
The workflow has no artifact upload step.
