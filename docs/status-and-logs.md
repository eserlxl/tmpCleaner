# Status and logs

The status report and its warnings, timer status, JSON status records, cleanup and rehearsal logs, JSON completion records, removal listings, Prometheus metrics, the scratch directory, the timer interval, and preview records.

## Status report

Run `tmpcleaner --status` for a one-shot readiness check. It needs no root. Add
`--env-file=FILE` when the service reads an `EnvironmentFile=`. A healthy
installation with an enabled timer prints a report like this one:

```text
tmpcleaner version: 2.1.1
backend: systemd-tmpfiles 257 (cleanup, previews, checks, --check-config and --with-sources)
config: /etc/tmpcleaner/tmpcleaner.conf: valid
/tmp usage: 12% (blocks 12%, inodes 3%)
distribution cleaner: systemd-tmpfiles-clean.timer removes /tmp entries older than 10d, kept paths included: q /tmp 1777 root root 10d
distribution timer: systemd-tmpfiles-clean.timer static, active (waiting)
timer: tmpcleaner.timer enabled, active (waiting)
timer last trigger: Tue 2026-12-15 20:45:00 UTC
timer next run: Tue 2026-12-15 21:00:00 UTC (5h 15min after boot)
service: tmpcleaner.service from /etc/systemd/system/tmpcleaner.service
service command: /usr/local/bin/tmpcleaner
rehearsal: off
last run: succeeded (exit status 0) at Tue 2026-12-15 20:45:02 UTC
```

The [CLI reference](cli-reference.md#options) explains the labels. The command
exits `1` when the configuration or an effective `TMPCLEANER_*` setting is
invalid, when the last run failed, when a `--require-ready` or `--max-run-age`
condition is not met, or on an early setup failure such as an unreadable,
non-regular or malformed `--env-file` or a scratch directory that cannot be
created. The [exit statuses](cli-reference.md#exit-statuses) section gives the
full list.

On a known `systemd-tmpfiles` version older than 256, `--status` does not check
the configuration. The `config:` line says `not checked`. No `TMPCLEANER_*`
value is validated, and an invalid value gives neither an error nor a warning.
The `--env-file` is still checked for its syntax and its variable names.
`--require-ready` always exits `1` there, because it requires a checked
configuration. To validate the values on such a system, pass the service's
settings to a manual mode that still works. Use `--env-file=FILE`, or name them
as in this example:

```sh
sudo env TMPCLEANER_AGE=6h tmpcleaner --print-rules > /dev/null
```

An invalid value stops the command with an error and exit status `1`.

`config:` has three forms:

- `FILE: valid`
- `FILE: invalid (errors on stderr)`
- `FILE: not checked (--check-config needs systemd-tmpfiles 256 or newer)`

`distribution timer:` and `timer:` give the name of the unit and then its state:

- `STATE, ACTIVE (SUB)`: systemd loaded the unit. `STATE` is its unit file state,
  such as `enabled`. `ACTIVE` and `SUB` are its active state and sub state, such
  as `active` and `waiting`. A value that systemd did not report is `unknown`.
- `not installed`: systemd found no such unit.
- Any other load state from systemd, such as `masked`, or `unknown` when systemd
  reported none.

A `timer:` line can end with a hint after a semicolon. The hints are listed under
`timer.hint` in [JSON status records](#json-status-records). When systemd has not
loaded `tmpcleaner.timer`, the report has no `timer last trigger:` or
`timer next run:` line.

`timer last trigger:` gives a date, or `never`. `timer next run:` has two forms
for a scheduled timer:

- `Tue 2026-12-15 21:00:00 UTC (5h 15min after boot)` is a date and the same time
  counted from boot. The shipped timer uses this form. The date comes from
  `systemctl list-timers`. If that gives none, the line shows only the time since
  boot.
- `Wed 2026-12-16 03:00:00 UTC` is a date. A timer with `OnCalendar=` uses this form.
  If it also has times since boot, as when a drop-in adds `OnCalendar=` to the shipped
  timer, this is the earlier of the two runs.

A timer with no next run shows `not scheduled`. While the timer's own run is in
progress, that is normal: systemd sets the next run when this one ends.

`service:` has these forms:

- `tmpcleaner.service from FILE`: systemd loaded the service from this unit file.
- `tmpcleaner.service from an unknown file`: systemd loaded the service but did
  not report its unit file.
- `tmpcleaner.service not installed`: systemd found no such unit.
- `tmpcleaner.service` and any other load state, such as `masked`, or `unknown`
  when systemd reported none.

When systemd has not loaded the service, the report ends at the `service:` line.

`rehearsal:` has these forms:

- `off`: timer runs do not rehearse.
- `on (TMPCLEANER_PREVIEW=1 in Environment=): timer runs remove nothing`: the
  service's `Environment=` enables it.
- `on (TMPCLEANER_PREVIEW=1 in FILE): timer runs remove nothing`: the service's
  `EnvironmentFile=` enables it. `FILE` is the `--env-file` path.
- `on (--dry-run in ExecStart=): timer runs remove nothing`: every `ExecStart=`
  command that runs `tmpcleaner` gives it `--dry-run`. This form comes before
  the others. An argument that names an installed `tmpcleaner` counts as running
  it. A shell command line that goes on after `tmpcleaner` (`;`, `&` or `|`)
  counts as one that cleans.
- `unknown (pass the EnvironmentFile= as --env-file=FILE to check it)`: the
  service reads an `EnvironmentFile=` that `--env-file` does not cover.

An optional `EnvironmentFile=-PATH` whose path does not exist is not read, as
systemd reads nothing from it, so `Environment=` alone decides rehearsal. The
entry still counts as read when a dangling symlink lies at the path, when the
path holds a wildcard or a backslash, or when a directory on it cannot be
searched by the caller. A service that reads two or more existing
`EnvironmentFile=` entries stays `unknown`, because `--env-file` covers only
one file.
When the service reads no `EnvironmentFile=`, `--status` ignores `--env-file`
for rehearsal and adds a [warning](#status-warnings) that the service does not
read it.

When the service uses `TMPCLEANER_PREVIEW=summary`, the line shows that value in
place of `TMPCLEANER_PREVIEW=1`.

The report does not see a rehearsal that `ExecStart=` turns on in another way:
in a wrapper script, with `env TMPCLEANER_PREVIEW=1`, or through an `--env-file=`
option. It does not notice either when a command only reports, such as
`tmpcleaner --print-rules`. Check the `service command:` line for these.

`last run:` has seven forms:

- `none recorded`: systemd has no finished run on record. It forgets a successful
  run that was started by hand while the timer was inactive.
- `running now`: a run is in progress.
- `succeeded (exit status 0) at TIME`: the last run succeeded.
- `skipped (ExecCondition=)`: an `ExecCondition=` of your own drop-in kept the
  last run from starting. systemd does not count that as a failure, and it does
  not change the exit status.
- `failed (RESULT, exit status N) at TIME`: the last run failed. `RESULT` is
  systemd's name for the cause, such as `exit-code` or `timeout`.
- `failed (RESULT, main process not started)`: systemd could not start the
  command (`ExecMainCode=0`), for example because a required `EnvironmentFile=`
  is missing.
- `failed (RESULT, main process still running)`: systemd gave up on the run, for
  example after `TimeoutStartSec=`, and its process has not ended yet.

When a signal ended the run, `signal N` replaces `exit status N`
(`ExecMainCode=2` in systemd). After a core dump it is `signal N, core dumped`
(`ExecMainCode=3`).

### Status warnings

Each problem that the report finds adds a line that starts with `warning:`.
The table lists the text after that label, roughly in the order of the report.
The JSON `warnings` array holds the same text. Words in angle brackets stand for
a path or a value.

A warning keeps the exit status, except for the `--max-run-age` warning. With
`--require-ready`, every warning makes the command exit `1`.

Some rows name an effective setting. That is the value from the caller's
environment. If it is unset there, the `--env-file` value counts, and then the
value in the service's `Environment=`. An invalid value gets no row here. The
configuration check reports it instead. On systemd older than 256 that check does
not run, as [Status report](#status-report) explains.

Some unit settings harm a run without a warning here.
[Harden the service further](configuration.md#harden-the-service-further) lists
the settings to keep out of the service.

| Warning | Meaning | Remedy |
| --- | --- | --- |
| `<file> is ignored; only *.conf drop-ins are read` | A regular file or symlink in the drop-in directory has a name that does not end in `.conf`. Its rules do not apply. A name that starts with a dot gives no warning. | Rename it to end in `.conf`, or move it out of the directory. |
| `<pending file> exists; merge new defaults into <config file>; review it with: <command>` | An upgrade left new defaults beside the configuration file, in a `.new` or `.pacnew` copy. The command is `tmpcleaner --check-config` with `--review-defaults=new` or `--review-defaults=pacnew`. It starts with `TMPCLEANER_CONF=` and the file when the configuration file is not `/etc/tmpcleaner/tmpcleaner.conf`. | Follow [Merge new defaults after an upgrade](configuration.md#merge-new-defaults-after-an-upgrade). |
| `metrics directory <directory> is missing or not a directory; runs cannot write metrics` | The effective `TMPCLEANER_METRICS` names a file in this directory. The metrics checks create and change nothing. A missing directory gives no warning when systemd creates it at each start of the loaded `tmpcleaner.service`: a `RuntimeDirectory=`, `StateDirectory=`, `CacheDirectory=`, `LogsDirectory=` or `ConfigurationDirectory=` directory, or a parent of one. This check follows symlinks too: a directory matches when it matches either as written or as the directory it leads to, so `/var/run/tmpcleaner` matches `RuntimeDirectory=tmpcleaner` where `/var/run` leads to `/run`. There is no warning either when you may not search a directory on the path, because the report cannot tell then whether the metrics directory exists; `sudo tmpcleaner --status` can. | Create the directory, or correct the setting. If `ReadWritePaths=` names the missing directory, the service does not start until it exists. |
| `metrics target <file> is a directory or symlink to a directory; runs cannot write metrics` | The effective `TMPCLEANER_METRICS` path itself leads to a directory. The check does not read or judge the contents of a `.prom` file. | Move the directory or symlink away, or choose another file name. |
| `metrics lock <path> is a symlink or not a directory; runs cannot write metrics` | Runs lock a directory beside the `.prom` file. It has the same name with `.lck` in place of `.prom`. Something else has that name. | Move it away. The next run that writes metrics creates the lock directory. |
| `/tmp is mounted read-only; cleanup cannot remove entries` | `/proc/self/mountinfo` lists `ro` in the per-mount or superblock options of `/tmp`. A disk error can cause this on a file system mounted with `errors=remount-ro`. | Find the cause, then make `/tmp` writable again. |
| `tmpcleaner.service --max-run-age=<duration> check failed (<reason>)` | The check could not confirm a recent run, so the command exits `1`. See [Run age reasons](#run-age-reasons). | Read `journalctl -u tmpcleaner.service` and the `timer:` line. |
| `<unit file> shadows <directory>/<unit>` | systemd uses the first file for `tmpcleaner.timer` or `tmpcleaner.service`. That file hides the second one, which is in a lower-priority unit directory. A source install and a package on the same host cause this. | Remove the copy that you do not want, then run `sudo systemctl daemon-reload`. See [Migrating from a source install](installation.md#migrating-from-a-source-install). |
| `<unit> changed on disk; run: systemctl daemon-reload` | systemd reports `NeedDaemonReload=yes` for the loaded `tmpcleaner.timer` or `tmpcleaner.service`. It still uses the old settings. | Run `sudo systemctl daemon-reload`. |
| `tmpcleaner.timer targets <unit> (expected tmpcleaner.service)` | The loaded timer's `Unit=` is neither `tmpcleaner.service` nor one of the aliases in the service's `Names=`. The `timer:` line then has no start or enable hint. A missing, empty or unknown `Unit=` gives no warning. | Run `sudo systemctl edit tmpcleaner.timer` and set `Unit=tmpcleaner.service` in the `[Timer]` section. |
| `tmpcleaner.service has PrivateTmp=<value>; the service cleans a private /tmp instead of the real /tmp` | `PrivateTmp=` has a value other than `no`, such as `yes` or `disconnected`. | Set `PrivateTmp=no` for the service. |
| `tmpcleaner.service ReadOnlyPaths= covers /tmp without ReadWritePaths= covering /tmp; cleanup cannot remove entries` | `ReadOnlyPaths=` names `/tmp` or `/`, and no `ReadWritePaths=` entry that covers `/tmp` is more specific. When both settings name the same path, the more restrictive one wins, so `ReadWritePaths=/tmp` does not lift `ReadOnlyPaths=/tmp`. | Remove the `ReadOnlyPaths=` entry. Or name only a directory above `/tmp` there, and keep `ReadWritePaths=/tmp`. |
| `tmpcleaner.service has ProtectSystem=strict without ReadWritePaths= covering /tmp; cleanup cannot remove entries` | `ProtectSystem=strict` makes `/tmp` read-only for the service, and no `ReadWritePaths=` entry covers `/tmp`. `ReadWritePaths=/` does not count, because `strict` makes `/` itself read-only. | Add `ReadWritePaths=/tmp`, as the shipped service does. |
| `tmpcleaner.service ReadOnlyPaths= blocks writes to metrics directory <directory>; allow the directory with ReadWritePaths=` | A `ReadOnlyPaths=` entry covers the directory of the effective `TMPCLEANER_METRICS`. No [writable path](#writable-paths-for-metrics) lifts the block. | Add the whole directory to `ReadWritePaths=`, as in [Prometheus metrics](#prometheus-metrics). If `ReadOnlyPaths=` names that same directory, remove the entry there. |
| `tmpcleaner.service ProtectSystem=<value> blocks writes to metrics directory <directory>; allow the directory with ReadWritePaths=` | `strict` blocks every directory outside the API file systems `/dev`, `/proc` and `/sys`, but leaves `/home`, `/root` and `/run/user` to `ProtectHome=`. `full` blocks `/usr`, `/boot`, `/efi` and `/etc`. `yes` blocks `/usr`, `/boot` and `/efi`. No [writable path](#writable-paths-for-metrics) lifts the block. | Add the whole directory to `ReadWritePaths=`, as in [Prometheus metrics](#prometheus-metrics). That does not help when the metrics directory is itself one that the value makes read-only (`/` for `strict`, the listed ones for `full` and `yes`): choose a directory below it. |
| `tmpcleaner.service ProtectHome=<value> blocks writes to metrics directory <directory>; runs cannot write metrics` | The metrics directory is in `/home`, `/root` or `/run/user`. `yes` and `tmpfs` block it even when `ReadWritePaths=` names it. `read-only` blocks it unless a [writable path](#writable-paths-for-metrics) lifts the block. | Choose a directory outside these three. With `read-only`, you can add the whole directory to `ReadWritePaths=` instead, unless it is one of these three itself. |
| `metrics directory <directory> is in tmpcleaner.service RuntimeDirectory=, which systemd removes when the service stops; runs cannot keep metrics` | The directory of the effective `TMPCLEANER_METRICS` is a `RuntimeDirectory=` directory under `/run`, or below one. Runs can write there, but systemd deletes the directory each time the service stops, unless `RuntimeDirectoryPreserve=yes`. `restart` keeps it only across restarts. The `.prom` file vanishes after every run, and the `_total` counters start again at the next run. | Choose a persistent directory, as in [Prometheus metrics](#prometheus-metrics). |
| `tmpcleaner.service has DynamicUser=yes; running unprivileged hides other users' open files from in-use protection` | The service does not run as root. It cannot see which files other users have open. | Remove `DynamicUser=yes`. |
| `tmpcleaner.service has User=<user>; running as a non-root user hides other users' open files from in-use protection` | The cause is the same as for `DynamicUser=yes`. An empty `User=`, `root` and `0` give no warning. | Remove `User=`, so that the service runs as root. |
| `tmpcleaner.service has PrivatePIDs=yes; the service sees only its own processes, so in-use protection cannot work` | The service has a PID namespace of its own. When the unit starts tmpcleaner directly, the run is PID 1, sees only itself and refuses. Behind a wrapper that stays its parent, the run only warns and can remove files that hidden processes hold open. With [`TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`](configuration.md#require-complete-protection-walks) it refuses. Any other visible process, such as the reader of its output in a pipe, silences the warning. Such files can then be removed also with that setting. | Remove `PrivatePIDs=yes`. |
| `tmpcleaner.service has PrivateUsers=yes; the user namespace hides other users' open files from in-use protection` | The service has a user namespace of its own, so it may not inspect processes outside it, those of root included. A run warns and can remove files that only those processes hold open. With [`TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`](configuration.md#require-complete-protection-walks) it refuses. systemd reports every mode of `PrivateUsers=` as `yes`. | Remove `PrivateUsers=`, whatever its mode. |
| `tmpcleaner.service CapabilityBoundingSet= lacks CAP_SYS_PTRACE; other users' open files are hidden from in-use protection` | Without this capability, the service may not inspect processes of other users, or root processes with more capabilities than its own. A run warns and can remove files that only those processes hold open. With [`TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`](configuration.md#require-complete-protection-walks) it refuses. `ProtectProc=` alone gives no warning, because it hides nothing from a root service that has the capability. If something outside the unit removes the capability, for example a container manager, the run reports it and `--status` does not. | Remove `CapabilityBoundingSet=`, or keep `CAP_SYS_PTRACE` in the set. |
| `the service runs <program>, which is missing or not executable` | The program of an `ExecStart=` command is not an executable file, so the command cannot run. A name without a path is looked up where systemd looks: `/usr/local/sbin`, `/usr/local/bin`, `/usr/sbin` and `/usr/bin`; `ExecSearchPath=` is not taken into account. Without root, the warning also appears for a program that only root may execute, and is left out for one below a directory that you may not search. `sudo tmpcleaner --status` gives the right answer. | Install the program again, or correct `ExecStart=`. |
| `tmpcleaner on PATH is <file>, but the service runs <program>` | The `tmpcleaner` that you run by name is not a copy that the service runs. The service runs a copy when any `ExecStart=` command starts it directly, or names it as an argument of a wrapper such as `flock` or `nice`, with an absolute path or as plain `tmpcleaner`. | Remove the copy that you do not want, or put the service's copy first on `PATH`. |
| `another tmpcleaner is installed at <file>; the service runs <program>` | `/usr/local/bin/tmpcleaner` or `/usr/bin/tmpcleaner` exists, and the service does not run it. The wrapper rule of the row above applies. A copy that the row above names is not reported again. | Remove the copy that you do not want. See [Migrating from a source install](installation.md#migrating-from-a-source-install). |
| `TMPCLEANER_CLEANUP_TIMEOUT=<seconds>s is not shorter than tmpcleaner.service TimeoutStartSec=<time>; systemd may stop the service before cleanup times out` | The effective `TMPCLEANER_CLEANUP_TIMEOUT` is equal to or longer than the service's `TimeoutStartSec=` (`TimeoutStartUSec` in `systemctl show`). A `TimeoutStartSec=` that is `infinity`, zero or unset gives no warning. | Choose a shorter `TMPCLEANER_CLEANUP_TIMEOUT`. See [Bound how long cleanup runs](configuration.md#bound-how-long-cleanup-runs). |
| `--env-file <file> is not an EnvironmentFile= of tmpcleaner.service; its settings were checked but the service does not read them` | The loaded `tmpcleaner.service` reads no `EnvironmentFile=`: it lists none, or only optional ones whose paths do not exist. The `--env-file` settings still feed the configuration check and the metrics and timeout warnings, so the report validates settings that timer runs never use. A run without `--env-file`, an `--env-file` that matches a read `EnvironmentFile=`, and a service that is not loaded give no warning. | Pass the file that the service reads, or add `EnvironmentFile=<file>` to the service. |

Warnings from the `--check-config` check go to stderr with a `tmpcleaner:`
prefix, not to the report. The JSON `warnings` array includes them.

### Writable paths for metrics

The `ReadOnlyPaths=`, `ProtectSystem=` and `ProtectHome=` warnings about the
metrics directory take the service's writable paths into account. These paths
count when they cover the metrics directory:

- every `ReadWritePaths=` entry
- the directories of `RuntimeDirectory=` under `/run`, `StateDirectory=` under
  `/var/lib`, `CacheDirectory=` under `/var/cache`, `LogsDirectory=` under
  `/var/log` and `ConfigurationDirectory=` under `/etc`. A `RuntimeDirectory=`
  directory is writable, but systemd removes it when the service stops, so
  metrics there do not last; `--status` warns about it
- `/tmp` and `/var/tmp`, when `PrivateTmp=` has a value other than `no`

A writable path lifts a block only when it is more specific than the blocked
path. When two settings name the same path, the more restrictive one wins. For
example, neither `ReadWritePaths=/` nor `ReadWritePaths=/usr` lifts the block
that `ProtectSystem=full` puts on `/usr`, but `ReadWritePaths=/usr/local` lifts
it for `/usr/local`. An entry for the `.prom` file alone does not count, because
runs also create a temporary file and the lock directory beside it.

systemd follows symlinks in the paths of the service's file system view, so
these checks also follow them in the metrics directory. A directory reached
through a symlink, such as `/var/run/tmpcleaner` where `/var/run` leads to
`/run`, gets the same verdict as the directory it leads to. The
`ProtectSystem=` and `RuntimeDirectory=` checks look only at that resolved
directory. A `ReadWritePaths=` or `ReadOnlyPaths=` entry covers the metrics
directory when it covers either spelling, so an entry written through the same
symlink still counts. The `ProtectHome=` check also accepts either spelling.
The entries themselves are compared as written. The warnings name the
directory as configured.

### Run age reasons

The `--max-run-age` warning gives one of these reasons:

| Reason | Meaning |
| --- | --- |
| `the last successful run was N seconds ago` | The last run succeeded, but longer ago than the limit. |
| `the run in progress started N seconds ago` | A run is in progress and started longer ago than the limit. |
| `the last run failed` | The `last run:` line gives the details. |
| `no successful completion is confirmed` | systemd did not report the result of the last run, or `ExecCondition=` skipped that run. |
| `no completion timestamp is recorded` | systemd has no completed run on record, and the system has been up longer than the limit, or `/proc/uptime` cannot be read or parsed. |
| `no start timestamp is recorded` | systemd has no start on record for the run in progress. This fails however long the system has been up. |
| `the completion timestamp is in the future` | The run ended later than the current system time. |
| `the completion timestamp is unparseable` | systemd returned a time in an unexpected form. |
| `the Unix completion timestamp query failed` | `systemctl --timestamp=unix` failed. It needs systemd 251 or newer. |
| `the completion timestamp could not be checked` | The comparison with the current time failed. |
| `the current time is unavailable` | `date` did not return the current time. |
| `systemd is unavailable` | `systemctl` is missing, cannot reach systemd, or runs in a chroot. |
| `the service is not loaded` | systemd has not loaded `tmpcleaner.service`. |

While a run is in progress, the other timestamp reasons say `start` in place
of `completion`.

## Timer status

Use `tmpcleaner --status --require-ready` as an installation or monitoring
gate. Exit `0` requires a validated configuration, available systemd, a loaded,
active and scheduled timer with no start or enable hint or reported target
mismatch, a loaded service with rehearsal off and no failed last run, and no
warnings from status or its configuration check. An unmet readiness condition
exits `1` and appears in the usual report or diagnostics. A timer whose own run is
in progress counts as scheduled, so add `--max-run-age` to notice a run that hangs.
The gate cannot pass on systemd older than 256, as [Status report](#status-report)
explains.

Use `tmpcleaner --status --max-run-age=1h` to check for stalled runs without
Prometheus. Choose a limit that allows for the timer interval and scheduling
delays. systemd keeps no completion timestamp across a reboot, and the shipped
timer first runs 5 minutes after boot, so a missing completion fails the check
only once the system has been up longer than the limit. The timer does not count
time spent in suspend, but the check does: after a suspend longer than the limit
it fails until the next timer run, up to 15 minutes later. In a container,
`/proc/uptime` can show the uptime of the host, so the check can also fail
between the start of the container and the first run. The check requires
systemd >= 251. It uses `systemctl --timestamp=unix` to read the service
completion timestamp in Unix seconds and compares it with
the current time. A successful completion exactly at the limit passes. While a
run is in progress, the check reads that run's start timestamp instead and
passes if the run started within the limit, so a probe during a normal run
raises no alarm. Otherwise the command exits `1` with a warning that names the
limit and the [reason](#run-age-reasons). The service state, the result and
both timestamps come from one `systemctl show` taken after the configuration
check, so a run that starts or ends while the report is being built is judged
by its new state.
The check also works with `--require-ready` and `--env-file=FILE`.

The timer schedule and run history come from systemd itself:

```sh
systemctl list-timers tmpcleaner.timer
journalctl -u tmpcleaner.service
journalctl -p warning -u tmpcleaner.service
```

## JSON status records

Run `tmpcleaner --status --json --require-ready` for automated installation
and live-timer checks. Use `tmpcleaner --status --json` for an advisory report.
Add `--env-file=FILE` when the service reads an `EnvironmentFile=`.
When the report is written successfully, the command writes one JSON object on
one stdout line and uses the same exit status as prose. The `exit_status` field
matches the command's exit status. It reports `1` for a failed configuration
check, failed last service run, setup failure, or unmet `--require-ready` or
`--max-run-age=DURATION` condition, and `2` for unsupported arguments. A
run-age failure appears in `warnings`. Early setup failures
such as an unreadable or malformed `--env-file` or a scratch directory that
cannot be created exit `1`. Usage errors exit `2`. In both cases, prose leaves
stdout empty and `--json` still emits a record if it can write the report.
Both formats print the error diagnostic to stderr. Unprobed values remain
unknown. For example, `systemd_available` and the unit objects are `null`.
If formatting or writing the report fails, the command prints a diagnostic
to stderr and changes an otherwise successful exit status to `1`.
An existing nonzero exit status takes precedence.
`TMPCLEANER_SUMMARY=json` applies to cleanup and previews. Interactive status
uses prose unless `--json` is passed.

```json
{"tmpcleaner":"status","exit_status":0,"tmpcleaner_version":"2.1.1","backend":{"version":257,"cleanup":true,"preview":true,"with_sources":true},"config":{"path":"/etc/tmpcleaner/tmpcleaner.conf","verdict":"valid","drop_ins":[]},"tmp_usage":{"percent":12,"blocks_percent":12,"inodes_percent":3},"distribution_cleaner":[{"age":"10d","rule":"q /tmp 1777 root root 10d"}],"systemd_available":true,"distribution_timer":{"load_state":"loaded","unit_file_state":"static","active_state":"active","sub_state":"waiting"},"timer":{"load_state":"loaded","unit_file_state":"enabled","active_state":"active","sub_state":"waiting","last_trigger":null,"next_run":"Tue 2026-12-15 20:30:00 UTC","hint":null},"service":{"load_state":"loaded","unit_file_state":"static","active_state":"inactive","sub_state":"dead","fragment_path":"/usr/lib/systemd/system/tmpcleaner.service","drop_in_paths":null,"commands":["/usr/bin/tmpcleaner"],"environment":null,"environment_files":null},"rehearsal":{"state":"off","preview":null,"source":null,"env_file":null},"last_run":{"state":"none","result":null,"exit_code":null,"signal":null,"core_dumped":null,"timestamp":null},"warnings":[]}
```

Every top-level key and every key within an object is present. Unavailable
values are `null`. Lists with no reported entries are `[]`.

- `tmpcleaner` is always `"status"`. `exit_status` is the command's exit status.
- `tmpcleaner_version` is the string that `tmpcleaner --version` prints after the program name. It names the copy that writes the record, not the copy the service runs. It is present in every record, also in one for a usage error.
- `backend` gives the numeric `systemd-tmpfiles` `version` and capability booleans. `cleanup` covers cleanup runs. `preview` covers previews, checks, and configuration validation. `with_sources` covers `--with-sources`.
- `config.path` is the plain path of the main configuration file. `config.verdict` is `valid`, `invalid`, or `unchecked` on a known backend older than 256. `drop_ins` lists active configuration paths in C-locale order.
- `tmp_usage` contains integer percentages. `percent` is the larger of `blocks_percent` and `inodes_percent`. `distribution_cleaner` is an array of `age` and `rule` pairs, empty when the distribution applies no age limit to `/tmp`, and `null` when the probe failed or was skipped.
- `systemd_available` is a boolean once queried. The unit objects `distribution_timer`, `timer` and `service` are `null` when systemd is unavailable. Each one gives the systemd states `load_state`, `unit_file_state`, `active_state` and `sub_state`. A queried unit that is missing has `load_state:"not-found"`. The service's `unit_file_state` and `sub_state` are `null` unless it is loaded. The timer's `last_trigger` and `next_run` are systemd timestamp strings or `null` when absent. If `systemctl list-timers` gives no date for a timer that counts from boot, `next_run` is the time since boot and ends in ` after boot`. The service's `fragment_path` is the plain path of its unit file. Its `commands` lists command lines. Its `drop_in_paths`, `environment` and `environment_files` are systemd display strings.
- `timer.hint` gives the command that makes `tmpcleaner.timer` ready. It is `null` when the timer is enabled and active, when the timer is not loaded, or when it targets a unit other than `tmpcleaner.service`. A wrong target is reported in `warnings` instead. Unit files in the state `enabled-runtime`, `static`, `generated` or `transient` count as enabled here. Otherwise the hint is one of three strings:
  - `start it with: systemctl start tmpcleaner.timer` when the timer is enabled but not active.
  - `enable it with: systemctl enable tmpcleaner.timer` when the timer is active but not enabled.
  - `start it with: systemctl enable --now tmpcleaner.timer` when the timer is neither enabled nor active.
- `rehearsal.state` is `on`, `off`, or `unknown` when an environment file is unchecked. It is `null` when systemd is unavailable or the service is not loaded. When on, `preview` is `"1"` or `"summary"`, and `source` is `"Environment"`, `"EnvironmentFile"` or `"ExecStart"`. `env_file` gives the path for `"EnvironmentFile"`. For `"ExecStart"`, which means `--dry-run` on the command line, `preview` is always `"1"`.
- `last_run.state` is `none`, `running`, `succeeded`, `skipped`, or `failed`. The record carries systemd's `result` and `timestamp` where available, with a numeric `exit_code` for a normal termination or a numeric `signal` and boolean `core_dumped` for a signal termination. All three are `null` when systemd did not start the main process or when it has not ended yet; a `skipped` run has no `result` and `timestamp` either. `last_run` is `null` if the service could not be inspected.
- `warnings` contains advisory messages in the order they appear in prose, including warnings from `--check-config`. Configuration diagnostics still go to stderr with their original severity. The JSON record escapes control bytes and encodes each malformed UTF-8 byte as `\ufffd`.

## Cleanup and rehearsal logs

With `TMPCLEANER_PREVIEW=1` in the service environment, each scheduled run
logs this notice followed by the usual `--dry-run` paths, removal estimates
and per-entry breakdown:

```text
tmpcleaner: TMPCLEANER_PREVIEW=1: previewing only, nothing is removed
```

With `TMPCLEANER_PREVIEW=summary`, each scheduled run omits the informational
per-path `Would remove`/`Would restore` lines while keeping backend warnings
and errors, removal estimates and the per-entry breakdown, preceded by:

```text
tmpcleaner: TMPCLEANER_PREVIEW=summary: previewing summary only, nothing is removed
```

These runs remove nothing and leave metrics files untouched. With
`TMPCLEANER_SUMMARY=json` they emit a [preview record](#preview-records) with
the would-remove counts instead of a completion record. Read them with
`journalctl -u tmpcleaner`; see [timer rehearsal](configuration.md#rehearse-timer-runs)
for the drop-in and how to start normal cleanup afterward.

By default, each real run that obtains disappearance counts logs a prose summary,
including runs that remove nothing:

```text
tmpcleaner: 3 files and 2 directories disappeared during the run
```

The counts compare listings of the cleaned trees taken just before and just
after the run, including roots selected by `d`, `D`, `e`, `v`, `q`, `Q`, `C`,
`r`, and `R` rules and their modifiers. They also cover directories matched by
an `X` rule with an explicit or inherited age, or an `x` rule with an explicit
age. For example, `X /tmp/job-* - - - mM:1h` accounts for removals under each
matching job directory even when it is the only rule. Previews and exclusion
suggestions use the same directories.
A `--prefix=PATH` argument narrows a real run or preview to configured rule
paths at or below PATH, matched before glob expansion, without lifting any
exclusion; see [previews and cleanup filters](cli-reference.md#previews-and-cleanup-filters).

Removed roots themselves count too. Overlapping roots count each path once,
and scratch paths are skipped.
The backend decides which rules apply, including boot-only rules and `r`/`R`
age cleanup (systemd 262 or newer). Names of any shape are counted. If
another process deletes an entry in a selected tree between walks, that
disappearance also counts.
A partial pre-cleanup walk can miss entries that later disappear. A partial
post-cleanup walk can make retained entries appear to have disappeared.
In either case the prose summary gives the observed counts and names the
incomplete walk or walks. A cleanup root that vanishes between walks still
counts as removed.

If tmpcleaner cannot create or sort a snapshot, compare the snapshots, or
generate the removal report, it logs `tmpcleaner: removal counts unavailable`
with the reason and withholds the prose counts and all removal records.
A failed pre-cleanup snapshot still allows cleanup to run. The process returns
the backend's exit status, including `0` when cleanup succeeds.

Cleanup roots must follow the supported path grammar for their rule type.
Unsupported encoded or ambiguous roots stop the run before cleaning. See the
[CLI reference](cli-reference.md#cleanup-rule-paths-and-globs).

When `JOURNAL_STREAM` matches stderr,
`tmpcleaner` prefixes its own warnings with `<4>` and errors with `<3>` so
`journalctl -p warning -u tmpcleaner.service` shows only warnings and errors;
`systemd-tmpfiles` itself logs to the journal as usual, so warnings keep their
severity.

## JSON completion records

Set `TMPCLEANER_SUMMARY=json` to replace the prose disappearance line with
exactly one JSON completion record on stderr for each real run, including
failed runs:

```json
{"tmpcleaner":"run","exit_status":0,"failure":null,"removed_files":3,"removed_directories":2,"removed_bytes":4096,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}
```

### Failure categories

The schema is fixed: `tmpcleaner` is always `"run"`, `exit_status` is the
integer process exit status, and `failure` is `null` on success or one of these
fixed strings on a non-zero exit:

| `failure` | Meaning |
| --- | --- |
| `config` | Failure before option and `TMPCLEANER_*` validation completes, including an unreadable, non-regular, or malformed `--env-file` (or an unknown key or control byte inside it), a missing, unreadable, or non-regular `--drop-in` file (in `--dry-run` previews), a scratch directory that cannot be created, an unreadable configuration file or drop-in, a missing, non-directory, or unreadable `TMPCLEANER_CONF_D`, an `--exclude-prefix` or `--exclude-from0` path outside `/tmp`, an `--exclude-from0` file that is not a readable regular file, or a real run aborted before cleanup because the main configuration file, drop-in directory, or a `*.conf` drop-in changed or became unreadable during preparation (`tmpcleaner: configuration changed during preparation; nothing was removed`). |
| `protection` | Rule generation failed, including unreadable or malformed mount information, a `cannot preserve directory access time` refusal, an in-use scan failure, an incomplete strict protection walk, or a rejected configuration rule (an unparsable exclusion, or a cleanup root outside `/tmp` or across a nested `/tmp` mount). |
| `stale-snapshot` | `TMPCLEANER_MAX_SCAN_AGE` refused cleanup because the snapshot was too old or its age could not be determined. |
| `backend` | `systemd-tmpfiles --clean` returned non-zero, including timing out under `TMPCLEANER_CLEANUP_TIMEOUT` (exit `124`, or `137` after `SIGKILL` escalation) or being terminated by signal `N` (exit `128 + N`, emitting `tmpcleaner: systemd-tmpfiles --clean terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr). |
| `signal` | The run received `SIGHUP`, `SIGINT` or `SIGTERM`. |
| `error` | Any other non-zero exit, including a `/tmp` mounted read-only (per-mount or superblock `ro`), an unreadable `/tmp` usage in pressure mode, and a missing `/proc`. |

`removed_files` and `removed_directories` are
non-negative integer disappearance counts. `removed_bytes` is the non-negative
integer sum of apparent byte sizes (`find` `%s`) of non-directory entries
observed to disappear, as for `tmpcleaner_removed_bytes`. `counts_available` is
a JSON boolean. Successful runs with counts available use `true`, including
zero removals. Failures before or during cleanup use `false` and zero counts
and bytes, even if the backend removed some paths before failing. A successful
run also uses `false` and zeros when either walk is incomplete or removal
accounting fails.

`pressure_active` is a JSON boolean: `true` when pressure mode selected
`TMPCLEANER_FULL_AGE` for the aged `d` and `D` rules, even if a later step
failed, and `false` otherwise, including usage errors that stop before the
`/tmp` usage check. It matches `tmpcleaner_pressure_mode_active` in the same
run's metrics.

`partial_protection_walk` is a JSON boolean or `null`: `true` when access to a
live process was incomplete, or the `/tmp` inode walk, after visiting its root,
or the `.tmpcleaner-keep` marker walk
[missed something](configuration.md#require-complete-protection-walks) (both
tolerated partial walks and strict refusals, even if a later step failed);
`false` when the protection walks completed; and `null` when completeness is
unknown (such as early configuration or scan failures). It matches
`tmpcleaner_partial_protection_walk` (`1`, `0`, or `NaN`) in the same run's
metrics.

If either walk is incomplete, `TMPCLEANER_LIST=nul` leaves stdout empty.
`TMPCLEANER_LIST=1` and `TMPCLEANER_LIST=top` withhold their removal records
and warn once on stderr, naming the incomplete walk or walks. For example, a
partial first walk logs
`tmpcleaner: removal list withheld: the pre-cleanup walk was incomplete`.

The exit handler writes the record as one line, without a journal severity
prefix. Warnings, errors and backend logs may still appear on stderr; collectors
can select the JSON record by its `tmpcleaner` field. `SIGHUP`, `SIGINT` and
`SIGTERM` produce exit statuses `129`, `130` and `143`; once the exit handler has
started, further signals are ignored so the record's status stands. `SIGKILL`
cannot emit a completion record. Setting opt-in
[`TMPCLEANER_CLEANUP_TIMEOUT`](configuration.md#bound-how-long-cleanup-runs)
below `tmpcleaner.service`'s `TimeoutStartSec` stops a hung
`systemd-tmpfiles --clean` cleanly with exit `124` (or `137` on `SIGKILL`
escalation) and `failure="backend"` while still running post-cleanup
accounting and emitting the completion record and Prometheus metrics.

Only real runs emit a completion record. Only `--dry-run` previews, explicit or
from `TMPCLEANER_PREVIEW`, emit a [preview record](#preview-records). No other
mode emits a JSON record in response to `TMPCLEANER_SUMMARY=json`, including
when it fails.

Unset or empty preserves the default prose output; enabling it leaves exit
statuses unchanged. Any value other than `json` or empty stops the run before
cleaning. Enable journal collection with
`sudo systemctl edit tmpcleaner.service`:

```ini
[Service]
Environment=TMPCLEANER_SUMMARY=json
```

This requires no collector directory or additional `ReadWritePaths` access.
It can be combined with removal listings and Prometheus metrics.
Real runs collect sizes only when JSON summaries or Prometheus metrics are enabled,
or with `TMPCLEANER_LIST=top` and `TMPCLEANER_TOP=bytes`.

## Removal listings

`TMPCLEANER_LIST=1` adds escaped path records on stderr. `TMPCLEANER_LIST=nul`
instead exports each path observed to disappear once as raw bytes plus NUL on
stdout, including directories, without type prefixes or an ordering guarantee.
The summary and backend output stay on stderr in this mode. These are observed
disappearances, including other processes' deletions, rather than proof that
tmpcleaner deleted each path. Check the exit status when consuming the list.
With two complete walks, it can include paths removed before a backend
failure. Removal listing settings apply only to real runs.

## Prometheus metrics

When `TMPCLEANER_METRICS` is set to the absolute path of a `*.prom` file (for
example `/var/lib/node_exporter/textfile_collector/tmpcleaner.prom`), each real
run atomically writes `tmpcleaner_removed_files`,
`tmpcleaner_removed_directories`, `tmpcleaner_removed_bytes`,
`tmpcleaner_counts_available`, `tmpcleaner_protected_paths`, `tmpcleaner_marked_directories`,
`tmpcleaner_expired_markers`, `tmpcleaner_partial_protection_walk`,
`tmpcleaner_last_run_timestamp_seconds`,
`tmpcleaner_last_success_timestamp_seconds`, `tmpcleaner_last_exit_status`,
`tmpcleaner_last_failure`, `tmpcleaner_pressure_mode_active`,
`tmpcleaner_last_run_duration_seconds`, and `tmpcleaner_scan_duration_seconds`
gauges, together with five cumulative counters (`tmpcleaner_runs_total`,
`tmpcleaner_failures_total`, `tmpcleaner_removed_files_total`,
`tmpcleaner_removed_directories_total`, and `tmpcleaner_removed_bytes_total`),
for the Prometheus `node_exporter` textfile collector.
Only real runs write the metrics file. No other mode touches it, including a
preview from `TMPCLEANER_PREVIEW`. A write failure logs one line to stderr
without changing the run's exit status.

Publication serializes concurrent runs on a persistent sibling `<name>.lck`
directory in the textfile collector directory (for example `tmpcleaner.lck`
alongside `tmpcleaner.prom`). Keeping `<name>.lck` across runs lets concurrent
writers lock the same inode without matching `*.prom`, and ensures the
read-increment-write of prior counters and
`tmpcleaner_last_success_timestamp_seconds` is serialized across overlapping
runs. `tmpcleaner` creates
`<name>.lck` with mode `0700`, requires it to be a non-symlink directory owned
by the invoking user, and acquires an exclusive `flock` with a 10-second
timeout (`flock -w 10`). If `<name>.lck` is a symlink, not a directory, owned
by another user, or contended past 10 seconds, publication is skipped, any
staged temporary file is removed, and `tmpcleaner` logs `cannot write metrics`
to stderr while leaving the existing `.prom` file and cleanup exit status
intact.

`tmpcleaner_removed_bytes` is the summed apparent byte size (`find` `%s`) of
non-directory entries observed to disappear during the run, or `0` when the
run cannot obtain complete counts.

`tmpcleaner_counts_available` is `1` when a successful run obtains counts
from two complete walks, even when all three removal gauges are zero. If
either walk is incomplete or removal accounting fails, all three removal
gauges and the availability gauge are `0`. A failed run also sets the
availability gauge to `0`. A backend failure after two complete walks still
publishes the observed removal gauges next to that `0`, while the JSON record
of the same run reports zero counts and `counts_available:false`.

`tmpcleaner_protected_paths` is the number of unique in-use `/tmp` paths the
last run protected from cleanup (excluding the scratch directory and its
descendants, as `--print-in-use0` reports), or `0` when the run failed before
its cleanup rules were generated. If the rules were generated but exporting,
sorting or counting the in-use paths then fails, the gauge is `NaN` (the paths
were protected, but their number is unknown) and the run logs the warning
`cannot count protected in-use paths`. The number includes each directory or
file below `/tmp` that is mounted elsewhere or is a mount point in another
mount namespace, each layer of a mounted overlay, each symbolic link that leads
to one, each mounted image file and each Btrfs subvolume there, also below a
path that an exclusion keeps anyway: each running service with `PrivateTmp=`
adds one.

`tmpcleaner_marked_directories` is the number of `/tmp` directories
`.tmpcleaner-keep` markers kept in the last run, or `0` when the run failed
before its cleanup rules were generated. If the rules were generated but
sorting or counting the marker directories then fails, the gauge is `NaN`
and the run logs the warning `cannot count marked directories`. A value
that keeps growing means markers were left behind; `sudo tmpcleaner --print-markers0 | tr '\0' '\n'` lists exactly the
directories the gauge counts (active markers only, symlinks and nested mounts
skipped).
With `TMPCLEANER_MARKER_AGE` set, only markers modified within that duration
count; expired markers no longer protect their directories, and the run
logs the warning `.tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: PATH`
for up to 5 of them, then `... and N more`. Jobs can renew
protection by touching the marker; see
[marker expiry](configuration.md#expire-abandoned-markers).

`tmpcleaner_expired_markers` is the number of unique `.tmpcleaner-keep` markers
expired by `TMPCLEANER_MARKER_AGE` during the last run's marker walk, or `0`
when `TMPCLEANER_MARKER_AGE` is unset or when the run failed before its cleanup
rules were generated. Unlike the stderr warning (which caps at five paths),
this gauge reports the exact count of expired markers found in the walk. To list
every expired `.tmpcleaner-keep` path the gauge counts without the five-path cap
or `?`-masked control bytes, run
`sudo env TMPCLEANER_MARKER_AGE=1h tmpcleaner --print-expired-markers0 | xargs -0 -r stat --`
(it prints nothing when `TMPCLEANER_MARKER_AGE` is unset). If
`TMPCLEANER_MARKER_AGE` is set and the rules were generated, but sorting or
counting the expired markers fails, the gauge is `NaN` and the run logs the
warning `cannot count expired markers`. Alerting on `tmpcleaner_expired_markers > 0`
separates abandoned jobs whose markers expired from finished jobs that removed
their markers cleanly:

```yaml
groups:
  - name: tmpcleaner-markers
    rules:
      - alert: TmpcleanerExpiredMarkers
        expr: tmpcleaner_expired_markers > 0
```

These three gauges are computed only after rule generation succeeds, and a count
failure there never changes the run's exit status. A failure before that
point, even after a successful in-use scan, still publishes `0` for all three:
refused cleanup rules, an exclusion rule that fails to parse, or an
incomplete marker walk under `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1` leaves
them at `0` just like a failed scan.

In Prometheus, `NaN` compares false with everything except through `!=`, so a
threshold alert such as `tmpcleaner_protected_paths == 0` stays silent while a
gauge is `NaN`. PromQL has no `isnan`; match the unknown value with `x != x`:

```yaml
groups:
  - name: tmpcleaner-counts
    rules:
      - alert: TmpcleanerCountUnknown
        expr: tmpcleaner_protected_paths != tmpcleaner_protected_paths or tmpcleaner_marked_directories != tmpcleaner_marked_directories or tmpcleaner_expired_markers != tmpcleaner_expired_markers
```

`tmpcleaner_partial_protection_walk` is `1` when access to a live process is
incomplete, or the `/tmp` inode walk, after visiting its root, or the
`.tmpcleaner-keep` marker walk
[missed something](configuration.md#require-complete-protection-walks). The
process warning `incomplete visibility into live processes` includes an affected
`/proc` path or one of the reasons why `/proc` can hide processes:

- `only this run and its parents are visible`: the run has a PID namespace of
  its own, or no other process runs in its container. As PID 1 it refuses.
- `/proc/1 cannot be read, as with hidepid=`: `/proc` hides or denies the
  processes of others.
- `/proc has hidepid=MODE and this run lacks CAP_SYS_PTRACE`: other processes
  can be hidden although PID 1 is visible.

A worker exiting or closing a descriptor during the scan leaves the gauge
at `0` if the other protections complete.

Both tolerated partial scans and strict refusals set the gauge to `1`, even if
a later step fails. It is `0` when the scans complete and `NaN` when
completeness is unknown. The following alert identifies partial scans.

```yaml
groups:
  - name: tmpcleaner-protection
    rules:
      - alert: TmpcleanerPartialProtectionWalk
        expr: tmpcleaner_partial_protection_walk == 1
```

`tmpcleaner_last_success_timestamp_seconds` is the Unix completion timestamp of
the last real run that exited `0`. Failed runs carry forward the previous value
from an existing metrics file, or write `0` when no prior successful timestamp
is recorded.

```yaml
groups:
  - name: tmpcleaner
    rules:
      - alert: TmpcleanerStalled
        expr: time() - tmpcleaner_last_success_timestamp_seconds > 3600 and tmpcleaner_last_success_timestamp_seconds > 0
        for: 15m
```

The 3600 threshold allows four cycles of the 15-minute timer interval before
alerting, while a value of `0` means the cleaner has never succeeded since
metrics were enabled (`tmpcleaner_last_success_timestamp_seconds == 0 and
tmpcleaner_last_exit_status != 0`).

On hosts without Prometheus, use `tmpcleaner --status --max-run-age=1h` as
an exit-status check against the latest service run reported by systemd.

`tmpcleaner_last_failure{category="..."}` publishes one series for each
failure category in the JSON summary's fixed set (`config`, `protection`,
`stale-snapshot`, `backend`, `signal`, and `error`), using the same
exit-status and failure classification. A failed run sets its category to `1`
and the remaining categories to `0`; a successful run sets all six series to
`0`.

`tmpcleaner_pressure_mode_active` is `1` when the run selected the pressure age
override, including when a later step failed. It is `0` when no override was
selected, including disabled pressure mode and failures before that decision.
This records the decision, not whether any paths were removed.

`tmpcleaner_last_run_duration_seconds` uses `/proc/uptime` to measure elapsed
time from metrics initialization to publication, including failed attempts.
It excludes writing the metrics file and scratch teardown. Values have two
decimal places and are independent of wall-clock changes; unavailable or
invalid timing produces `NaN` while other gauges are still published.
Previews and runs without metrics do not sample duration. This interval does
not exactly match the service's `TimeoutStartSec` interval.

`tmpcleaner_scan_duration_seconds` uses `/proc/uptime` to measure elapsed
seconds from just before the in-use scan to immediately before
`systemd-tmpfiles --clean` runs — covering the in-use scan, marker walk, rule
generation, and pre-cleanup snapshot, while excluding backend deletion and
post-cleanup accounting. It measures the same interval as
`TMPCLEANER_MAX_SCAN_AGE` with two decimal places, even when
`TMPCLEANER_MAX_SCAN_AGE` is unset. When `TMPCLEANER_MAX_SCAN_AGE` refuses a
stale snapshot, the gauge publishes the offending duration; early failures
before cleanup start and unavailable or invalid `/proc/uptime` readings publish
`NaN` (without blocking cleanup when `TMPCLEANER_MAX_SCAN_AGE` is unset).
Previews and runs without `TMPCLEANER_METRICS` or `TMPCLEANER_MAX_SCAN_AGE` do
not sample scan duration. Alerting below your `TMPCLEANER_MAX_SCAN_AGE` limit
(for example at 20 seconds for a 30-second limit) surfaces growing scan latency
before `stale-snapshot` refusals halt cleanup:

```yaml
groups:
  - name: tmpcleaner-scan
    rules:
      - alert: TmpcleanerScanDurationHigh
        expr: tmpcleaner_scan_duration_seconds > 20
        for: 15m
```

Five cumulative `counter` families complement the last-run gauges so Prometheus
can compute multi-hour or daily totals and failure rates with `increase()` and
`rate()` even when scrapes are much more frequent than the 15-minute timer:

- `tmpcleaner_runs_total`: total number of completed real runs that published
  metrics, incremented by `1` on both successful and failed runs.
- `tmpcleaner_failures_total{category="..."}`: total number of failed real runs
  for each fixed failure category (`config`, `protection`, `stale-snapshot`,
  `backend`, `signal`, and `error`). Each series starts at `0`, increments by
  `1` for the active category on a nonzero exit, and stays unchanged on exit
  `0`.
- `tmpcleaner_removed_files_total`, `tmpcleaner_removed_directories_total`, and
  `tmpcleaner_removed_bytes_total`: cumulative files, directories, and apparent
  bytes removed across runs with complete counts (`tmpcleaner_counts_available
  == 1`). Runs without complete counts — including failed runs, backend
  failures after two complete walks, and partial snapshot walks — leave these
  three counters unchanged while still incrementing `tmpcleaner_runs_total`
  (and the active `tmpcleaner_failures_total` series on failure).

Inside the `<name>.lck` flock, `tmpcleaner` reads prior counter values only
when `TMPCLEANER_METRICS` is an existing regular, non-symlink file, adds the
current run's deltas, and publishes the updated totals atomically. Missing or
unparseable prior counter lines default cleanly to `0`. An existing directory or
a symlink pointing to a directory at `TMPCLEANER_METRICS` is refused before
locking or writing with `cannot write metrics` on stderr (leaving it and any
symlink target untouched without changing the run's exit status), while any
other symlink (such as a symlink to a regular file or a dangling symlink) is
replaced atomically without reading or altering its target (so counters start
from `0` plus the current run, and failed runs write `0` for
`tmpcleaner_last_success_timestamp_seconds`). Removing the `.prom` file resets
all counters to `0`, which PromQL `increase()` and `rate()` handle automatically
as a counter reset:

```promql
# Files and bytes removed over the last 24 hours
increase(tmpcleaner_removed_files_total[24h])
increase(tmpcleaner_removed_bytes_total[24h])

# Failure rate per second by category over the last hour
rate(tmpcleaner_failures_total[1h])

# Total failures by category over the last 24 hours
sum by (category) (increase(tmpcleaner_failures_total[24h]))
```

```yaml
groups:
  - name: tmpcleaner-counters
    rules:
      - alert: TmpcleanerFailuresIncreasing
        expr: sum(increase(tmpcleaner_failures_total[1h])) > 0
```

Metrics publication is armed after CLI, `--env-file`, metrics-path validation,
and preview classification, before scratch creation. Real runs that fail after
that point (including `TMPCLEANER_CONF_D` and other configuration failures,
pressure, scratch or in-use scan failures) replace stale success metrics with
their nonzero exit status and zero removals when cleanup counts were not
obtained, while incrementing `tmpcleaner_runs_total` and the active
`tmpcleaner_failures_total` category and preserving prior
`tmpcleaner_removed_*_total` values. Invalid CLI usage, an unreadable or invalid
`--env-file`, an invalid metrics path or an invalid `TMPCLEANER_PREVIEW` leaves
metrics untouched.
All preview modes preserve an existing metrics file even when they fail.
Publication uses the shell's exit handler: `SIGHUP`, `SIGINT`, and `SIGTERM`
publish exit status `129`, `130`, and `143`, while `SIGKILL` leaves the
previous file in place.

The service runs with `ProtectSystem=strict`, which makes the file system
read-only except for the API file systems `/dev`, `/proc` and `/sys`.
`ProtectKernelTunables=yes` and `ProtectControlGroups=yes` make `/sys`,
`/sys/fs/cgroup` and the kernel settings below `/proc/sys` read-only as well.
`/dev`, which holds the `/dev/shm` scratch fallback, stays writable.
The shipped `tmpcleaner.service` makes `/tmp` writable with
`ReadWritePaths=/tmp` and `/run/tmpcleaner` writable with
`RuntimeDirectory=tmpcleaner`. systemd removes `/run/tmpcleaner` each time the
service stops, so it cannot hold the metrics file. Use `sudo systemctl edit tmpcleaner.service`
to allow writes to the whole collector directory so the service can create
the staged temporary file and the persistent `<name>.lck` lock directory
described above.

```ini
[Service]
Environment=TMPCLEANER_METRICS=/var/lib/node_exporter/textfile_collector/tmpcleaner.prom
ReadWritePaths=/var/lib/node_exporter/textfile_collector
```

Create the directory first. While a directory named in `ReadWritePaths=` is
missing, systemd does not start the service, and nothing is cleaned.

Run `tmpcleaner --status` after the change. Its configuration check validates
the `TMPCLEANER_METRICS` path syntax. On systemd older than 256 that check does
not run, as [Status report](#status-report) explains. See
[Status warnings](#status-warnings) for the lines that report a destination the
service cannot write.

## Scratch directory

`tmpcleaner` creates its scratch directory in the first location that applies:

1. Under `TMPDIR`, when it is set and not empty.
2. Under `RUNTIME_DIRECTORY`, when it is an absolute path. In a colon-separated
   list, the first entry counts.
3. Under `/tmp`.

The service sets `RuntimeDirectory=tmpcleaner` and leaves `TMPDIR` unset. Its
scratch files therefore live under `/run/tmpcleaner`, outside `/tmp`, and a full
`/tmp` still gets cleaned. `%T` exclusions keep resolving to `/tmp`. A `TMPDIR`
set for the service would also make `%T` exclusions resolve to that directory
instead of `/tmp`, which is why the shipped unit sets none.

When the chosen location cannot create the directory or store 1 MiB in it (for
example a full or nearly full `/tmp`), `tmpcleaner` uses a private scratch
directory under `/dev/shm`. If that has no room for 1 MiB either, the first of
the two that can store a byte is used; if neither can, `tmpcleaner` stops with
`tmpcleaner: cannot create a scratch directory` (exit 1, or 2 for
`--check`/`--check0`) before anything is cleaned. When a write fails while the
run still reads its options and configuration, it stops with a diagnostic such as
`tmpcleaner: cannot write a scratch file` and the same exit statuses, also before
anything is cleaned. A write that fails while the run collects its rules and the
paths to keep stops it in the same way with `nothing was removed`, because a cut
list could lack a path to keep.

The scan for files in use needs the most room and time. It lists the open files
of every thread, because a thread can have open files of its own. The cost of a
process is its number of threads times its number of open files: about 1 second
of processor time and 3 MB for every 100,000, so 9 seconds and 30 MB for a
database with 200 threads and 5,000 open files. A scan that runs out of space
stops the run, and nothing is removed.

## Timer interval

Change the interval with `sudo systemctl edit tmpcleaner.timer`. Timer settings
in a drop-in add to the shipped ones. An empty `OnUnitActiveSec=` clears both
the boot trigger and the 15-minute interval. Restore the five-minute boot
trigger before setting the hourly interval.

```ini
[Timer]
OnUnitActiveSec=
OnBootSec=5min
OnUnitActiveSec=1h
```

A run that takes longer than ten minutes is stopped and logged as failed; the
next timer run starts normally. To stop a hung `systemd-tmpfiles --clean`
before `TimeoutStartSec=10min` terminates the whole cgroup, set opt-in
[`TMPCLEANER_CLEANUP_TIMEOUT`](configuration.md#bound-how-long-cleanup-runs)
below ten minutes so tmpcleaner logs the timeout, classifies `failure="backend"`,
and still completes post-cleanup accounting, JSON reporting, and metrics
publication. `tmpcleaner --status` [warns](#status-warnings) when the value is
too long.

## Preview records

With `TMPCLEANER_SUMMARY=json`, a `--dry-run` run, explicit (with or without
`--summary-only`) or from `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary`,
prints its prose preview output and then exactly one JSON
preview record on stderr, including when it fails:

```json
{"tmpcleaner":"preview","exit_status":0,"failure":null,"would_remove_files":3,"would_remove_directories":2,"would_remove_bytes":4096,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}
```

The schema is fixed: `tmpcleaner` is always `"preview"`, so collectors that
select records by this field keep previews apart from `"run"` records.
`exit_status` and `failure` follow the completion record: `failure` is `null`
on success, `"backend"` when `systemd-tmpfiles --clean --dry-run` returned
non-zero (including signal termination `128 + N`, emitting
`tmpcleaner: systemd-tmpfiles --clean --dry-run terminated by signal N` on stderr,
prefixed with `<3>` when `JOURNAL_STREAM` matches stderr), and otherwise one of
the same fixed strings. `would_remove_files`,
`would_remove_directories` and `would_remove_bytes` are the non-negative
integers of the `tmpcleaner: would remove N files and M directories (about B
bytes)` line, estimates read from the backend's preview. `counts_available` is
`true` when that summary was computed and the run exited `0`, or exited `73`
because the backend could not open some directories; the counts then cover
only what the backend could preview. Every other failure, including a summary
that cannot be computed, uses `false` and zero counts.
`pressure_active` follows the completion record: `true` when pressure mode
selected `TMPCLEANER_FULL_AGE` for the preview, `false` otherwise.
`partial_protection_walk` also follows the completion record: `true` when a
protection walk was partial (tolerated or refused), `false` when the protection
walks completed, and `null` when completeness is unknown (for example on an
early configuration, version, or scan failure).

A preview record never accompanies a `"run"` record, and previews still write no
metrics. Usage errors stop before the preview mode is known and emit no record.
