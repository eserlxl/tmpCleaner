# Development

How to test, lint, mutation-check and publish tmpCleaner from a checkout.

The gate commands are listed in the README under [Development](../README.md#development).
Optional checks in a disposable systemd container, for the source install and
for the AUR package, are in [Container qualification](qualification.md).

## Tests

`make test` runs the rules against a scratch directory (no root needed), including a file
held open and a directory used by a background process.

`make check-package` runs hermetic smoke checks for the AUR package check().

## Lint

`make lint` runs shellcheck (0.10 or later) at warning level, skipping dataflow analysis for the large `tests/test.sh` to keep memory low.

## Mutation checks

`make mutate` runs the optional guard-mutation suite via `tests/test-mutations.sh` against a disposable copy, running the full suite once per case (about 6 minutes per case).
It is optional before a release. The mandatory gate is `sh tests/test.sh && make lint`.

### Adding a guard mutant

Each case in the `cases()` table of `tests/test-mutations.sh` is one line of four tab-separated, non-empty fields: a case name, the text to replace in `tmpcleaner`, its replacement, and the expected failure text. The text to replace must occur in `tmpcleaner` exactly once; the driver reports an anchor that matches zero or several times as an `ERROR`, and `tests/test.sh` checks every anchor against the current `tmpcleaner` so a refactor cannot silently break a case. The driver first runs the suite once on an unchanged copy, then once per mutant. A mutant counts as killed only when the suite exits non-zero and its output contains the expected text, matched as a fixed string (`grep -F`), so copy it from a `FAIL:` line the suite prints for that guard. The suite stops at checkpoints after a failing section, so an earlier check may kill the mutant first and the guard's own test never runs; use a `FAIL:` line that the mutant actually produces. The disposable copy holds only git-tracked files: `git add` any new fixture or test file before running the driver. To run selected cases alone, name them: `sh tests/test-mutations.sh NAME...`.

## AUR package

From a checkout of this repository, `aurgen local` builds and installs a local test package. `aurgen aur` writes the release recipe, with the version taken from the git tag `v<version>`.

To publish the AUR package, edit `aur/aurgen.install.yaml`, tag the release, run `aurgen aur`, test with `aurgen local` or `aurgen test`, and publish with `aurgen aur-deploy`.
