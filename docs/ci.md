# Local build and browser checks

**GitHub Actions is disabled for this repository.** Run tests locally only.
Do not start or rerun hosted checks.

## Before merging

The full `make test` suite must pass on the exact commit proposed for merge.
The suite opens windows and can enter full screen. Use a local, headless
macOS VM with a disposable, logged-in desktop isolated from your own.
Keep the VM offline except for loopback during tests.

Prepare the [build prerequisites](../README.md#build-and-run) and Python 3
in the VM. Check `blood --version` for 0.0.25 and `python3 --version`.
Run the following in the VM from the root of the candidate checkout.

```sh
git status --porcelain
git rev-parse HEAD
```

The first command must print nothing. Check that the second prints the
full commit SHA you intend to merge. Then run the suite.

```sh
make test
```

The [Makefile](../Makefile) builds and signs the app locally, runs Blood
tests without cached verdicts and runs each `tests/*.sh` script.
Report the exact SHA, result and any untested steps in the pull request.
An interrupted run is incomplete. If the candidate changes, repeat the
full suite on the new revision before merging.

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
