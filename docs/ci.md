# Build and browser checks

GitHub Actions runs on pull requests and pushes to `main` using the Apple
silicon `macos-15` image. The job checks out the repository with read access,
downloads Blood 0.0.25 from its GitHub release and checks the archive's
SHA-256 before extraction. It uses Xcode, Python 3 and the system WebKit
from the runner. No package manager or external test site is needed.

## Reproduce a failure

On an Apple silicon Mac with macOS 15 or later, follow the [build
instructions](../README.md#build-and-run). Check `blood --version` and
`python3 --version`, then run `make test` in a clean checkout of the failing
revision. This builds and signs the app, runs Blood tests without cached
verdicts and runs each `tests/*.sh` script, including any browser smoke tests.

- For a named Blood failure, use the rerun command in the local output.
- For a script failure, rerun the last script shown by CI after building.
  For example, run `bash tests/fixtures.sh build/Vein.app/Contents/MacOS/Vein`.
- To reproduce the filtered CI log and exit status, run
  `bash .github/workflows/check.sh`. The job prints stages, Blood failure
  names and script names. It uploads no artifacts. Keep test names free of
  browsing data and redact private details before sharing local output.

## Controlled pages

Use disposable browser state and loopback pages for integration tests.
Run a command against a fixed HTML page with a temporary port like this.

```sh
python3 tests/fixtures/serve.py sh -c 'curl -qfsS --noproxy "*" "$VEIN_FIXTURE_URL"'
```

The wrapper sets `VEIN_FIXTURE_URL` only for the command. It closes the
listener on success or failure and propagates a failing exit status. A Python
test under `tests/` can use `from fixtures.serve import serve` and
`with serve(Handler) as url:` for a custom `BaseHTTPRequestHandler`. Each
context binds its own port on `127.0.0.1`. Use `python3 -B` to avoid bytecode
files in the checkout.

## Desktop checks

Use `make run` in a disposable macOS account for visual checks once the
browser window is available. Check focus and keyboard navigation, resizing,
rendering at different display scales, VoiceOver, and closing and reopening
the app. Leave personal profiles and the system default browser unchanged.
