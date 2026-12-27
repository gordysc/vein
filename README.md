<img src="assets/icons/vein-macos.png" alt="vein app icon" width="128" height="128" />

# vein

A web browser for Apple silicon Macs running macOS 15 or later. Vein uses
[Blood](https://blood-lang.org/) for application logic and the Mac's
built-in WebKit to display pages.

## Quick start

**V1 is in development.** There is no public V1 download yet. The
[V1 quick start](docs/quick-start.md) previews installation, opening a page
and choosing Vein as your default browser.

- [Browsing and shortcuts](docs/quick-start.md#browsing-and-shortcuts)
  and the [keyboard and VoiceOver walkthrough](docs/keyboard.md)
- [Known limits](docs/quick-start.md#known-limits)
- [What Vein stores](docs/quick-start.md#what-vein-stores) and
  [how to clear data](docs/quick-start.md#clear-browsing-data)
- [Upgrades](docs/quick-start.md#upgrade-vein) and
  [troubleshooting](docs/quick-start.md#troubleshooting)
- [Packaging, installation and removal](docs/packaging.md)

For development, [build and run from source](#build-and-run) and read the
[contribution guide](CONTRIBUTING.md).

## Build and run

Use an Apple silicon Mac running macOS 15 or later. Install Xcode with the
macOS SDK and make sure `blood`, `clang` and `make` are on your PATH. The
project pins Blood 0.0.25. The build was tested on macOS 27.3 with Blood
0.0.25, Xcode 27.3 (Apple Clang 21.0.0) and GNU Make 3.81.

The app and its desktop tests open windows. Use a disposable macOS desktop
in an isolated local VM with Python 3 for the test fixtures. From the root
of a clean checkout in the VM, run these commands in order.

```sh
make build
make run
make test
```

`make build` creates `build/Vein.app` and signs it locally with an ad hoc
signature. It uses the system AppKit and WebKit frameworks and needs no
developer account or external packages.

`make run` builds and runs `build/Vein.app/Contents/MacOS/Vein` in the
terminal. Vein opens a window on its offline start page. Press Command-L
to focus the address bar. Close the last window to quit.

`make test` builds the app, runs the Blood tests and checks the app bundle
and browser features. A failed assertion or script stops the command with
a nonzero exit status. Before merging, follow the
[local test instructions](docs/ci.md#before-merging) for the exact tree
that would land on `main`.

Build output stays in the ignored `build/` directory. Blood caches compiler
data under `$XDG_CACHE_HOME/blood`, which defaults to `~/.cache/blood`.

## Extend the app

- Put application logic in root-level `.blood` files in `namespace vein`.
  Add Blood `test` blocks inline or in a sibling `*_tests.blood` file.
- `main.blood` calls `uint8_t vein_run(void)` in `native/App.m` and returns
  its exit status. List each new Objective-C source under `c_sources` in
  `package.blood`. All compile with ARC. Use `vein_` names for C symbols and
  `@export("vein_name")` to call a Blood function from Objective-C.
- Add integration tests as `tests/*.sh`. Make runs each with `/bin/bash`
  from the repository root and passes the relative executable path as `$1`.
  Use disposable data and return a nonzero status on failure.

## License

[MIT](LICENSE)
