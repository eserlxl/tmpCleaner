# Development

How to test, lint, mutation-check and publish tmpCleaner from a checkout.

The gate commands are listed in the README under [Development](../README.md#development).
Optional checks in a disposable systemd container, for the source install and
for the AUR package, are in [Container qualification](qualification.md).

## Tests

`make test` runs the rules against a scratch directory (no root needed), including a file
held open and a directory used by a background process.

`make check-package` runs hermetic smoke checks for the AUR package check().

### Optional tools

The suite skips some checks when a tool is missing, and can still pass.
Before you trust a passing run, search its output for lines that start with `SKIP`.
Each line names the skipped check and the reason.

| Tool | Checks it unlocks |
|------|-------------------|
| `python3` | Sockets in the host namespace, holders of a shared socket, and a multi-threaded process with its own `TMPDIR`. The mapped-file check uses `python3` too, but can use the system `libm` instead when `/tmp` permits execution. |
| C compiler, as `cc` | Files and directories held only by a worker thread. |
| `unshare -rm` (unprivileged user namespaces) | Bind mounts, mount points in other namespaces, overlay layers, `/tmp` on an overlay, mounted image files, lazy unmounts, chrooted processes, nested mounts, directory aging on `strictatime` mounts, and cleaning a full `/tmp`. |
| `python3` with `unshare -rmn` | Sockets of chrooted processes. |
| `python3` 3.12 or later (`os.unshare`) with `unshare -rmn` and `unshare -rn` | Sockets in other network namespaces, and a listener whose process changes its network namespace. |
| `unshare -rmpf` with a private `/proc` | PID namespaces and `hidepid=` mounts that hide processes from a run. |
| `setpriv` | Loss of search permission during a run, needed only when the suite runs with root's file-access capabilities. Also the process views of a run without `CAP_SYS_PTRACE`. |
| `systemd-analyze` | Verification of the generated `tmpcleaner.service`. |
| `systemd-tmpfiles` 262 or later | Attribution, counts and suggestions for `r` and `R` rules, and `X` rules that inherit their age from an owning rule. |

A `SKIP` line can also come from the host itself:

- The suite runs as root, who can read files and directories that the checks make unreadable.
- `/tmp` does not permit execution.
- A tmpfs cannot be mounted over `/tmp` in a user namespace.
- The kernel does not report `scm_fds` in `fdinfo`.
- The kernel exempts the user's group from `hidepid=`, as it does for root on the host.
- The kernel cannot mount `/proc` with `hidepid=ptraceable`.
- The kernel refuses an overlay mount in a user namespace, or its options `lowerdir+=` and `datadir+=`.
- A user namespace cannot be created inside another one.
- The suite runs inside a user namespace where `systemd-tmpfiles` rejects the path from `/` to `/tmp` as unsafe.

The suite stops at once when it runs as PID 1, as in a container without an init process, or when `/proc` hides processes from the user who runs it (`hidepid=`), because its scans would warn or refuse.

### Another shell

The scripts declare `/bin/sh`, which is a different shell on each distribution.
To run the suite with another shell, put a link named `sh` first in `PATH`:

```sh
( d=$(mktemp -d) && trap 'rm -r "$d"' EXIT && ln -s /path/to/busybox "$d/sh" && env PATH="$d:$PATH" "$d/sh" tests/test.sh )
```

The command returns the exit status of the suite and removes its directory.
It starts the link itself, so a wrong path is an error and not a run with the system shell.
For dash, put its path in place of the one of busybox.
Files that start through `#!/bin/sh` and the recipes of `make` still use the system shell.

The suite was run with busybox ash.
It shares its origin with dash, but the two differ: busybox ash has a builtin `sleep`, for example, and dash does not.
A pass with one of them does not prove the other.

## Lint

`make lint` runs shellcheck (0.10 or later) at warning level, skipping dataflow analysis for the large `tests/test.sh` to keep memory low.

## Mutation checks

`make mutate` runs the optional guard-mutation suite via `tests/test-mutations.sh` against a disposable copy, running the suite once per case.
A full suite run takes about 11 minutes on a quiet host; a killed case ends sooner, shortly after its expected `FAIL:` line.
It is optional before a release.
The mandatory gate before every push or release is `sh tests/test.sh && make lint`.
Two packaging checks run before a release only: `aurgen test` checks the recipe but does not build the package, and `aurgen --build-only local` builds it and installs nothing.

`make mutate JOBS=N`, or `sh tests/test-mutations.sh -j N [NAME...]`, runs N cases at once, each in its own copy of the tree. `N` is a whole number from 1 to 9999; `-j` must be the first argument.
The default is one job: a job keeps about one processor busy, the host may be shared, and full suites that run side by side on one `/tmp` have not been compared with a serial run yet.
By estimate, not measurement, a case takes about 5 minutes on average, so 700 cases take about 60 hours in one job and 15 hours in four.
Use fewer jobs on a busy host: checks that wait for a background process give up after about 10 seconds, which shows as an `ERROR` case. Repeat such a case alone, by name.
The driver judges and counts the cases in the same way for any number of jobs, so apart from these effects of load and a shared `/tmp` the verdicts and the exit status should be the same; the lines appear in the order in which the cases end.

### Fast run

`make mutate-fast`, or `python3 tests/mutate-fast.py [-j N] [NAME...]`, checks the same cases in much less time: 1,009 cases took 76 minutes with 6 jobs on a busy host.
For each case it runs only the parts of the suite that can print the expected `FAIL:` line, in a sandbox with its own `/tmp`. A verdict counts only when the same short suite passes on the unchanged program.
It needs Python 3.9 or later, `bwrap`, and a user systemd manager, which limits every run to 10 minutes and 1200 MB of memory. The default is four jobs.
The first line names the directory with the logs. `--out DIR` chooses it, and `--resume` with the same `DIR` continues an interrupted run of an unchanged tree.

The verdicts of `tests/test-mutations.sh` decide. When the fast run does not report `KILLED`, look again:

- `FULL`: there is no short suite for the case, or it fails on the unchanged program.
- `SURVIVED`: the suite may skip this check in the sandbox. Repeat the case with `--host`, which runs it without the sandbox.
- `ERROR`: the short suite failed without the expected line. Its log shows why.

Run `sh tests/test-mutations.sh NAME` for every case that is still not killed. Version 2.0.0 needed this for 10 of the 1,009 cases, and `--host` for 19.

### Adding a guard mutant

Each case in the `cases()` table of `tests/test-mutations.sh` is one line of four tab-separated, non-empty fields: a case name, the text to replace in `tmpcleaner`, its replacement, and the expected failure text. The text to replace must occur in `tmpcleaner` exactly once; the driver reports an anchor that matches zero or several times as an `ERROR`, and `tests/test.sh` checks every anchor against the current `tmpcleaner` so a refactor cannot silently break a case. The driver first runs the suite once on an unchanged copy, unless no selected case has a matching anchor, then once per mutant. A mutant counts as killed only when the suite exits non-zero and a line that starts with `FAIL: ` contains the expected text, matched as a fixed string (`grep -F`), so copy it from a `FAIL:` line the suite prints for that guard; a failing suite that shows the text on no `FAIL:` line is an `ERROR`, and its line ends with the first `FAIL:` line of that suite, or with the last line of output when there is none. Once that `FAIL:` line appears, the driver gives the suite about two seconds to end by itself, then ends it with `TERM` so that its cleanup still runs. Expected text on any other kind of line does not end the suite early. The suite stops at checkpoints after a failing section, so an earlier check may kill the mutant first and the guard's own test never runs; use a `FAIL:` line that the mutant actually produces. The disposable copy holds only git-tracked files: `git add` any new fixture or test file before running the driver. To run selected cases alone, name them: `sh tests/test-mutations.sh NAME...`.

## Version and changelog

`VERSION` in `tmpcleaner` and [CHANGELOG.md](../CHANGELOG.md) must agree, or `make check-package` fails, and with it the suite and the package build.
`NUMBER` below is the first version heading under `[Unreleased]`:

| `[Unreleased]` | `VERSION` |
|----------------|-----------|
| Has at least one list entry | `NUMBER+dev` |
| Has no list entry, as on a release commit | `NUMBER` |

A commit that changes something users can notice adds its line to `[Unreleased]` in the same commit.
The first such commit after a release also adds `+dev` to `VERSION`.
A change to what is deleted or kept, to which runs stop, or to what users must do goes into the upgrade notes at the top of `[Unreleased]`.

## AUR package

The recipe needs `aurgen` 2.0.0 or later. From a checkout of this repository, `aurgen local` builds and installs a local test package. `aurgen aur` writes the release recipe, with the version taken from the git tag `v<version>`.

To release a version and publish the AUR package:

1. Edit `aur/aurgen.install.yaml` if the recipe changes.
2. Set `VERSION` in `tmpcleaner` to the plain new number, without `+dev`.
3. In `CHANGELOG.md`, rename `[Unreleased]` to `[NUMBER] - YYYY-MM-DD` and add a new, empty `## [Unreleased]` above it.
4. Run the gate, `sh tests/test.sh && make lint`, build the package with `aurgen --build-only local`, and commit.
5. Tag the commit `vNUMBER`.
6. Compare the tag with the program: `sh tmpcleaner --version` must print the number of the tag. No test compares them, because the source archive has no git data.
7. Run `aurgen aur`, then `aurgen test`. Optionally install the package with `aurgen local`.
8. Publish with `aurgen aur-deploy`.
