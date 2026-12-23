# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Upgrade notes

Read this part before you upgrade from 1.4.0.

#### What is deleted or kept differently

In these notes a path is protected if a running process uses it, if it has a `.tmpcleaner-keep` marker, or if `--exclude-prefix` or `--exclude-from0` names it. An `x` rule is weaker, and that has not changed: an `X` rule or another cleanup rule that names the excluded directory or one below it, directly or with a wildcard, can still delete old files there.

1.4.0 can delete files in modes that promise to delete nothing:

- Previews and checks no longer delete files. In 1.4.0, `--dry-run`, `TMPCLEANER_PREVIEW=1`, `--check`, `--check0`, `--suggest-exclusions` and every `--print-*` option really deleted old files below a directory whose `x` or `X` rule has its own age, such as `X /tmp/jobs - - - 1h`, and the preview then reported 0 files.

1.4.0 also deletes files, once they are old enough, that the configuration or a running process should keep:

- A protected directory is now kept when an `x` or `X` rule with its own age names it or a directory below it. 1.4.0 deleted the old files in the named directory, in previews and in real runs.
- A protected directory is now also kept when an `X` rule without an age names it or a directory below it. 1.4.0 deleted the old files in the named directory; with systemd's own rule `X /tmp/systemd-private-%b-*/tmp` this includes the private `/tmp` of a service.
- An `X` rule with its own age no longer deletes sooner than `systemd-tmpfiles` would. With `d /tmp - - - 12h` and `X /tmp/jobs - - - 1h`, files in `/tmp/jobs` now stay for 12 hours; 1.4.0 deleted them after one.
- `--prefix` with a path that contains a wildcard character, such as `--prefix='/tmp/build/job-*'` for an `X` rule or `--prefix='/tmp/a[1]'` for a directory of that name, keeps marked directories and open files. 1.4.0 deleted them.
- `--prefix` no longer switches off exclusions whose path lies outside the prefix. With `--prefix=/tmp/jobs`, 1.4.0 ignored `x /tmp/*/keep` and deleted the files in `/tmp/jobs/keep`.
- `TMPCLEANER_AGE` and the pressure age leave a `d` or `D` rule alone if it cleans nothing by itself: one with the age `infinity`, or with a dash in quotes or written as an escape (`"-"`, `\x2d`). 1.4.0 cleaned such directories at the override age.
- A protected directory inside an aged directory stays when it has a `d` rule without an age and a wildcard `X` rule such as `X /tmp/jobs/*` matches it too. The run now stops with an error; 1.4.0 deleted the old files in every match, the protected one included.
- `--exclude-prefix=/tmp/link/`, with a slash after a symlink, now keeps the directory that the link points to; the same holds for `--exclude-from0`. 1.4.0 kept only the link, which is no longer kept itself.
- An `x` or `X` rule can no longer delete outside `/tmp` or in another file system mounted below it. 1.4.0 did so for a rule with its own age, such as `x /var/tmp/build - - - 1h`, and below such a mount also for an `X` rule that takes its age from the directory rule above it. These rules now stop the run.
- An `e`, `r` or `R` rule with braces in its path, such as `R /tmp/{a,b} - - - 1h`, now stops the run. 1.4.0 expanded the braces and cleaned every match at the age of the rule, without regard to markers, `--exclude-prefix` and `--exclude-from0`.
- Several failures of helper commands that could cost 1.4.0 a protected path now stop the run. For example, when `od` failed, 1.4.0 accepted an `--exclude-from0` list without its final NUL and lost the last path.
- Open files, and files excluded with `--exclude-prefix` or `--exclude-from0`, are now kept when a cleanup rule reaches their directory through a symlink. 1.4.0 deleted them.
- Files and directories with a backslash in their name are now kept when they are protected. 1.4.0 deleted them.
- A file or directory that only a worker thread uses is now recognized as in use, and so is the socket of a running server that was bound with a relative name or whose server has moved to another network namespace. 1.4.0 could delete them.
- A run now warns when it can tell that `/proc` hides processes from it: in a container or a service with `PrivatePIDs=yes` where nothing else runs, and with the mount option `hidepid=` if tmpcleaner lacks `CAP_SYS_PTRACE`. 1.4.0 deleted the open files of hidden processes without a message. A run that only warns still cannot protect them; a run that sees no process but itself stops, as listed below. The [limits](docs/what-gets-deleted.md#limits) name the cases that stay silent.
- On Btrfs, a file that a process only has mapped into memory is now recognized as in use. This was tested with simulated mount data, not on a real Btrfs `/tmp`.
- More spellings of exclusions for `/tmp` from `tmpfiles.d` now count: an `x` or `X` rule that writes `/tmp` as `%T` or whose type is quoted, escaped or written with `=`, and an `x` rule with an escape in its `/tmp` part, such as `x /tm\x70/build`. 1.4.0 ignored these rules; an `X` rule with such an escape stops the run, as listed below.
- The shipped directory rule now also requires an old status-change time before it removes an empty directory. On file systems without a creation time, 1.4.0 could remove a directory that was just unpacked with an old date.

These changes can remove files or directories **sooner** than 1.4.0:

- **Sooner:** `TMPCLEANER_AGE` and the pressure age now also apply to an aged `d` or `D` rule whose quoted path contains spaces, or whose type is quoted or escaped. 1.4.0 left these rules at their own age.
- **Sooner:** an override now keeps the time selector of a quoted age such as `"m:10d"`. 1.4.0 dropped it, so a file stayed until all its times were old.
- **Sooner:** an override no longer replaces an age that `systemd-tmpfiles` cannot read, such as a typing error or a number that is too large. That rule is dropped and the run exits 65. The directory then follows the rule of the directory above it, at the override age if that rule takes one, and can itself be removed; without such a rule it is left alone. 1.4.0 exited 0, cleaned the directory at the override age and kept the directory itself.
- **Sooner:** a protected path longer than 1000 bytes usually no longer protects its neighbours. 1.4.0 kept a whole parent directory instead of the path.
- **Sooner:** rules that age directories by access time, which includes every age without a selector such as `10d`, now remove idle empty directories. In 1.4.0 the scan itself could renew that time before each run, so they stayed.

#### Runs that now stop or work again

A run that stops removes nothing. It exits with status 1, or 2 for `--check` and `--check0`, unless noted. Besides the cases above, these runs now stop:

- A run that is process 1 and sees no other process, previews and checks included: in a container that runs only tmpcleaner, or in a service with `PrivatePIDs=yes`. Clean a shared `/tmp` from the host instead.
- With `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`: a run that may not read the `/proc` entries of a live process, or that finds signs of hidden processes. Without the setting it warns and goes on.
- A `--prefix` that is relative or contains `.` or `..` exits 2. 1.4.0 did nothing and exited 0.
- A real run during which the configuration file or a drop-in changes before the cleanup starts.
- A real run on a read-only `/tmp`, where 1.4.0 could remove nothing either.
- Rules that 1.4.0 accepted: a cleanup path with `.` or `..` below a protected directory; an `X` rule outside `/tmp`, even without an age; an `X` rule, or an `x` rule with its own age, that contains braces, escapes or a specifier other than `%T`, `%b` and `%%`.
- An exclusion with a slash after a symlink, such as `--exclude-prefix=/tmp/link/`, if the link points outside `/tmp`; the same holds for `--exclude-from0`.
- A wildcard `X` rule, if a protected path lies in one of its matches and a match also has a directory rule of its own.
- A configuration with a NUL byte, or with a stray carriage return at the very end of the file.
- `TMPCLEANER_AGE` or `TMPCLEANER_FULL_AGE` above `14880952w`, which is about 285,000 years.
- Rules that age directories by access time, if tmpcleaner lacks the rights to keep its own scan from renewing that time. This affects previews without root, and every run in a container that may not create a mount namespace, unless `/tmp` is mounted with `noatime` or `nodiratime`. Every age without a selector, such as `d /tmp - - - 10d`, is such a rule. With systemd 262 or later the shipped rule is not, and you avoid the refusal with a selector that has uppercase letters but no `A`, such as `abcmBCM:10d`, which no longer looks at the access time of directories.
- With systemd before 262, the same refusal affects every directory rule that has an age, the shipped rule included, and no selector avoids it. The reason is an `X` rule without an age below the directory, such as systemd's own `X /tmp/systemd-private-%b-*/tmp`, which ages directories by access time there. Mount `/tmp` with `noatime` or `nodiratime`, or give tmpcleaner the right to create a mount namespace.

These runs stopped in 1.4.0. They work again and therefore **remove files**:

- Pressure mode on a `/tmp` without a size limit, for which `df` prints `-` as the usage.
- An age override on a `/tmp` rule with a partly quoted age, such as `mM:"1h 30m"`. 1.4.0 dropped such a rule and exited 65. A directory below `/tmp` with such a rule was cleaned through the rule above it and could itself be removed; now its own rule applies.
- A run with a relative `TMPDIR`, such as `TMPDIR=.`.
- A run on a host where the path of any mount contains a control character.

#### What to do after the upgrade

- Preview with the new version, not with 1.4.0, because the preview of 1.4.0 can delete files. `tmpcleaner --version` shows which one you run; 1.4.0 rejects that option.
- Run `sudo tmpcleaner --check-config` to find rules that the new version refuses, then `sudo tmpcleaner --dry-run`, which also shows refusals that `--check-config` cannot see, such as those that depend on markers, open files or access times. Both need systemd 256 or later.
- If you edited `tmpcleaner.conf`, it keeps the old directory rule until you [merge the new defaults](docs/configuration.md#merge-new-defaults-after-an-upgrade).
- If you now use the package after an install from source, [remove the old units](docs/installation.md#migrating-from-a-source-install). A unit left in `/etc/systemd/system` takes precedence over the packaged one, lacks its new sandbox settings and still sets `TMPDIR`, so timer runs ignore `tmpfiles.d` exclusions with `%T`. The package reports it as a local override instead of printing a command that removes it, because the units have changed.
- If you extended `tmpcleaner.service` with commands of your own, check that they still work: the unit has ten more sandbox settings, such as `MemoryDenyWriteExecute=` and `RestrictSUIDSGID=`.
- `make uninstall` now also stops a cleanup that is running. If the timer or the service stays active, it fails and removes nothing.

### Added

- The manual page `tmpcleaner(8)` and the user guides are now installed, by the package and by `make install`, so `man tmpcleaner` and the guides in `share/doc/tmpcleaner` below the installation prefix can be read offline.

## [1.4.0] - 2026-11-30

Version 1.4.0 and earlier versions have no notes. See the
[tags](https://github.com/eserlxl/tmpCleaner/tags) for their history.
