# What gets deleted

Will my file be deleted? The age rule, everyday examples, what is never deleted,
and how to protect or check a path before a run.

## The rule

Every run applies one cleaning rule from `tmpcleaner.conf`:

```text
d /tmp - - - abcmBCM:12h
```

Each letter before `:12h` selects a timestamp that must be old. Lowercase
letters apply to files and uppercase letters to directories (`man tmpfiles.d`,
"Age"). Birth time counts when the filesystem reports it.

| Entry | Timestamps that must **all** be older than 12 hours | Also required |
|-------|------------------------------------------------------|---------------|
| File | access (`a`), birth (`b`), status change (`c`), modification (`m`) | Not [protected](#never-deleted) |
| Directory | birth (`B`), status change (`C`), modification (`M`) | Empty once its old contents are gone; not protected |

A file that was recently written or extracted survives because its
status-change time is fresh even when the archive kept an old modification time.
Reading alone is a weak signal: with the usual `relatime` mount option the
access time moves at most once a day, and with `noatime` it never does.

A directory's access time is ignored, because merely listing a directory
(`ls`, a `--dry-run` preview) can renew it. An empty directory created less
than 12 hours ago has a recent status-change time. It stays even if an archive
restored an old modification time and the filesystem has no birth time.
A directory that is itself old goes in the same run as its old contents. If an
entry in it stays, the directory stays too, and every removal inside it renews
its status-change time, because systemd-tmpfiles restores its modification time.
Such a directory goes about 12 hours after the last removal inside it.

A run removes only one name of a hard-linked file, because that renews the
status-change time of its other names. The next name goes about 12 hours later.
Previews and `--check` judge the times before the run, so they announce all
names. They also announce the directory of a file that an aged `r` or `R` rule
removes, although that removal renews the directory and it stays for this run.

12 hours is the shipped age. `TMPCLEANER_AGE` and the opt-in pressure mode
change it; see [configuration.md](configuration.md).

## Examples

| Case | Verdict | Why |
|------|---------|-----|
| A file downloaded 2 hours ago | Kept | Its modification time is 2 hours old |
| A file extracted 1 hour ago from an archive that stores 3-day-old times | Kept | Its status-change time is 1 hour old |
| A file nobody touched for 3 days | Removed | All its available timestamps are 3 days old |
| A 3-day-old file read for the first time 2 hours ago | Kept, for now | Under `relatime` the first read in over a day moves the access time; it goes once that read is 12 hours old |
| A 3-day-old file read every hour | Removed within a day | Under `relatime` the access time moves at most once a day, so it is older than 12 hours for part of each day |
| An empty directory extracted 1 hour ago with a 3-day-old modification time | Kept | Its status-change time is 1 hour old |
| An empty directory created 2 days ago and not changed since | Removed | All its selected timestamps are 2 days old |
| A 2-day-old directory whose last file was deleted 1 hour ago | Kept | Deleting an entry renews the directory's status-change and modification times |
| A 3-day-old file a running process holds open | Kept | It is in use |
| A 3-day-old file in `/tmp/build` while a running shell works there | Kept | Everything under a process's current directory is in use (a process working in `/tmp` itself does not count) |
| An idle 3-day-old file in `/tmp/job` while a live process declares `TMPDIR=/tmp/job` | Kept with `TMPCLEANER_PROTECT_TMPDIR=1` if the directory owner matches the process's real UID | The opt-in treats the directory like an in-use working directory; unset keeps the usual age behavior |
| A 3-day-old socket a running server listens on | Kept | The server still holds the listener, even if it has changed network namespaces |
| `/tmp/.X11-unix/X0` | Kept | Excluded by `tmpcleaner.conf` |

## Never deleted

Each row holds except for the cases listed under [Limits](#limits) below.

| Category | Examples | Why it is kept |
|----------|----------|----------------|
| Files in use | Executables of running processes, files a running process holds open, memory-mapped files such as loaded libraries | Each one gets its own exclusion, read from `/proc` just before the run |
| Directories in use | Everything inside a directory a running process works in (its current directory) or uses as its root directory (chrooted or containerized processes), including files and directories reached through bind mounts | Same scan; a process working in `/tmp` itself does not keep all of `/tmp` |
| Directories and files that are mounted elsewhere or are mount points, overlay layers and mounted image files | The source of a container volume, such as `/tmp/data` mounted at `/data` in a container, a directory that is a mount point only in a container or sandbox that shares `/tmp`, every layer of a mounted overlay with its upper and work directory, and everything below them; the image file behind an attached loop device, or one that the kernel mounts without a loop device | The scan also reads the mounts that each running process sees and the files that `/sys/block` shows for loop devices; after the unmount or the detach these paths age like everything else. A mount of all of `/tmp` keeps nothing |
| Live processes' TMPDIR directories (opt-in) | A directory strictly below `/tmp` named by a live process's absolute `TMPDIR`, owned by that process's real UID, and everything below it | With `TMPCLEANER_PROTECT_TMPDIR=1`, readable process environments are scanned and directories resolved inside each process's root; directories owned by another UID, bare `/tmp`, relative paths, paths escaping `/tmp` and non-directories add no protection ([configuration](configuration.md#protect-live-jobs-tmpdir-directories)) |
| Unix sockets that are still in use | Filesystem sockets where a service listens, including services in other network namespaces | A server may sit idle on its socket longer than the age limit |
| Marked job directories | `/tmp/<a>` or `/tmp/<a>/<b>` (or up to `TMPCLEANER_MARKER_DEPTH` levels below `/tmp`, at most 5) holding a regular `.tmpcleaner-keep` file | Scanned before each run; kept until the marker is removed or its modification age reaches the opt-in `TMPCLEANER_MARKER_AGE` (symlinks are ignored; a regular marker directly in `/tmp` or in a directory deeper than the configured level keeps nothing, and markers found up to file depth 6, or file depth 7 when `TMPCLEANER_MARKER_DEPTH=5`, warn `tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: PATH` on stderr for up to 5 paths, then `tmpcleaner: ... and N more`) |
| X11/ICE socket dirs and X lock files | `/tmp/.X11-unix`, `/tmp/.ICE-unix`, `/tmp/.XIM-unix`, `/tmp/.font-unix`, `/tmp/.Test-unix`, `/tmp/.X0-lock`, ... | `x` rules in `tmpcleaner.conf` |
| Private service `/tmp` dirs | systemd `PrivateTmp` dirs (`/tmp/systemd-private-*`), `/tmp/snap-private-tmp` | `x` rules in `tmpcleaner.conf` |
| Kerberos ticket caches and grid proxy certificates | `/tmp/krb5cc_*`, `/tmp/x509up_u*` | MIT Kerberos and grid tools such as VOMS keep them here by default; they can outlive the age limit |
| Links of Chromium-based browsers and desktop programs | `/tmp/org.chromium.Chromium.*/SingletonCookie` | `x` rules in `tmpcleaner.conf`; a second start needs the link to reach the running program, and older versions kill the running program without it |
| Package and local `tmpfiles.d` exclusions | Any other `/tmp` exclusion (`x` or `X` rule, except a bare `/tmp`) shipped by installed packages or local overrides in `tmpfiles.d` | Read from `systemd-tmpfiles --cat-config` at every run. An `X` rule without an age keeps only the directory itself; old files in it are removed at the age of `/tmp` |
| Your exclusions | `x` lines you add to `/etc/tmpcleaner/tmpcleaner.conf` | See [How to keep something](#how-to-keep-something) |
| Other mounts and Btrfs subvolumes | Anything on a different mount or in a Btrfs subvolume below `/tmp` | Cleaning stays on the `/tmp` filesystem and, on Btrfs, in the subvolume of `/tmp`. `--check` gives a subvolume the same reason as a path in use |

tmpcleaner reads the Unix socket table through a process in each visible network
namespace. A server can keep its listening descriptor after the last process
leaves the namespace where it bound the socket. If an open descriptor could
belong to a Unix socket missing from those tables, tmpcleaner keeps every
socket pathname it finds on the `/tmp` filesystem for that run.

The table lists the name that a program bound, not where the file is now. Two
kinds of held sockets therefore get the same protection. One is a socket with a
relative name, because its server may have changed directory after binding it.
The other is a socket whose absolute name leads nowhere any more, because the
program renamed or linked the file into place, as OpenSSH does with a
`ControlPath` socket, or moved its directory. This counts only if the name
contains `/tmp/`, and not for connected stream and sequenced-packet sockets,
which nothing can reach through a file.

This protection can also keep stale socket files until a later run. While such a
server runs, they stay, and so do the directories that hold them.

A name starting with `@` in the table can represent either an abstract address
or a relative pathname. For these entries, tmpcleaner keeps sockets under
`/tmp` whose filename matches the last component of the listed name. It does the
same for a held socket whose name begins with `/proc/`, does not contain `/tmp/`
and leads nowhere. Programs bind through `/proc/self/fd` to get around the length
limit of a socket name, and the table does not tell which directory that was.

A held socket whose absolute name the run may not look up is also kept in this
way. That happens in a rootless container whose root directory is a FUSE mount,
such as one of `fuse-overlayfs`, if it has a network namespace of its own. The
container can have all of `/tmp` under another name, such as `/data`. If the name
does not contain `/tmp/`, tmpcleaner therefore keeps the sockets under `/tmp`
whose filename matches its last component. A socket that was renamed after the
program bound it is not recognized by such a name. tmpcleaner also goes by the
last component for a listening socket that no process holds because it is being
passed to another one.

### Limits

- A running program is protected through what it holds open, has mapped, works
  in, uses as its root directory or listens on. What it will only need again
  later is not: the other files of a program that has unpacked itself into
  `/tmp`, such as `/tmp/_MEI*` of PyInstaller, a script that its interpreter has
  read, an empty work, session or lock directory, a symbolic link that leads
  other programs to it, a named pipe that a process still waits to open, or a
  directory that is only watched for changes. These go at the age of `/tmp`. Add
  an `x` line for them, put a `.tmpcleaner-keep` marker into the directory, or
  start the program with a `TMPDIR` of its own and set
  `TMPCLEANER_PROTECT_TMPDIR=1`.
- `TMPCLEANER_PROTECT_TMPDIR=1` sees only the environment a process started
  with; a `TMPDIR` set later inside the process is not seen. Export it before
  launching the job's children, or use a `.tmpcleaner-keep` marker
  ([configuration](configuration.md#protect-live-jobs-tmpdir-directories)).
- By default, if access to a live worker's `/proc` entries is denied, tmpcleaner
  warns and cleans using the references it could read. An old file held only
  by that worker can then be removed. An unreadable `/tmp` subtree can also
  hide an in-use path or a `.tmpcleaner-keep` marker. Set
  [`TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`](configuration.md#require-complete-protection-walks)
  to refuse cleanup on any of these partial scans. Tasks that exit and
  descriptors that close during the scan are routine.
- The process scan covers only what the cleaner's `/proc` shows. tmpcleaner
  gives the same warning, and refuses with the same setting, when `/proc` shows
  only the run and its parents, when `/proc/1` cannot be read, or when `/proc`
  is mounted with `hidepid=invisible` or `hidepid=ptraceable` and the run lacks
  `CAP_SYS_PTRACE`. A run that sees only itself as PID 1 could protect nothing,
  so it always refuses, previews and `--check` included. That is the case in a
  container that runs only tmpcleaner, and with `PrivatePIDs=yes` when the unit
  starts tmpcleaner directly. Behind a wrapper that stays its parent, the run
  warns, and refuses only with that setting.
- A cleaner in a container, or in a unit with `PrivatePIDs=yes`, cannot see
  processes of the host or of other containers that use the same `/tmp`. Any
  visible process that is neither one of its parents nor started by it, such as
  the reader of its output in a pipe, silences the warning. Files that hidden
  processes hold open can then be removed, also with
  `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`. Clean a shared `/tmp` from the host,
  without `PrivatePIDs=yes`.
- A PID namespace without a `/proc` of its own, started inside a private one,
  gives no warning: `/proc` then shows the outer namespace, and tmpcleaner
  cannot tell that processes outside that one are missing.
- An open file that a process has sent through a Unix socket and that no other
  process has received yet appears nowhere in `/proc`. If the sender has closed
  it meanwhile, it is not protected. Neither is a file that a process has
  registered with io_uring and then closed: only the entry of the ring in
  `/proc/PID/fdinfo` names it.
- A directory renamed while the protection walk runs is skipped, so open files
  inside it may not be protected in that run. Files elsewhere stay protected: a
  walk that a move cuts short is
  [repeated](configuration.md#require-complete-protection-walks).
- Every run stops with `Argument list too long` and removes nothing if the
  filesystem that holds `/tmp` is mounted again at places below `/tmp`, as with
  bind mounts of its directories, whose paths together exceed 128 KiB. Mounts of
  other filesystems do not stop a run, except in a chroot whose mount table does
  not show the mount that holds `/tmp`. But if the paths of all mounts below
  `/tmp` exceed that size, a run cleans without counting or listing what it
  removed and says that the removal counts are unavailable. `--dry-run`,
  `--suggest-exclusions` and `--print-removable0` then exit 1 because they
  `cannot snapshot the cleanup trees`, and `--check` and `--check0` exit 2 for a
  directory because they cannot read it.
- The in-use list is taken from `/proc` just before each run (a snapshot
  before cleaning), so files opened during a run are not covered and
  long-lived work belongs in the exclusion list. The cleanup-tree snapshot
  walk can widen this gap on large trees. Opt-in
  [`TMPCLEANER_MAX_SCAN_AGE`](configuration.md#refuse-cleanup-with-a-stale-in-use-snapshot)
  refuses real cleanup when the time from scan start to cleanup exceeds the
  configured seconds (or uptime cannot be read). Unset or empty keeps today's
  behavior; previews do not refuse. A small limit can prevent cleanup on busy
  hosts, and the bound does not close the race for files opened after the scan
  or limit how long cleanup itself takes (use opt-in
  [`TMPCLEANER_CLEANUP_TIMEOUT`](configuration.md#bound-how-long-cleanup-runs)
  to bound `systemd-tmpfiles --clean` runtime).
- Do not mount another filesystem over `/tmp` while a run is in progress. The run
  has scanned the one below it, so open and marked files of the new one are not
  protected. Stop `tmpcleaner.timer` and wait for a running `tmpcleaner.service`
  first.
- `systemd-tmpfiles` cleans 256 levels of directories below a configured root such
  as `/tmp` and leaves everything deeper. A run then prints
  `Reached max depth on "DIRECTORY".` and still exits 0.
- Memory-mapped files are matched by the `/tmp` device that `stat` reports or
  the one its mount lists. On filesystems where `/proc/PID/maps` shows a backing
  file's device instead, such as older overlayfs, a file that is only mapped
  (its descriptor already closed) is not protected. On every overlay this also
  holds for a file of a lower layer that has several hard links and was changed
  after it was mapped. When `/tmp` is on btrfs, all subvolumes of that file
  system share the listed device. A file mapped from another subvolume then
  keeps a `/tmp` entry with the same inode number while the mapping lives, and
  `--check` names that process. When `/tmp` is on an overlay, the same holds for
  a file mapped from another layer or from elsewhere on that overlay.
- The source of a mount, a mount point in another mount namespace and an image
  file mounted without a loop device are protected only if the scan finds the
  mount in the mount table of a running process. It misses a mount in a
  namespace without a process or in one whose table it may not read, a mount
  that no process of its namespace can reach from its root directory, and a
  mount made after the scan. A mount point is also missed if only processes in a
  `chroot` see the mounts on or below it, and their root directory lies deeper or
  is that mount point under another path than the cleaner sees. A cleaner in a
  `chroot` can also miss a mount outside its root directory. If that root is not
  a mount point and its `/tmp` is not one either, it cannot tell which mounts use
  its `/tmp`: it keeps no source and no mount point and gives no warning, not
  even with `TMPCLEANER_REQUIRE_COMPLETE_SCAN=1`. The same holds for the source
  of a mount if `/tmp` is on NFS, because the mount table does not name the
  mounted directory there, and for a mount point below such a source.
- The source of a mount and a mount point can stay longer than expected. A
  namespace with private propagation keeps its own copy of a mount that the host
  has unmounted, so both stay while a process of that namespace lives. A
  directory below `/tmp` that another namespace uses as its whole `/tmp`, such
  as the one of a running service with `PrivateTmp=` or of a login session, is
  kept entirely. If a second mount of the same directory covers `/tmp`, as after
  `mount --bind /tmp /tmp`, every entry with a mount below the covered one stays.
- Overlay layers and mounted image files are found by the path that the kernel
  shows. The path of a layer can lead through symbolic links, as container
  engines name image layers. The links in `/tmp` on the way are kept too. Layers
  are read from the same mount tables as the source of a mount and are missed in
  the same cases, and also after a lazy unmount (`umount -l`) while a process
  still uses the overlay. The scan also misses a layer that was mounted with a
  relative path, as container engines do when the options would be too long, by
  a file descriptor (`/proc/self/fd/N`), as bubblewrap does, or with a path
  through a symbolic link that is outside the filesystem of `/tmp` or below a
  mount point in `/tmp`, and a layer or image file that was used through another
  path of its directory, such as a bind mount that is gone. It also misses an
  image file mounted without a loop device if the mount names it by a relative
  path or through a symbolic link. Protect these with a `.tmpcleaner-keep`
  marker or an exclusion.
- A process can have another directory as its `/tmp`. If a mount there names a
  layer or an image file `/tmp/data`, or if the process has the mount point
  `/tmp/data` as its root directory, whatever that path leads to in the real
  `/tmp` is kept too while the process lives. Any local user can cause this in a
  private namespace; it only keeps entries, as holding them open does.
- Socket protection can miss a socket that is no longer at the absolute name
  that the server bound, in two cases. In the first, the server sees another file
  under that name, such as the socket of a second server that has taken the name
  since, or a file in a private `/tmp` that the server uses now. In the second,
  the name does not contain `/tmp/`, because it led there another way, such as
  through another mount, a symbolic link or `/dev/fd`. If such a name begins with
  `/proc/`, only a socket that has got another filename since is missed. A socket
  whose own name forges a line of `/proc/net/unix` counts by the part of its name
  before that line, so it can be missed in the same two cases.
- Any local user can forge such a line about the socket of another server. This
  changes nothing while a table lists that socket. If the server still holds it
  after the last process has left its network namespace, tmpcleaner takes it for
  a listed one and does not keep it.

## Scope

- Only `/tmp` is touched; `/var/tmp` keeps the distribution's defaults.
- Anything on a different mount below `/tmp` is skipped.
- Cleanup walks skip symlink targets they encounter. A configured cleanup root
  can have a symlinked parent if the root resolves inside `/tmp`. In that case,
  tmpCleaner generates exclusions for the same children under both spellings.
  An open file stays while an eligible sibling can be cleaned. The cleaner's
  own scratch directory is also protected when `TMPDIR` uses a symlink.
- The distribution's own `systemd-tmpfiles-clean.timer` applies its own `/tmp`
  age (10 days on Arch) and ignores tmpCleaner's exclusions and in-use
  protection, so a kept path lasts at most that long. `tmpcleaner.conf` is not
  in a `tmpfiles.d` directory, so its rules apply only to tmpCleaner's runs.
  `/tmp` is not meant for long-term storage, so keep such data elsewhere.
- Of the lines in `tmpfiles.d`, only `x` and `X` keep something from tmpCleaner.
  The distribution's cleaner also leaves a path alone that has another line there
  without an age and without `!`, such as `d /tmp/app 0755 app app -`. tmpCleaner
  removes such a path when it is old and idle, and nothing creates it again before
  the next boot. Add an `x` line for it.

## How to keep something

Add an `x` line to `/etc/tmpcleaner/tmpcleaner.conf`. It excludes matching paths
and their contents while a parent cleanup rule walks the tree, whatever their
age, and accepts the shell globs `*`, `?` and `[...]`. Braces are not expanded, so
write one line for each name:

```text
x /tmp/my-long-job-*
```

A separately configured cleanup root at or below the excluded directory can
still clean its contents. For example, `x /tmp/tree/keep` cannot save
`/tmp/tree/keep/old` if a separate `d /tmp/tree/keep ...` rule cleans it. Remove
the conflicting cleanup rule; see [configuration.md](configuration.md).
`--check-config` warns on stderr when an active literal cleanup root overrides
a configured or imported literal, unaged `x` exclusion. It checks the rules
even if the paths do not exist yet.
For an individual path, `--check` adds a note on stderr naming the exclusion
and overriding cleanup root when the path would be removed. Glob rules are skipped;
the verdict on stdout and its exit status stay the same, as does `--check0`.

A `*.conf` file in `/etc/tmpcleaner/tmpcleaner.conf.d/` works the same and
survives package upgrades untouched ([configuration.md](configuration.md)).
Generate candidate `x` rules for entries the next run would clean. After
generation succeeds, the commands append the suggestions to `50-keep.conf`
and open it for review. Keep the rules for paths you want to protect, then
save and exit to preview the result.

```sh
(
  keep_conf=/etc/tmpcleaner/tmpcleaner.conf.d/50-keep.conf
  keep_tmp=$(mktemp) || exit 1
  trap 'rm -f -- "$keep_tmp"' EXIT
  trap 'exit 1' HUP INT TERM
  sudo tmpcleaner --suggest-exclusions > "$keep_tmp" &&
    sudo tee -a "$keep_conf" < "$keep_tmp" > /dev/null &&
    sudoedit "$keep_conf" &&
    sudo tmpcleaner --dry-run
)
```

With the shipped rule, each suggestion covers a top-level entry in `/tmp`.
If a separate rule cleans `/tmp/build/cache`, old files in
`/tmp/build/cache/objects` get their own `x "/tmp/build/cache/objects"`
suggestion. Keep that block to protect those files, even if you also keep a
block for `/tmp/build`. When an aged `r` or `R` rule would remove its own
target, the command prints that rule on stderr. Edit the named cleanup rule
to keep the target itself.

You can repeat these steps when younger entries age or files in use are
released. The next run reads `50-keep.conf` directly. Package upgrades keep
an edited config (pacman writes new defaults to `.pacnew`, `make install` to
`tmpcleaner.conf.new`). See
[Merge new defaults after an upgrade](configuration.md#merge-new-defaults-after-an-upgrade).

To protect a path from the distribution's own cleaner too, put the same line in
a `tmpfiles.d` file instead, for example `/etc/tmpfiles.d/my-long-job.conf`;
tmpCleaner imports `x` and `X` rules under `/tmp` from there at every run.

Without root, a job can create a regular `.tmpcleaner-keep` file in its
`/tmp/<a>` or `/tmp/<a>/<b>` directory and delete it when done; a symlink with
that name keeps nothing. For deeper job trees, `TMPCLEANER_MARKER_DEPTH` raises
the deepest marked level
([configuration.md](configuration.md#mark-deeper-job-directories)). When `TMPCLEANER_MARKER_AGE` is set, touch the marker
before that duration elapses to renew protection; abandoned markers expire
automatically, and real runs and `--dry-run` warn
`tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: PATH` for
up to 5 of them, then `tmpcleaner: ... and N more`. Unset keeps markers effective regardless of age
([configuration.md](configuration.md#expire-abandoned-markers)).
Only tmpCleaner reads the marker: the distribution's own
cleaner does not, so work that must outlive the distribution's `/tmp` age still
needs a `tmpfiles.d` `x` rule.

For a single manual run, `--exclude-prefix=PATH` keeps PATH and everything
below it ([cli-reference.md](cli-reference.md#previews-and-cleanup-filters)).

## How to check before it happens

Preview the next run without deleting anything:

```sh
sudo tmpcleaner --dry-run --summary-only
```

`--summary-only` omits the per-path `Would remove` and `Would restore` lines
and prints any backend warnings or errors, the summary, and a count for each of
up to ten top-level `/tmp` entries, largest first. Drop `--summary-only` to see
every path as well:

```sh
sudo tmpcleaner --dry-run 2>&1 | less
```

The full preview goes to stderr, one line per entry, then the same summary and
top-ten breakdown ([cli-reference.md](cli-reference.md#previews-and-cleanup-filters)):

```text
Would remove "/tmp/old-build.log"
Would remove directory "/tmp/old-build"
tmpcleaner: would remove 1 files and 1 directories (about 4096 bytes)
tmpcleaner:   1 under /tmp/old-build
tmpcleaner:   1 under /tmp/old-build.log
```

Run it as root: without root, directories that only root can open are not
listed (and `--dry-run` exits `73`), and files or directories held by other
users' processes in `/proc` cannot be inspected so unprivileged previews or
`--check` cannot see them as in use. From a source checkout, `sudo make preview`
saves a preview to `preview.txt`, but of the checkout's shipped
`tmpcleaner.conf` (and a `./tmpcleaner.conf.d` beside it, if any), not of the
installed `/etc/tmpcleaner` policy and its drop-ins; after installing, use
`sudo tmpcleaner --dry-run` to preview the policy that will actually run.
The `preview.txt` report is private and is owned by root when made with `sudo`;
read it with `sudo less preview.txt`.

In previews, `systemd-tmpfiles` still prints `Would remove directory` for old
directories that hold a kept entry, even though they stay; `tmpcleaner`'s
summary and per-entry breakdown omit those directories from the counts.

To ask about one path, use `--check`; it prints `would be removed: PATH` or
`kept: PATH` and, when kept, the reason:

```sh
sudo tmpcleaner --check /tmp/my-long-job-1/output.log
```

When a directory stays because it still holds a retained entry and no more
specific reason applies, `--check` names the first such descendant in sorted
order on stderr and exits 1:

```text
tmpcleaner: kept because it still holds an entry that stays: /tmp/old-build/fresh.log
```

Control bytes in the path are masked as `?`. `--check0` records are unchanged.

`sudo tmpcleaner --print-rules` shows every rule and in-use exclusion a run
would apply.
