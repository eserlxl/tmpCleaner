# Installation

Requirements, AUR and source installs, Makefile variables, and uninstalling.

## Requirements

Linux with systemd (`systemd-tmpfiles`: systemd >= 249 for the service, >= 256 for the previews: `--dry-run`, `--check`, `--check0`, `--print-removable0` and `--suggest-exclusions`).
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

**Migrating from a source install:** run `sudo make uninstall KEEP_CONFIG=1` from your source checkout, then install the package. Older checkouts default to removing the configuration, so pass `KEEP_CONFIG=1` explicitly. Uninstall then keeps `/etc/tmpcleaner/tmpcleaner.conf`, its `.new` copy and the `/etc/tmpcleaner/tmpcleaner.conf.d/` drop-ins, and removes the `.default` comparison copy. Pacman keeps the existing `tmpcleaner.conf` and writes new defaults as `.pacnew`. Removing the source units also prevents units left in `/etc/systemd/system` from shadowing the packaged ones in `/usr/lib/systemd/system`.

Package installation and upgrades warn if `/usr/local/bin/tmpcleaner`,
`/etc/systemd/system/tmpcleaner.service` or `/etc/systemd/system/tmpcleaner.timer`
remain from a source install, listing each leftover path and how to remove it.
The source units override the packaged ones, so package upgrades do not update the
running copy. Run `sudo make uninstall KEEP_CONFIG=1` from the source checkout.
For manual removal, run `sudo systemctl disable tmpcleaner.timer`,
`sudo systemctl stop tmpcleaner.timer` and `sudo systemctl stop tmpcleaner.service`
in order. Once both units have stopped, delete the listed files and run
`sudo systemctl daemon-reload`. Then run `sudo systemctl enable --now tmpcleaner.timer`
if it was enabled before migration.

### From source

**Preview first.** On a machine that keeps work in `/tmp` (build trees,
snapshots, long-lived tool sessions), the first run can remove a lot. Save a
preview of what would go to `preview.txt`, without deleting:

```sh
sudo make preview
```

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

Targets: `preview` (dry-run to `preview.txt`), `install`, `install-conf`, `uninstall`, `test`, `check-package` (hermetic smoke checks for the AUR package check());
`lint` runs shellcheck at warning level. To publish the AUR package, edit `aur/aurgen.install.yaml`, tag the release, run `aurgen aur`, test with `aurgen local` or `aurgen test`, and publish with `aurgen aur-deploy`.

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
