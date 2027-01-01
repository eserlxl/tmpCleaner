# Configuration

The exclusion list, merging new defaults after an upgrade, service environment variables, age overrides, pressure mode, and removal listings.

## Exclusion rules

Anything that must survive even while no program uses it goes into the
exclusion list in `/etc/tmpcleaner/tmpcleaner.conf` or a `*.conf` drop-in file
in `/etc/tmpcleaner/tmpcleaner.conf.d` (format: `man tmpfiles.d`):

```text
x /tmp/my-long-job-*
```

`x` and `X` rules for paths under `/tmp` from the distribution's `tmpfiles.d`
files are appended automatically via `systemd-tmpfiles --cat-config`, except a
bare `/tmp`.

The age is on the `d /tmp` line of the main file. Change it there or with
[`TMPCLEANER_AGE`](#override-the-age): the first line for a path wins and
the main file is read first, so a `d /tmp` line in a drop-in changes nothing.

Regular files matching `/etc/tmpcleaner/tmpcleaner.conf.d/*.conf` (or
`$TMPCLEANER_CONF_D/*.conf` when `TMPCLEANER_CONF_D` is non-empty, else
`$TMPCLEANER_CONF.d/*.conf`) are read after the main file in byte order (`C`
locale), each followed by a newline, so packages and configuration management
tools can install their own exclusions (for example
`/etc/tmpcleaner/tmpcleaner.conf.d/50-my-job.conf`) without editing
`tmpcleaner.conf`. Other filenames and directories (including `*.conf`
subdirectories and symlinks to directories) in the directory are ignored
without a message. The exception is `tmpcleaner --status`: it warns about a
regular file or symlink whose name does not end in `.conf`, unless the name
starts with a dot. See [Status warnings](status-and-logs.md#status-warnings).
When `TMPCLEANER_CONF_D` is unset or empty, a missing or empty
`*.conf.d` directory is not an error; when `TMPCLEANER_CONF_D` is non-empty,
that path must exist as a readable, searchable directory so a typo never
silently drops drop-in exclusions. A missing or unreadable `TMPCLEANER_CONF_D`,
a dangling `*.conf.d` symlink, a non-directory `*.conf.d` entry, an unreadable
or unsearchable `*.conf.d` directory, a dangling `*.conf` symlink, or any other
unreadable or non-regular, non-directory `*.conf` entry stops the run before
cleaning. An
`x`/`X` line that `systemd-tmpfiles` cannot parse stops every mode before
cleaning.

For real cleanup runs, tmpcleaner fingerprints the main configuration file, the
drop-in directory (when present), and every
`*.conf` drop-in immediately before reading the rules and again immediately
before invoking `systemd-tmpfiles --clean`. If any of them is modified,
atomically replaced, added, removed, or becomes unreadable while preparation
(the in-use scan, marker walk, and pre-cleanup snapshot) is running, tmpcleaner
aborts with exit `1`,
`tmpcleaner: configuration changed during preparation; nothing was removed`, and
`failure="config"` without deleting anything. Read-only, preview, check, and
status modes are unaffected; the next run picks up the updated configuration
cleanly.

To validate a configuration before installing it, for example from a
configuration management tool or CI, run
`TMPCLEANER_CONF=/path/to/candidate.conf tmpcleaner --check-config`; its
drop-ins are read from `/path/to/candidate.conf.d` unless `TMPCLEANER_CONF_D`
is set. Pass `TMPCLEANER_CONF_D` to validate a staged main file alongside the
installed drop-in directory (for example, in an Ansible `template` or `copy`
task:
`validate: 'env TMPCLEANER_CONF=%s TMPCLEANER_CONF_D=/etc/tmpcleaner/tmpcleaner.conf.d tmpcleaner --check-config'`)
or to validate a candidate drop-in directory in CI against the shipped main
file (`TMPCLEANER_CONF=./tmpcleaner.conf TMPCLEANER_CONF_D=/path/to/candidate.conf.d tmpcleaner --check-config`).

To validate or preview one or more staged drop-in files alongside the live main
configuration and existing sibling drop-ins without copying them into a
temporary directory or editing `/etc/tmpcleaner/tmpcleaner.conf.d/`, pass
repeatable `--drop-in=[NAME=]FILE` to `--check-config` or another read-only
mode. The [CLI reference](cli-reference.md#previews-and-cleanup-filters) lists
the modes that accept it and explains where each file is placed. For example,
in an Ansible `template` or `copy` task deploying `50-my-job.conf`, use
`validate: 'tmpcleaner --check-config --drop-in=50-my-job.conf=%s'`, or in a
Puppet `file` resource, use
`validate_cmd => 'tmpcleaner --check-config --drop-in=50-my-job.conf=%'`, or
preview a draft exclusion file before installing it with
`sudo tmpcleaner --dry-run --drop-in=50-keep.conf=/path/to/50-keep.conf` or
`sudo tmpcleaner --check /tmp/my-job/file --with-sources --drop-in=50-keep.conf=/path/to/50-keep.conf`.

To verify that every nominated path is kept with a staged drop-in before
enabling cleanup, pass NUL-terminated paths to `--check0 --require-kept`.

```sh
printf '%s\0' /tmp/my-job/file /tmp/my-job/results |
    sudo tmpcleaner --check0 --require-kept --drop-in=50-keep.conf=/path/to/50-keep.conf
```

Exit status 0 confirms that all requested paths are kept in the current
snapshot. Exit status 1 means at least one would be removed, and 2 means the
check failed. A later cleanup run can see different ages and protections.

To validate a candidate service environment file without shell sourcing, pass
`--env-file=FILE` (for example, Ansible
`validate: 'tmpcleaner --check-config --env-file=%s'` or Puppet
`validate_cmd => 'tmpcleaner --check-config --env-file=%'`).

`--check-config` needs no root and skips the in-use scan, the
`.tmpcleaner-keep` marker walk and any cleanup preview, except that aged `x` and `X` globs still enumerate the
`/tmp` directories they match (failing if a matched directory is unreadable), as
in every mode. Unlike `--print-rules`, which parses only `x`/`X` lines, it
passes every rule to `systemd-tmpfiles`, so an invalid age, mode, user or type
on a `d`, `e` or `R` line fails too. It exits `0` with empty stdout when the
configuration, drop-ins, `TMPCLEANER_*` values and every rule are valid, `1`
naming the offending rule, file or setting, and `2` on unsupported arguments.
On a valid configuration it warns on stderr when an active literal cleanup
rule overrides a configured or imported literal, unaged `x` exclusion.
The warning names both paths and the check still exits `0`.
See [the CLI reference](cli-reference.md#options).

Use lowercase `x` to keep a directory and its contents during a parent cleanup
walk. With the age omitted or set to `-`, this recursive exclusion may also name
a path outside `/tmp`. A separate rule rooted at or below an excluded directory
can still clean its contents. Giving `x` an explicit age such as `mM:1h` lets
the rule start its own cleanup walk inside each matching directory.
See [how to keep something](what-gets-deleted.md#how-to-keep-something).

Uppercase `X` keeps the matching directory entry. When `systemd-tmpfiles`
selects an owning directory rule with an age, the owner's duration governs
cleanup of the children even if `X` specifies a different duration. Without
an owner supplying an age, `X` uses its own duration. An `X` with its age
omitted or set to `-` needs an age from its owner to clean its children.

```text
d /tmp/jobs - - - mM:1h
X /tmp/jobs/cache - - - mM:7d
```

With both rules, the one-hour duration applies inside `/tmp/jobs/cache`, so a
file last modified 13 hours ago is eligible for cleanup. With the `X` rule
alone, the seven-day duration applies and the same file stays.

For both an aged `x` and an `X`, tmpcleaner suppresses cleanup at or below
an in-use directory, a marked directory or a CLI exclusion. Other matches
can still clean their children.
See [systemd's definition of X](https://www.freedesktop.org/software/systemd/man/latest/tmpfiles.d.html#X).

`tmpcleaner.conf` is a cleanup policy, so every rule other than an unaged
lowercase `x` or a boot-only (`!`) `x`/`X` exclusion must name a path under
`/tmp`. This includes types that `--clean` ignores, such as `f`, `L` and `w`:
a line like `L /etc/foo - - - - /tmp` stops every mode with
`cleanup root is outside /tmp`, whatever `--prefix` selects.

For every cleanup root, including an aged `x` or an active `X`, both the
normalized path and its resolved target must stay under `/tmp`. Outside roots,
`..` escapes and symlinks leading outside `/tmp` stop every mode before cleanup.
`/tmp` itself must not be a symlink, matching the scanner's literal `/tmp` scope.
Separately configured roots at or below nested `/tmp` mounts are also refused,
including bind mounts and missing descendants. Keep cleanup on the parent
tree, whose traversal skips nested mounts; a mount at `/tmp` itself is supported.
Where a match of a wildcard in an `x` or `X` rule leads does not stop the run by
itself, because any user can make a link or directory with a matching name. A
match that is a symlink is skipped, wherever it leads, and so is a match on a
nested mount: the rule cleans nothing behind it, only its other matches. The
same holds for a match below which a later name in the pattern is a symlink or
lies on a nested mount.
A wildcard `X` can still stop the run beside a directory rule for one of its
matches, such as `d /tmp/job-1 - - - 1h` beside `X /tmp/job-*`: it does if a
match is a mount point or is itself protected, such as the working directory of
a process. If the wildcard is not in the last component, as in
`X /tmp/job-*/tmp`, that directory rule alone is enough.
Unreadable or malformed mount information stops the run before cleaning.
Raw control bytes that the kernel leaves unescaped in mount points, sources or
types are accepted, so such a mount elsewhere on the host does not stop cleanup.

Cleanup rules take absolute paths, plain or simply quoted, without `.` or `..`
components. `%%` represents a literal percent. Aged `x` rules and uppercase `X`
also accept shell-style globs under `/tmp`, `%T` for the temporary directory
and `%b` for the boot ID used in systemd's private-directory rules. An ambiguous
pattern stops cleanup. See the [supported path grammar](cli-reference.md#cleanup-rule-paths-and-globs).
Records may use LF or CRLF endings, with spaces or tabs between fields.
Any raw NUL byte or any other raw carriage return (CR), form feed (FF) or
vertical tab (VT) is rejected, including in comments and `x`/`X` records, before
rules are forwarded. Generated exclusions retain their encoded control-byte paths.

## Merge new defaults after an upgrade

An upgrade keeps an edited `tmpcleaner.conf` and puts the new defaults beside it.
A source install writes `tmpcleaner.conf.new`. An Arch package upgrade writes
`tmpcleaner.conf.pacnew`.

The two files come back at different times. Pacman writes `.pacnew` only when
the packaged defaults change. `make install` and `make install-conf` write `.new`
every time the live file has local edits, even when the defaults are unchanged.
To stop that, see
[Replace the live file or delete the pending file](#replace-the-live-file-or-delete-the-pending-file).

`tmpcleaner --status` prints a `warning:` line while either file exists.
The warning also makes `tmpcleaner --status --require-ready` exit `1`.
Merging by hand does not clear it. The pending file must replace the live file
or be deleted.

The commands below use `pacnew` and the default paths. For a source install,
replace `pacnew` with `new`. For a custom `CONFDIR`, replace `/etc/tmpcleaner`
with that directory and set `TMPCLEANER_CONF` for each `tmpcleaner` command.
If the service uses a custom `TMPCLEANER_CONF_D`, set that variable too and
install the drop-in in that directory. If the service reads these settings from
an environment file, pass `--env-file=FILE` instead. The review and the export
do not read the unit's `Environment=` lines. The review command that `--status`
prints does not include `TMPCLEANER_CONF_D`.

The review and the export need systemd 256 or newer. On an older version, skip
both and start at [Compare the other local edits](#compare-the-other-local-edits).
You then have no exported drop-in. During that step, copy each local exclusion
that you want to keep from the live file into the pending file by hand.

### Review the pending file

Before merging upgrade defaults, run `tmpcleaner --check-config --review-defaults=new`
for a source install or `tmpcleaner --check-config --review-defaults=pacnew`
for an Arch package upgrade. Keep `TMPCLEANER_CONF` pointed at the live main
file. The review validates its `.new` or `.pacnew` sibling with the live
drop-in directory (`TMPCLEANER_CONF_D` when set and non-empty, otherwise
`<live-config>.d`).

The review compares declarations. Each unaged lowercase `x` declaration in
the live main file needs a match in the pending file or the effective drop-ins,
including any staged drop-ins. The decoded action, including modifiers, and
the exact path field must match. Keep the same quoting, escapes and glob
spelling. One matching declaration covers duplicates. A finite-age rule,
uppercase `X`, package exclusion or temporary filter cannot stand in for the
declaration. The review does not expand paths or globs for this comparison
or determine which rule wins at runtime. It reports each missing declaration
by live file and line number on stderr and exits `1`.

### Keep missing exclusions in a drop-in

Use `tmpcleaner --print-missing-exclusions=new` or
`tmpcleaner --print-missing-exclusions=pacnew` to export those rules into a
staged drop-in. The export preserves the first missing line for each
declaration, including quoting and indentation, with LF line endings.
It validates the live file and the pending defaults with their effective
drop-ins, then validates the pending rules and export together before writing
stdout. Exit `0` with empty stdout means all declarations are already retained.
The export writes only to scratch and stdout. It skips the cleanup preview,
process scan, marker walk and `df` call.

Choose a drop-in name that is not in use. `--drop-in` checks the staged file in
place of an existing drop-in with the same name.

Stage the export and check it alongside the pending defaults before
installing it in the live drop-in directory.

```sh
tmpcleaner --print-missing-exclusions=pacnew > /path/to/local-exclusions.tmp &&
  tmpcleaner --check-config --review-defaults=pacnew \
    --drop-in=50-local.conf=/path/to/local-exclusions.tmp
```

Read the staged file. If it is empty, skip the next command. Otherwise install
it once the check exits `0`. The command installs nothing if the name is already
in use:

```sh
[ ! -e /etc/tmpcleaner/tmpcleaner.conf.d/50-local.conf ] &&
  sudo install -m 644 -- /path/to/local-exclusions.tmp \
    /etc/tmpcleaner/tmpcleaner.conf.d/50-local.conf
```

To drop an exclusion on purpose, leave it out of the drop-in and delete its line
from the live file with `sudoedit`. The review reports it until then.

### Compare the other local edits

The review covers only unaged lowercase `x` declarations. It does not report a
changed age, an added cleanup rule, an aged `x`, an uppercase `X` or a default
rule you removed. Compare the two files yourself:

```sh
diff -u /etc/tmpcleaner/tmpcleaner.conf /etc/tmpcleaner/tmpcleaner.conf.pacnew
```

Lines starting with `-` are only in the live file. Lines starting with `+` are
only in the pending file. An exclusion that you saved in a drop-in can stay a
`-` line. Make every other local edit you want to keep in the pending file:

```sh
sudoedit /etc/tmpcleaner/tmpcleaner.conf.pacnew
```

Run `diff` again until you accept every remaining difference.

### Replace the live file or delete the pending file

After you have read the final `diff`, replace the live file. This discards every
remaining `-` line. The move runs only if the review exits `0`:

```sh
tmpcleaner --check-config --review-defaults=pacnew &&
  sudo mv -- /etc/tmpcleaner/tmpcleaner.conf.pacnew /etc/tmpcleaner/tmpcleaner.conf
```

On systemd older than 256, check the pending file with `--print-rules` instead.
The move runs only if this check exits `0`:

```sh
sudo env TMPCLEANER_CONF=/etc/tmpcleaner/tmpcleaner.conf.pacnew \
  TMPCLEANER_CONF_D=/etc/tmpcleaner/tmpcleaner.conf.d \
  tmpcleaner --print-rules > /dev/null &&
  sudo mv -- /etc/tmpcleaner/tmpcleaner.conf.pacnew /etc/tmpcleaner/tmpcleaner.conf
```

Keep both variables in this command, even with `--env-file=FILE`.
`TMPCLEANER_CONF` names the pending file, and `TMPCLEANER_CONF_D` names the live
drop-in directory.

This check covers less than `--check-config`:

- It confirms that the pending file and the drop-ins are readable.
- It refuses a cleanup root outside `/tmp`.
- It checks the syntax of the `x` and `X` rules, their ages included.
- It does not check the age, mode, user, group or type of any other rule.
- It does not report a local exclusion that is missing from the pending file.

To keep the live file instead, copy the new defaults you want into it with
`sudoedit /etc/tmpcleaner/tmpcleaner.conf`. Then delete the pending file:

```sh
sudo rm -- /etc/tmpcleaner/tmpcleaner.conf.pacnew
```

On a source install, a live file that still has local edits gets a new
`tmpcleaner.conf.new` at the next `make install` or `make install-conf`. The
`--status` warning and the `--require-ready` failure come back with it. To end
this cycle, keep the live file equal to the shipped file:

- Put every local rule in a drop-in. The export above does this only for missing
  unaged `x` rules. Move other added rules by hand.
- Replace the live file with the pending file without editing the pending file.

A drop-in cannot change or remove a rule of the shipped file. To change only the
age of the shipped `/tmp` rule, [set `TMPCLEANER_AGE`](#override-the-age). It
applies to every `d` and `D` rule with a finite age. If you need any other change
to a shipped rule, keep it in the live file and merge `.new` after each install.

Check the result:

```sh
tmpcleaner --status
```

The `config:` line should end in `valid`, with no `warning:` line for a pending
file. If both `.new` and `.pacnew` exist, repeat the steps for the other file.

On systemd older than 256, the `config:` line says `not checked`. Check the live
file with this command as well. It exits `0` when the check passes, and it has
the limits listed above:

```sh
sudo tmpcleaner --print-rules > /dev/null
```

## Environment variables

Service environment settings below go in a unit drop-in via `sudo systemctl edit tmpcleaner.service` (works for both AUR and source installs).
Manual runs such as `sudo tmpcleaner --dry-run` or `--check` do not read the unit's `Environment=` lines, and `sudo` drops exported variables, so pass the same settings to preview what the service will do (for example `sudo env TMPCLEANER_AGE=6h tmpcleaner --dry-run`).

To share one set of `TMPCLEANER_*` settings between `tmpcleaner.service` and manual or configuration-management runs without retyping them or sourcing them in a shell, put the settings in a regular file (for example `/etc/tmpcleaner/tmpcleaner.env`) and point the unit drop-in at it with `EnvironmentFile=`:

```ini
[Service]
EnvironmentFile=/etc/tmpcleaner/tmpcleaner.env
```

Then pass the same absolute file to manual previews, checks, rule dumps, validation or status reports with `--env-file=FILE`:

```sh
sudo tmpcleaner --dry-run --env-file=/etc/tmpcleaner/tmpcleaner.env
sudo tmpcleaner --check /tmp/my-job/file --env-file=/etc/tmpcleaner/tmpcleaner.env
tmpcleaner --check-config --env-file=/etc/tmpcleaner/tmpcleaner.env
tmpcleaner --status --env-file=/etc/tmpcleaner/tmpcleaner.env
```

The [CLI reference](cli-reference.md#previews-and-cleanup-filters) gives the file
syntax, the modes that accept `--env-file` and how the caller's environment
overrides the file.

- `TMPCLEANER_CONF`: Path to configuration file (default: `/etc/tmpcleaner/tmpcleaner.conf`; regular files in `$TMPCLEANER_CONF.d/*.conf` are read after it unless `TMPCLEANER_CONF_D` is set).
- `TMPCLEANER_CONF_D`: Path to the drop-in directory holding `*.conf` files read after the main file in `C`-locale byte order (unset or empty: `$TMPCLEANER_CONF.d`, which may be absent). When non-empty, the directory must exist as a readable, searchable directory; a missing path, dangling symlink, non-directory, or unreadable directory stops every mode before cleaning.
- `TMPCLEANER_AGE`: Override finite durations on `d` and `D` rules (any modifier) (e.g. `6h`, `30m`; empty or invalid stops the run).
- `TMPCLEANER_MARKER_AGE`: Expire `.tmpcleaner-keep` protection by marker modification age (e.g. `1h`; default: never).
- `TMPCLEANER_MARKER_DEPTH`: Deepest directory level below `/tmp` whose `.tmpcleaner-keep` marker keeps it (`2` to `5`; unset or empty: `2`, so `/tmp/<a>` and `/tmp/<a>/<b>`). Other values stop before cleaning.
- `TMPCLEANER_PROTECT_TMPDIR`: Set to `1` to protect live processes' `TMPDIR` directories strictly below `/tmp` when owned by the declaring process's real UID (default: off).
- `TMPCLEANER_REQUIRE_COMPLETE_SCAN`: Set to `1` to refuse cleanup when the live process scan, `/tmp` inode walk or marker walk is incomplete. Unset or empty tolerates partial results. Other values stop before cleaning.
- `TMPCLEANER_PREVIEW`: Set to `1` to make cleanup runs use `--dry-run`, or `summary` for `--dry-run --summary-only` (omitting per-path `Would remove`/`Would restore` lines while keeping warnings, errors, counts, the top-10 breakdown and JSON); unset or empty keeps normal cleanup. Other values stop before cleaning.
- `TMPCLEANER_MAX_SCAN_AGE`: Refuse real cleanup if the in-use scan and snapshot walk took longer than this many seconds (positive integer, at most six digits; unset or empty keeps no limit; applies to real cleanup runs only).
- `TMPCLEANER_CLEANUP_TIMEOUT`: Stop real cleanup if `systemd-tmpfiles --clean` runs longer than this many seconds (positive integer, at most six digits; unset or empty keeps no timeout; applies to real cleanup runs only).
- `TMPCLEANER_FULL_PERCENT`: Threshold percentage of `/tmp` usage (1-100; empty or invalid stops the run like `TMPCLEANER_AGE=`); the larger of block and inode usage counts (`-` is 0), and a `df` error aborts pressure-mode runs. `--check-config` and `--print-missing-exclusions=new|pacnew` skip `df`. `--status` reports `unavailable` on a `df` error.
- `TMPCLEANER_FULL_AGE`: Age duration to override finite `d` and `D` durations when `/tmp` usage meets or exceeds `TMPCLEANER_FULL_PERCENT` (empty or invalid stops the run like `TMPCLEANER_AGE=`).
- `TMPCLEANER_LIST`: Set to `1` for escaped removal logs, `top` for the top-10 per-entry breakdown, or `nul` for raw NUL-separated paths on stdout (real runs only; default: off).
- `TMPCLEANER_TOP`: Set to `bytes` to rank the `--dry-run`, `TMPCLEANER_LIST=top`, and `--suggest-exclusions` breakdowns by summed apparent bytes and show each group's byte total (unset, empty or `entries`: rank by entry count; any other value stops before cleaning).
- `TMPCLEANER_TOP_DEPTH`: Set to `1`-`5` to group the `--dry-run` and `TMPCLEANER_LIST=top` breakdowns by the first that many path components below `/tmp`, so a job-root rule such as `d /tmp/jobs 1d` shows each job instead of one `/tmp/jobs` line (unset or empty: `1`, the top-level entry; `--suggest-exclusions` keeps its cleanup-root grouping; any other value stops before cleaning).
- `TMPCLEANER_TOP_GROUP`: Set to `owner` to group the `--dry-run` and `TMPCLEANER_LIST=top` breakdowns by the user that owned each entry, as `N owned by USER` lines, to see whose files a run reclaims on a shared host (unset, empty or `path`: group by path; under `owner`, `TMPCLEANER_TOP_DEPTH` is ignored; `--suggest-exclusions` is unaffected; any other value stops before cleaning).
- `TMPCLEANER_SUMMARY`: Set to `json` for one JSON completion record on stderr per real run, or one JSON preview record per `--dry-run`, `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary` run (unset or empty: usual prose; any other value stops before cleaning).
- `TMPCLEANER_METRICS`: Absolute path of a `*.prom` file for the `node_exporter` textfile collector (real runs only).

A configuration file other than the installed one can be previewed with
`sudo env TMPCLEANER_CONF=/path/to/custom.conf tmpcleaner --dry-run` (add
`TMPCLEANER_CONF_D=/etc/tmpcleaner/tmpcleaner.conf.d` to keep the installed
drop-ins, or point it at an alternate drop-in directory); an unreadable file,
missing or invalid `TMPCLEANER_CONF_D` directory, dangling `*.conf.d` symlink,
non-directory `*.conf.d` entry, unreadable `*.conf.d` directory, or unreadable
or non-regular, non-directory `*.conf` drop-in (including a dangling symlink;
`*.conf` subdirectories are ignored) stops the run before cleaning.

## Rehearse timer runs

To watch scheduled runs before allowing deletion, run
`sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_PREVIEW=summary
```

Use `TMPCLEANER_PREVIEW=summary` to keep multi-day journal output compact on
busy `/tmp` trees: each run logs a preview notice, any backend warnings or
errors, the would-remove counts, and the top-10 breakdown without per-path
`Would remove`/`Would restore` lines. Use `Environment=TMPCLEANER_PREVIEW=1`
instead when you want every per-path `Would remove` line in the journal.

Reload the unit and enable the timer:

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now tmpcleaner.timer
journalctl -u tmpcleaner
```

Preview runs use `systemd-tmpfiles --dry-run`, so they need systemd >= 256.

Read the journal for a few days to see what each run would remove. Neither
mode removes anything or writes metrics. With `TMPCLEANER_SUMMARY=json`, both
emit one JSON preview record (`"tmpcleaner":"preview"`) carrying the
would-remove counts instead of a completion record, so a collector can graph
or alert on them before real deletion is enabled; see the
[preview record](status-and-logs.md#preview-records).
Manual runs can use `sudo env TMPCLEANER_PREVIEW=summary tmpcleaner` or
`sudo env TMPCLEANER_PREVIEW=1 tmpcleaner` too.
Explicit `--dry-run`, help, `--print-*`, `--suggest-exclusions`, `--check`,
`--check0`, `--check-config` and `--status` keep their existing behavior without
an extra notice.

When ready, remove the `Environment=TMPCLEANER_PREVIEW=...` line using
`sudo systemctl edit tmpcleaner.service`, then run
`sudo systemctl daemon-reload`. Subsequent timer runs perform normal cleanup.

## Override the age

Set `TMPCLEANER_AGE` to override the finite duration on `d` and `D` rules
(any modifier) (e.g. `6h`, `30m`) while keeping any `~` prefix, age-by letters,
and the config unchanged. Use a non-negative integer with
an optional unit: `us`, `ms`, `s`, `m`, `min`, `h`, `d`, or `w` (seconds when
omitted), below 9×10¹⁸ microseconds (about 285,000 years, at most
`14880952w`), so systemd-tmpfiles can represent it. `0` does not switch cleaning
off: every run then removes everything in `/tmp` that is not
[protected](what-gets-deleted.md#never-deleted), however new it is. An empty or
invalid value stops the run before cleaning; when unset, the configured ages
apply.
Only finite `d` and `D` durations are overridden: `d` and `D` rules with an
unset age (`-` or omitted), an `infinity` age (e.g. `infinity`, `mM:infinity`,
`~mM:infinity`), or an invalid age are left untouched so non-cleaning rules
remain uncleaned and `systemd-tmpfiles` and `--check-config` still reject
invalid ages.

For the service, run `sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_AGE=12h
```

Preview a one-off override without editing the config:

```sh
sudo env TMPCLEANER_AGE=12h tmpcleaner --dry-run
```

## Age directories by access time

`A:12h` makes an empty directory eligible once its last access is 12 hours old.
A bare duration such as `12h`, or a selector with only lowercase letters such
as `m:12h`, uses the default directory selector `ABM`, which also checks access
time. The shipped `abcmBCM:12h` rule checks birth, status-change and modification
times for directories. See the [tmpfiles.d age selectors](https://www.freedesktop.org/software/systemd/man/latest/tmpfiles.d.html#Age).

Before systemd 262, an `X` rule without an age takes over the duration of the
directory rule above it, but not its selector, so it uses the default selector
and checks access time. systemd itself ships such a rule,
`X /tmp/systemd-private-%b-*/tmp`. On these versions the next paragraph
therefore applies to every directory rule with an age, the shipped one
included, whatever its selector.

When a policy uses directory access time, tmpcleaner preserves it during
protection scans, previews and cleanup. A read-only (per-mount or superblock
`ro`, such as after `errors=remount-ro`), `noatime` or `nodiratime` mount
already preserves it (real cleanup runs still refuse a read-only `/tmp` before
scanning, while read-only modes such as `--dry-run` and `--check` skip
`unshare`). Otherwise tmpcleaner uses `unshare` and `mount`
from util-linux to set `nodiratime` on the mount containing `/tmp` in a private
mount namespace. If it cannot establish that view, it reports
`cannot preserve directory access time` before the protection walk and exits
with status 1 (2 for `--check` and `--check0`). A run reports this refusal
under the `protection` [failure category](status-and-logs.md#failure-categories).
`--check-config`, which `--status` also runs, preserves the access time where it
can and otherwise goes on without refusing.

This refusal affects previews without root, every run in a container that may not
create a mount namespace, and the service if
[a drop-in takes that right from it](#harden-the-service-further). To avoid it,
mount `/tmp` with `noatime` or `nodiratime`, or give tmpcleaner the right to
create a mount namespace. With systemd 262 or later, a selector that has
uppercase letters but no `A`, such as the shipped `abcmBCM:12h`, avoids it too.

## Expire abandoned markers

Set `TMPCLEANER_MARKER_AGE` to a positive integer of at most six digits
followed by `m`, `min`, `h`, `d`, or `w` (whole minutes or larger units), for
example `1h`; zero and longer numbers are invalid. Only markers
modified within that duration protect their directories. A long-running job
can renew protection by touching its `.tmpcleaner-keep` file before it expires.
Expired markers no longer exclude the directory; the usual cleanup age and
other protections still apply. This affects real runs and all previews and
checks. Unset preserves markers regardless of age; an empty or invalid value
stops the run before cleaning.

Real runs and `--dry-run` warn on stderr, and so in the journal, about each
expired marker as
`tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: PATH`,
for up to 5 paths, then `tmpcleaner: ... and N more`. The warning does not change the exit status. `--check` instead prints a
note on stderr only when the verdict is `would be removed` and the checked
directory or an ancestor directory holding a checked path (nearest first, up to
`TMPCLEANER_MARKER_DEPTH` levels below `/tmp`) has an expired marker; `kept`
verdicts emit no expired-marker note. To inspect every expired
marker without the five-path cap or `?`-masked control bytes, run
`sudo env TMPCLEANER_MARKER_AGE=1h tmpcleaner --print-expired-markers0 | xargs -0 -r stat --`
(when `TMPCLEANER_MARKER_AGE` is unset, `--print-expired-markers0` outputs
nothing and exits `0`).

With `TMPCLEANER_METRICS` enabled, real runs also publish the exact unique
count of expired markers as `tmpcleaner_expired_markers` (not capped at five,
`0` when `TMPCLEANER_MARKER_AGE` is unset or before rule generation succeeds,
and `NaN` with a warning if sorting or counting fails). Alerting on
`tmpcleaner_expired_markers > 0` distinguishes abandoned markers from jobs that
removed their marker cleanly; see [status and logs](status-and-logs.md#prometheus-metrics).

For the service, run `sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_MARKER_AGE=1h
```

## Mark deeper job directories

By default a `.tmpcleaner-keep` marker keeps its directory only one or two
levels below `/tmp` (`/tmp/<a>` or `/tmp/<a>/<b>`). For nested job trees such
as `/tmp/ci/<runner>/<job>`, set `TMPCLEANER_MARKER_DEPTH` to the deepest level
a marker may keep, from `2` to `5`; `3` lets `/tmp/ci/<runner>/<job>` be marked
directly. A marker directly in `/tmp` or in a directory deeper than the
configured level keeps nothing; the warning walk reports such markers up to
file depth `6` (directory depth `5`), or file depth `7` (directory depth `6`)
when `TMPCLEANER_MARKER_DEPTH=5`, as `ignored .tmpcleaner-keep at unsupported depth`.
The setting only adds protection and applies to real runs, previews (`--dry-run`,
`TMPCLEANER_PREVIEW=1`/`summary`, `--print-removable0`, and
`--suggest-exclusions`), `--print-rules`, `--check`, `--check0`,
`--print-markers0`, `--print-expired-markers0`, and the marked-directories and
expired-markers metrics.
Unset or empty keeps the default of `2`; any other value stops the run before
cleaning with exit status 1 (2 for `--check` and `--check0`).

For the service, run `sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_MARKER_DEPTH=3
```

## Protect live jobs' TMPDIR directories

Set `TMPCLEANER_PROTECT_TMPDIR=1` to keep a directory and everything below it
when a live process declares it as `TMPDIR`, even if none of its files are
open, provided the directory is owned by the declaring process's real UID.
Each run reads NUL-separated process environments from `/proc` and
resolves the directory inside that process's root, matching it by device and
inode like a working directory. If access to a live task's environment or real
UID is denied, the process scan reports partial visibility. A directory owned
by another UID adds no TMPDIR protection.
Only absolute paths strictly below `/tmp` qualify; bare `/tmp` (including
spellings such as `/tmp/.`), relative paths, paths escaping `/tmp`, missing
paths and non-directories add no protection. When the process exits, the next
scan adds no protection from its `TMPDIR`; the usual age and other protections
still apply. Only the environment a process received when it started counts: a
`TMPDIR` it sets later (with `setenv`, or Python's `os.environ`) is not seen.
A job that changes `TMPDIR` after starting must export it before launching
its children, or keep the directory with a `.tmpcleaner-keep` marker.

Unset or empty keeps the default behavior. Any value other than `1` or empty
stops the run before cleaning. For the service, add a drop-in with
`sudo systemctl edit tmpcleaner.service`:

```ini
[Service]
Environment=TMPCLEANER_PROTECT_TMPDIR=1
```

## Require complete protection walks

Set `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1` to refuse cleanup if tmpcleaner
cannot enumerate a visible process's workers or inspect a live worker's
references. For example, a worker can have its own file descriptors even
when its leader is readable. The setting also refuses if the `/tmp` inode walk
or the `.tmpcleaner-keep` marker walk missed something, such as a directory
that it may not read.

A partial process or inode scan reports
`cannot scan processes in use; nothing was removed`. A partial marker walk
reports `cannot apply path protections; nothing was removed`. Strict cleanup
and previews exit 1, or 2 for `--check` and `--check0`. A task exiting, a
descriptor closing or a directory entry disappearing during the walk is routine.

A process that uses a file, a working directory or a program on another user's
FUSE mount, such as one of `sshfs` or `rclone`, does not make the scan partial.
Only the owner may look at such a mount, but what lies there is not on the
filesystem of `/tmp`. The same holds for the walks if the mount point itself is
in `/tmp`, as for a running AppImage, if the server of such a mount has died, or
if a bind mount shows `/tmp` below itself. Cleaning never enters a mount below
`/tmp`, so nothing is missed there. Only a process that names such a mount as its
`TMPDIR` still makes the scan partial if `TMPCLEANER_PROTECT_TMPDIR=1` is set.
A mount point still makes the walk partial if its path contains a single quote, a
backslash, a control character or a character outside ASCII, if it was mounted
after the run read the list of mounts, or if it shows `/tmp` below itself and
`find` words its message about the loop differently, as older versions may.

If the scan of the processes or one of these two walks runs out of file
descriptors or memory, every run refuses, with this setting or without it.

A walk of `/tmp` ends early if a directory is moved to another one while the
walk is four or more levels below it. tmpcleaner then repeats the walk, five
walks at most. If none of them is complete, every run refuses, with this setting
or without it, and reports that five walks of `/tmp` ended early. The message
usually names the place where the last one ended: a program or user there keeps
moving directories. It can name none if an overlay has a layer in `/tmp`, or if
only the search for markers is cut short.

Unset or empty tolerates partial results. A partial process scan warns
`incomplete visibility into live processes` and names an affected `/proc`
path, or the reason why `/proc` can hide processes
([limits](what-gets-deleted.md#limits)). Both modes stop if the run is PID 1
and sees only itself. Any value other than `1` or empty stops before cleaning.
To enable strict mode for the service, add this drop-in with
`sudo systemctl edit tmpcleaner.service`.

```ini
[Service]
Environment=TMPCLEANER_REQUIRE_COMPLETE_SCAN=1
```

## Harden the service further

The shipped `tmpcleaner.service` makes most of the file system outside `/tmp`
read-only and denies new privileges, set-ID bits and changes to the kernel,
control groups and host name. These further settings would blind the in-use scan
or block cleanup, so keep them out of your drop-ins. The last column says
whether `tmpcleaner --status` has a [warning](status-and-logs.md#status-warnings)
for the setting.

| Setting | Effect on a run | `--status` |
| --- | --- | --- |
| `PrivatePIDs=yes` | Hides all processes outside the service, so files that they hold open can be removed. A run that the unit starts directly is PID 1 and refuses. Behind a wrapper that stays its parent it only warns. Beside another visible process, such as the reader of its output in a pipe, it is silent. | Warns |
| `PrivateUsers=` other than `no` | Hides the open files of all processes outside its user namespace, those of root included, so those files can be removed. The run warns. With `yes`, `self` or `managed` it also cannot empty other users' directories. | Warns |
| `CapabilityBoundingSet=` without `CAP_SYS_PTRACE` | Hides the open files of other users' processes, and of root processes with more capabilities than the run, so those files can be removed. The run warns. | Warns |
| `User=` other than root, `DynamicUser=yes` | Hides the open files of other users' processes, and the run warns. It also cannot remove files of other users. `DynamicUser=yes` implies a private `/tmp` as well. | Warns |
| `ProtectProc=` other than `default` | Harmless alone. With a setting from the three rows above it hides other processes, and the run warns. | Silent |
| `ProcSubset=pid` | Hides the boot ID and the uptime. A run refuses with `cannot resolve %b` if a rule contains `%b`, as rules in systemd's own `systemd-tmp.conf` do. With [`TMPCLEANER_MAX_SCAN_AGE`](#refuse-cleanup-with-a-stale-in-use-snapshot), every real run refuses. Other runs keep stale sockets. | Silent |
| `PrivateTmp=` other than `no` | The run cleans a private `/tmp` and leaves the real one alone. | Warns |
| `ReadOnlyPaths=` or `InaccessiblePaths=` for `/tmp`, or no `ReadWritePaths=` for `/tmp` | The run refuses because `/tmp` is read-only, or cannot reach the real `/tmp`. | Warns, but not for `InaccessiblePaths=` |
| `RestrictNamespaces=` that denies `mnt`, `SystemCallFilter=` without `@mount`, `CapabilityBoundingSet=` without `CAP_SYS_ADMIN` | A run whose rules [need a private mount](#age-directories-by-access-time) refuses with `cannot preserve directory access time`. `PrivateUsers=`, `User=` and `DynamicUser=` have this effect too. | Silent |

No smaller `CapabilityBoundingSet=` has been tested with the service, so leave
it unset. `ProtectClock=`, `PrivateDevices=` and `DeviceAllow=` limit which
device nodes a run may open. Cleanup skips device nodes, so no harm is known,
but the service has not been tested with them and `--status` is silent.

`systemd-analyze security` gives a better score for many of these settings. A
better score is not a goal for this service. After any change to the unit:

1. Set [`TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`](#require-complete-protection-walks).
   A run then refuses wherever the middle column says that the run warns. It
   does not help in the other cases, such as a private `/tmp`.
2. Run `tmpcleaner --status`, then [rehearse a timer run](#rehearse-timer-runs).
   A rehearsal shows the refusals above, except those for a read-only `/tmp`
   and for `TMPCLEANER_MAX_SCAN_AGE`.

## Refuse cleanup with a stale in-use snapshot

Set `TMPCLEANER_MAX_SCAN_AGE` to a positive integer number of seconds of at
most six digits, for example `30`. Unset or empty leaves cleanup unchanged;
zero, longer numbers and other values stop the run before cleaning with
`invalid TMPCLEANER_MAX_SCAN_AGE: <value>`, where control characters in the
value show as `?`.

For real cleanup, tmpcleaner reads the first field of `/proc/uptime` just
before the in-use scan and again immediately before invoking cleanup. This
includes the scan itself and the walk that snapshots the cleanup trees. If
the elapsed time exceeds the limit, it exits 1 without cleaning and reports
`tmpcleaner: in-use snapshot is <n>s old (limit <m>s); nothing was removed`.
Elapsed seconds include fractional seconds; exactly the limit is allowed.
Unreadable or invalid uptime also refuses cleanup (`?s` means age unknown).
All preview modes, including `TMPCLEANER_PREVIEW=1` and `TMPCLEANER_PREVIEW=summary`, ignore the age limit;
the setting is still validated.

For the service, run `sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_MAX_SCAN_AGE=30
```

Choose a limit above the usual scan and snapshot time, which [grows with the
threads and open files](status-and-logs.md#scratch-directory) of the running processes. With
`TMPCLEANER_METRICS` enabled, `tmpcleaner_scan_duration_seconds` publishes this
exact interval on every real run (including `stale-snapshot` refusals), so you
can observe normal scan latency and alert before it reaches
`TMPCLEANER_MAX_SCAN_AGE`; see [run metrics](status-and-logs.md#prometheus-metrics). A slow or
large tree can otherwise prevent cleanup on every run. This bounds snapshot age
at cleanup start; it does not protect files opened after the scan. See
[protection limits](what-gets-deleted.md#limits).

## Bound how long cleanup runs

Set `TMPCLEANER_CLEANUP_TIMEOUT` to a positive integer number of seconds of at
most six digits, for example `300`. Unset or empty leaves cleanup unbounded;
zero, longer numbers and other values stop the run before cleaning with
`invalid TMPCLEANER_CLEANUP_TIMEOUT: <value>`, where control characters in the
value show as `?`.

For real cleanup, tmpcleaner wraps `systemd-tmpfiles --clean` with
`timeout --foreground -k 10` inside any private `nodiratime` mount namespace.
If the backend does not finish within the limit, `timeout` sends `SIGTERM`
(exit `124`) and escalates to `SIGKILL` after 10 seconds if it still does not
exit (exit `137`). tmpcleaner logs
`tmpcleaner: systemd-tmpfiles --clean timed out after <n>s`, classifies the run
as `failure="backend"`, and still runs post-cleanup snapshot accounting, emits
any `TMPCLEANER_SUMMARY=json` completion record, publishes Prometheus metrics,
and removes its scratch directory. All preview, check, export and status modes
validate the setting without applying it. The exception is `--status` on
systemd older than 256, which
[validates no setting](status-and-logs.md#status-report).

For the service, run `sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_CLEANUP_TIMEOUT=300
```

Choose a value below `tmpcleaner.service`'s `TimeoutStartSec=10min` so a hung
backend is stopped cleanly with post-cleanup accounting, JSON summary, and
metrics rather than triggering systemd's cgroup `SIGTERM`/`SIGKILL` teardown;
`tmpcleaner --status` emits an advisory warning when an effective valid
`TMPCLEANER_CLEANUP_TIMEOUT` is not shorter than the service's finite
`TimeoutStartSec`; see [status and logs](status-and-logs.md#timer-interval).

## Use a different age when /tmp is nearly full

Pressure mode is off by default (both variables unset). Set both
`TMPCLEANER_FULL_PERCENT` (threshold percentage of `/tmp` usage, an integer from
1 to 100) and `TMPCLEANER_FULL_AGE` (age duration to use when `/tmp` usage meets
or exceeds `TMPCLEANER_FULL_PERCENT`, in the same format as `TMPCLEANER_AGE`, `0`
included) to enable it. With only one valid variable set, it is ignored with a warning and
the usual age applies. Empty or invalid values always stop the run before
cleaning (like `TMPCLEANER_AGE=`, setting `TMPCLEANER_FULL_PERCENT=` or
`TMPCLEANER_FULL_AGE=` stops the run even if the other is unset; leave both
unset to disable pressure mode). `TMPCLEANER_FULL_AGE` is not compared
with the configured age: a value longer than it lengthens retention while
`/tmp` is full.

Run `sudo systemctl edit tmpcleaner.service` and add, for example:

```ini
[Service]
Environment=TMPCLEANER_FULL_PERCENT=90
Environment=TMPCLEANER_FULL_AGE=30m
```

Each run reads `/tmp` usage with `df --output=pcent,ipcent /tmp` and uses the
larger of the block percentage and the inode percentage, so a `/tmp` that runs
out of inodes while block usage stays low still triggers pressure mode. `df`
prints `-` in a column it cannot compute: for inodes on a filesystem without
inode accounting (such as btrfs), and for blocks on a `/tmp` with no size limit
(such as an unlimited tmpfs or ramfs). A `-` in either column counts as 0. At
or above the threshold, it overrides finite durations on `d` and `D` rules,
including `TMPCLEANER_AGE`, and reports
`tmpcleaner: /tmp is N% full (blocks B%, inodes I%), using age X` on stderr.
Below the threshold, the configured age or `TMPCLEANER_AGE` applies; preview
modes (`--print-rules`, `--print-in-use0`, `--print-holders0`,
`--print-markers0`, `--print-expired-markers0`, `--print-removable0`, `--check`,
`--check0`, `--suggest-exclusions`, `--dry-run`) and cleanup runs under
`TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary` report
`tmpcleaner: /tmp is N% full (blocks B%, inodes I%), below T%; keeping the configured age`
on stderr, while a real run prints nothing extra.

With `TMPCLEANER_METRICS` enabled, `tmpcleaner_pressure_mode_active` records this
decision: `1` if the pressure age override was selected, even if a later step
failed; `0` if no override was selected before exit. See [run metrics](status-and-logs.md#prometheus-metrics).
With `TMPCLEANER_SUMMARY=json`, the run and preview records carry the same
decision as `"pressure_active":true` or `false`.

If `df` fails or its output cannot be parsed in pressure mode, tmpcleaner aborts: it prints `tmpcleaner: cannot read /tmp usage` and exits 1 (2 with `--check` or `--check0`) in every
mode that uses `/tmp` usage for pressure-age selection, and nothing is removed.
`-h`/`--help`, `-V`/`--version`, `--check-config` and
`--print-missing-exclusions=new|pacnew` skip `df`.
Both `--check-config` and `--print-missing-exclusions=new|pacnew` validate
the pressure variables. `--status` reads `/tmp` usage with `df` to report `/tmp usage: ...`,
prints `/tmp usage: unavailable` without aborting if `df` fails or its output
cannot be parsed, and validates both pressure variables via `--check-config`.
On systemd older than 256, `--status` [validates no setting](status-and-logs.md#status-report).

**The pressure age replaces only finite durations on `d` and `D` rules**, so
the files those rules clean (all of `/tmp` under the shipped rule) can be
deleted sooner and recent temporary work with them. Unset (`-` or omitted),
`infinity` (e.g. `infinity`, `mM:infinity`, `~mM:infinity`), and invalid `d` and
`D` ages are left untouched so non-cleaning rules remain uncleaned and
`systemd-tmpfiles` and `--check-config` still reject invalid ages. Rules of other
types keep their own ages: `x` and `X` rules with an age, and `e`, `v`, `q`, `Q`,
`C`, `r` and `R` rules. In-use protection and configured exclusions still apply.

## List removed paths

Set `TMPCLEANER_LIST=1` to log each path that disappeared during a real
cleanup, in addition to the summary. Files are logged as
`tmpcleaner: removed: PATH` and directories as
`tmpcleaner: removed directory: PATH`. Control bytes and backslashes in each
path use `\xHH` escapes so a filename cannot start a new journal line.
Set `TMPCLEANER_LIST=top` to log up to ten `tmpcleaner:   N under PATH`
lines on stderr right after the prose summary (before the completion record
with `TMPCLEANER_SUMMARY=json`), grouped by top-level `/tmp` entry
in descending count order (ties broken by path byte order) with control bytes
shown as `?`, matching the `--dry-run` breakdown.
Set `TMPCLEANER_TOP_DEPTH` to `2`-`5` to group both breakdowns by the first
that many components below `/tmp` instead (a shallower removed path is its own
group); unset, empty or `1` keeps the top-level grouping, and any other value
stops the run before cleaning. The grouping changes only the report, never
what is removed or the totals.
Set `TMPCLEANER_TOP_GROUP=owner` to group both breakdowns by the user that
owned each entry when the pre-cleanup (or pre-preview) snapshot was taken, as
`tmpcleaner:   N owned by USER` lines, so a shared host can see whose files a
run reclaims. USER is the user name, or the numeric ID when it has no name, with
control bytes shown as `?`; an entry the snapshot did not record counts as
`tmpcleaner:   N with an unknown owner`. `TMPCLEANER_TOP_DEPTH` is ignored
under owner grouping and `--suggest-exclusions` is unaffected. Owner groups that
tie on count are ordered by owner byte order, with the unknown-owner group last.
With `TMPCLEANER_TOP=bytes` they rank by bytes, a tie on bytes goes to the
group with more entries, and only then to owner byte order; the lines read
`tmpcleaner:   N (B bytes) owned by USER`.
Unset, empty or
`path` keeps the path grouping, and any other value stops the run before
cleaning.
Set `TMPCLEANER_TOP=bytes` to rank the `--dry-run`,
`TMPCLEANER_LIST=top`, and `--suggest-exclusions` breakdowns by summed apparent
bytes of non-directory entries instead (ties broken by entry count, then path
byte order) and print `tmpcleaner:   N (B bytes) under PATH` (or
`# N entries (B bytes) would be removed under PATH` in `--suggest-exclusions`);
unset, empty or `entries` keeps the entry-count ranking, and any other value
stops the run before cleaning.
Listings and counts cover every supported age-cleanup rule type, including
removed roots; overlapping configured roots do not duplicate paths. See
[counting and metrics](status-and-logs.md#cleanup-and-rehearsal-logs) for details.
Set `TMPCLEANER_LIST=nul` to export the same observed disappearances as raw
NUL-terminated paths on stdout instead; see
[status and logs](status-and-logs.md#removal-listings) for its format and caveats.
Unset or empty leaves the usual output unchanged (default: off); values other than `1`, `top` or `nul` stop
the run before cleaning.

For the service, run `sudo systemctl edit tmpcleaner.service` and add:

```ini
[Service]
Environment=TMPCLEANER_LIST=1
```

## Emit JSON completion records

Set `TMPCLEANER_SUMMARY=json` to replace the prose disappearance summary with
one fixed-schema JSON completion record on stderr per real run, including
failed runs. `--dry-run`, `TMPCLEANER_PREVIEW=1` and `TMPCLEANER_PREVIEW=summary` runs emit one preview
record with their would-remove counts instead, and the other preview, check and
status modes emit none. Unset or empty preserves prose output;
other values stop the run before cleaning.

For journal collectors, add this service drop-in with
`sudo systemctl edit tmpcleaner.service`:

```ini
[Service]
Environment=TMPCLEANER_SUMMARY=json
```

See [status and logs](status-and-logs.md#json-completion-records) for the record schema, failure
categories, counting rules and signal handling.
