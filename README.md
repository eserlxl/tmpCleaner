# tmpCleaner

[![License: GPL v3+](https://img.shields.io/badge/License-GPLv3%2B-blue.svg)](LICENSE)
[![AUR](https://img.shields.io/aur/version/linux-tmpcleaner)](https://aur.archlinux.org/packages/linux-tmpcleaner)

Deletes entries under `/tmp` that are older than 12 hours. Runs as a systemd
timer: 5 minutes after boot, then every 15 minutes.

The deletion itself is done by `systemd-tmpfiles --clean` with its own rule
file (`tmpcleaner.conf`), the same code your distribution already uses for
`/tmp`. A small wrapper (`tmpcleaner`) adds one thing it lacks: protection for
files that running programs still use.

## Contents

- [Quick start](#quick-start)
- [Install](#install)
- [What gets deleted](#what-gets-deleted)
- [Keeping files](#keeping-files)
- [Documentation](#documentation)
- [Development](#development)
- [License](#license)

## Quick start

The first preview shows what cleanup would remove. In the editor, remove
suggestions for paths you want cleaned. The commands then preview the edited
rules and start the timer if that preview succeeds. Cleanup can begin immediately.
Read stderr as well: entries that need a manual follow-up get no rule in the
editor (see [Keeping files](#keeping-files)).

```sh
sudo tmpcleaner --dry-run && (
  keep_conf=/etc/tmpcleaner/tmpcleaner.conf.d/50-keep.conf
  keep_tmp=$(mktemp) || exit 1
  trap 'rm -f -- "$keep_tmp"' EXIT
  trap 'exit 1' HUP INT TERM
  sudo tmpcleaner --suggest-exclusions > "$keep_tmp" &&
    sudo tee -a "$keep_conf" < "$keep_tmp" > /dev/null &&
    sudoedit "$keep_conf" &&
    sudo tmpcleaner --dry-run &&
    sudo systemctl enable --now tmpcleaner.timer
)
```

Confirm that the configuration validates and the timer is enabled and
scheduled (without root), check a single path, or read the summary from each run.

```sh
tmpcleaner --status
sudo tmpcleaner --check /tmp/my-job/file
journalctl -u tmpcleaner.service
```

Every option is in the [command-line reference](docs/cli-reference.md).

## Install

On Arch Linux, install the [`linux-tmpcleaner`](https://aur.archlinux.org/packages/linux-tmpcleaner)
AUR package (`yay -S linux-tmpcleaner` or `paru -S linux-tmpcleaner`). The
timer is **not** enabled automatically: preview with `sudo tmpcleaner --dry-run`,
keep what you need with `--suggest-exclusions`, then enable it as in the quick
start.

From a checkout, keep the shipped `tmpcleaner.conf` unedited, install (`make install`
reloads systemd without enabling the timer), review the suggested exclusions under
`/etc/tmpcleaner/tmpcleaner.conf.d/`, preview the installed configuration, and
enable the timer when ready (or run `sudo make preview` beforehand to save a
preview to `preview.txt`):

```sh
sudo make install && (
  keep_conf=/etc/tmpcleaner/tmpcleaner.conf.d/50-keep.conf
  keep_tmp=$(mktemp) || exit 1
  trap 'rm -f -- "$keep_tmp"' EXIT
  trap 'exit 1' HUP INT TERM
  sudo /usr/local/bin/tmpcleaner --suggest-exclusions > "$keep_tmp" &&
    sudo tee -a "$keep_conf" < "$keep_tmp" > /dev/null &&
    sudoedit "$keep_conf" &&
    sudo /usr/local/bin/tmpcleaner --dry-run &&
    sudo systemctl enable --now tmpcleaner.timer
)
```

To enable the timer during installation (the previous default), run
`sudo make install-conf` and add any exclusions under `/etc/tmpcleaner/` first,
then run `sudo make install ENABLE_TIMER=1`. Value `0` (default `0`) does not stop
an already running timer.

Linux with systemd >= 249 (>= 256 for `--check-config`,
`--print-missing-exclusions=new|pacnew` and the previews:
`--dry-run`, also run by `TMPCLEANER_PREVIEW=1`, `TMPCLEANER_PREVIEW=summary`
and `make preview`, `--check`, `--check0`, `--print-removable0` and
`--suggest-exclusions`; >= 255 for `--with-sources`)
and GNU coreutils >= 8.32 are required. `--status --max-run-age=DURATION`
requires systemd >= 251 for `systemctl --timestamp=unix`.
Requirements, Makefile variables, migrating from a source install to the
package, and uninstalling are in
[docs/installation.md](docs/installation.md).

> [!WARNING]
> `sudo make uninstall` keeps `tmpcleaner.conf`, its `.new` copy,
> and the `tmpcleaner.conf.d` drop-ins by default (`KEEP_CONFIG=1`); passing
> `KEEP_CONFIG=0` (the previous default) removes them and deletes the local
> exclusions.

## What gets deleted

A file is removed only when its access, status-change and modification times
are **all** older than 12 hours. An empty directory's status-change and
modification times must both be that old. In either case, birth time also
counts when the filesystem reports it. Only `/tmp` is touched. `/var/tmp`
keeps the distribution's defaults.

> [!WARNING]
> **Preview first.** On a machine that keeps work in `/tmp` (build trees,
> snapshots, long-lived tool sessions), the first run can remove a lot. Files
> in use are protected only by a `/proc` snapshot taken just before each run,
> so long-lived work that is not always open belongs in the exclusion list.

Running executables, open and memory-mapped files, everything under a running
process's current or root directory, live Unix sockets, X11/ICE sockets,
`PrivateTmp` dirs, Kerberos caches, and other mounts below `/tmp` are never
deleted; the full rules are in [docs/what-gets-deleted.md](docs/what-gets-deleted.md).

## Keeping files

Add an `x` rule to `/etc/tmpcleaner/tmpcleaner.conf` (format: `man tmpfiles.d`)
for anything that must survive even while no program uses it:

```text
x /tmp/my-long-job-*
```

`sudo tmpcleaner --suggest-exclusions` prints ready-to-paste `x` rules on
stdout for the verified entries the next run would remove, as in the quick
start. Some entries get no rule and are reported on stderr instead:

- A target that an aged `r` or `R` rule removes directly cannot be kept by an
  `x` rule. Stderr names that cleanup rule, and
  `sudo tmpcleaner --print-rules --with-sources` shows the file to edit.
- A preview line that cannot be verified (the entry changed during the
  preview, the line was cut short, or a filename with a line break could have
  forged it) is skipped with a warning. Re-run `--dry-run` before enabling the
  timer.

A directory the preview announces stays if it still holds a kept entry, so it
gets no rule either. See [docs/cli-reference.md](docs/cli-reference.md#options).
A `*.conf` file in `/etc/tmpcleaner/tmpcleaner.conf.d/` works the same and
survives package upgrades (see [docs/configuration.md](docs/configuration.md)).
Without root, a job can instead create a regular `.tmpcleaner-keep` file in its
`/tmp/<dir>` or `/tmp/<dir>/<subdir>` directory and remove it when done
(`TMPCLEANER_MARKER_DEPTH` allows deeper job directories; see
[docs/configuration.md](docs/configuration.md#mark-deeper-job-directories)).

> [!WARNING]
> Exclusions, `.tmpcleaner-keep` markers and in-use protection apply only to
> tmpCleaner's runs. The distribution's own `systemd-tmpfiles-clean.timer` still
> removes `/tmp` entries older than its own age (10 days on Arch), kept ones
> included. `/tmp` is not long-term storage: keep data that must last longer
> elsewhere.

Age overrides, the opt-in pressure mode (a different age when `/tmp` is nearly
full, which replaces **finite durations on `d` and `D` rules, so recent
temporary work can be deleted sooner**; `infinity` and other rule types keep
their own ages), and the other service settings are in
[docs/configuration.md](docs/configuration.md).

## Documentation

**User guides**

| Document | Contents |
|----------|----------|
| [docs/installation.md](docs/installation.md) | Requirements, AUR and source installs, Makefile variables and targets, uninstalling |
| [docs/what-gets-deleted.md](docs/what-gets-deleted.md) | Age rules for files and directories, and everything that is never deleted |
| [docs/configuration.md](docs/configuration.md) | Exclusion list, environment variables, age override, pressure mode, removal listing |
| [docs/cli-reference.md](docs/cli-reference.md) | Every option, `--check` verdicts and reasons, exit statuses |
| [docs/status-and-logs.md](docs/status-and-logs.md) | Timer status, run summaries, Prometheus metrics, scratch space, interval |

**Maintainer docs**

| Document | Contents |
|----------|----------|
| [docs/installation.md](docs/installation.md#makefile-variables-and-targets) | AURGen packaging flow and the `lint` target |
| [docs/qualification.md](docs/qualification.md) | Optional disposable systemd container qualification (`tests/qualify-container.sh`) |
| [aur/aurgen.install.yaml](aur/aurgen.install.yaml) | AUR package recipe |
| [tests/test.sh](tests/test.sh) | Test suite run by `make test` |
| [tests/check-package.sh](tests/check-package.sh) | Hermetic smoke checks run by `make check-package` in the AUR package's check() |
| [tests/test-mutations.sh](tests/test-mutations.sh) | Guard-mutation driver run by `make mutate`; see [Adding a guard mutant](docs/installation.md#adding-a-guard-mutant) |
| [tests/qualify-package.sh](tests/qualify-package.sh) | Optional AUR package lifecycle qualification; see [docs/qualification.md](docs/qualification.md) |

## Development

The local gate runs before every push or release:

```sh
make lint            # shellcheck at warning level
make test
aurgen test          # dry-runs every AURGen mode
```

Publishing: edit `aur/aurgen.install.yaml`, tag the release, run `aurgen aur`, test with `aurgen local` or `aurgen test`, and publish with `aurgen aur-deploy`.

`make test` runs the rules against a scratch directory (no root needed), including a file
held open and a directory used by a background process.

`make mutate` runs the guard mutants against a disposable copy (about 6 minutes per case),
is optional before a release, and the mandatory gate stays `sh tests/test.sh && make lint`.

## License

tmpCleaner is free software: you can redistribute it and/or modify it under the
terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version. See [LICENSE](LICENSE).
