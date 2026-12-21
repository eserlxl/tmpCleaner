# Installation

Requirements, AUR and source installs, Makefile variables, and uninstalling.

## Requirements

Linux with systemd (`systemd-tmpfiles`: systemd >= 249 for the service, >= 256 for `--check-config`, `--print-missing-exclusions=new|pacnew` and the previews: `--dry-run` (also run by `TMPCLEANER_PREVIEW=1`, `TMPCLEANER_PREVIEW=summary` and `make preview`), `--check`, `--check0`, `--print-removable0` and `--suggest-exclusions`; >= 255 for `--with-sources`; `tmpcleaner --status` reports the backend version).
`--status --max-run-age=DURATION` requires systemd >= 251 for `systemctl --timestamp=unix`.
GNU coreutils >= 8.32, GNU findutils, gawk, grep, sed, and util-linux (`flock`, `mount`, `unshare`). diffutils is optional for a source install: only the merge notice's diff output needs it.

## Install

### Arch Linux (AUR)

Install with an AUR helper (`yay -S linux-tmpcleaner` or `paru -S linux-tmpcleaner`), or build manually:

```sh
git clone https://aur.archlinux.org/linux-tmpcleaner.git && cd linux-tmpcleaner && makepkg -si
```

From a checkout of this repository, `aurgen local` builds and installs a local test package. `aurgen aur` writes the release recipe, with the version taken from the git tag `v<version>`.

It conflicts with the unrelated AUR package `tmpcleaner`, which installs a command of the same name.
The package installs `/usr/bin/tmpcleaner`, the systemd units in `/usr/lib/systemd/system`, `/etc/tmpcleaner/tmpcleaner.conf` (tracked by pacman as a backup file so local edits survive upgrades and new defaults arrive as `.pacnew`), and the drop-in directory `/etc/tmpcleaner/tmpcleaner.conf.d`. The timer is **not** enabled automatically.
The package depends on systemd >= 256, so every mode works.

Before merging a `.pacnew` copy, run `tmpcleaner --check-config --review-defaults=pacnew`.
It validates the pending defaults with the live drop-ins and points to any
missing unaged `x` declarations in the live main file.
The package prints that review command after an install or upgrade while
`/etc/tmpcleaner/tmpcleaner.conf.pacnew` exists.
Use `tmpcleaner --print-missing-exclusions=pacnew` to export those rules to a
staging file, then review it as a drop-in before merging the new defaults.
See [Merge new defaults after an upgrade](configuration.md#merge-new-defaults-after-an-upgrade)
for all the steps, including how to clear the `--status` warning.

You can adjust `/etc/tmpcleaner/tmpcleaner.conf` before the first preview.
After generation succeeds, the commands append the suggested rules to
`50-keep.conf` and open it in `sudoedit`. Remove suggestions for paths you
want cleaned. The timer starts if the preview of the edited rules succeeds.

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

On a running system the first cleanup starts as soon as the timer is enabled (the 5-minute boot delay has already passed), so put your exclusions in place before enabling it.

To confirm the installation afterwards, run `tmpcleaner --status` (no root
needed). It exits `0` once the effective configuration and `TMPCLEANER_*`
settings (including `tmpcleaner.service`'s `Environment=`, such as a custom
`CONFDIR`) validate and the last service run did not fail, and reports whether
the timer is enabled and scheduled, which unit file and command the service
runs, and whether `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary` keeps
it rehearsing; see
[Status and logs](status-and-logs.md).

For Ansible, CI, or monitoring, run `tmpcleaner --status --require-ready`
after enabling the timer. Exit `0` confirms a valid configuration, an active,
scheduled timer and a loaded service with rehearsal off, no failed last run
and no warnings. Add `--env-file=FILE` if the service reads an `EnvironmentFile=`
and `--json` if the caller needs a structured report.

#### Migrating from a source install

The default source install puts the wrapper at `/usr/local/bin/tmpcleaner`
and both `tmpcleaner.service` and `tmpcleaner.timer` in `/etc/systemd/system`.
Systemd loads those units ahead of the packaged ones. The local wrapper
shadows `/usr/bin/tmpcleaner` when `/usr/local/bin` comes first on `PATH`.
`tmpcleaner --status` names shadowed `tmpcleaner.service` and `tmpcleaner.timer`
unit files as well as shadowed `tmpcleaner` commands in `warning:` lines.
If all three paths are still the unmodified regular files you installed, you can
run `sudo make uninstall KEEP_CONFIG=1` from that checkout before installing
the package. The uninstall target removes all three paths. Passing
`KEEP_CONFIG=1` explicitly keeps `/etc/tmpcleaner/tmpcleaner.conf`, its
`.new` copy and the `/etc/tmpcleaner/tmpcleaner.conf.d/` drop-ins even
with older checkouts. Uninstall removes the `.default` comparison copy.
Pacman keeps the existing configuration and supplies new defaults as `.pacnew`.

If you have a mask or an administrator override, install the package with it
in place. On install and upgrade, the hook prints a removal command for each
regular file that matches the default source install. It compares the wrapper
and timer with the packaged copies and checks the entire service unit,
allowing for its source `ExecStart` path. A unit linked to `/dev/null` or an
empty unit file keeps the unit masked. Other symlinks and locally edited
files stay in place. For a different source version or a custom install,
compare the files with your original checkout to establish their origin.
The hook also prints a separate removal command for
`/etc/tmpcleaner/tmpcleaner.conf.default` when it is a regular file, even if
none of the three paths remain. The package does not use this comparison copy.

Before using a removal command, confirm you want to retire that copy. Keep
`/usr/local/bin/tmpcleaner` if a local unit still calls it. Record the timer's
enabled and active states. If replacing an enabled source timer, run
`sudo systemctl disable tmpcleaner.timer` to remove its old enablement link.
Stop any active timer and service that use the source files, in that order.
Once both have stopped, remove the confirmed copies and run
`sudo systemctl daemon-reload`. Restore the previous enabled and active
states of the timer you migrated.

### From source

**Preview first.** On a machine that keeps work in `/tmp` (build trees,
snapshots, long-lived tool sessions), the first run can remove a lot. Save a
preview of what would go to `preview.txt`, without deleting:

```sh
sudo make preview
```

The report is private (mode `0600`) and is owned by root when made with `sudo`.
Read it with `sudo less preview.txt`.

Add any needed exclusions under `/etc/tmpcleaner/tmpcleaner.conf.d/` or in `/etc/tmpcleaner/tmpcleaner.conf` *after* installing rather than editing `tmpcleaner.conf` in the source checkout (`make install` copies `tmpcleaner.conf` to both `/etc/tmpcleaner/tmpcleaner.conf` and `/etc/tmpcleaner/tmpcleaner.conf.default`, creates `/etc/tmpcleaner/tmpcleaner.conf.d`, installs the wrapper to `/usr/local/bin/tmpcleaner`, installs the units, and reloads systemd without enabling the timer; keeping checkout `tmpcleaner.conf` unedited lets future upgrades detect local changes against `.default`; see [Configuration](configuration.md)), preview the installed configuration, and enable the timer when ready:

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

In `sudoedit`, remove suggestions for paths you want cleaned. As with the package, the first cleanup starts as soon as the timer is enabled on a running system.

To enable and start the timer during installation, install the default config first with `sudo make install-conf`, add any needed exclusions as drop-ins under `/etc/tmpcleaner/tmpcleaner.conf.d/`, and then pass `ENABLE_TIMER=1` (editing `/etc/tmpcleaner/tmpcleaner.conf` directly between those commands still preserves changes, but triggers a `.new` notice on `install`):

```sh
sudo make install-conf
# add any exclusions under /etc/tmpcleaner/tmpcleaner.conf.d/
sudo make install ENABLE_TIMER=1
```

`ENABLE_TIMER` accepts only `0` or `1` (default `0`). Value `0` still reloads
systemd after installation but does not stop an already running timer; value `1`
also runs `systemctl enable --now tmpcleaner.timer`.
Staged installs skip all service actions with either value.

`make install` checks the destination paths and generates the service unit before updating the configuration. Run `sudo make install-conf` to update the configuration alone.

On reinstall, both targets replace `/etc/tmpcleaner/tmpcleaner.conf` if it matches the shipped file or the saved `tmpcleaner.conf.default`. Otherwise they keep the live policy and write the new defaults to `tmpcleaner.conf.new` for merging. This also preserves local edits on installations that predate `.default`.

When either target writes a `.new` copy, it prints a notice and the command that
reviews the copy. Run that command before merging. It is
`tmpcleaner --check-config --review-defaults=new` with the full path of the
installed program. If you installed with a custom `CONFDIR`, it also sets
`TMPCLEANER_CONF` to the live configuration path. Set that variable yourself for
other `tmpcleaner` commands. The review checks the pending file with the live drop-ins
and reports missing unaged `x` declarations without editing either file.
Use `tmpcleaner --print-missing-exclusions=new` to export the missing rules to a
staging file, then review it as a drop-in before merging the new defaults.
See [Merge new defaults after an upgrade](configuration.md#merge-new-defaults-after-an-upgrade)
for all the steps, including how to clear the `--status` warning.

The installer finishes writing the new policy and its `.default` copy to temporary files in the configuration directory before renaming either into place. A timer firing during an upgrade reads either the complete previous policy or the complete new one. An interrupted copy or failed unit generation leaves the previous exclusions in place.

#### Makefile variables and targets

Variables: `PREFIX=/usr/local`, `BINDIR=$(PREFIX)/bin`, `CONFDIR=/etc/tmpcleaner`, `UNITDIR=/etc/systemd/system`, `ENABLE_TIMER=0`, `KEEP_CONFIG=1`, and `DESTDIR=` (staged install; skips `systemctl` calls when non-empty). `install` rewrites `ExecStart=` in the installed service to `$(BINDIR)/tmpcleaner`. The wrapper's built-in default config is `/etc/tmpcleaner/tmpcleaner.conf`; with a different `CONFDIR`, `install` also adds `Environment="TMPCLEANER_CONF=$(CONFDIR)/tmpcleaner.conf"` to the installed service. `CONFDIR` must be absolute; quotes, backslashes, control bytes and `%` are escaped for systemd.

Quote shell arguments when setting paths containing spaces or punctuation.
Source-install paths cannot contain newlines. `BINDIR` must be absolute and
cannot contain quotes, backslashes or control bytes, which systemd rejects in
executable paths; installation refuses these before copying the binary or units.
Spaces, percent signs and literal dollar signs are supported. GNU make requires
literal dollars in command-line variable values to be doubled, for example
`make install 'BINDIR=/opt/my $$tools/bin'` installs under `/opt/my $tools/bin`.

Targets: `preview` (dry-run of the checkout's `./tmpcleaner.conf` and `./tmpcleaner.conf.d` to `preview.txt`; after `sudo make preview`, open the report with `sudo less preview.txt`; the preview never reads `/etc/tmpcleaner`, so after installing use `sudo tmpcleaner --dry-run`), `install`, `install-conf`, `uninstall`, `test`, `check-package` (hermetic smoke checks for the AUR package check());
`lint` runs shellcheck (0.10 or later) at warning level, skipping dataflow analysis for the large `tests/test.sh` to keep memory low, and `mutate` runs the optional guard-mutation suite via `tests/test-mutations.sh` against a disposable copy, running the full suite once per case. To publish the AUR package, edit `aur/aurgen.install.yaml`, tag the release, run `aurgen aur`, test with `aurgen local` or `aurgen test`, and publish with `aurgen aur-deploy`.

#### Adding a guard mutant

Each case in the `cases()` table of `tests/test-mutations.sh` is one line of four tab-separated, non-empty fields: a case name, the text to replace in `tmpcleaner`, its replacement, and the expected failure text. The text to replace must occur in `tmpcleaner` exactly once; the driver reports an anchor that matches zero or several times as an `ERROR`, and `tests/test.sh` checks every anchor against the current `tmpcleaner` so a refactor cannot silently break a case. The driver first runs the suite once on an unchanged copy, then once per mutant. A mutant counts as killed only when the suite exits non-zero and its output contains the expected text, matched as a fixed string (`grep -F`), so copy it from a `FAIL:` line the suite prints for that guard. The suite stops at checkpoints after a failing section, so an earlier check may kill the mutant first and the guard's own test never runs; use a `FAIL:` line that the mutant actually produces. The disposable copy holds only git-tracked files: `git add` any new fixture or test file before running the driver. To run selected cases alone, name them: `sh tests/test-mutations.sh NAME...`.

## Uninstall

### Arch Linux (AUR)

```sh
sudo systemctl disable tmpcleaner.timer &&
  sudo systemctl stop tmpcleaner.timer &&
  sudo systemctl stop tmpcleaner.service &&
  sudo pacman -R linux-tmpcleaner
```

Pacman preserves an edited `/etc/tmpcleaner/tmpcleaner.conf` as `/etc/tmpcleaner/tmpcleaner.conf.pacsave`.

### From source

```sh
sudo make uninstall
```

A live uninstall disables and stops `tmpcleaner.timer`, then stops `tmpcleaner.service`.
It waits for both units to be inactive or absent before removing the unit files, binary
or configuration. If systemd fails to disable or stop a present unit, or cannot confirm
its state, uninstall exits with the files in place.

By default (`KEEP_CONFIG=1`), `make uninstall` keeps `tmpcleaner.conf`, its `.new`
copy, and the `tmpcleaner.conf.d` drop-ins (the local exclusions).
Uninstall always removes the `.default` comparison copy, so a later `make install`
over an edited config writes a `.new` once, even if the shipped defaults are unchanged.

To remove the configuration as well, pass `KEEP_CONFIG=0`:

```sh
sudo make uninstall KEEP_CONFIG=0
```

**Warning:** `KEEP_CONFIG=0` also removes `tmpcleaner.conf`, its `.new` copy,
and the `tmpcleaner.conf.d` drop-ins (the local exclusions), while keeping anything
else in the directory (removing `CONFDIR` itself only when empty); back up your rules first.

`KEEP_CONFIG` accepts only `0` or `1` (default `1`) and controls only configuration
removal. A staged uninstall (non-empty `DESTDIR`) skips all service actions.

**Migration note:** Earlier versions defaulted to `ENABLE_TIMER=1` (enabling the timer
during `make install`) and `KEEP_CONFIG=0` (removing the configuration during
`make uninstall`). Pass `sudo make install ENABLE_TIMER=1` and
`sudo make uninstall KEEP_CONFIG=0` when you want the previous behaviour.

If `PREFIX`, `BINDIR`, `CONFDIR`, or `UNITDIR` was customized during installation, pass the same values when uninstalling (e.g. `sudo make uninstall CONFDIR=... UNITDIR=...`).
