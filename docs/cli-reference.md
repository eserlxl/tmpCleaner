# Command-line reference

Every `tmpcleaner` option, what `--check` reports, and its exit statuses.

Started in a directory that the caller may not enter, such as somebody's home
directory on NFS with `root_squash`, tmpcleaner works from `/`. It refuses a
relative `TMPCLEANER_CONF` or `TMPCLEANER_CONF_D` there.

## Options

- `-h`, `--help`: Show help and exit (exits 0 even when configuration is missing).
- `-V`, `--version`: Print `tmpcleaner VERSION` for the copy that runs, and exit (exits 0 without root and even when configuration is missing). A version that ends in `+dev` is a development copy made after that release. It names the release cycle, not a commit: two development copies of the same cycle can differ and still print the same version.
- `--print-rules`: Print the configured rules and generated in-use exclusions without deleting anything (`sudo tmpcleaner --print-rules`).
  Trailing `--exclude-prefix=PATH`, `--exclude-from0=FILE`, `--env-file=FILE` and repeatable `--drop-in=[NAME=]FILE` options apply their exclusions, environment settings or staged drop-ins to the printed rules. Arguments other than `--exclude-prefix=PATH`, `--exclude-from0=FILE`, `--env-file=FILE`, `--drop-in=[NAME=]FILE` and `--with-sources` exit 2 before the configuration is read, and so does `--with-sources` in any mode other than `--print-rules` or `--check`, or `--with-reasons` in any mode other than `--check0`.
  Add `--with-sources` (`sudo tmpcleaner --print-rules --with-sources`) to label each configuration file and drop-in (including staged `--drop-in` files by their staged path), each package file contributing an `x`/`X` exclusion, and the generated exclusions with `# source: ...` comments. Control bytes in source names appear as `?`; the generated block is labeled `# source: generated (in-use, markers, --exclude-prefix, --exclude-from0)`. These comments appear only with `--with-sources`; plain output and real runs are unchanged. `--with-sources` reads the configuration through `systemd-tmpfiles --tldr`, so it needs systemd >= 255; on an older `systemd-tmpfiles` it exits with `tmpcleaner: --with-sources needs systemd-tmpfiles 255 or newer (found N)` before the in-use scan.
  It still runs the in-use scan (without root, files held by other users' processes in `/proc` and markers in root-only directories are left out) and the exclusion-only rule check, but never cleans. To validate the configuration without the scan, use `--check-config`.
- `--print-in-use0`: Export unique in-use `/tmp` paths, including each directory or file that is mounted elsewhere or is a mount point in another mount namespace, the layers of mounted overlays, the symbolic links that lead to them, mounted image files and Btrfs subvolumes, byte-sorted in the C locale and terminated by NUL, preserving filename bytes. This standalone option rejects every extra argument (exit 2). Run it as root (`sudo tmpcleaner --print-in-use0`): without root, files held by other users' processes and paths under root-only directories are left out and the exit status is still 0 unless `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`, which turns that partial walk into exit 1 as in a real run.
- `--print-markers0`: Export unique marker-protected `/tmp` directories (directories one or two levels below `/tmp`, or up to `TMPCLEANER_MARKER_DEPTH` levels when set, holding an unexpired regular `.tmpcleaner-keep` file), byte-sorted in the C locale and terminated by NUL, without deleting anything or writing metrics (`sudo tmpcleaner --print-markers0`). This standalone option rejects every extra argument (exit 2) and honors `TMPCLEANER_MARKER_AGE` and `TMPCLEANER_REQUIRE_COMPLETE_SCAN` like a real run.
- `--print-expired-markers0`: Export unique expired regular `.tmpcleaner-keep` file paths (one or two directory levels below `/tmp`, or up to `TMPCLEANER_MARKER_DEPTH` levels when set, skipping symlinks and nested mounts), byte-sorted in the C locale and terminated by NUL, without deleting anything, writing metrics or JSON, or emitting the capped stderr warning (for example `sudo env TMPCLEANER_MARKER_AGE=1h tmpcleaner --print-expired-markers0 | xargs -0 -r stat --`). When `TMPCLEANER_MARKER_AGE` is unset, it runs the same configuration and protection checks, prints nothing to stdout, and exits 0. This standalone option rejects every extra argument (exit 2), honors `TMPCLEANER_MARKER_AGE`, `TMPCLEANER_MARKER_DEPTH`, and `TMPCLEANER_REQUIRE_COMPLETE_SCAN` like a real run, and exits 1 with empty stdout if sorting fails.
- `--print-removable0` exports removal candidates from the cleanup preview without deleting anything or writing metrics (`sudo tmpcleaner --print-removable0`). Stdout contains one NUL-terminated record (`PATH\0`) per unique `/tmp` path, byte-sorted in the C locale. It accepts trailing `--prefix=PATH`, `--exclude-prefix=PATH`, `--exclude-from0=FILE`, `--env-file=FILE` and repeatable `--drop-in=[NAME=]FILE` like `--dry-run`. `systemd-tmpfiles` cuts long preview lines, so the list leaves out paths longer than about 2,000 bytes and the directories above them, although a run can remove them. A warning on stderr then gives the number of lines that were skipped.
  A path must exist in the pre-preview snapshot and appear in a complete `Would remove "..."`, `Would remove file "..."`, or `Would remove directory "..."` message. The closing quote may be followed by a period, as it is for direct removals by aged `r` and `R` rules. The export omits directories that keep an entry. If a line could come from a name containing a carriage return (CR) or newline (LF) seen in either snapshot, the command skips the line and warns on stderr.
  An incomplete walk before or after the preview, or an error reading either snapshot or the preview, exits `1` with empty stdout. With complete snapshots, backend status `0` or `73` permits an export and is returned to the caller. Other backend failures return the backend's status with empty stdout. Backend diagnostics go to stderr.
  Every export warns on stderr that the list is advisory. Concurrent changes can affect which paths appear with any age selector, including the shipped `abcmBCM:` selector. An old tree can move into the cleanup root between snapshots, and a zero retention period lets newly created entries meet the age threshold. Never use the list as input to a deletion command.
- `--print-holders0`: Export unique in-use `/tmp` paths with known holder PIDs as NUL-separated `PATH\0PIDS\0` pairs (where `PIDS` is space-separated), byte-sorted by path in the C locale. In-use paths without a known holder PID are left out and appear only in `--print-in-use0`, so this export can be shorter. Such paths include the sources of mounts, mount points in other mount namespaces, overlay layers, the links that lead to them, mounted image files, Btrfs subvolumes, sockets protected by the socket fallback or the `@`-basename match, and sockets named in a socket table but held by no visible descriptor. This standalone option rejects every extra argument (exit 2). Run it as root (`sudo tmpcleaner --print-holders0`): without root, files held by other users' processes and paths under root-only directories are left out and the exit status is still 0 unless `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`, which turns that partial walk into exit 1 as in a real run.
- `--suggest-exclusions` prints escaped `x` rules for entries the next run would clean. Each suggestion covers one immediate child of the deepest applicable cleanup root. With the shipped `/tmp` rule, these are top-level `/tmp` entries. The preceding `# N entries would be removed under PATH` comment counts each removable entry once. A directory that the preview announces but that still holds a kept entry stays, so it is not counted and gets no rule of its own. `TMPCLEANER_TOP=bytes` adds `(B bytes)` after `entries` (`# N entries (B bytes) would be removed under PATH`) and ranks groups by the summed apparent size of their non-directory entries. If an aged `r` or `R` rule would remove its own target, stderr names the cleanup rule to edit. The command deletes nothing and writes no metrics. Trailing `--exclude-prefix=PATH` and `--exclude-from0=FILE` filters count as already kept, so `--suggest-exclusions --exclude-prefix=/tmp/a` lists only what the next run would still remove with `/tmp/a` protected. It also accepts a single trailing `--env-file=FILE` and repeatable `--drop-in=[NAME=]FILE`. Every other extra argument exits 2. See [How to keep something](what-gets-deleted.md#how-to-keep-something).
  The command skips a removal line and warns on stderr if it cannot verify the path against the pre-preview snapshot or if the line could come from a filename containing a carriage return or newline seen before or after the preview. Other verified entries still count toward suggestions.
  Without root, the preview covers readable trees and tolerates `systemd-tmpfiles` exit `73`. The protection scan can miss files held by other users' processes and markers in root-only directories. When the `tmpfiles.d` configuration gives `/tmp` an age, stderr also warns that the distribution's `systemd-tmpfiles-clean.timer` removes older entries, including kept ones. The warning preserves stdout and the exit status. See [Scope](what-gets-deleted.md#scope).
- `--check PATH`: Report whether an existing absolute `/tmp` path would be removed without deleting anything (`sudo tmpcleaner --check /tmp/my-job/file`). Accepts trailing `--exclude-prefix=PATH`, `--exclude-from0=FILE`, `--env-file=FILE`, repeatable `--drop-in=[NAME=]FILE`, and `--with-sources` (which adds `tmpcleaner: rule source: <label>` on stderr after a `kept by configuration rule:` reason, and names the governing cleanup rule after a `not old enough` reason and before a `would be removed: PATH` verdict, as the reason list below describes). Run as root: without root, other users' `/proc` entries and root-only directories are invisible to the in-use scan, so `--check` can report `would be removed: PATH` (exit 0) for a readable `/tmp` path held open by another user.
- `--check0`: Judge NUL-terminated `/tmp` paths from standard input in one scan and print `removed\0PATH\0` or `kept\0PATH\0` records without deleting anything (`find /tmp/my-job -print0 | sudo tmpcleaner --check0`). Accepts trailing `--exclude-prefix=PATH`, `--exclude-from0=FILE`, `--env-file=FILE`, repeatable `--drop-in=[NAME=]FILE`, `--with-reasons` (adds a reason token to each record), and `--require-kept` (asserts every path is kept in the current snapshot). Like `--check`, run as root so other users' `/proc` entries and root-only directories are visible to protection checks.
- `--check-config`: Validate the configuration for configuration management tools and CI without root, without the in-use scan, the `.tmpcleaner-keep` marker walk or a cleanup preview, and without reading `/tmp` usage (`TMPCLEANER_CONF=/path/to/candidate.conf tmpcleaner --check-config`). See [Exclusion rules](configuration.md#exclusion-rules) for Ansible, Puppet and CI examples that validate a staged main file, drop-in directory, drop-in file or service environment file. It reads the configuration file and its drop-ins, imports the package `x`/`X` exclusions, and checks every `TMPCLEANER_*` value, trailing filter, and the mount information. Every cleanup root must pass the same scope checks as in every other mode, with only the scratch directory and explicit exclusions protected. Then every configured and imported rule goes through `systemd-tmpfiles --create --dry-run`, so an invalid type, modifier, mode, user, group or age on any rule type fails, not only on `x`/`X` lines. Aged `x` and `X` globs still list the directories they match, as in every mode.
  On success it exits `0` with empty stdout (warnings such as `--prefix selected no cleanup rule` still go to stderr). A rule that `systemd-tmpfiles` rejects exits `1` with `tmpcleaner: cannot parse rule: RULE (REASON)` on stderr. Other failures also exit `1`, naming the refused cleanup root, the unreadable or invalid `--env-file`, the unreadable `--drop-in` file, the invalid `TMPCLEANER_*` value, filter or mount information. Unsupported arguments (including relative or repeated `--env-file`, relative `--drop-in` paths, or invalid or duplicate `--drop-in` names) exit `2`. It accepts trailing `--prefix=PATH`, `--exclude-prefix=PATH`, `--exclude-from0=FILE`, `--env-file=FILE` and repeatable `--drop-in=[NAME=]FILE` like `--print-removable0` and `--dry-run`. It never creates, removes or changes anything under `/tmp`, and writes no metrics or `TMPCLEANER_SUMMARY=json` record. Because no in-use path or marker shields a cleanup root, it can refuse a root that a run skips only while that root is protected.
  It warns on stderr when an active literal cleanup root is at or below a configured or imported literal, unaged `x` exclusion and can override it. This warning leaves the successful exit status and empty stdout intact. `--status` relays the warning from its configuration check.
- `--print-missing-exclusions=new|pacnew` exports unaged lowercase `x` rules from the live main file that have no matching declaration in its pending `.new` or `.pacnew` sibling or the effective drop-ins. It emits the first live line for each missing declaration in file order, preserving spelling and whitespace with LF line endings. It validates the rules with `systemd-tmpfiles --create --dry-run` before writing stdout. Diagnostics go to stderr. It accepts one trailing `--env-file=FILE` and repeatable `--drop-in=[NAME=]FILE`. See [Merge new defaults after an upgrade](configuration.md#merge-new-defaults-after-an-upgrade) for matching and staging an export.
- `--status`: Report in one read-only pass whether the installation is ready, without root (`tmpcleaner --status`, or `tmpcleaner --status --env-file=/etc/tmpcleaner/tmpcleaner.env` to include the service's `EnvironmentFile=` settings). It accepts `--json`, `--require-ready`, `--max-run-age=DURATION`, and a single trailing `--env-file=FILE`. Every other argument exits 2 before anything is probed. The report goes to stdout as `LABEL: VALUE` lines, with control bytes in echoed values shown as `?`:
  - `tmpcleaner version:` the version that `--version` prints, for the copy that prints the report. The service can run another copy; the report does not ask that copy for its version.
  - `backend:` the `systemd-tmpfiles` version and what it supports: everything from 256, cleanup and `--with-sources` on 255, cleanup only on 249 to 254, unsupported below 249, and `unavailable or of unknown version` when `systemd-tmpfiles` is unavailable or its `--version` cannot be parsed.
  - `config:` the configuration file and the `--check-config` verdict for it, its drop-ins, the effective `TMPCLEANER_*` settings, the mount information and every rule. When `tmpcleaner.service` is loaded, `--status` fills any `TMPCLEANER_*` variable unset in the caller environment and `--env-file` from the service's `Environment=` (filtering through the same 18-variable allowlist, ignoring other variables, and decoding systemd C-quoted values) before invoking the child `--check-config`, so custom `CONFDIR` (`TMPCLEANER_CONF`) installs and invalid service `Environment=` settings are validated (the sandboxing directives of the service unit are checked separately, see `warning:` below); when `systemd` is unavailable or the service is not loaded, it checks only caller and `--env-file` settings. The child prints its diagnostics to stderr. On a known `systemd-tmpfiles` version older than 256 (including versions below 249) the check is skipped and reported as `not checked`, while an unavailable or unparseable version still invokes `--check-config`.
  - `config drop-ins:` space-separated paths of active `*.conf` regular files in the effective drop-in directory (`TMPCLEANER_CONF_D` when non-empty, else `<config>.d`) in `C`-locale byte order; omitted when none are present.
  - `/tmp usage:` the larger of block and inode usage from `df`, as pressure mode reads it, or `unavailable`.
  - `distribution cleaner:` the age that the distribution's own `tmpfiles.d` rule for `/tmp` gives `systemd-tmpfiles-clean.timer`, which removes kept paths too, `no /tmp age limit`, or `unknown (systemd-tmpfiles --cat-config failed)`.
  - `distribution timer:`, `timer:`, `timer last trigger:`, `timer next run:`, `service:`, `service drop-ins:`, `service command:`, `service environment:`, `service environment files:`, `rehearsal:` and `last run:` come from `systemctl show` for `systemd-tmpfiles-clean.timer`, `tmpcleaner.timer` and `tmpcleaner.service`. For a timer that counts from boot, the date of the next run comes from `systemctl list-timers`. Without `systemctl` or its bus (in a container or a chroot, for example) these lines are replaced by `systemd: unavailable`.
  - `service:` names the unit file that systemd loaded. Each `service command:` line gives one command that the service runs.
  - `timer:` gives the unit's state and, when the timer is not ready, a hint. A loaded timer that is not active suggests `systemctl start tmpcleaner.timer` when its unit file state is `enabled`, `enabled-runtime`, `static`, `generated` or `transient`, and `systemctl enable --now tmpcleaner.timer` otherwise; an active timer in another state (such as `disabled` or `linked`) suggests `systemctl enable tmpcleaner.timer`, while active `enabled`, `enabled-runtime`, `static`, `generated` and `transient` timers emit no hint.
  - `rehearsal:` is `on` when every `ExecStart=` command that runs `tmpcleaner` gives it `--dry-run`. Otherwise it follows systemd's `EnvironmentFile=`-over-`Environment=` precedence: it is `unknown` while the service reads an `EnvironmentFile=` not covered by `--env-file` (even if `Environment=` or `--env-file` sets `TMPCLEANER_PREVIEW`), `on` when `--env-file` matches the service's `EnvironmentFile=` and sets `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary`, `off` when `--env-file` matches the service's `EnvironmentFile=` and explicitly clears `TMPCLEANER_PREVIEW=` (overriding `Environment=`), and otherwise `on` when the service's `Environment=` sets `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary` or `off` when neither enables preview (ignoring `--env-file` when the service reads no `EnvironmentFile=`). In that case a `warning:` line says that the service does not read the `--env-file`, whose settings the report still checks. An optional `EnvironmentFile=-PATH` whose path does not exist is not read; see [Status report](status-and-logs.md#status-report) for the details. A rehearsal that a wrapper script, `env NAME=...` or an `--env-file=` option in `ExecStart=` turns on is not seen; the `service command:` line shows the command.
  - `config:`, `distribution timer:`, `timer:`, `timer last trigger:`, `timer next run:`, `service:`, `rehearsal:` and `last run:` each have several forms. See [Status report](status-and-logs.md#status-report) for all of them and for a sample report.
  - `warning:` reports a problem, next to the lines that it concerns. See [Status warnings](status-and-logs.md#status-warnings) for the exact text of each warning, its meaning and the remedy.

  It never scans `/proc` for processes, walks markers, previews or removes anything, writes no metrics or `TMPCLEANER_SUMMARY=json` record, and only calls `systemctl show` and `systemctl list-timers`.
- `--json` prints a [single JSON status record](status-and-logs.md#json-status-records) on stdout with the same readiness verdict and exit status as prose when the report is written successfully. Use it after `--status`, for example `tmpcleaner --status --json`. If formatting or writing the report fails, the command prints a diagnostic to stderr and changes an otherwise successful exit status to 1. Diagnostics from `--check-config` still go to stderr. `TMPCLEANER_SUMMARY=json` does not select this format. On every other mode, `--json` reports `tmpcleaner: --json requires --status` and exits 2.
- `--require-ready` makes `--status` a readiness gate for a live installation. It works with `--json` and `--env-file=FILE` and uses the usual report, with the JSON `exit_status` matching the command's exit status. Outside `--status` it reports `tmpcleaner: --require-ready requires --status` and exits 2. See [Exit statuses](#exit-statuses) for the readiness conditions.
- `--max-run-age=DURATION` requires the last completed `tmpcleaner.service` run to have succeeded at most `DURATION` ago, or a run in progress to have started at most `DURATION` ago. It requires systemd >= 251 for `systemctl --timestamp=unix`. Use one to six decimal digits with an optional `s`, `m`, `min`, `h`, `d`, or `w` suffix. The value must be positive and defaults to seconds when the suffix is omitted. Use it once after `--status`, for example `tmpcleaner --status --max-run-age=1h`. It works with `--json`, `--env-file=FILE`, and `--require-ready`.
- `--dry-run`: Preview what would be removed without deleting anything and print a summary to stderr. See [Previews and cleanup filters](#previews-and-cleanup-filters).
- `--summary-only`: Omit informational per-path preview lines (`Would remove ...` and `Would restore ...`, including multi-line filenames) while keeping backend warnings and errors, the would-remove summary, the top-10 breakdown, and any `TMPCLEANER_SUMMARY=json` preview record (`--dry-run` only; rejected with exit 2 on real runs or any other mode). See [Previews and cleanup filters](#previews-and-cleanup-filters).
- `--prefix=PATH`: Limit cleanup to configured rule paths equal to or below PATH; configured `x`/`X` exclusions apply whatever the prefix. See [Previews and cleanup filters](#previews-and-cleanup-filters).
- `--exclude-prefix=PATH`: Keep PATH and everything below it for this run. See [Previews and cleanup filters](#previews-and-cleanup-filters).
- `--exclude-from0=FILE`: Keep every NUL-terminated path listed in FILE, or on standard input with `-`. See [Previews and cleanup filters](#previews-and-cleanup-filters).
- `--env-file=FILE`: Safely load unset `TMPCLEANER_*` settings from an absolute regular file without shell evaluation, matching systemd `EnvironmentFile=` files. See [Previews and cleanup filters](#previews-and-cleanup-filters) and [Configuration](configuration.md#environment-variables).
- `--drop-in=[NAME=]FILE`: Stage one or more candidate drop-in files alongside the main configuration and existing drop-ins in a read-only mode. See [Previews and cleanup filters](#previews-and-cleanup-filters) for the modes and the placement rule, and [Configuration](configuration.md#exclusion-rules) for examples.
- `--review-defaults=new|pacnew` selects the `.new` or `.pacnew` sibling of the live main configuration for `--check-config`. Pass it once, after `--check-config`. The review validates the pending file with the live drop-in directory and reports missing unaged lowercase `x` declarations by live source line on stderr. It exits `1` if the candidate is missing or invalid, an input is unreadable, or a declaration is missing, and `2` for invalid or repeated selectors. See [Merge new defaults after an upgrade](configuration.md#merge-new-defaults-after-an-upgrade) for how declarations are compared.

Append repeated `--exclude-prefix=PATH` or `--exclude-from0=FILE` options to `--check`, `--check0`, `--print-rules`, `--print-removable0` or `--check-config` (both of which also take `--prefix=PATH`, as `--dry-run` does) or `--suggest-exclusions` to check or print with temporary exclusions, for example
`sudo tmpcleaner --check /tmp/my-job/file --exclude-prefix=/tmp/my-job`.
The same modes accept [staged drop-ins and a service environment file](#previews-and-cleanup-filters).
Exclusions use the same canonicalized, literal paths as other modes. Actual
in-use protection keeps its own reason. Other unsupported trailing options
(including `--dry-run` and `--summary-only` on all of these modes, and
`--prefix` on `--check`, `--check0`, `--print-rules` and `--suggest-exclusions`)
are rejected before configuration is read.

## Check verdicts and reasons

`--check PATH` requires an existing absolute path under `/tmp`. A trailing slash
requires a directory. If `link` is a symlink, `link/` checks its target directory,
which must resolve below `/tmp`. The spelling `link` checks the symlink itself,
even when its target is missing.

Both check modes recognize aged `r` and `R` rules that remove their own targets,
including an `R` rule that names a regular file.

`--check` prints
`would be removed: PATH` (exit 0) or `kept: PATH` (exit 1, only) on stdout, using the
same age, pressure and in-use rules as a real run; when a path is kept, it also
prints one reason line to stderr (`tmpcleaner: in use by a running process: PID ... (...)`
(or `tmpcleaner: in use by a running process or a mount` when no holder PID is known),
`tmpcleaner: holds an in-use path: ...; used by PID ... (...)`
(the first in-use path below it in sorted order, or without `; used by PID ...` when
no holder PID is known),
`tmpcleaner: inside an in-use directory: ...; used by PID ... (...)`
(the outermost in-use directory above it),
`tmpcleaner: kept by a .tmpcleaner-keep marker in ...` (the first such marker
directory in sorted order),
`tmpcleaner: kept by an explicit --exclude-prefix`,
`tmpcleaner: kept by an explicit --exclude-from0 entry` (when every exclusion that
keeps the path came from an `--exclude-from0` list),
`tmpcleaner: kept by configuration rule: x ...` (the first configured or package
`x`/`X` rule that keeps an otherwise-removable path; with trailing `--with-sources`,
followed on stderr by `tmpcleaner: rule source: <label>` naming the `# source: <label>`
file that holds that rule, with control bytes shown as `?`, and nothing extra when no
rule is named),
`tmpcleaner: kept because it still holds an entry that stays: ...` (an old
directory the preview announces but that a younger entry keeps; the first such
entry in sorted order),
`tmpcleaner: kept because it is on a nested /tmp mount`, or
`tmpcleaner: not old enough, or kept by a configuration rule`; with trailing
`--with-sources`, followed on stderr by `tmpcleaner: cleanup rule: ...` and
`tmpcleaner: rule source: <label>` for the most specific literal cleanup root at or
above the path, with the governing aged `d`/`D`/`v`/`q`/`Q` rule and source after an
`X` rule (aged or unaged) when one governs it, or by
`tmpcleaner: no selected cleanup rule reaches this path` when no cleanup rule can reach
it, and nothing extra when a glob rule may govern the path).
With trailing `--with-sources`, a `would be removed: PATH` verdict also prints the
same `tmpcleaner: cleanup rule: ...` and `tmpcleaner: rule source: <label>` lines on
stderr, never the `no selected cleanup rule` line, and nothing extra when a glob rule
may govern the path.
The verdict and the exit status stay the same. The three in-use
reasons name at most three distinct holder PIDs, in recorded order, with `?` for a
command name that cannot be read; `--print-holders0` lists every holder. When a path
would be removed only because a literal cleanup root at or below a literal `x`
exclusion overrides it, `--check` also prints
`tmpcleaner: note: ... is excluded, but the cleanup rule for ... still cleans it`
on stderr, naming the most specific such root. When a path receives a
`would be removed` verdict while `TMPCLEANER_MARKER_AGE` is set, and the
checked directory or an ancestor directory containing the checked path (for
example, when checking a file inside a marked directory, nearest first) one or
two levels below `/tmp` (up to `TMPCLEANER_MARKER_DEPTH` levels when set)
holds an expired regular `.tmpcleaner-keep` file, `--check` also prints
`tmpcleaner: note: the .tmpcleaner-keep marker in ... expired under TMPCLEANER_MARKER_AGE`
on stderr (this note is not printed on `kept` verdicts). Control bytes in
these paths and in `--check` and `--check0` error messages are printed as `?`.
Any error exits 2; [Exit statuses](#exit-statuses) lists every cause.
Paths on a nested `/tmp` mount and directories containing one are kept even when
the backend returns `73`. For every other requested path, both check modes accept
`73` only when the backend reports directory permission denials confined to
unrelated trees. A denial at the path, at an ancestor, or below a checked directory
blocks its verdict. A report that the preview
[reached its depth limit](what-gets-deleted.md#limits) blocks none, because a
cleanup stops there too. If any verdict is blocked or depends on a preview that reports
an unsafe path transition or an unexplained failure, the checker exits 2, prints
the backend's warnings and errors on stderr, and withholds the entire batch. The same rule
applies when `--check` previews again without an exclusion to explain a kept path.

Exit 1 always means "kept". The checker reads the preview's text, which a
crafted file name can imitate, so it may raise a false "would be removed" but
never a false "kept". `systemd-tmpfiles` cuts long preview lines, so a path longer
than about 2,000 bytes gets "would be removed" as soon as the run would remove any
path that begins with the same 2,000 bytes. Both check modes reject newlines (LF)
and carriage returns (CR) in the supplied path before resolving it. They also exit
2 if the resolved path contains either byte, a checked directory holds such names,
or a directory needed for the check cannot be read.

`--check0` reads NUL-terminated paths from standard input, validates every one
with the same rules as `--check` (any invalid path exits 2 naming it, before any
verdict is printed), runs rule generation and the dry-run preview once, and
prints `removed\0PATH\0` or `kept\0PATH\0` per input path in input order with
`PATH` exactly as given. Kept reasons are not printed unless `--with-reasons`
follows `--check0`. Then each record gains a third field, `VERDICT\0PATH\0REASON\0`:
`REASON` is empty for `removed`, and for `kept` it is the first of these tokens
that applies, in the order `--check` picks its reason:

- `in-use`: a running process holds the path, it is mounted elsewhere, it is a mount point in another mount namespace, a mounted overlay or image uses it, or it is a Btrfs subvolume below `/tmp`.
- `holds-in-use`: the path is a directory holding an in-use path.
- `inside-in-use`: the path is below an in-use directory.
- `marker`: a `.tmpcleaner-keep` marker keeps the path, an ancestor, or a directory below it.
- `exclude-prefix`: an `--exclude-prefix` covers the path (or an ancestor).
- `exclude-from0`: only `--exclude-from0` entries cover the path (or an ancestor).
- `nested-mount`: the path is on a nested `/tmp` mount.
- `holds-mount`: the path is a directory holding a nested mount.
- `other`: age, a configuration rule, or an entry below the path that stays
  (including an excluded descendant, which `--check` judges with a second preview).

The tokens come from the protection sets this run already loaded, so a batch
costs one scan instead of one `--check` per path; run `--check` on a path to get
its full reason, holder PIDs or rule. Records without `--with-reasons` are
unchanged. It requires at least one path on standard input; an empty list
exits 2 before configuration is read. It exits 0 when every path would be removed,
1 when at least one is kept, and 2 on any error. Its path, stdin and scratch
diagnostics name the mode, so they start with `tmpcleaner: --check0 ` where
`--check` prints `tmpcleaner: --check `.

With `--check0 --require-kept`, exit status 0 means every requested path is
kept in the current snapshot, 1 means at least one would be removed, and 2
means an error. The same preview produces the same verdict records, including
reason fields when requested. Other modes reject `--require-kept` with exit 2.

## Cleanup rule paths and globs

Retained cleanup roots with `.` or `..` components stop every mode before cleanup
(exit 1, or 2 with `--check`/`--check0`). Use canonical configured roots for
reliable preview matching.

Checks also exit 2 for any retained cleanup root that uses:

- duplicate or trailing slashes, including in retained `X` and aged `x` globs;
- a symlink alias, including in retained `X` and aged `x` globs, unless the
  link is, or lies behind, a match of a wildcard;
- a symlinked parent;
- an outside-`/tmp` or nested-mount target, even for a final symlink.

Checks still accept:

- symlinks that a wildcard in an `X` or aged `x` rule matches, or that lie
  behind such a match, wherever they lead, because the rule cleans nothing
  behind them;
- in-`/tmp` final symlinks under canonical parents that `X` or aged `x` rules
  name without a wildcard in the last component, once scope and mount checks
  pass: `systemd-tmpfiles` never walks them, and the symlink itself stays
  protected from parent cleanup;
- in-`/tmp` final symlinks under canonical parents named by `r`/`R` rules, which act on
  the link itself;
- roots removed by in-use protection, `--exclude-prefix`/`--exclude-from0`, or
  `.tmpcleaner-keep` markers.

Other modes continue to accept duplicate/trailing slashes and symlink aliases
under the usual safety rules.

In-use paths, marker directories and explicit exclusions protect contents even
when a rule starts cleanup at or below the protected path. This includes `X`
with an explicit or inherited age.

A selected owning directory rule with an age overrides the duration shown on
an `X` line in `--print-rules`. With a one-hour `d /tmp/jobs` and a seven-day
`X /tmp/jobs/cache`, `--dry-run --prefix=/tmp/jobs` uses one hour for the
cache's children. `--dry-run --prefix=/tmp/jobs/cache` selects only `X` and
uses seven days. See the [configuration example](configuration.md#exclusion-rules).

Cleanup rule paths must be absolute and may be unquoted or simply single- or
double-quoted. `%%` denotes a literal percent.
Directory-root types `d`, `D`, `v`, `q`, `Q`, and `C` may contain literal glob
characters, including braces. Recursive `x` exclusions retain their tmpfiles syntax.

Uppercase `X` and aged lowercase `x` accept `*`, `?` and bracket patterns,
plus the `%T` and `%b` specifiers; both follow the same expansion and
narrowing rules below. Expansion, suggestions, previews and cleanup match
filename bytes in the C locale. `?` matches one byte, so `job-??` matches
`job-é` when `é` is encoded in UTF-8. Bracket ranges use byte order.

A final-component glob can stay in the printed rules when its matches are clear
of protection and mount boundaries. When a wildcard selects parent directories
or could select a protected root or a nested mount, or when `/tmp` could not be
listed completely, such as beside a FUSE mount whose daemon has died,
`--print-rules` shows an unaged `x` for the pattern and, for each eligible
target, a line of the original type: an `X` for an `X` pattern, or an aged `x`
with the same age for an aged `x` pattern. The unaged `x` keeps newly appearing
matches until the next scan. For example, `'--prefix=/tmp/job-*'` selects the configured
`X /tmp/job-*` pattern before expansion. In-use paths, marker directories and
explicit exclusions keep their protection inside each matching job, including
when the rule is narrowed to individual directories. If narrowing an `X` would
make its inherited age ambiguous, cleanup stops; an aged `x` carries its own
age, so this check applies only to `X`.

Backslash-encoded cleanup roots, unsupported specifiers and ambiguous globs
stop the run before cleaning (exit 1, or 2 with `--check`/`--check0`). This
includes brace expansion in `X` and aged `x`, and matches that cannot be emitted
as literal roots. Other glob-capable cleanup types, including `e`, `r`, and `R`,
require literal paths and reject `*`, `?`, `[`, `{`, and `}`.
LF and CRLF record endings and ordinary spaces/tabs are accepted. Any raw NUL
byte or remaining raw CR, FF or VT byte stops every mode, including in comments
or `x`/`X` records; generated exclusions use encoded paths and remain supported.
The refusal, and every other diagnostic that quotes a configured rule, shows
each non-NUL control byte (tabs included) as `?` (a line rejected for raw NUL
is echoed up to the NUL).
Every cleanup root must normalize under `/tmp` and resolve inside `/tmp`'s
canonical tree. Outside roots and lexical or symlink escapes stop all modes
before cleanup, including with `--prefix` (exit 1, or 2 with `--check`/`--check0`).
`/tmp` itself must not be a symlink.
A match of a wildcard in an `X` or aged `x` rule is skipped instead if it, or a
later component without a wildcard, is a symlink, wherever it leads, or lies on
a nested mount. The rule cleans nothing behind such a match. A wildcard directly
behind the name of a symlink, as in `X /tmp/link/*`, matches nothing: like
`systemd-tmpfiles`, tmpcleaner does not list a directory through a link.
The config is a cleanup policy: this path scope covers every rule except unaged
lowercase `x` and boot-only (`!`) `x`/`X` exclusions, including types that
`--clean` ignores, such as `f`, `L` and `w`. A line like `L /etc/foo - - - - /tmp`
stops every mode with `cleanup root is outside /tmp`.
Other roots at or below nested `/tmp` mountpoints are refused too, including
bind mounts and missing descendants. A parent root such as `/tmp` remains valid,
including when `/tmp` itself is a mount. Unreadable or malformed mount information
stops every mode before cleanup.

## In-use inventory exports

A raw inventory can be consumed without decoding tmpfiles rules, for example
`sudo tmpcleaner --print-in-use0 | xargs -0 -r stat --` (or `--print-holders0` for `PATH\0PIDS\0` pairs).
It reports process-held paths, including working directories, the sources of mounts, mount points in other mount namespaces, overlay layers and mounted image files; configured `x`/`X`
exclusions are not added, and the command's own scratch directory and descendants are omitted.
It validates configuration (including the supported root grammar above) and
`TMPCLEANER_*` values just like `--print-rules`, but never cleans or writes metrics.
Use sufficient privileges to inspect the relevant processes. This is a snapshot
of visible processes and paths, not a promise that they will remain in use.
Scan, filtering or sorting failures exit nonzero with empty stdout.

A failed in-use scan stops every mode before cleaning
(`--print-rules`, `--print-in-use0`, `--print-holders0`, `--print-markers0`, `--print-expired-markers0`, and `--print-removable0` print nothing to stdout; `--suggest-exclusions` exits `1`
and `--check`/`--check0` exit `2`, both with empty stdout; `--dry-run` and the real run exit
non-zero and nothing is removed).

## Previews and cleanup filters

`--dry-run` (optionally with `--summary-only` and repeatable `--drop-in=[NAME=]FILE`), `--prefix=PATH`, `--exclude-prefix=PATH`, `--exclude-from0=FILE`
and `--env-file=FILE` can be combined on a cleanup run (`--summary-only` and `--drop-in` require explicit `--dry-run` and are rejected with exit 2 on real cleanup runs, including `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary` without `--dry-run`). Any other argument (for
example `--remove`, `--create`, `--purge`, `--boot`, `--root=...`,
`--replace=...`, or a positional config file) exits 2 before any config is read
or anything is cleaned.

`--dry-run` previews what would be removed without deleting and prints a summary
to stderr: `tmpcleaner: would remove N files and M directories (about B bytes)`,
where B estimates the summed apparent size of non-directory entries that would
be removed. Up to 10 groups follow, by default top-level `/tmp` entries, ordered by descending count
then name, as `tmpcleaner:   <count> under <path>`. With `TMPCLEANER_TOP=bytes`
they are ordered by descending summed apparent bytes and printed as
`tmpcleaner:   <count> (<B> bytes) under <path>`. `TMPCLEANER_TOP_DEPTH=N`
(`1`-`5`, default `1`) groups by the first N path components below `/tmp`
instead of the top-level entry. `TMPCLEANER_TOP_GROUP=owner` groups by the
user that owned each entry in the pre-preview snapshot instead, printed as
`tmpcleaner:   <count> owned by <user>` (or `<count> (<B> bytes) owned by <user>`;
`<user>` is a numeric ID when it has no name, and an entry missing from the
snapshot counts as `<count> with an unknown owner`; ties order owners by name,
with the unknown-owner group last, and with `TMPCLEANER_TOP=bytes` a tie on
bytes goes to the group with more entries first). Control bytes in `<path>`
and `<user>` are printed as `?`. A directory that keeps an entry the preview does not remove is
announced by the preview but left out of the counts. `systemd-tmpfiles` cuts long
preview lines, so the counts also leave out the directories above a path longer
than about 2,000 bytes, although a run can remove them. Such a path itself is
counted in the first line only, without its bytes; the groups below leave it out.
Run it as root: without root, other users' `/proc` entries and root-only
directories are omitted, and `--dry-run` exits `73` if any directory cannot be opened. With
`TMPCLEANER_MARKER_AGE` set, `--dry-run` and real runs also warn
`tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: PATH` for up
to five expired markers, then `tmpcleaner: ... and N more`.

Add `--summary-only` (accepted only with `--dry-run`; exit 2 on real runs or
any other mode) to omit informational per-path preview lines (`Would remove ...`
and `Would restore ...`, including multi-line filenames) while keeping backend
warnings and errors (such as permission denials under exit `73`), the
would-remove summary, the top-10 breakdown, and any `TMPCLEANER_SUMMARY=json`
preview record. Non-`0`/non-`73` backend failures still print all backend
diagnostics.

`--prefix=PATH` selects configured rule paths equal to or below any supplied
prefix, comparing whole path components literally. PATH must be an absolute
path without `.` or `..` components, in the `=` form only; any other value exits
2 before any config is read. When the prefixes select no cleanup rule, stderr
warns `tmpcleaner: --prefix selected no cleanup rule` and the exit status is
unchanged. Only a rule that can clean under `--clean` counts: an aged `d`, `D`,
`e`, `v`, `q`, `Q`, `C`, `r`, `R` or `x` rule without `!`, or an `X` rule, which
may inherit an age. A prefix that matches only boot-only (`!`) rules, unaged
rules other than `X`, or non-cleanup types such as `f`, `L` or `w` keeps those
rules but selects no cleanup rule, so it warns too.
Configured and imported `x` and `X` exclusions apply whatever the prefix: an
exclusion outside every prefix still keeps the paths it matches. A path with
another rule of its own is left alone as well, unless that rule is boot-only
(`!`). So a run with `--prefix` never removes, previews or exports an entry that
the same configuration keeps without it. There is one exception: when the prefix
leaves out the directory rule above an `X` rule with an age of its own, that age
counts, and it can be shorter. An aged `x` or `X` outside every prefix only keeps
paths: it starts no cleanup walk of its own.

`--exclude-prefix=PATH` keeps PATH and everything below it, in addition to the
in-use protection, and never lets a path that is in use be removed
(`sudo tmpcleaner --dry-run --exclude-prefix=/tmp/my-job`). PATH must be
absolute, in the `=` form only. Parent directories are canonicalized, so `..`
components and symlinked parents still match. A trailing slash on a symlink such
as `/tmp/link/` resolves through the symlink to its target, while bare
`/tmp/link` protects the symlink itself. A PATH that does not resolve to `/tmp`
or below it is rejected with `tmpcleaner: --exclude-prefix must be under /tmp: PATH`
before anything is cleaned: exit 1, or exit 2 with `--check`/`--check0`.

`--exclude-from0=FILE` applies the same rules to every NUL-terminated path in
FILE, so automation can protect many exact paths without one argument per path
or shell quoting (`sudo tmpcleaner --exclude-from0=/run/my-job.keep` or
`find /tmp/my-job -print0 | sudo tmpcleaner --dry-run --exclude-from0=-`). FILE
must be an absolute path to a readable regular file, in the `=` form only, or
`-` to read standard input once outside `--check0`. `--exclude-from0=-` with
`--check0`, or specified more than once, exits 2. A missing or non-regular FILE,
a final record without its NUL, a record holding a newline or carriage return,
an empty or relative record (`tmpcleaner: --exclude-from0 record must be an
absolute path: RECORD`), or a path outside `/tmp` (`tmpcleaner: --exclude-from0 must be under /tmp: PATH`)
aborts before anything is cleaned with the same exit status as
`--exclude-prefix`.

`--env-file=FILE` loads `TMPCLEANER_*` settings from a regular file without
shell evaluation, bridging systemd `EnvironmentFile=` service configurations
with manual `--dry-run`, `--check`, `--check0`, `--print-rules`,
`--print-removable0`, `--suggest-exclusions`, `--check-config`,
`--print-missing-exclusions=new|pacnew`, `--status` and
cleanup runs (`sudo tmpcleaner --dry-run --env-file=/etc/tmpcleaner/tmpcleaner.env`).
Standalone `--print-in-use0`, `--print-holders0`, `--print-markers0` and
`--print-expired-markers0` remain argument-free and reject `--env-file` with
exit 2. `FILE` must be an absolute path in the `=` form only, specified at most
once; relative paths, missing values, or repeats exit 2 before reading any file.
The file must be a readable regular file and is parsed line by line (LF or CRLF
endings) without `eval`: blank lines and `#`/`;` comments are ignored, every
other line must be `KEY=VALUE` with optional simple single or double quoting
(no backslash escapes, line continuations, or inline comments), and `KEY` must
be one of the 18 documented
[`TMPCLEANER_*` variables](configuration.md#environment-variables) (later
assignments to the same variable in the file override earlier ones). Unknown keys (such as `PATH`),
shell syntax (such as `export`, `$VAR`, `$(...)`, backticks, or unquoted
operators), raw NUL or control bytes, or an unreadable or non-regular file stop
the run fail-closed before anything is cleaned (exit 1, or 2 with `--check` or
`--check0`). Only variables unset in the caller's environment are applied, so
explicit CLI environment overrides (including an explicit empty value such as
`TMPCLEANER_PREVIEW=`) always take precedence, for example
`sudo env TMPCLEANER_AGE=1h tmpcleaner --dry-run --env-file=/etc/tmpcleaner/tmpcleaner.env`.
Loaded values pass through the
same validators as process environment variables, including `TMPCLEANER_PREVIEW=1`
or `TMPCLEANER_PREVIEW=summary` turning a cleanup run into a preview without
removals or metrics.

`--drop-in=[NAME=]FILE` stages one or more candidate drop-in files alongside
the main configuration and existing `*.conf` drop-ins without modifying files
on disk (for example `sudo tmpcleaner --dry-run --drop-in=50-keep.conf=/path/to/50-keep.conf`).
The read-only modes that accept repeatable drop-ins are explicit
`--dry-run`, `--print-rules`, `--print-removable0`, `--suggest-exclusions`,
`--check`, `--check0`, `--check-config` and `--print-missing-exclusions=new|pacnew`.
`--drop-in=NAME=FILE` replaces an
existing `NAME` slot in the drop-in directory or inserts `FILE` at `NAME`'s
`C`-locale byte-order position among `*.conf` drop-ins, where `NAME` is a valid
`*.conf` basename without `/` or a leading `.`; `--drop-in=FILE` appends `FILE`
after existing and named drop-ins in argument order. Each `FILE` must be an
absolute path to a readable regular file; a missing, unreadable or non-regular
file stops before cleaning or previewing with
`tmpcleaner: --drop-in requires a readable regular file: FILE` (exit `1`, or `2`
with `--check`/`--check0`). Under `--with-sources`, `--print-rules` and
`--check` label rules from staged drop-ins with their staged `FILE` path
(control bytes shown as `?`). Relative paths, invalid or duplicate `NAME`s, or
passing `--drop-in` to a real cleanup run (with or without `TMPCLEANER_PREVIEW`),
standalone `--print-in-use0`/`--print-holders0`/`--print-markers0`/`--print-expired-markers0`
or `--status` exit `2` before reading configuration or creating
scratch.

## Exit statuses

- **Setup failures shared by every mode**: every mode except `-h`/`--help`, `-V`/`--version` and `--status` (which exits `1` on an early `--env-file` or scratch-directory failure, with empty stdout in prose and a single failure record on stdout if the JSON report is written successfully, reports configuration, drop-in, `TMPCLEANER_*`, mount and rule failures via its `--check-config` child during the report (skipped on a known `systemd-tmpfiles` version older than 256), warns on a read-only `/tmp` mount without failing, and does not fail on missing `/proc`, `df`, access-time, scan or marker checks) exits `1` (`2` for `--check` and `--check0`) before cleaning, previewing or printing anything when setup fails: an unreadable, non-regular or malformed `--env-file` (or an unknown key or control byte inside it); a missing, unreadable or non-regular `--drop-in` file (`tmpcleaner: --drop-in requires a readable regular file: FILE`); unreadable or invalid configuration or drop-ins (including a missing, non-directory, or unreadable `TMPCLEANER_CONF_D`, and rule validation); an invalid `TMPCLEANER_*` value (including invalid `TMPCLEANER_METRICS` path syntax); an invalid absolute `--exclude-prefix`/`--exclude-from0` filter path or file; missing `/proc` (`tmpcleaner: /proc is not available`); unreadable `/tmp` usage in pressure mode (`tmpcleaner: cannot read /tmp usage`); a scratch directory that cannot be created (`tmpcleaner: cannot create a scratch directory`); a scratch file that cannot be written while options and configuration are read (`tmpcleaner: cannot write a scratch file`); unreadable or malformed mount information in `/proc/self/mountinfo` or any other failure to apply path protections (`cannot apply path protections`); an access-time refusal (`cannot preserve directory access time`); a failed in-use scan (`cannot scan processes in use`); an incomplete marker walk under `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1` (also `cannot apply path protections`); five walks of `/tmp` in a row that [end early](configuration.md#require-complete-protection-walks) (one of the last two messages); cleanup rules that cannot be generated (`cannot generate cleanup rules`); and an exclusion rule `systemd-tmpfiles` cannot parse (`an exclusion rule failed to parse`, also emitting `tmpcleaner: systemd-tmpfiles --create --dry-run terminated by signal N` or `tmpcleaner: systemd-tmpfiles --create terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr, when the probe is terminated by signal `N`). The mode bullets below list only their own statuses.
- **`-h`, `--help`, `-V`, `--version`**: `0` when passed first, even when configuration is missing or unreadable, unless the command line also includes `--with-sources`, `--with-reasons`, `--require-kept`, `--summary-only`, `--json`, `--require-ready`, or `--max-run-age=DURATION`. Any of those flags causes exit `2`, as does passing the help or version option after another option, such as `--dry-run --help`.
- **Normal cleanup run**: `0` on success; `1` on any shared setup failure listed first in this section, when `/proc/self/mountinfo` reports `/tmp` mounted read-only (per-mount or superblock `ro`: `tmpcleaner: /tmp is mounted read-only; nothing was removed`, before the in-use scan and without invoking `systemd-tmpfiles --clean`; read-only modes such as `--dry-run`, `TMPCLEANER_PREVIEW=1`/`summary`, `--check`, `--check0`, `--print-*`, `--suggest-exclusions`, `--check-config` and `--status` continue unchanged), on a stale in-use snapshot refused by `TMPCLEANER_MAX_SCAN_AGE` (see [Refuse cleanup with a stale in-use snapshot](configuration.md#refuse-cleanup-with-a-stale-in-use-snapshot)) before cleanup, or when the main configuration file, drop-in directory, or any `*.conf` drop-in changes or becomes unreadable during preparation (`tmpcleaner: configuration changed during preparation; nothing was removed`, before invoking `systemd-tmpfiles --clean`, classified as `failure="config"`; read-only, preview, check and status modes are unaffected) (post-cleanup metrics write failures only warn and preserve the cleanup exit status); `2` on unsupported CLI arguments (including `--summary-only` or `--drop-in` without explicit `--dry-run`, even under `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary`, malformed, relative or repeated `--env-file`, or malformed `--exclude-prefix` or `--exclude-from0` syntax); `systemd-tmpfiles`' own non-zero exit status on backend failure (including `73` if run without root and a root-only `/tmp` directory cannot be opened), `124` (`137` after `SIGKILL` escalation) when `TMPCLEANER_CLEANUP_TIMEOUT` stops a hung `systemd-tmpfiles --clean` run (see [Bound how long cleanup runs](configuration.md#bound-how-long-cleanup-runs)), or `128 + N` when `systemd-tmpfiles --clean` is terminated by signal `N` (emitting `tmpcleaner: systemd-tmpfiles --clean terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr, while preserving post-cleanup accounting, JSON summary, and metrics); `129`/`130`/`143` on `SIGHUP`/`SIGINT`/`SIGTERM` (see [Status, logs and metrics](status-and-logs.md#json-completion-records)).
- **`--dry-run`, `--print-removable0` and `TMPCLEANER_PREVIEW=1`/`summary`** (when `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary` wraps a cleanup run; `-h`, `--help`, `-V`, `--version`, `--print-*`, `--suggest-exclusions`, `--check`, `--check0`, `--check-config`, and `--status` keep their own modes and exit statuses): `0` when the preview succeeds; `73` when an unprivileged preview cannot open root-only `/tmp` directories while still summarizing readable entries; other `systemd-tmpfiles` non-zero status on backend failures (including `128 + N` when `systemd-tmpfiles --clean --dry-run` is terminated by signal `N`, emitting `tmpcleaner: systemd-tmpfiles --clean --dry-run terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr, and any `TMPCLEANER_SUMMARY=json` preview record for `--dry-run`, `TMPCLEANER_PREVIEW=1`, or `TMPCLEANER_PREVIEW=summary`); `1` on any shared setup failure listed first in this section, when the lines of the preview cannot be saved to scratch (`tmpcleaner: cannot write the --dry-run scratch file` or `tmpcleaner: cannot write the --print-removable0 scratch file`), and on the version, snapshot and summary failures below; `2` on unsupported CLI arguments.
  These modes preview through `systemd-tmpfiles --dry-run`, which needs systemd >= 256. On an older `systemd-tmpfiles` whose `--version` parses, they return `1` with empty stdout and `tmpcleaner: <mode> needs systemd-tmpfiles 256 or newer (found N)` on stderr before the in-use scan (`--dry-run` also under `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary`); `--check` and `--check0` refuse the same way with `2`. A version that does not parse leaves the decision to the backend.
  `--dry-run` (also under `TMPCLEANER_PREVIEW=1` or `TMPCLEANER_PREVIEW=summary`) takes one snapshot of the cleanup trees before the preview; `--print-removable0` takes one before and one after. A snapshot that fails returns `1` with empty stdout and `tmpcleaner: <mode> cannot snapshot the cleanup trees` on stderr.
  For `--print-removable0`, a snapshot parent that resolves differently after the preview returns `1` with empty stdout and `tmpcleaner: --print-removable0 snapshot parent changed during the preview` on stderr, a preview that cannot be checked against the two snapshots (including a failed comparison of the snapshot parents) returns `1` with empty stdout and `tmpcleaner: --print-removable0 could not verify the preview against the snapshots` on stderr, and a verified list that cannot be sorted or exported returns `1` with empty stdout and `tmpcleaner: --print-removable0 cannot export removable paths` on stderr.
  For `--dry-run`, a summary that cannot be computed from the preview and snapshots returns `1` with empty stdout and `tmpcleaner: --dry-run cannot summarize the preview` on stderr, after the backend's `Would remove` lines (or after its non-info diagnostics with `--summary-only` or `TMPCLEANER_PREVIEW=summary`).
  For `--print-removable0`, an incomplete or unreadable snapshot returns `1` with empty stdout even if the backend reports `73`; an incomplete one is reported as `tmpcleaner: --print-removable0 snapshot before the preview is incomplete` or `tmpcleaner: --print-removable0 snapshot after the preview is incomplete`. A mount point that `find` cannot look at does not make a snapshot incomplete, with [few exceptions](configuration.md#require-complete-protection-walks) and unless a rule names the cleanup root above it through a symbolic link.
- **`--print-rules` and `--suggest-exclusions`**: `0` on success (`--suggest-exclusions` ignores `systemd-tmpfiles` exit `73` so readable entries still emit rules); `1` on any shared setup failure listed first in this section or a non-`73` backend error (including emitting `tmpcleaner: systemd-tmpfiles --clean --dry-run terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr, when `systemd-tmpfiles --clean --dry-run` is terminated by signal `N`), and with `tmpcleaner: --suggest-exclusions cannot snapshot the cleanup trees` when a snapshot of the cleanup trees fails, `tmpcleaner: --suggest-exclusions snapshot parent changed during the preview` when a snapshot parent resolves differently after the preview, `tmpcleaner: cannot write the --suggest-exclusions scratch file` when the preview cannot be saved to scratch, and `tmpcleaner: cannot generate exclusion suggestions` when the snapshot parents cannot be compared or the rules cannot be computed or printed, and `tmpcleaner: --suggest-exclusions needs systemd-tmpfiles 256 or newer (found N)` or (`--print-rules --with-sources`) `tmpcleaner: --with-sources needs systemd-tmpfiles 255 or newer (found N)` on an older backend; `2` on invalid or extra trailing arguments.
- **`--check PATH` and `--check0`** return `0` when every requested path would be removed, `1` when any path is kept, and `2` on error (any shared setup failure listed first in this section, invalid arguments or paths, empty `--check0` stdin, noncanonical configuration, a refused or noncanonical cleanup root, a `systemd-tmpfiles` older than 256 (`tmpcleaner: --check needs systemd-tmpfiles 256 or newer (found N)`, or `--check0`), failed preview (emitting `tmpcleaner: systemd-tmpfiles --clean --dry-run terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr, when `systemd-tmpfiles --clean --dry-run` is terminated by signal `N`), or a scratch file the checker cannot read or write, reported as `tmpcleaner: --check cannot process its scratch files` or `tmpcleaner: --check0 cannot process its scratch files`, with no verdict on stdout, or a `--check` verdict that cannot be written to stdout, reported as `tmpcleaner: --check cannot write the verdict`). Backend status `73` permits verdicts when every path is kept by a mount boundary or can be judged despite an unrelated directory permission denial.
  With `--check0 --require-kept`, exit `0` means every path is kept and exit `1` means at least one would be removed. Errors still exit `2`, and verdict records are unchanged.
- **`--print-in-use0`, `--print-holders0`, `--print-markers0`, and `--print-expired-markers0`**: `0` on success (omitting other users' `/proc` entries and paths under root-only directories when unprivileged; `--print-expired-markers0` prints nothing when `TMPCLEANER_MARKER_AGE` is unset); `1` on any shared setup failure listed first in this section, or when the paths cannot be exported or sorted; `2` if any extra argument is passed.
- **`--check-config`**: `0` with empty stdout when the configuration is valid; `1` on any shared setup failure listed first in this section that it can reach, on a missing, unreadable or non-regular `--drop-in` file (`tmpcleaner: --drop-in requires a readable regular file: FILE`), on a refused cleanup root, on a rule `systemd-tmpfiles --create --dry-run` rejects (`tmpcleaner: a rule failed to parse`, also emitting `tmpcleaner: systemd-tmpfiles --create --dry-run terminated by signal N` on stderr, prefixed with `<3>` when `JOURNAL_STREAM` matches stderr, when `systemd-tmpfiles --create --dry-run` is terminated by signal `N`), and, with empty stdout, on a `systemd-tmpfiles` older than 256 (`tmpcleaner: --check-config needs systemd-tmpfiles 256 or newer (found N)`); `2` on unsupported arguments (including relative or repeated `--env-file`, relative `--drop-in` paths, or invalid or duplicate `--drop-in` names). It never reads `/tmp` usage, scans processes or walks markers, so pressure-mode usage failures, scan failures, access-time refusals and `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1` partial-walk refusals do not apply. Backend status `73` passes only without an error-priority or unprefixed `<stdin>:N:` error diagnostic (non-error `<stdin>:N:` notices such as duplicate-line notices are ignored).
  With `--review-defaults=new` or `--review-defaults=pacnew`, exit `1` also covers a missing, unreadable, or non-regular pending or live configuration file, a raw NUL, CR, FF or VT byte in the live main file (comments included; the CR of a CRLF line ending is accepted), or an unaged `x` declaration from the live main file missing from the pending configuration. An invalid or repeated `--review-defaults` selector exits `2`.
- **`--print-missing-exclusions=new|pacnew`** returns `0` on success, with empty stdout when every declaration is retained, and `1` with empty stdout when configuration or rule validation fails, a live or pending file is missing, unreadable or non-regular, or a known `systemd-tmpfiles` version is older than 256. An invalid selector or unsupported argument exits `2`. The export writes only to scratch and stdout and skips cleanup, process scans, marker walks and `/tmp` usage checks.
- **`--status`**: `0` when the configuration is valid (or cannot be checked on a `systemd-tmpfiles` older than 256) and the last `tmpcleaner.service` run did not fail, including a freshly installed timer that is disabled or has never run, any `systemd-tmpfiles-clean.timer` state, and `systemd: unavailable`; `1` when the `--check-config` child rejects the configuration or an effective setting (including `TMPCLEANER_*` values from `tmpcleaner.service`'s `Environment=`), when `tmpcleaner.service` last failed (`last run: failed (RESULT, exit status N)`, `signal N`, or `signal N, core dumped`), or on an early setup failure such as an unreadable, non-regular or malformed `--env-file` or a scratch directory that cannot be created, or when a scratch file or the prose report cannot be written (`tmpcleaner: cannot write a scratch file` or `tmpcleaner: cannot write the --status report`); `2` on unsupported arguments (including a relative or repeated `--env-file` or an invalid or repeated `--max-run-age`). Before probing, setup and usage errors leave prose stdout empty. With `--json`, they produce one record on stdout with the same `exit_status` (`1` or `2`) if the report is written successfully. Unprobed values remain unknown, for example `systemd_available` and the unit objects are `null`. In both formats the error diagnostic goes to stderr. A JSON formatting or write failure adds a diagnostic on stderr and changes an otherwise successful exit status to `1`.
  By default, warnings preserve the exit status in both prose and `--json` output. That includes the warnings relayed from `--check-config`. See [Status warnings](status-and-logs.md#status-warnings) for the list.

  With `--require-ready`, exit `0` requires a validated configuration, available systemd, a loaded, active, scheduled `tmpcleaner.timer` with no start or enable hint or reported target mismatch, a loaded `tmpcleaner.service` with rehearsal off and no failed last run, and no warnings from status or its configuration check. A timer whose own run is in progress counts as scheduled. Each unmet readiness condition exits `1`. A configuration that cannot be checked on a known `systemd-tmpfiles` version older than 256 is an unmet condition. The usual report identifies the warning or state that prevented readiness.

  With `--max-run-age=DURATION`, exit `0` also requires a successful service completion within the limit, inclusive. While a run is in progress (`ActiveState=activating`), its start must be within the limit instead. systemd keeps no completion timestamp across a reboot, so with none recorded the check passes while the uptime is within the limit, inclusive. Exit `1` adds a warning naming the cause and limit if the last run failed, `ExecCondition=` skipped it, no successful completion is recorded and the system has been up longer than the limit (or `/proc/uptime` cannot be read or parsed), no start of the run in progress is recorded, the completion or that start is too old or in the future, or the check cannot verify the result or timestamp. That includes unavailable systemd, an unloaded service unit, or a failed Unix timestamp query. The query uses `systemctl --timestamp=unix` and requires systemd >= 251. The warning appears in prose and in JSON `warnings`.
