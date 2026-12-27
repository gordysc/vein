# Local test timings

On 2026-12-27 a clean `make test/all` took **309.06 s** with shared test
drivers, 16.4% below the baseline median of 369.58 s. This is one result.
[#67](https://github.com/gordysc/vein/issues/67) still needs three comparable
runs of the same change with a median at or below 277.185 s (25% faster).

## Clean runs

Each run used a fresh clone of the same local headless macOS 15.7.7 arm64
guest, Blood 0.0.25 and Python 3.9.6. External networking was disabled.
All runs passed 59 uncached Blood tests with zero skips and the same 27 shell
suites. The candidate adds checks within the Makefile suite. Browsing
journeys remain a separate command, `make test/journeys`.

| Revision | Run | Queue | Startup | Build | Blood | Shell suites | Guest total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `3a58d33` | 1 | 0.0 | 15.70 | 12.76 | 12.00 | 344.82 | 369.58 |
| `3a58d33` | 2 | 393.0 | 17.81 | 12.64 | 11.87 | 343.25 | 367.76 |
| `3a58d33` | 3 | 402.7 | 19.08 | 12.37 | 12.21 | 349.88 | 374.45 |
| `afb041d` | 1 | 157.8 | 18.03 | 11.86 | 12.13 | 285.10 | 309.06 |

Times are seconds. Start from a [clean tree](ci.md#check-the-source).
Use the launcher's queue report. Measure startup from VM launch to the
guest's start marker, including snapshot preparation in the guest. Run
this command inside each guest from the project root.

```sh
python3 --version && echo Timing-start && /usr/bin/time -p make test/all
```

Use the guest's `real` value for the total. It excludes queue and startup.
For comparable stage times on both revisions, timestamp arrival of the
start marker, Blood command, first suite and `real` line with a monotonic
clock. Output delivery and rounding can affect the splits. Concurrent
work counts once in elapsed time.

## Focused check

In separate disposable guests, `/usr/bin/time -p make test/profile` took
48.46 s on the baseline and 40.59 s with the initial driver reuse prototype.
Both include the app build. The prototype preceded the packaging overlap
and final driver filename encoding. These focused runs are excluded from
the full-suite comparison.

## Where the time went

| Slowest suites | Baseline median (s) | Candidate run (s) |
| --- | ---: | ---: |
| Session | 58.83 | 43.94 |
| Clear data | 38.90 | 35.88 |
| Profile | 35.31 | 27.17 |

Session launches Vein 18 times and profile launches it 13 times. Rebuilding
the session driver took 0.68 s in a guest probe. Precompiling the common
header and runner object took 0.50 s once, then building that driver took
0.12 s. The runner now builds each driver once per invocation in a new
temporary directory. Every launch still gets its own signed copy of the app
and pass marker. Relaunch checks keep their intended disposable profile.

Packaging took a median 15.82 s before the change. It uses a separate
checkout and reads the finished app. In the candidate it took 17.89 s
alongside the 24.01 s bookmarks suite. The runner waits for both results.

A separate experiment (`b596fea`) ran uncached Blood checks alongside the
app build in a second source copy with its own compiler cache. It passed
in 308.20 s. Blood took 20.44 s and the build took 13.46 s. A single
0.86 s difference is within the variation in the baseline runs, so the
candidate keeps these two steps serial.

To investigate the remaining 31.88 s, measure launch, WebKit readiness,
sheet transitions and shutdown separately in the three slowest suites.
Keep the relaunch checks and the time WebKit needs to persist changes.
