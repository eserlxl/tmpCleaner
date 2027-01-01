# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [2.1.1] - 2027-01-01

### Upgrade notes

- If the configuration has two `x` or `X` lines with the same wildcard pattern and different settings, as when `tmpcleaner.conf` overrides a line of a drop-in, the first one decides again, as in `systemd-tmpfiles` and in 1.4.0. 2.0.0 and 2.1.0 could also apply the later one. With `x /tmp/job-*/cache` before `x /tmp/job-*/cache - - - 1h` they deleted files in these directories that were older than an hour, although the first line keeps them. A pattern with the wildcard in its last component, such as `/tmp/job-*`, was affected only while a protected path matched it, and any user can create one with a `.tmpcleaner-keep` marker.

### Security

- The metrics file can no longer lead a run to another file. With `TMPCLEANER_METRICS` in a directory that belongs to another user, such as the user of `node_exporter`, that user could swap the unfinished metrics file for a link during the run. The run, as root, then replaced the content of the file behind the link with the metrics and made it readable for everyone. 1.4.0 has the same fault, with less time for the swap. A run now creates and writes the unfinished file in one step that follows no link, and then only renames it.

### Fixed

- `--status` gives the earlier run when `tmpcleaner.timer` has an `OnCalendar=` time beside the shipped `OnBootSec=` and `OnUnitActiveSec=`, as after a drop-in that only adds one. 2.1.0 and earlier gave the calendar time, also in `next_run` of the JSON record, although the next cleanup could come hours before.

## [2.1.0] - 2026-12-26

### Changed

- `--status` shows the date of the next run also when the timer counts from boot, as the shipped timer does: `timer next run: Tue 2026-12-15 21:00:00 UTC (5h 15min after boot)`. In the JSON record, `next_run` is then this date. 2.0.0 gave only the time since boot in both.

## [2.0.0] - 2026-12-25

### Upgrade notes

Read this part before you upgrade from 1.4.0.

#### What is deleted or kept differently

In these notes a path is protected if a running process uses it, if it is mounted elsewhere, if it has a `.tmpcleaner-keep` marker, or if `--exclude-prefix` or `--exclude-from0` names it. An `x` rule is weaker, and that has not changed: an `X` rule or another cleanup rule that names the excluded directory or one below it, directly or with a wildcard, can still delete old files there.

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
- An `x` or `X` rule can no longer delete outside `/tmp` or in another file system mounted below it. 1.4.0 did so for a rule with its own age, such as `x /var/tmp/build - - - 1h`, and below such a mount also for an `X` rule that takes its age from the directory rule above it. These rules now stop the run. A match of a wildcard does not: it is skipped if it lies on a mount, or if it or a later part of the path is a link, such as one that another user made in the place of a private service directory. 1.4.0 could also clean inside `/tmp` behind such a link at the age of the rule if the path goes on after it, as in `x /tmp/job-*/tmp - - - 1h`; those files now stay until the rule for their real place removes them.
- An `e`, `r` or `R` rule with braces in its path, such as `R /tmp/{a,b} - - - 1h`, now stops the run. 1.4.0 expanded the braces and cleaned every match at the age of the rule, without regard to markers, `--exclude-prefix` and `--exclude-from0`.
- Several failures of helper commands that could cost 1.4.0 a protected path now stop the run. For example, when `od` failed, 1.4.0 accepted an `--exclude-from0` list without its final NUL and lost the last path.
- Open files, and files excluded with `--exclude-prefix` or `--exclude-from0`, are now kept when a cleanup rule reaches their directory through a symlink. 1.4.0 deleted them.
- Files and directories with a backslash in their name are now kept when they are protected. 1.4.0 deleted them.
- A file or directory that only a worker thread uses is now recognized as in use, and so is the socket of a running server that was bound with a relative name or whose server has moved to another network namespace. 1.4.0 could delete them.
- The socket of a running server that was renamed or linked into place after the server bound it is now kept, such as the `ControlPath` socket of an OpenSSH master connection. The same holds if its directory was renamed, or if the server bound it through `/proc/self/fd`. 1.4.0 deleted these sockets after 12 hours, although they still worked. The kernel does not tell where such a file is now, so while the server runs, every socket below `/tmp` stays, stale ones included. For a name through `/proc/self/fd`, only the sockets with the same filename stay. The [limits](docs/what-gets-deleted.md#limits) name the cases that are still missed, such as another file under the old name.
- The socket of a running server in a rootless container is now also kept if the root directory of the container is a FUSE mount, such as one of `fuse-overlayfs`, and the container has the host's `/tmp` and a network namespace of its own. Root may not look below such a directory, and 1.4.0 deleted the socket after 12 hours. While the server runs, other sockets in `/tmp` can stay longer too.
- A run whose scratch directory is full for a moment now stops. 1.4.0 did not notice some of the failed writes: it worked with an incomplete list of package exclusions, `.tmpcleaner-keep` markers or files in use, deleted what the list should have kept, exited 0 and printed nothing about it. Runs by hand or from cron were affected most, because their scratch directory lies in `/tmp` itself.
- A symbolic link that has a rule of its own, such as `d /tmp/current` or `L /tmp/current`, now stays while its target is in use. 1.4.0 deleted it at the age of `/tmp`.
- Moving a directory at the wrong moment no longer costs other files in `/tmp` their protection. When a directory was moved to another one while the scan was four or more levels below it, 1.4.0 left out the rest of `/tmp` without a message and could delete open files there. Any user could cause this. The scan is now repeated.
- A directory or file below `/tmp` that is mounted elsewhere, such as a container volume, is now kept with its contents while a visible process has the mount in its namespace. 1.4.0 deleted the old contents, and the name of a mounted file, when no process had them open. The same now holds for a directory or file that is a mount point only in the namespace of another process, such as `/tmp/data` in a container that shares `/tmp`: 1.4.0 removed it once it was old, which ended the mount there and lost what lay on a tmpfs. The private `/tmp` of a running service is such a source too, so it is kept whole even if your configuration does not exclude it; the shipped one excludes `/tmp/systemd-private-*` and `/tmp/snap-private-tmp` anyway. `--print-in-use0` lists these sources and mount points and `tmpcleaner_protected_paths` counts them, so its value rises by one for each such service. The [limits](docs/what-gets-deleted.md#limits) name the mounts that the scan misses.
- The shipped configuration now also keeps old files in the private `/tmp` of a service that has no running process, as its comment always promised. 1.4.0 deleted them because of systemd's own rule `X /tmp/systemd-private-%b-*/tmp`. If you keep your own `tmpcleaner.conf`, add the two rules `x /tmp/systemd-private-*/tmp/*` and `x /tmp/systemd-private-*/tmp/.*` to it.
- The shipped configuration now also keeps the link `SingletonCookie` that Chromium-based browsers and desktop programs have in a directory of `/tmp`. 1.4.0 deleted it after 12 hours without use, and a second start of older versions then kills the running program. If you keep your own `tmpcleaner.conf`, add the two rules `x /tmp/*/SingletonCookie` and `x /tmp/.*/SingletonCookie` to it.
- The shipped configuration now also keeps the proxy certificates of grid tools such as VOMS, `/tmp/x509up_u*`, like Kerberos ticket caches. 1.4.0 deleted them after 12 hours without use, although they can be valid for longer. If you keep your own `tmpcleaner.conf`, add the rule `x /tmp/x509up_u*` to it.
- The layers of a mounted overlay and a mounted image file, with or without a loop device, are now protected in the same way when they are below `/tmp`. 1.4.0 deleted old ones, which could empty a mounted overlay.
- A run now warns when it can tell that `/proc` hides processes from it: in a container or a service with `PrivatePIDs=yes` where nothing else runs, and with the mount option `hidepid=` if tmpcleaner lacks `CAP_SYS_PTRACE`. 1.4.0 deleted the open files of hidden processes without a message. A run that only warns still cannot protect them; a run that sees no process but itself stops, as listed below. The [limits](docs/what-gets-deleted.md#limits) name the cases that stay silent.
- On Btrfs, a file that a process only has mapped into memory is now recognized as in use. This was tested with simulated mount data, not on a real Btrfs `/tmp`.
- Files in use are now recognized when `/tmp` is on an overlay whose files report the device numbers of its layers, and a Btrfs subvolume below `/tmp` is kept whole, like a mount. In both cases 1.4.0 could delete open files, and in a subvolume also marked directories. Old files in such a subvolume are no longer cleaned, not even by a rule that names it. The subvolume was tested with simulated device numbers, not on a real Btrfs.
- More spellings of exclusions for `/tmp` from `tmpfiles.d` now count: an `x` or `X` rule that writes `/tmp` as `%T` or whose type is quoted, escaped or written with `=`, and an `x` rule with an escape in its `/tmp` part, such as `x /tm\x70/build`. 1.4.0 ignored these rules; an `X` rule with such an escape stops the run, as listed below.
- The shipped directory rule now also requires an old status-change time before it removes an empty directory. On file systems without a creation time, 1.4.0 could remove a directory that was just unpacked with an old date.

These changes can remove files or directories **sooner** than 1.4.0:

- **Sooner:** `TMPCLEANER_AGE` and the pressure age now also apply to an aged `d` or `D` rule whose quoted path contains spaces, or whose type is quoted or escaped. 1.4.0 left these rules at their own age.
- **Sooner:** an override now keeps the time selector of a quoted age such as `"m:10d"`. 1.4.0 dropped it, so a file stayed until all its times were old.
- **Sooner:** an override no longer replaces an age that `systemd-tmpfiles` cannot read, such as a typing error or a number that is too large. That rule is dropped and the run exits 65. The directory then follows the rule of the directory above it, at the override age if that rule takes one, and can itself be removed; without such a rule it is left alone. 1.4.0 exited 0, cleaned the directory at the override age and kept the directory itself.
- **Sooner:** a protected path longer than 1000 bytes usually no longer protects its neighbours. 1.4.0 kept a whole parent directory instead of the path.
- **Sooner:** rules that age directories by access time, which includes every age without a selector such as `10d`, now remove idle empty directories. In 1.4.0 the scan itself could renew that time before each run, so they stayed.
- **Sooner:** rules with an age above one day that look at the access time of files, such as `10d` or `abcmBCM:3d`, now remove idle symbolic links directly in `/tmp`, though not what they point to. In 1.4.0 each run could renew that time, so they stayed. They still stay with systemd 257, for example, where `systemd-tmpfiles` itself renews it if a rule has a wildcard, as the shipped ones do. To keep a link, exclude it, for example with `x /tmp/current`.

#### Runs that now stop or work again

A run that stops removes nothing. It exits with status 1, or 2 for `--check` and `--check0`, unless noted. Besides the cases above, these runs now stop:

- A run that is process 1 and sees no other process, previews and checks included: in a container that runs only tmpcleaner, or in a service with `PrivatePIDs=yes`. Clean a shared `/tmp` from the host instead.
- With `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`: a run that may not read the `/proc` entries of a live process, or that finds signs of hidden processes. Without the setting it warns and goes on. With it, a run also stops when it cannot read a directory of `/tmp` although nothing there is in use, because it could miss a subvolume.
- A run in which five scans of `/tmp` in a row end early because directories are moved. The message usually names the place.
- A `--prefix` that is relative or contains `.` or `..` exits 2. 1.4.0 did nothing and exited 0.
- A real run during which the configuration file or a drop-in changes before the cleanup starts.
- A real run on a read-only `/tmp`, where 1.4.0 could remove nothing either.
- Rules that 1.4.0 accepted: a cleanup path with `.` or `..` below a protected directory; an `X` rule outside `/tmp`, even without an age; an `X` rule, or an `x` rule with its own age, that contains a `.` or `..` component, braces, escapes or a specifier other than `%T`, `%b` and `%%`; any other rule with braces in its path, also one that cleans nothing, such as `z`, except the types `d`, `D`, `v`, `q`, `Q`, `C` and an `x` rule without an age.
- `--check` and `--check0` only, for every path: an `X` rule, or an `x` rule with its own age, that is written with a trailing or double slash or through a symlinked directory, such as `X /tmp/jobs/`, also if a package brings it in `tmpfiles.d`. Write the [path without it](docs/cli-reference.md#cleanup-rule-paths-and-globs). Runs, previews and `--check-config` accept such a rule.
- An exclusion with a slash after a symlink, such as `--exclude-prefix=/tmp/link/`, if the link points outside `/tmp`; the same holds for `--exclude-from0`.
- A wildcard `X` rule beside a directory rule for one of its matches, such as `X /tmp/job-*` beside `d /tmp/job-1 - - - 1h`, if a match is a mount point or is itself protected. For a pattern that goes on behind the wildcard, such as `X /tmp/job-*/tmp`, a directory rule with an age for a match or for a directory above it, such as the same `d /tmp/job-1`, is enough.
- A configuration with a NUL byte, or with a stray carriage return at the very end of the file.
- `TMPCLEANER_AGE` or `TMPCLEANER_FULL_AGE` above `14880952w`, which is about 285,000 years.
- Rules that age directories by access time, if tmpcleaner lacks the rights to keep its own scan from renewing that time. This affects previews without root, every run in a container that may not create a mount namespace, and timer runs if a drop-in of yours takes that right from the service, such as `RestrictNamespaces=yes`, `SystemCallFilter=@system-service` or a `CapabilityBoundingSet=` without `CAP_SYS_ADMIN` (see [hardening](docs/configuration.md#harden-the-service-further)), unless `/tmp` is mounted with `noatime` or `nodiratime`. Every age without a selector, such as `d /tmp - - - 10d`, is such a rule. With systemd 262 or later the shipped rule is not, and you avoid the refusal with a selector that has uppercase letters but no `A`, such as `abcmBCM:10d`, which no longer looks at the access time of directories.
- With systemd before 262, the same refusal affects every directory rule that has an age, the shipped rule included, and no selector avoids it. The reason is an `X` rule without an age below the directory, such as systemd's own `X /tmp/systemd-private-%b-*/tmp`, which ages directories by access time there. Mount `/tmp` with `noatime` or `nodiratime`, or give tmpcleaner the right to create a mount namespace.

These runs stopped in 1.4.0. They work again and therefore **remove files**:

- Pressure mode on a `/tmp` without a size limit, for which `df` prints `-` as the usage.
- An age override on a `/tmp` rule with a partly quoted age, such as `mM:"1h 30m"`. 1.4.0 dropped such a rule and exited 65. A directory below `/tmp` with such a rule was cleaned through the rule above it and could itself be removed; now its own rule applies.
- A run with a relative `TMPDIR`, such as `TMPDIR=.`.
- A run by hand or from cron on a nearly full `/tmp`. It uses `/dev/shm` if `/tmp` has no room for 1 MiB; 1.4.0 stopped when only a few KiB were free.
- A run in pressure mode whose message about it cannot be written, for example because its log is on a full disk.
- A run on a host where the path of any mount contains a control character.

#### What to do after the upgrade

- Preview with the new version, not with 1.4.0, because the preview of 1.4.0 can delete files. `tmpcleaner --version` shows which one you run; 1.4.0 rejects that option.
- Run `sudo tmpcleaner --check-config` to find rules that the new version refuses, then `sudo tmpcleaner --dry-run`, which also shows refusals that `--check-config` cannot see, such as those that depend on markers, open files or access times. Both need systemd 256 or later.
- If you edited `tmpcleaner.conf`, it keeps the old directory rule until you [merge the new defaults](docs/configuration.md#merge-new-defaults-after-an-upgrade).
- If you now use the package after an install from source, [remove the old units](docs/installation.md#migrating-from-a-source-install). A unit left in `/etc/systemd/system` takes precedence over the packaged one, lacks its new sandbox settings and still sets `TMPDIR`, so timer runs ignore `tmpfiles.d` exclusions with `%T`. The package reports it as a local override instead of printing a command that removes it, because the units have changed.
- If you made a full copy of `tmpcleaner.service`, for example with `systemctl edit --full`, the copy still hides the new unit and sets `TMPDIR`, with the same effect. Replace it by a drop-in (`systemctl edit tmpcleaner.service`) that holds only your changes, or at least delete its `Environment=TMPDIR=` line and take over the new settings. `tmpcleaner --status` warns about such a copy of the packaged unit.
- If you extended `tmpcleaner.service` with commands of your own, check that they still work: the unit has ten more sandbox settings, such as `MemoryDenyWriteExecute=` and `RestrictSUIDSGID=`. If a drop-in of yours restricts the service, [rehearse a timer run](docs/configuration.md#rehearse-timer-runs): `--check-config` and a preview by hand do not run in its sandbox.
- `make uninstall` now also stops a cleanup that is running. If the timer or the service stays active, it fails and removes nothing.

### Added

- `--status` reports without root whether the installation works: the configuration, the use of `/tmp`, the timer, the service and its last run. The first line, `tmpcleaner version:`, names the copy that prints the report. See the [status report](docs/status-and-logs.md#status-report).
- `--status --json` prints the report as one JSON record, with the version in the key `tmpcleaner_version`. See [JSON status records](docs/status-and-logs.md#json-status-records).
- `--status --require-ready` exits 1 unless the configuration is valid, the timer is scheduled, the service is loaded and does not only rehearse, and nothing is warned about. `--status --max-run-age=1h` exits 1 if the last run failed or is older than an hour. Both suit monitoring; the [exit statuses](docs/cli-reference.md#exit-statuses) give the exact conditions.
- `--status` warns about settings that make runs useless or less safe: ignored drop-ins, pending defaults, shadowed or changed units, a second copy of tmpcleaner, a read-only `/tmp`, metrics that cannot be written or kept, and unit settings such as `PrivateTmp=`, `User=`, `PrivatePIDs=`, `PrivateUsers=` or a `CapabilityBoundingSet=` without `CAP_SYS_PTRACE`. The table of [status warnings](docs/status-and-logs.md#status-warnings) gives a remedy for each.
- `-V` and `--version` print the version.
- `--check-config` checks the configuration, the drop-ins and the `TMPCLEANER_*` settings without root and without looking at processes. It exits 1 and names each rule that `systemd-tmpfiles` rejects, and warns when a cleanup rule still cleans a path that an `x` rule excludes. See [exclusion rules](docs/configuration.md#exclusion-rules).
- `--check-config --review-defaults=new` or `=pacnew` checks the defaults that an upgrade left beside your configuration and names the `x` rules that they lack. `--print-missing-exclusions=new` or `=pacnew` prints those rules for a drop-in. See [merging new defaults](docs/configuration.md#merge-new-defaults-after-an-upgrade).
- `--drop-in=[NAME=]FILE` tries a drop-in in previews and checks before you install it, and `TMPCLEANER_CONF_D` names another drop-in directory. See [previews and filters](docs/cli-reference.md#previews-and-cleanup-filters).
- `--env-file=FILE` reads `TMPCLEANER_*` settings from the file that the service uses as `EnvironmentFile=`, so previews and checks by hand use the same settings. See [environment variables](docs/configuration.md#environment-variables).
- `--dry-run --summary-only`, or `TMPCLEANER_PREVIEW=summary` for timer runs, leaves out the line for each path and keeps the warnings and totals. See [rehearsing timer runs](docs/configuration.md#rehearse-timer-runs).
- `TMPCLEANER_TOP_DEPTH` groups the top-10 list of `--dry-run` and `TMPCLEANER_LIST=top` by deeper directories, and `TMPCLEANER_TOP_GROUP=owner` groups it by user. See [listing removed paths](docs/configuration.md#list-removed-paths).
- `--check0 --with-reasons` adds the reason to each kept path, and `--check0 --require-kept` exits 0 only if every path is kept. See [check verdicts](docs/cli-reference.md#check-verdicts-and-reasons).
- `TMPCLEANER_MARKER_DEPTH` lets a `.tmpcleaner-keep` marker keep a directory up to five levels below `/tmp` instead of two. `--print-expired-markers0` lists the markers that `TMPCLEANER_MARKER_AGE` has expired. See [deeper job directories](docs/configuration.md#mark-deeper-job-directories) and [expiring markers](docs/configuration.md#expire-abandoned-markers).
- `TMPCLEANER_CLEANUP_TIMEOUT` stops a cleanup that hangs. The run then exits 124, or 137 if it had to be killed, and still writes its summary and metrics. See [bounding a cleanup](docs/configuration.md#bound-how-long-cleanup-runs).
- `TMPCLEANER_SUMMARY=json` adds `pressure_active` and `partial_protection_walk` at the end of the record of a run. Previews, for which 1.4.0 wrote no record, now write one with `"tmpcleaner":"preview"`. See [completion records](docs/status-and-logs.md#json-completion-records) and [preview records](docs/status-and-logs.md#preview-records).
- `TMPCLEANER_METRICS` adds the gauges `tmpcleaner_expired_markers` and `tmpcleaner_scan_duration_seconds`, and the counters `tmpcleaner_runs_total`, `tmpcleaner_failures_total`, `tmpcleaner_removed_files_total`, `tmpcleaner_removed_directories_total` and `tmpcleaner_removed_bytes_total`. See [Prometheus metrics](docs/status-and-logs.md#prometheus-metrics).
- The manual page `tmpcleaner(8)` and the user guides are now installed, by the package and by `make install`, so `man tmpcleaner` and the guides in `share/doc/tmpcleaner` below the installation prefix can be read offline. When you install the package over a source install, its install hook prints the commands that remove the page and the guides below `/usr/local`, where the old page would hide the packaged one.

### Changed

- `--check` and `--check0` exit 2 when they cannot write the verdict. 1.4.0 exited 1, which means "kept". They also exit 2 for a path with a slash after a file, such as `/tmp/report/`, where 1.4.0 gave a verdict; `--check0` then prints no verdict for any path of its list. A slash after a symlink, such as `/tmp/link/`, now asks about the directory that the link points to, and exits 2 if there is none below `/tmp`; 1.4.0 judged the link.
- `--print-removable0` prints nothing and exits 1 when it cannot read a directory that a rule cleans, which is common without root. 1.4.0 printed an incomplete list and exited 73. It now always warns that the list is advisory; 1.4.0 did so only for some ages.
- `--suggest-exclusions` exits 1 when it cannot write its rules; 1.4.0 exited 0.
- `--with-sources` needs systemd 255 or later; in 1.4.0 `--print-rules --with-sources` also worked with older versions. Previews and checks still need 256, and now say so instead of showing an error about an unknown option.
- Some messages have new texts. Path errors of `--check0` start with `--check0`, not `--check`. The reason for a path from a list is `kept by an explicit --exclude-from0 entry`. When a directory walk was incomplete, the summary names the walk. Control characters appear as `?` in more messages, for example those about a wrong argument. `--print-rules` can show a wildcard `X` rule as an `x` rule and one `X` rule for each match.
- `tmpcleaner_protected_paths` and `tmpcleaner_marked_directories` are `NaN`, not 0, when the rules were applied but the number is unknown. `tmpcleaner_partial_protection_walk` is now also 1 if the scan of processes was incomplete. The removal counts are now also marked as unavailable if the walk before the cleanup was incomplete.
- New warnings can appear in the log: for up to five [expired markers](docs/configuration.md#expire-abandoned-markers), for a `--prefix` that [selects no cleanup rule](docs/cli-reference.md#previews-and-cleanup-filters), for [processes that the run may not inspect](docs/configuration.md#require-complete-protection-walks), which is usual without root, and for [removal counts](docs/status-and-logs.md#cleanup-and-rehearsal-logs) that are unavailable. tmpcleaner now says so itself if `systemd-tmpfiles` is killed, or if it cannot write a scratch file, the verdict of `--check` or the status report, for example on a full disk.
- `TMPCLEANER_METRICS` now creates a lock directory beside the file, such as `tmpcleaner.lck`. A run cannot write metrics if another user owns it or if it stays locked for 10 seconds.
- `--check --with-sources` also names the cleanup rule and its file for a path that is not old enough or would be removed.
- The scan now reads every thread, so runs and previews take longer, about three times as long in one measurement. A process with many threads and many open files costs most: beside one with 200 threads and 5,000 open files a scan took 9 seconds of processor time and 30 MB of scratch space. Check this if you set a low `TMPCLEANER_MAX_SCAN_AGE` or if `/run` is small. The guide has [a rule of thumb](docs/status-and-logs.md#scratch-directory).
- The service no longer sets `TMPDIR`. Its [scratch directory](docs/status-and-logs.md#scratch-directory) is still `/run/tmpcleaner`.
- util-linux is a new [requirement](docs/installation.md#requirements), and the package now lists every tool that tmpcleaner needs as a dependency.
- The package prints the command that reviews a pending `.pacnew` file, leaves masked units alone, prints removal commands only for unchanged files of a source install, and asks you to stop the service as well before you remove the package. See [migrating from a source install](docs/installation.md#migrating-from-a-source-install).
- `make install` prints the command that reviews `tmpcleaner.conf.new`. `make preview` now writes `preview.txt` so that only its owner can read it. See [installing from source](docs/installation.md#from-source).

### Fixed

- A preview stops when its scratch directory is full, instead of listing too few files.
- `--dry-run` and `--suggest-exclusions` stop when a signal ends their walk of `/tmp`, for example because memory ran out. 1.4.0 went on and exited 0: `--dry-run` could print a total that was too small, and `--suggest-exclusions` could suggest a directory that a run keeps.
- A run now reports what it removed beside a mount in `/tmp` that only its owner may look at, as a running AppImage makes it, and `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1` no longer refuses there. 1.4.0 had no certain counts and stopped with that setting for as long as the program ran. The same holds for a FUSE mount whose server has died, and for a bind mount that shows `/tmp` below itself. See [the exceptions](docs/configuration.md#require-complete-protection-walks).
- `TMPCLEANER_FULL_PERCENT` no longer stops the run when `df` prints `-` as the block usage, as it does for a `/tmp` without a size limit.
- `TMPCLEANER_AGE` and the pressure age work with a partly quoted age, such as `mM:"1h 30m"`; 1.4.0 dropped the rule and exited 65. They no longer print `age override skipped` for a rule that has no age.
- `make install` no longer replaces an edited `tmpcleaner.conf` when the checksum commands fail. It also puts the new file in place in one step, so a timer run during the installation never reads half of it.
- `make install` and `make uninstall` with `DESTDIR` refuse a path that leaves it through a symlink. 1.4.0 could overwrite or remove the configuration of the host.
- `make uninstall KEEP_CONFIG=0` no longer stops halfway when `CONFDIR` is a symlink written with a trailing `/`, or a path that ends in `/.`. 1.4.0 failed there and left the program installed.
- `--suggest-exclusions` suggests rules that work when a directory below `/tmp` has a cleanup rule of its own. 1.4.0 suggested the directory above it, which protects nothing there. Its warning that the distribution cleans `/tmp` too now also appears if that rule is a `C` rule or writes `/tmp` as `%T`.
- The removal counts and lists no longer count a file twice that two rules reach through a symlink, no longer include files that other programs delete outside `--prefix`, and no longer miss what a rule with a quoted type removes, or an `X` rule where no directory rule applies.
- `tmpcleaner_last_success_timestamp_seconds` no longer goes back when a failed run overlaps a successful one.
- `--check` names the rule that keeps a path also when the rule contains `%T` or `%b`.
- `--check` and `--check0` no longer call a path longer than about 2,000 bytes, or a directory above it, `kept` when the run would remove it. 1.4.0 did, because `systemd-tmpfiles` cuts long preview lines. `--print-removable0` still leaves such paths out, but now warns about it.
- `--check`, `--check0`, `--print-removable0` and `--suggest-exclusions` no longer miss a file that an `r` or `R` rule with an age names, such as `r /tmp/jobs/list - - - 1d`. 1.4.0 called it `kept`, although the next run removed it, and its preview did not count it for an `R` rule.
- `--exclude-from0` and `--check0` are much faster with long lists: 2,000 excluded paths took 24 seconds in one measurement and now take 2.
- `--check` and `--check0` exit 2 for an error also when the error output cannot be written, as on a full disk; 1.4.0 exited 1, which means kept.
- `gawk` is now called by that name. 1.4.0 called `awk` and failed where that is another program.
- `TMPCLEANER_CONF` now works with a relative name that starts with `-`, and with one that contains `=` also under an age override.

## [1.4.0] - 2026-11-30

Version 1.4.0 and earlier versions have no notes. See the
[tags](https://github.com/eserlxl/tmpCleaner/tags) for their history.
