#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Disposable-copy mutation driver for tmpcleaner's safety guards.
# usage: test-mutations.sh [-j JOBS] [NAME...]
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
tab=$(printf '\t')

cases() {
	cat <<'EOF'
in-use-open-file	if (id[1] == tmpdev || overlay) want(id[1] ":" id[2], pid)	if ((id[1] == tmpdev || overlay) && (parts[6] != "fd" || parts[5] == pid)) want(id[1] ":" id[2], pid)	FAIL: worker fd must report the process PID once (live leader)
in-use-cwd	if (id[1] == tmpdev || overlay) want(id[1] ":" id[2], pid)	if ((id[1] == tmpdev || overlay) && (parts[6] != "cwd" || parts[5] == pid)) want(id[1] ":" id[2], pid)	FAIL: worker cwd must report the process PID once (live leader)
marker-protection	-type f \( "$@" -printf '%h\0' -o	-type f \( "$@" -printf '' -o	FAIL: the find shim must walk the fixture tree by default and the host /tmp only on request (default)
x-rule-import	import_keep_action($0) {	0 {	FAIL: --print-rules should import /tmp X rules from --cat-config
strict-scan-refusal	(gaps && ENVIRON["TMPCLEANER_REQUIRE_COMPLETE_SCAN"] == "1")) exit 1	(0 && ENVIRON["TMPCLEANER_REQUIRE_COMPLETE_SCAN"] == "1")) exit 1	FAIL: strict partial-walk cleanup must remove nothing and never invoke cleanup
stale-snapshot-refusal	if (ENVIRON["LIMIT"] != "" && elapsed > ENVIRON["LIMIT"] * 100) exit 1	if (0 && ENVIRON["LIMIT"] != "" && elapsed > ENVIRON["LIMIT"] * 100) exit 1	FAIL: stale in-use snapshot must refuse both cleanup output modes without calling the backend
scan-age-seconds	if (ENVIRON["LIMIT"] != "" && elapsed > ENVIRON["LIMIT"] * 100) exit 1	if (ENVIRON["LIMIT"] != "" && elapsed > ENVIRON["LIMIT"] * 10) exit 1	FAIL: unset, empty or sufficiently large scan age must allow cleanup (bounded)
tmpdir-owner-check	((path in path_uid) && id[4] == path_uid[path])	(path in path_uid)	FAIL: TMPDIR must not add protection for a directory owned by another UID
in-use-readdir-race	"find /tmp /proc/self -ignore_readdir_race -xdev	"find /tmp /proc/self -xdev	FAIL: find deletion races must not fail strict cleanup, mark the protection walk partial, or invalidate counts
walk-cut-accepted	if (path == "/proc/self") { complete = 1; continue }	complete = 1	FAIL: a walk that a moved directory cut short must be repeated or stop the run (inode, 1 moves: exit 0)
walk-cut-not-repeated	} while (!complete && status == 1 && ++cut < 5)	} while (0)	FAIL: a walk that a moved directory cut short must be repeated or stop the run (inode, 1 moves: exit 1)
walk-without-root	if (!walked || !complete || status < 0	if (!complete || status < 0	FAIL: --print-rules should exit 1 with empty stdout when the scan fails (FIND_SHIM_FAIL=walk-unlisted)
walk-cut-never-refused	if (!walked || !complete || status < 0	if (!walked || status < 0	FAIL: a walk that a moved directory cut short must be repeated or stop the run (inode, 9 moves: exit 0)
walk-cut-raw-name	the last one near " masked(path))	the last one near " path)	FAIL: only a run without a full walk may stop, and it must say why (inode, 9 moves)
marker-walk-cut-not-repeated	[ "$capture_status" -le 1 ] && [ -z "$walk_ended" ] || break	break	FAIL: a walk that a moved directory cut short must be repeated or stop the run (marker, 1 moves: exit 1)
marker-walk-cut-never-refused	[ -n "$walk_ended" ] && [ "${TMPCLEANER_REQUIRE_COMPLETE_SCAN:-}" != 1 ] ||	[ "${TMPCLEANER_REQUIRE_COMPLETE_SCAN:-}" != 1 ] ||	FAIL: a walk that a moved directory cut short must be repeated or stop the run (marker, 9 moves: exit 0)
capture-write	} | cat > "$capture_file" && IFS=	} | cat > "$capture_file"; IFS=	FAIL: a preview must stop when it cannot store its lines (--dry-run, exit
capture-status-write	IFS= read -r capture_status < "$scratch/capture-status"	{ IFS= read -r capture_status < "$scratch/capture-status" || capture_status=0; }	FAIL: a run must refuse when a scratch file cannot be written (capture-status, exit 0
capture-status-lost	{ capture_status=1; return 1; }	return 1	FAIL: a marker walk whose exit status cannot be stored must be repeated
expired-markers-write	-printf 'expired %p\0'	-fprint0 "$expired_markers"	FAIL: a run must refuse when a scratch file cannot be written (expired-markers, exit 0
capture-status-open	true > "$scratch/capture-status" || return 1	: > "$scratch/capture-status" || return 1	FAIL: --check must exit 2 with a message when a scratch file cannot be created
cat-config-status	parsed_tmpfiles "$@" && [ "$capture_status" -eq 0 ] || return 1	parsed_tmpfiles "$@" || return 1	FAIL: --print-rules should exit 1 with empty stdout when the scan fails (CAT_SHIM_FAIL=1)
status-cat-config-status	parsed_tmpfiles --cat-config 2>/dev/null && [ "$capture_status" -eq 0 ] &&	parsed_tmpfiles --cat-config 2>/dev/null &&	FAIL: --status on systemd 255 must report an unknown distribution cleaner with exit 0 when --cat-config fails
status-age-write	if (fflush() != 0) exit 1  # A plain exit would hide a write error.	# A plain exit would hide a write error.	FAIL: --status must not take a scratch file that it cannot write for no age limit (tmp-age)
dry-run-write	3>&1 || preview_not_written "$arg"	3>&1 || :	FAIL: a preview must stop when it cannot store its lines (--dry-run, exit 1)
print-removable-write	3>&2 || preview_not_written "$arg"	3>&2 || :	FAIL: a preview must stop when it cannot store its lines (--print-removable0, exit 1)
dry-run-closed-stdout	true 2> /dev/null 3>&1 || exec 1< /dev/null	:	FAIL: --dry-run must work with a closed standard output (exit 1)
closed-stdout-readable	exec 1< /dev/null	exec 1> /dev/null	FAIL: --print-rules must fail with a closed standard output (exit 0)
in-use-write	printf ""; if (fflush() != 0) exit 1	{}	FAIL: a run must refuse when a scratch file cannot be written (inuse, exit 0
in-use-earlier-write	printf ""; if (fflush() != 0) exit 1	if (fflush() != 0) exit 1	FAIL: a run must refuse when a scratch file cannot be written (inuse before a socket, exit 0
nested-mounts-write	if (fflush() != 0) exit 1  # The close() below would drop a write error.	# The close() below would drop a write error.	FAIL: a run must refuse when a scratch file cannot be written (nested-mounts, exit 0
keep-probe-write	if (fflush() != 0 || close(keep_rules) != 0) exit 1	if (close(keep_rules) != 0 || fflush() != 0) exit 1	FAIL: a run must refuse when a scratch file cannot be written (keep-probe, exit 0
package-rules-write	END { printf "" }	END { }	FAIL: a run must refuse when a scratch file cannot be written (rules-raw, exit 0
dropins-write	if (got < 0 || fflush() != 0 || close(append) != 0) exit 1	if (got < 0 || close(append) != 0) exit 1	FAIL: a configuration check must fail when it cannot write a scratch file (dropins-merged)
missing-exclusions-write	if (fflush() != 0) exit 1  # close(live_file) would drop a write error.	# close(live_file) would drop a write error.	FAIL: a configuration check must fail when it cannot write a scratch file (missing-exclusions)
scratch-probe-size	try_scratch "$scratch_base" 1048576 &&	try_scratch "$scratch_base" 1 &&	FAIL: a run must clean a nearly full /tmp
scratch-probe-any-size	! try_scratch "$scratch_base" 1 && ! try_scratch /dev/shm 1; then	:; then	FAIL: a run must use a scratch place with less than 1 MiB if there is no other
loop-list-failure	if (got < 0 || close(cmd) != 0) exit 1	close(cmd)	FAIL: cleanup must remove nothing if the loop devices cannot be listed (mount, exit 0)
ancestors-sort-status	"$scratch/ancestors" > "$2" || return 1	"$scratch/ancestors" > "$2" || :	FAIL: real run should exit 1 and keep old files when the scan fails (SORT_SHIM_FAIL=exclusions)
marker-walk-status	[ "$capture_status" -le 1 ] || return 1	:	FAIL: real run should exit 1 and keep old files when the scan fails (FIND_SHIM_FAIL=markers-died)
in-use-device	key = substr(line, 1, n - 1)	key = tmpdev substr(line, index(line, ":"), n - index(line, ":"))	FAIL: a matching inode on another device must not acquire the held path or PID
in-use-maps-device	if (fields[4] == devhex || fields[4] == sbhex) want((overlay ? "" : tmpdev) ":" fields[5], pid)	if (fields[4] == devhex) want((overlay ? "" : tmpdev) ":" fields[5], pid)	FAIL: --print-rules must protect mappings on the /tmp superblock device and no other device
overlay-descriptor-device	if (id[1] == tmpdev || overlay) want(	if (id[1] == tmpdev) want(	FAIL: cleanup must keep a file in use (overlay: /tmp/low-held)
overlay-descriptor-inode	|| overlay) want(id[1] ":" id[2], pid)	|| overlay) want((overlay ? "" : tmpdev) ":" id[2], pid)	FAIL: cleanup must remove a file that nothing uses (overlay: /tmp/twin)
overlay-maps	want((overlay ? "" : tmpdev) ":" fields[5], pid)	want(tmpdev ":" fields[5], pid)	FAIL: cleanup must keep a file in use (overlay: /tmp/mapped)
overlay-maps-walk	|| layered in wanted ||	||	FAIL: cleanup must keep a file in use (overlay: /tmp/mapped)
overlay-maps-holders	(who = file_holders[layered] " " file_holders[key])	(who = " " file_holders[key])	--print-holders0 must name each holder of a file once
overlay-maps-directory	overlay && kind != "d" ? substr(key	overlay ? substr(key	FAIL: cleanup must remove a file that nothing uses (overlay: /tmp/dir/old)
overlay-without-mount-line	overlay=$(stat -f -c %T /tmp) || return 1	overlay=$(! grep -q ' - overlay ' /proc/self/mountinfo || echo overlayfs)	FAIL: cleanup must keep a file in use (chroot: /tmp/held)
overlay-socket-path	if ((id[1] == tmpdev || overlay) && id[3] == type) {	if (id[1] == tmpdev && id[3] == type) {	FAIL: cleanup must keep a file in use (overlay: /tmp/socket)
overlay-socket-fallback	else if (kind == "s") {	else if (kind == "s" && index(key, tmpdev ":") == 1) {	FAIL: cleanup must keep a file in use (overlay: /tmp/named)
subvolume-kept	(kind == "d" && index(key, tmpdev ":") != 1)	0	FAIL: cleanup must keep a subvolume below /tmp whole (/tmp/dir/sub/old)
subvolume-without-use	cmd = walk_tmp("-printf	n = 0; for (key in wanted) n++; for (key in mounted) n++; if (!n) exit; cmd = walk_tmp("-printf	FAIL: cleanup must keep a subvolume below /tmp whole (/tmp/dir/sub/old)
mount-source-filesystem	if (fields[3] == sbdev && fields[4] !~	if (fields[4] !~	FAIL: cleanup must remove a file that no mount uses (mount: /tmp/foreign/old)
mount-source-below-tmp	if (index(path, root "/") == 1 && length(path) > 	if (length(path) > 	FAIL: cleanup must remove a file that no mount uses (directory: /tmp/dir2/old)
mount-point	"/" substr(parts[5], skip[parts[2]] + 1)	""	FAIL: a mount of another namespace must outlive cleanup (mount: /tmp/points/a name\dir/data)
mount-point-parent-path	path = shown[parts[2]] "/" substr(	path = "/" substr(	FAIL: a mount of another namespace must outlive cleanup (directory: /work/at/all/points/moved/data)
mount-point-parent-point	skip[parts[2]] + 1)	1)	FAIL: a mount of another namespace must outlive cleanup (mount: /work/at/all/points/moved/data)
mount-point-moved-mount	else if (!(n in seen)) late	else if (0) late	FAIL: a mount of another namespace must outlive cleanup (mount: /work/at/all/points/moved/data)
mount-point-whole-filesystem	if (shown[n] != "/" || index(line, root "/")) mount	if (shown[n] != "/") mount	FAIL: a mount of another namespace must outlive cleanup (directory: /tmp/points/a name\dir/data)
mount-point-chroot	if (index(path, "/tmp") == 1 && !(	if (0 && !(	FAIL: a mount that only a process in a chroot sees must outlive cleanup (mount, exit 0: /tmp/a\040jail, in)
mount-point-chroot-elsewhere	if (index(path, "/tmp") == 1 && !(	if (!(	FAIL: cleanup must remove a directory with the name of a mount point in a chroot (mount: /opt/jail)
mount-point-chroot-listed	 && !(fields[2] in seen)) shown	) shown	FAIL: a mount that only a process in a chroot sees must outlive cleanup (mount, exit 0: /tmp/a\040jail, at/moved)
mount-point-chroot-escape	gsub(/\\/, "\\134", path)	0	FAIL: a mount that only a process in a chroot sees must outlive cleanup (mount, exit 0: /tmp/a\040jail, in)
mount-image-file	if (index(fields[n - 1], "/tmp/") == 1) keep	if (0) keep	FAIL: cleanup must keep a mounted image file (mount)
mount-image-line-precheck	 && !index(line, " /tmp/")	 && 1	FAIL: cleanup must keep a mounted image file (mount)
walk-pattern-other-filesystems	device[below[i]] == device[id]	1	FAIL: --print-in-use0 must not depend on other filesystems mounted below /tmp (many mounts
walk-pattern-tmp-filesystem	device[below[i]] == device[id]	0	FAIL: --print-in-use0 must not depend on other filesystems mounted below /tmp (few mounts
walk-pattern-without-mount-line	(!(id in parent) || device	(device	FAIL: the inode walk must prune a same-device mount and retain its literal sibling
walk-pattern-covered-mount	 && !named[point]++)	 && listed[point] == 1)	FAIL: --print-in-use0 must not depend on other filesystems mounted below /tmp (few mounts
covered-tmp-mounts	if ((id in parent) && m != id) continue	if (0) continue	FAIL: a mount point of a covered /tmp must not cost the visible one its protection (bind: bind/held)
covered-tmp-without-mount-line	if ((id in parent) && m != id) continue	if (m != id) continue	FAIL: the inode walk must prune a same-device mount and retain its literal sibling
covered-tmp-parents	(m in parent) && parent[m] != m) m = parent[m]	0) m = parent[m]	FAIL: --print-in-use0 must not depend on other filesystems mounted below /tmp (few mounts
walk-pattern-in-use	MOUNT_PATTERN=$walk_re	MOUNT_PATTERN=$mount_re	FAIL: --print-in-use0 must not depend on other filesystems mounted below /tmp (many mounts
walk-pattern-markers	-maxdepth "$((marker_depth + 1))" -regextype posix-extended -regex "$walk_re"	-maxdepth "$((marker_depth + 1))" -regextype posix-extended -regex "$mount_re"	FAIL: --print-markers0 must not depend on other filesystems mounted below /tmp (many mounts
walk-pattern-deep-markers	-maxdepth "$warn_depth" -regextype posix-extended -regex "$walk_re"	-maxdepth "$warn_depth" -regextype posix-extended -regex "$mount_re"	FAIL: --print-markers0 must not depend on other filesystems mounted below /tmp (many mounts
mount-point-in-use	if (path in nested) continue	0	FAIL: --print-in-use0 must list the mount points of other namespaces and mounted image files (mount
mount-point-marker	!(($0 "/.tmpcleaner-keep") in nested)	1	FAIL: --print-markers0 must not depend on other filesystems mounted below /tmp (few mounts
mount-point-expired-marker	{ if (!($0 in nested)) print > expired; next }	{ print > expired; next }	FAIL: --print-expired-markers0 must not depend on other filesystems mounted below /tmp (few mounts
mount-point-deep-marker	!($0 in nested) {	1 {	FAIL: --print-markers0 must not depend on other filesystems mounted below /tmp (few mounts
mount-source-plain-tmp	$4 == "/" ? "" : $4, $5 == "/" ? "/tmp" : ""	$4 == "/" ? "" : $4, ""	FAIL: cleanup must keep the source of a mount below /tmp (directory: /tmp/dir/old)
mount-source-octal	while (match(path, /\\[0-7]{3}/)) {	while (0 && match(path, /\\[0-7]{3}/)) {	FAIL: cleanup must keep the source of a mount below /tmp (mount: /tmp/odd name\dir/old)
mount-source-empty-table	if (read_error(got)) mounts_error[task] = view	if (read_error(got) || !readable) mounts_error[task] = view	FAIL: strict cleanup must accept an empty mount table and count three sources of mounts (mount, exit 1)
mount-source-emit	layered in wanted || path in mounted ||	layered in wanted ||	FAIL: cleanup must keep the source of a mount below /tmp (mount: /tmp/dir/old)
mount-source-second-table	if (!have_mounts[view]) have_mounts[view] = mount_sources(task, view)	if (!(view in have_mounts)) have_mounts[view] = mount_sources(task, view)	FAIL: only a view without any readable mount table is partial (fallback, complete=1, exit 1)
mount-source-unreadable-table	if (!have_mounts[mounts_error[task]]) unreadable[task] = 1	if (0 && !have_mounts[mounts_error[task]]) unreadable[task] = 1	FAIL: strict cleanup without a readable mount table must remove nothing
mount-source-unknown-namespace	view = (namespace[task] != "" ? namespace[task] : pid) SUBSEP $0	view = namespace[task] SUBSEP $0	FAIL: cleanup must keep the sources from each readable mount table (unknown-namespace: 999999401)
overlay-layers	 && index(line, " - overlay ")) keep	 && 0) keep	FAIL: cleanup must keep the layers of a mounted overlay (mount: /tmp/com,ma/in com,ma)
overlay-line-precheck	 && !index(line, " - overlay ")) continue	) continue	FAIL: cleanup must keep the layers of a mounted overlay (mount: /tmp/com,ma/in com,ma)
overlay-layer-split	j = split(parts[i], layers, ":")	j = split(parts[i], layers, " ")	FAIL: cleanup must keep the layers of a mounted overlay (mount: /tmp/com,ma/in com,ma)
overlay-layer-escaped-colon	gsub(/\\134:/, "\\072", parts[i])	{}	FAIL: cleanup must keep the layers of a mounted overlay (mount: /tmp/co:lon/in co:lon)
overlay-layer-escaped-backslash	gsub(/\\134\\134/, ",", parts[i])	{}	FAIL: cleanup must keep the layers of a mounted overlay (mount: /tmp/back\slash/in back\slash)
overlay-layer-escaped-prefix	index(fields[n], "\\134")	0	FAIL: cleanup must keep an overlay layer whose option escapes /tmp (mount: /tmp/first/in first)
overlay-layer-lone-backslash	gsub(/\\134/, "", parts[i])	{}	FAIL: cleanup must keep an overlay layer whose option escapes /tmp (mount: /tmp/first/in first)
overlay-layer-unsplit	for (layers[0] = parts[i]; j >= 0; j--)	for (; j > 0; j--)	FAIL: cleanup must keep the layers of a mounted overlay (mount: /tmp/up:p\er/in up:p\er)
overlay-layer-as-is	keep_mounted(parts[i], 1)	{}	FAIL: cleanup must keep the single layers of a mounted overlay (mount: /tmp/one\layer/in one\layer)
overlay-layer-links	if (path in link) {	if (0) {	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/a/one)
overlay-layer-links-kept	mounted[path] = body	{}	FAIL: cleanup must keep the links to overlay layers (mount, first run: /tmp/graph/l/A)
overlay-layer-absolute-link	path = substr(body, 1, 1) == "/" ? "" : parent_dir(path)	path = parent_dir(path)	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/b/two)
overlay-layer-parent	if (part == "..") path =	if (0) path =	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/a/one)
overlay-layer-dot	 && part != "."	 && 1	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/b/two)
overlay-layer-empty-part	part != "" && 	1 && 	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/a/one)
overlay-layer-double-slash	gsub(/\/+/, "/", name)	{}	FAIL: cleanup must keep an overlay layer with a long name (mount: in flat)
overlay-layer-too-long	++steps[name] > 256	++steps[name] > 64	FAIL: cleanup must remove a file beside an overlay layer with a long name (mount: deep)
overlay-layer-many-links	hops[name] > 40	hops[name] > 39	FAIL: cleanup must remove a file beside an overlay layer with a long name (mount: chain)
overlay-layer-nested-mount	 -xdev -regextype posix-extended -regex \"$MOUNT_PATTERN\" -prune -o " actions	 " actions	FAIL: the lookup of overlay layers must not read a link on a nested mount (mount)
overlay-layer-unused-link	-type l -print0	-lname \"*\" -print0	FAIL: the lookup of overlay layers must not read a link that leads to none of them (mount)
overlay-layer-list-failure	if (!("/proc/self" in link) || status < 0 || status > 1) failed = 1	if (!("/proc/self" in link) && status == 1) failed = 1	FAIL: cleanup must remove nothing if the lookup of overlay layers fails (mount, no-list, exit 0)
overlay-layer-list-partial	|| status < 0 || status > 1) failed = 1	|| status) failed = 1	FAIL: an unreadable directory must not stop the lookup of overlay layers (mount, exit 1)
overlay-layer-list-cut-not-repeated	} while (!("/proc/self" in link) && status == 1 && ++cut < 5)	} while (0)	FAIL: a walk that a moved directory cut short must be repeated or stop the run (links, 1 moves: exit 1)
overlay-layer-list-cut-accepted	if (!("/proc/self" in link) || status < 0	if (status < 0	FAIL: a walk that a moved directory cut short must be repeated or stop the run (links, 9 moves: exit 0)
overlay-layer-top-link	-type l -print0	-type l \\( -path \"/tmp/*/*\" -o -path /proc/self \\) -print0	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/up)
overlay-layer-unread-link	if (body != "") link[path] = body	link[path] = body	FAIL: a run must end with /tmp as a mount
overlay-layer-dots-in-name	name ~ /^\/tmp\/|\/\.\.?\//	name ~ /^\/tmp\//	FAIL: cleanup must keep an overlay layer behind a link (mount, first run: /tmp/graph/a/one)
overlay-layer-elsewhere	else if (name ~ /^\/tmp\/|\/\.\.?\//) layer_names	else layer_names	FAIL: a run must not list the links in /tmp for overlay layers elsewhere (mount)
overlay-layer-read-failure	if (close(cmd)) failed = 1	close(cmd)	FAIL: cleanup must remove nothing if the lookup of overlay layers fails (mount, no-read, exit 0)
mount-source-removed	 && fields[4] !~ /\/\/deleted$/	 && 1	FAIL: cleanup must remove a file named deleted in a new directory with the name of a removed mount source (mount)
loop-file-read	if ((getline path < file) > 0 && index(	if (0 && index(	FAIL: cleanup must keep the file behind a loop device (mount: /tmp/images/disk \054image)
loop-file-as-is	mounted[path] = 1	keep_mounted(path)	FAIL: cleanup must keep the file behind a loop device (mount: /tmp/images/disk \054image)
long-path-ancestor	path_max = 4096	path_max = 1001	FAIL: --print-rules must format glob, quote, backslash, percent, control-byte, and overlong exclusions directly without sed or tr
dot-root-refusal	canonical = normalize(path, "-mz")	canonical = normalize(path, "-mz"); if (path ~ /(^|\/)\.\.?($|\/)/) path = lexical	FAIL: noncanonical owner (dot) with unaged X must skip unshare on systemd 262
root-suppression	if (under(lexical, prefix) || under(canonical, prefix) || (resolved_leaf != "" && under(resolved_leaf, prefix))) return 0	if (0) return 0	FAIL: explicit exclusion must protect exact/deeper roots and keep siblings eligible
strict-marker-walk	walk_incomplete=1; return 1;	:;	FAIL: strict partial-walk cleanup must remove nothing and never invoke cleanup
exclusion-parse-refusal	if ! probe_rules "$scratch/keep-probe" 'exclusion rule' "$keep_allow_73" "$@"; then	if false; then	FAIL: --print-rules must reject malformed imported /tmp exclusion
nested-mount-refusal	if (under(lexical, mount) || under(canonical, mount)) {	if (0) {	FAIL: nested mount root must fail before cleanup
mount-parent	-regex "$mount_re" -prune -printf M	-false -prune -printf M	FAIL: checking the mount parent must keep it without reading foreign entries
snapshot-mount	-regex "$snapshot_re" -prune	-false -prune	FAIL: a disappearance behind a mount must not enter either snapshot removal list
after-walk-failure	elif [ "$walk_state" = partial ]; then	elif false; then	FAIL: incomplete snapshots must withhold removal records (after:0, list=nul)
removable0-forged-skip	$0 in forged {	0 {	FAIL: --print-removable0 must skip preview lines a name with a newline could forge
removable0-blocked-dir	for (path in dirs) if (!(path in blocked)) printf "%s%c", path, 0	for (path in dirs) printf "%s%c", path, 0	FAIL: --print-removable0 must export sorted NUL records for removable paths without removing files or writing metrics
escape-fail-closed	x_rule_paths rule '\n' "$2" > "$3" || return 1	x_rule_paths rule '\n' "$2" > "$3" || :	FAIL: a failed exclusion escape must stop
quoted-target-refusal	if (length(path) >= path_max) refuse(label " exceeds the tmpfiles path limit")	if (length(path) > path_max) refuse(label " exceeds the tmpfiles path limit")	FAIL: --print-rules must refuse an overlong narrowed X glob match before running the backend
check-denial-scope	|| affected(path)) { uncertain = 1; exit }	|| 0) { uncertain = 1; exit }	FAIL: --check must judge only paths unaffected by a partial preview (exact)
stat-batch-count	if (seen_total != queued) {	if (0) {	FAIL: --print-rules should exit 1 with empty stdout when the scan fails (STAT_SHIM_FAIL=verify-short)
marker-depth-walk	-xdev -maxdepth "$((marker_depth + 1))" -regextype	-xdev -maxdepth 3 -regextype	FAIL: --check must name a child .tmpcleaner-keep marker for its parent directory
expired-marker-mount-prune	-maxdepth "$((marker_depth + 1))" -regextype posix-extended -regex "$walk_re" -prune -o \	-maxdepth "$((marker_depth + 1))" -regextype posix-extended \	FAIL: both marker walks must prune the literal bind mount and scan its sibling
marker-age-format	if (span !~ /^[0-9]{1,6}(m|min|h|d|w)$/ || !finite_timespan(span) || timespan_usec <= 0) exit 1	if (!finite_timespan(span) || timespan_usec <= 0) exit 1	FAIL: --check-config age validation for TMPCLEANER_MARKER_AGE=1s
marker-age-positive	if (span !~ /^[0-9]{1,6}(m|min|h|d|w)$/ || !finite_timespan(span) || timespan_usec <= 0) exit 1	if (span !~ /^[0-9]{1,6}(m|min|h|d|w)$/ || !finite_timespan(span)) exit 1	FAIL: --check-config age validation for TMPCLEANER_MARKER_AGE=0h
marker-age-day	printf "%.0f", timespan_usec / 6e7	printf "%.0f", timespan_usec / (span ~ /d$/ ? 24 * 6e7 : 6e7)	FAIL: --check must keep a 23-hour-old marker under a 1d expiry
marker-age-week	printf "%.0f", timespan_usec / 6e7	printf "%.0f", timespan_usec / (span ~ /w$/ ? 7 * 6e7 : 6e7)	FAIL: --check must keep a 6-day-old marker under a 1w expiry
outside-root-refusal	if (!under(lexical, "/tmp") || !under(canonical, canonical_tmp)) refuse(	if (0) refuse(	FAIL: drop-in d rule outside /tmp must be refused
raw-control-refusal	if ($0 ~ /[\013\014\015]/) refuse("raw CR, FF or VT in rule")	if (0) refuse("raw CR, FF or VT in rule")	FAIL: --cat-config import must not double-strip an embedded CR before CRLF
from0-unterminated	print ENVIRON["ERR_TAG"] "tmpcleaner: --exclude-from0 file ends with an unterminated record: " file > "/dev/stderr"	print; next	must reject an unterminated final path directly before cleanup
snapshot-parent-change	if (p1 != p2 || s1 == "outside"	if (0 || s1 == "outside"	FAIL: redirecting a parent symlink
check-newline-names	\( -name "*$nl*" -o -name "*$cr*" \) -printf '!' -quit	-false -printf '!' -quit	FAIL: --check must reject directories holding control newline/CR filenames
inuse-scratch-filter	$0 != canonical && index($0, canonical "/") != 1 { printf	1 { printf	FAIL: raw inventory must be unique sorted NUL records with exact held paths and no synthetic exclusions
tmp-symlink-refusal	if (canonical_tmp != "/tmp")	if (0)	FAIL: a symlinked /tmp must refuse
denial-alias	resolve_path -- "$denied" && [ "$resolved_path" = "$denied" ] || return 1	:	FAIL: --check must judge only paths unaffected by a partial preview (alias)
held-name-glob-escape	if (path ~ /[[*?]/) gsub(	if (0) gsub(	FAIL: environment preview must announce dry-run without removals or metrics, and print one preview record matching the summary
x-glob-lookup-refusal	system(walk "LC_ALL=C ls -f " quote(base) " > /dev/null 2>&1") == 0	0	FAIL: a mount in /tmp that find cannot look up must not stop the cleanup beside it
x-glob-unlisted-accepted	system(walk "LC_ALL=C ls -f " quote(base) " > /dev/null 2>&1") == 0	1	FAIL: an X glob in an unreadable directory must stop
x-glob-listing-atime	system(walk "LC_ALL=C ls	system("LC_ALL=C ls	FAIL: a mount in /tmp that find cannot look up must not stop the cleanup beside it
x-glob-lookup-literal	> /dev/null 2>&1") == 0)) literal_targets = 1	> /dev/null 2>&1") == 0)) base_kind = ""	FAIL: a mount in /tmp that find cannot look up must not stop the cleanup beside it
x-glob-on-mount	if (globbed) return 0	if (0) return 0	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-root-on-mount	if (globbed) return 0	return 0	FAIL: nested mount root must fail before cleanup
x-glob-reset	globbed = ""	0	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-glob-link-behind	if (globbed && canonical != globbed_real	if (0 && canonical != globbed_real	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-glob-link-behind-alias	if (globbed && canonical != globbed_real	if (globbed == globbed_real && canonical != globbed_real	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-glob-link-before	canonical != globbed_real substr(lexical, length(globbed) + 1)	canonical != lexical	FAIL: single-alias X glob rule must emit lexical exclusion paths in --suggest-exclusions
x-glob-link-match	if (kind == "l") continue	if (0) continue	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-glob-link-directory	LC_ALL=C find -P " quote(base)	LC_ALL=C find -H " quote(base)	glob directory during enumeration must not be followed
x-glob-looped-link	|Too many levels of symbolic links|	|	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-glob-overlong-link	|File name too long)$/	)$/	FAIL: a wildcard match that is a link or a mount must stay whole and not stop the run
x-glob-owner-refusal	refuse("cannot narrow X glob across a directory age rule")	0	FAIL: first-wins aged strict-ancestor duplicate d must still refuse narrowing X glob
check-cleanup-rule-deepest	|| length(root) <= length(cleanup_root)) return	|| (cleanup_root != "" && length(root) >= length(cleanup_root))) return	FAIL: --check --with-sources must name the cleanup rule and source behind a fallback verdict (an unaged X and the d rule it inherits from)
top-group-unknown-owner	key = (path in owners) ? "o" owners[path] : "u"	key = (path in owners) ? "o" owners[path] : "o"	FAIL: TMPCLEANER_TOP_GROUP=owner should group a preview path missing from the owner snapshot with an unknown owner
socket-path-match	if ((id[1] == tmpdev || overlay) && id[3] == type) {	if ((id[1] == tmpdev || overlay) && id[3] == type && type != "socket") {	FAIL: --print-holders0 should name PID
json-pressure-active	[ "${metric_pressure_active:-0}" != 1 ] || pressure_json=true	[ "${metric_pressure_active:-0}" != 1 ] || pressure_json=false	FAIL: the JSON run record must report pressure_active true like the metrics gauge (95%|true|1)
json-preview-counts-gating	if [ "$preview_counts" != true ] || { [ "$exit_status" -ne 0 ] && [ "$exit_status" -ne 73 ]; }; then	if [ "$preview_counts" != true ] || [ "$exit_status" -ne 0 ]; then	FAIL: backend status 73 in dry must keep the partial removal summary, exit 73, write no metrics, and report the counts in a backend preview record
check0-reasons-holds-marker	else if ((path in markers) || (path in holds_marker) || inside(path, markers)) reason = "marker"	else if ((path in markers) || inside(path, markers)) reason = "marker"	FAIL: --check0 --with-reasons must yield marker for a parent directory of a marked subdirectory
check-sources-unparsed-glob	if (unparsed_depth < 0 || unparsed_depth < depth(cleanup_root)) {	if (1) {	FAIL: --check --with-sources must name the cleanup rule and source behind a fallback verdict (a deeper X glob root)
top-depth-components	for (i = 1; i <= depth; i++) {	for (i = 1; i <= 1; i++) {	FAIL: TMPCLEANER_TOP_DEPTH should regroup the --dry-run breakdown by job directory with unchanged totals (TMPCLEANER_TOP=entries)
cleanup-walk-first-wins	if (root in first_dir) return	if (0) return	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (an aged d rule shadowed by an earlier unaged duplicate)
cleanup-walk-unaged-block	if (length(cleanup_root) < length(blocked_root)) {	if (0) {	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (a parent d rule blocked by an unaged child d rule)
cleanup-walk-r-scope	if (action ~ /^r/) { if (check == "" || check == root) record(root, line, 0, "") }	if (action ~ /^r/) record(root, line, 0, "")	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an old file beneath an ancestor r rule)
cleanup-walk-aged-x-owner	if (x_owner != "" || x_aged[i]) record(x_roots[i], x_lines[i], 1, x_owner)	if (x_owner != "" || x_aged[i]) record(x_roots[i], x_lines[i], 1, x_aged[i] ? "" : x_owner)	FAIL: --check --with-sources must name the cleanup rule and source behind a fallback verdict (an aged X governed by an owning d rule)
cleanup-walk-literal-glob	root = literal_path(f[2], action ~ /^[dDvqQC]/)	root = literal_path(f[2])	FAIL: --check --with-sources must read glob characters in a d root literally (job*: an aged rule owns the files below it)
cleanup-walk-x-glob	root = literal_path(f[2], action ~ /^[dDvqQC]/)	root = literal_path(f[2], action ~ /^[dDvqQCxX]/)	FAIL: --check --with-sources must name the cleanup rule and source behind a fallback verdict (a deeper X glob root)
cleanup-walk-adjust-block	} else if ((root = literal_path(f[2])) == "") return	} else return	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (a parent d rule blocked by a child z rule)
cleanup-walk-create-block	if ((root = literal_path(f[2], 1)) == "") return	return	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (a parent d rule blocked by an f rule on the path)
cleanup-walk-create-shadow	if (!(root in first_dir)) first_dir[root] = 1	if (0) first_dir[root] = 1	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (an aged d rule shadowed by an earlier f rule)
cleanup-walk-adjust-share	if (action ~ /^[fFLpbc]/) {	if (action ~ /^[fFLpbcz]/) {	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (an aged d rule sharing its path with an earlier z rule)
cleanup-walk-optional-block	/^[fFLpbcwzZhHtTaA][-=~^+$?]*$/	/^[fFLpbcwzZhHtTaA][-=~^+$]*$/	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (a parent d rule blocked by a child L? rule)
cleanup-walk-boot-only-block	/^[fFLpbcwzZhHtTaA][-=~^+$?]*$/	/^[fFLpbcwzZhHtTaA][-=~^+$?!]*$/	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (a parent d rule beside a boot-only child z rule)
marker-depth-warn-walk	warn_depth=$((marker_depth + 2))	warn_depth=6	FAIL: TMPCLEANER_MARKER_DEPTH=5 --dry-run must keep a depth-5 marked directory, warn on a depth-6 marker without protecting it, and stop before file depth 8
age-overflow-refusal	exit !finite_timespan(span)	exit (!finite_timespan(span) && (span !~ /us$/ || span + 0 != 9e18))	FAIL: overflowing duration TMPCLEANER_AGE=9000000000000000000us should be rejected
prefix-unselected-x-glob	if (!selected) { emit(type " " raw_field); next }	if (!selected) next	FAIL: --prefix selecting a deeper cleanup rule must keep configured x exclusions in real mode
prefix-unselected-x-literal	if (type ~ /^[xX]$/) emit(type " " raw_field)	if (type ~ /^[xX]$/) next	FAIL: --prefix selecting X job-* must keep its protected children and clean only the eligible sibling
prefix-unselected-own-rule	else if (action !~ /!/) emit("x "	else if (0) emit("x "	FAIL: --prefix selecting X job-* must keep its protected children and clean only the eligible sibling
prefix-unselected-boot-only	else if (action !~ /!/) emit("x "	else emit("x "	FAIL: --prefix selecting X job-* must keep its protected children and clean only the eligible sibling
tmpfiles-version-256	if [ -n "$dry_run_mode" ] && [ "$tmpfiles_version" -lt 256 ]; then	if [ -n "$dry_run_mode" ] && [ "$tmpfiles_version" -lt 255 ]; then	FAIL: --dry-run on systemd 255 must name the version it needs before the in-use scan
tmpfiles-version-255	if [ -n "$with_sources" ] && [ "$tmpfiles_version" -lt 255 ]; then	if [ -n "$with_sources" ] && [ "$tmpfiles_version" -lt 254 ]; then	FAIL: with-sources-254 on systemd 254 must name the version it needs before the in-use scan
check-config-every-rule	cat -- "$scratch/rules-raw" "$scratch/excl" > "$scratch/config-probe"	cat -- "$scratch/excl" > "$scratch/config-probe"	FAIL: --check-config must reject an invalid rule and name it
review-defaults-mode	--print-rules) validate_mode_args '--with-sources --exclude --exclude-from0=- --drop-in'	--print-rules) validate_mode_args '--with-sources --exclude --exclude-from0=- --drop-in --review-defaults'	FAIL: --print-rules must reject --review-defaults outside --check-config
review-defaults-selector	--review-defaults=new|--review-defaults=pacnew)	--review-defaults=*)	FAIL: --check-config must reject an invalid --review-defaults selector
review-defaults-repeat	if [ "$review_defaults_count" -gt 1 ]; then	if false; then	FAIL: --check-config must reject repeated --review-defaults selectors
review-defaults-suffix	conf=$live_conf.$review_defaults	conf=$live_conf.new	rc 1, want 1 and 'no pending default copy
review-defaults-pending	if [ ! -e "$conf" ] && [ ! -L "$conf" ]; then	if false; then	rc 1, want 1 and 'no pending default copy
review-defaults-live-input	[ -f "$live_conf" ] && [ -r "$live_conf" ] || {	[ -r "$live_conf" ] || {	FAIL: --review-defaults=new must reject a non-regular live main file
review-defaults-live-dropins	conf=$live_conf.$review_defaults	conf=$live_conf.$review_defaults; conf_d=${TMPCLEANER_CONF_D:-$conf.d}	FAIL: --review-defaults=pacnew must keep the live default drop-in directory
review-defaults-probe-copy	cat -- "$scratch/review-rules" || return 1	cat -- "$live_conf" || return 1	FAIL: --review-defaults=new must validate the pending candidate rule syntax
review-defaults-local-rules	' "$scratch/review-rules"	' "$scratch/rules-raw"	FAIL: --review-defaults=pacnew must report each missing exact unaged x declaration by masked live source line
review-defaults-lowercase	if (action !~ /^x[-!=~^+$?]*$/) return ""	if (action !~ /^[xX][-!=~^+$?]*$/) return ""	FAIL: --review-defaults=new must match decoded unaged x declarations without a live drop-in directory
review-defaults-unaged	if (f[2] == "" || rule_age(f[6]) != "") return ""	if (f[2] == "") return ""	FAIL: --review-defaults=pacnew must report each missing exact unaged x declaration by masked live source line
review-defaults-action	return action SUBSEP f[2]	return f[2]	FAIL: --review-defaults=pacnew must report each missing exact unaged x declaration by masked live source line
review-defaults-path-field	return action SUBSEP f[2]	return action SUBSEP simple_path(f[2])	FAIL: --review-defaults=pacnew must report each missing exact unaged x declaration by masked live source line
review-defaults-source-mask	shown = masked(live)	shown = live	FAIL: --review-defaults=pacnew must report each missing exact unaged x declaration by masked live source line
review-defaults-missing-status	review_default_exclusions || exit "$errstatus"	review_default_exclusions || :	FAIL: --review-defaults=pacnew must report each missing exact unaged x declaration by masked live source line
review-defaults-live-dash	live_file = live ~ /^\// ? live : "./" live	live_file = live	FAIL: --review-defaults=new must read a live file named - literally and name it as given
review-defaults-live-dash-shown	shown = masked(live)	shown = masked(live ~ /^\// ? live : "./" live)	FAIL: --review-defaults=new must read a live file named - literally and name it as given
review-defaults-live-absolute	live_file = live ~ /^\// ? live : "./" live	live_file = "./" live	FAIL: --review-defaults=new must match decoded unaged x declarations without a live drop-in directory
export-exclusions-live-dash	live_file = live ~ /^\// ? live : "./" live	live_file = (ENVIRON["EXPORT_LIVE"] != "" || live ~ /^\//) ? live : "./" live	FAIL: --print-missing-exclusions=new must read a live file named - literally
review-defaults-live-controls	if (line ~ /[\000\013\014\015]/) {	if (export_live != "" && line ~ /[\000\013\014\015]/) {	FAIL: --review-defaults must reject raw controls in the live file
version-read-only	-h|--help|-V|--version|--print-rules|	-h|--help|--print-rules|	FAIL: tmpcleaner -V must print only its name and version on stdout and exit 0
version-printed	echo "tmpcleaner $VERSION"	echo "tmpcleaner"	FAIL: tmpcleaner -V must print only its name and version on stdout and exit 0
version-on-stdout	echo "tmpcleaner $VERSION"	echo "tmpcleaner $VERSION" >&2	FAIL: tmpcleaner -V must print only its name and version on stdout and exit 0
version-changelog	VERSION=	VERSION=0	FAIL: the version constant and CHANGELOG.md disagree
export-exclusions-read-only	--print-missing-exclusions|--print-missing-exclusions=*) cleanup_run=0 ;;	--print-missing-exclusions) cleanup_run=0 ;;	FAIL: --print-missing-exclusions=pacnew must export unique verbatim unaged x declarations without cleanup or scans
export-exclusions-bare-read-only	--print-missing-exclusions|--print-missing-exclusions=*) cleanup_run=0 ;;	--print-missing-exclusions=*) cleanup_run=0 ;;	FAIL: --print-missing-exclusions must reject invalid selectors ()
export-exclusions-selector	--print-missing-exclusions=new|--print-missing-exclusions=pacnew)	--print-missing-exclusions=*)	FAIL: --print-missing-exclusions must reject invalid selectors
export-exclusions-args	validate_mode_args '--drop-in' "$@"	validate_mode_args '--drop-in --prefix' "$@"	FAIL: --print-missing-exclusions must reject unsupported trailing arguments
export-exclusions-version	--print-missing-exclusions) dry_run_mode=$1 ;;	--print-missing-exclusions) dry_run_mode= ;;	FAIL: --print-missing-exclusions must require systemd-tmpfiles 256 before probing
export-exclusions-pressure	|| [ "${1:-}" = --print-missing-exclusions ]; }; then	|| false; }; then	FAIL: --print-missing-exclusions=pacnew must export unique verbatim unaged x declarations without cleanup or scans
export-exclusions-crlf	if (RT == "\n") sub(/\015$/, "", line)  # Leave a bare CR for the check below.	sub(/\015$/, "", line)	FAIL: --print-missing-exclusions must reject raw controls in the live file (\015)
export-exclusions-controls	if (line ~ /[\000\013\014\015]/) {	if (0) {	FAIL: --print-missing-exclusions must reject raw controls in the live file
export-exclusions-deduplicate	retained[key]++	delete retained[key]	FAIL: --print-missing-exclusions=pacnew must export unique verbatim unaged x declarations without cleanup or scans
export-exclusions-staging	review_default_exclusions "$scratch/live-rules" > "$scratch/missing-exclusions" || config_check_failed	review_default_exclusions "$scratch/live-rules" > "$scratch/missing-exclusions" || :	FAIL: --print-missing-exclusions must reject raw controls in the live file
export-exclusions-live-probe	probe_rules "$scratch/live-rules" rule 1 --dry-run || config_check_failed	probe_rules "$scratch/live-rules" rule 1 --dry-run || :	FAIL: --print-missing-exclusions must validate the live main file even with no exportable rules
export-exclusions-combined-probe	probe_rules "$scratch/export-probe" rule 1 --dry-run || config_check_failed	probe_rules "$scratch/export-probe" rule 1 --dry-run || :	FAIL: --print-missing-exclusions must withhold output when the combined pending and export probe fails
config-audit-r	if (action ~ /^r/) { if (check == "" || check == root) record(root, line, 0, "") }	if (action ~ /^r/) { if (check == root) record(root, line, 0, "") }	FAIL: --check-config must warn about a staged literal override (r)
config-audit-x	if (check == "" || (under(check, root) && check != root)) {	if (under(check, root) && check != root) {	FAIL: --check-config must warn when a literal X inherits a cleanup age
config-audit-glob-class	if (action ~ /^[erRxX]/) {	if (check == "" || action ~ /^[erRxX]/) {	FAIL: --check-config must warn about a staged literal override (d)
check-source-glob-shadowing	if (action ~ /^[erRxX]/) {	if (check == "" && action ~ /^[erRxX]/) {	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (an aged e rule shadowed by an earlier unaged x rule)
config-audit-glob-first	if ((root in first_glob) && first_glob[root] != rule_key) return	if (0) return	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (an aged e rule shadowed by an earlier unaged x rule)
config-audit-infinite-age	if (rule_age(age) == "" && !infinite_age(age)) return "unset"	if (rule_age(age) == "") return "unset"	FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules (an unaged X rule shadowed by an earlier infinity x rule)
glob-age-duration	a = sprintf("%.0f", timespan_usec)	a = "finite"	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an aged R rule shadowed by an earlier e rule with another duration)
glob-age-duration-parse	a = sprintf("%.0f", timespan_usec)	a = a	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an aged R rule beside an earlier e rule with an equivalent duration)
glob-age-selector	return tilde " " (files == "" ? "abcm" : files) (dirs == "" ? "ABM" : dirs) " " a	return tilde " " a	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an aged e rule shadowed by an earlier r rule with other age-by letters)
glob-age-selector-defaults	(files == "" ? "abcm" : files) (dirs == "" ? "ABM" : dirs)	files dirs	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an aged e rule beside an earlier r rule with equivalent age-by letters)
glob-age-tilde	tilde = sub(/^~/, "", a)	tilde = 0; sub(/^~/, "", a)	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an aged R rule shadowed by an earlier ~ e rule)
glob-mode	mode_key(f[3])	""	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (another mode)
glob-user	id_key(f[4], "passwd")	""	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (another user)
glob-group	id_key(f[5], "group")	""	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (another group)
glob-field-empty	return field ~ /^["\047]*$/ ? "-" : decode_action(field)	return decode_action(field)	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (an unset mode after an empty one)
glob-mode-mask-flag	(index(substr(value, 1, RLENGTH), "~") ? "~" : "")	""	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (a mode without ~)
glob-mode-create-flag	(index(substr(value, 1, RLENGTH), ":") ? ":" : "")	""	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (a mode without :)
glob-mode-flag-order	flags = (index(	flags = substr(value, 1, RLENGTH) (index(	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (equal mode flags in another order)
glob-mode-blank	sub(/^[ \t\n\r]+/, "", value)	0	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (an equal quoted mode after a blank)
glob-mode-leading-zero	sub(/^0+/, "", value)	0	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (an equal mode without the leading zero)
glob-id-create-flag	flag = sub(/^:/, "", name) ? ":" : ""	flag = ""; sub(/^:/, "", name)	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (a user without :)
glob-id-lookup	ids[database, name] = parts[3]	ids[database, name] = ""	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (an equal numeric user)
glob-id-database	cmd = "getent " database " -- 	cmd = "getent passwd -- 	FAIL: --check --with-sources must follow the systemd-tmpfiles mode, user and group comparison (the ID of a group that is no user)
config-audit-literal-driver	if (!(line in configured_lines)) return	if (0) return	FAIL: --check-config must stay silent without an active literal override (glob-x)
config-audit-dedup	if (audited_roots[root]++) return	if (0) return	FAIL: --check-config must deduplicate literal cleanup roots
config-audit-exclusion-order	keep_n = asorti(keeps, keep_list, "@ind_str_asc")	keep_n = asorti(keeps, keep_list, "@ind_str_desc")	FAIL: --check-config must report nested literal exclusions in byte order
config-audit-component	if (under(root, excluded))	if (index(root, excluded) == 1)	FAIL: --check-config must stay silent without an active literal override (component)
config-audit-exclusion-type	if (decode_action($0) !~ /^x[-=~^+$]*$/) next	if (decode_action($0) !~ /^[xX][-!=~^+$]*$/) next	FAIL: --check-config must stay silent without an active literal override (boot-exclusion)
config-audit-exclusion-age	if (rule_age(f[6]) != "") next	if (0) next	FAIL: --check-config must stay silent without an active literal override (aged-exclusion)
config-audit-literal-exclusion	if (excluded != "") keeps[excluded] = 1	keeps[excluded] = 1	FAIL: --check-config must stay silent without an active literal override (glob-exclusion)
config-audit-no-boot-lookup	else if (strict == 1 && spec == "%b") {	else if (strict && spec == "%b") {	FAIL: --check-config must stay silent without an active literal override (boot-specifier)
config-audit-specifier-stderr	cmd = strict == 2 ? "systemd-path temporary 2>/dev/null" : "systemd-path temporary"	cmd = "systemd-path temporary"	FAIL: --check-config must stay silent if the audit cannot resolve an exclusion specifier
config-audit-unresolved-specifier	if (strict == 2) { tmpdir = ""; return "" }	if (0) { tmpdir = ""; return "" }	FAIL: --check-config must stay silent if the audit cannot resolve an exclusion specifier
config-audit-advisory-status	"$scratch/rules-raw" "$scratch/rules" || :	"$scratch/rules-raw" "$scratch/rules" || exit 1	FAIL: --check-config must preserve successful validation if the advisory audit fails
json-partial-protection-walk	1) partial_walk_json=true ;;	1) partial_walk_json=false ;;	FAIL: JSON run record must report partial_protection_walk true like the metrics gauge (walk-tolerated)
expired-markers-metric	if [ "$expired_markers_sorted" = 1 ] &&	if true &&	FAIL: real run must publish tmpcleaner_expired_markers NaN, warn once and exit 0 when sorting expired markers fails after partial output
check-config-status73-notice	if (pri % 8 > 3) next	if (0) next	FAIL: --check-config must accept status 73 with only non-error <stdin>:N: notices and permission denials
check-config-status73-error	/<stdin>:[0-9]+:/ { parse_error = 1; exit 1 }	0 { parse_error = 1; exit 1 }	FAIL: --check-config must reject status 73 with an error <stdin>:N: diagnostic and name the rule
scan-duration-metric	if [ -n "${TMPCLEANER_MAX_SCAN_AGE:-}" ] || [ -n "${TMPCLEANER_METRICS:-}" ]; then	if [ -n "${TMPCLEANER_MAX_SCAN_AGE:-}" ]; then	FAIL: scan duration must measure scan and snapshot time independently of backend delay
expired-markers-export	if [ "$expired_markers_sorted" != 1 ]; then	if false; then	FAIL: --print-expired-markers0 must stage sorting, keep stdout empty, and exit 1 on sort failure
conf-d-missing-refusal	if [ -n "${TMPCLEANER_CONF_D:-}" ] || [ -e "$conf_d" ] || [ -L "$conf_d" ]; then	if [ -e "$conf_d" ] || [ -L "$conf_d" ]; then	missing.conf.d): rc 0, want 1
metrics-counter-counts-gate	if (ENVIRON["COUNTS_AVAILABLE"] == "true") {	if (1) {	FAIL: backend failure with unavailable counts must preserve cumulative removal counters
drop-in-duplicate-name	if [ -n "$dup_dropin_name" ]; then	if false; then	FAIL: --check-config must reject duplicate --drop-in names with exit 2
drop-in-sort-order	for (i = 1; i <= n; i++) emit_path(slots[ordered[i]])	for (i = n; i >= 1; i--) emit_path(slots[ordered[i]])	FAIL: --check-config --drop-in=NAME=FILE must merge in C-locale byte order
drop-in-replace-slot	read_pairs(ENVIRON["DROPINS_NAMED"])	read_pairs(ENVIRON["DROPINS_NAMED"]); read_pairs(ENVIRON["DROPINS_DIR"])	FAIL: --check-config --drop-in=NAME=FILE must replace an existing drop-in at its slot
drop-in-mode-guard	validate_mode_args '--prefix --dry-run --exclude --exclude-from0=- standalone' "$@"	validate_mode_args '--prefix --dry-run --exclude --exclude-from0=- --drop-in standalone' "$@"	rc 0, want 2 and 'unsupported argument: --drop-in=
env-file-allowlist	if (!(key in allowed)) {	if (0) {	want 1 and 'unsupported variable: PATH'
env-file-repeat	if [ "$env_file_count" -gt 1 ]; then	if false; then	want 2 and '--env-file may only be specified once'
env-file-caller-precedence	eval "[ -n \"\${$env_key+x}\" ] || { $env_key=\${env_line#*=}; export $env_key; }"	eval "$env_key=\${env_line#*=}; export $env_key"	from-env.conf): rc 1, want 1 and 'cannot read 
env-file-preview-recompute	previewing=1 dry_run_mode=--dry-run	dry_run_mode=--dry-run	FAIL: TMPCLEANER_PREVIEW=1 from --env-file must preview without removing files or writing metrics
env-file-nul-refusal	if (index(line, "\0")) {	if (0) {	FAIL: --env-file must reject raw NUL bytes
age-override-finite-guard	if (finite_timespan(substr(age, RLENGTH + 1))) {	if (1) {	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
age-override-overflow-guard	if (total >= 9e18) return 0	if (0) return 0	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
metrics-lock-symlink	{ mkdir -m 0700 -- "$mlock" 2>/dev/null || [ -d "$mlock" ]; } && [ ! -L "$mlock" ] &&	{ mkdir -m 0700 -- "$mlock" 2>/dev/null || [ -d "$mlock" ]; } &&	FAIL: symlinked .lck must be rejected before stat or flock without altering the link
metrics-lock-owner	[ "$(stat -c %u -- "$mlock" 2>/dev/null)" = "$(id -u)" ] &&	[ -n "$(stat -c %u -- "$mlock" 2>/dev/null)" ] &&	FAIL: foreign-owned .lck must be rejected after stat ownership check without calling flock
metrics-staged-excl	 conv=excl status=none	 status=none	FAIL: a link put into the metrics directory during a run must not lead it to another file (dd)
metrics-staged-mode	umask 022	:	FAIL: the metrics file must have mode 0644 (umask 000)
metrics-dir-physical	cd -P -- "${mdir:-/}"	cd -- "${mdir:-/}"	FAIL: metrics must be written to a path with .. after a link
metrics-prior-symlink	if [ ! -L "$TMPCLEANER_METRICS" ] && [ -f "$TMPCLEANER_METRICS" ]; then	if [ -f "$TMPCLEANER_METRICS" ]; then	FAIL: metrics symlink must be replaced without inheriting prior counters or modifying target
metrics-counter-failure-gate	if (ENVIRON["EXIT_STATUS"] != "0" && fc != "") fail[fc] += 1	if (0 && ENVIRON["EXIT_STATUS"] != "0" && fc != "") fail[fc] += 1	FAIL: failed runs must increment only their failure category and preserve cumulative removal totals
metrics-dir-target-refusal	if [ ! -d "$TMPCLEANER_METRICS" ] &&	if true &&	FAIL: directory metrics targets must warn once, preserve status/structure and leave no temporary files
metrics-uint-overflow-guard	if (v < 0 || v >= 1e300 || sprintf("%.0f", v) !~ /^[0-9]+$/) return 0	if (v < 0 || sprintf("%.0f", v) !~ /^[0-9]+$/) return 0	FAIL: overflowing all-digit prior counters must reset cleanly to 0
metrics-last-success-uint-guard	if (!seen["last_success"]++) last_success = uint($2)	if (!seen["last_success"]++) last_success = $2	FAIL: overflowing all-digit prior last_success must reset cleanly to 0
metrics-runs-first-wins	if (!seen["runs"]++) runs = uint($2)	runs = uint($2)	FAIL: duplicate prior metric lines must honor the first occurrence
env-file-preview-json	elif [ "$cleanup_run" = 1 ] && { [ -n "$has_dry_run" ] || [ "${TMPCLEANER_PREVIEW:-}" = 1 ]; }; then	elif false; then	FAIL: the JSON preview record must report pressure_active true (95%|true|1)
env-file-preview-cleanup-gate	elif [ "$cleanup_run" = 1 ] && { [ -n "$has_dry_run" ] || [ "${TMPCLEANER_PREVIEW:-}" = 1 ]; }; then	elif [ -n "$has_dry_run" ] || [ "${TMPCLEANER_PREVIEW:-}" = 1 ]; then	FAIL: failing --env-file on --check-config must not emit JSON even with TMPCLEANER_PREVIEW=1
rule-age-infinity-unset	|| infinite_age(age)) ? "" : age	) ? "" : age	FAIL: explicit infinity-aged X under abcmBCM:12h must refuse before walking on systemd 261
rule-age-infinity-selector	return age ~ /^~?([abcmABCM]+:)?[ \t]*infinity[ \t]*$/	return age ~ /^infinity$/	FAIL: explicit mM:infinity-aged X under abcmBCM:12h must refuse before walking on systemd 261
owner-state-infinity-unaged	&& f[6] != "-" && !infinite_age(f[6])) ? 1 : 0)	&& f[6] != "-") ? 1 : 0)	FAIL: first-wins unaged strict-ancestor duplicate d (infinity) must allow narrowing X glob
drop-in-escape-backslash	gsub(/\\/, "\\\\&", p)	gsub(/\\/, "&", p)	FAIL: --check-config --drop-in must round-trip staged paths containing backslashes and octal digits
drop-in-escape-newline	gsub(/\n/, "\\n", p)	gsub(/\n/, "&", p)	FAIL: --check-config --drop-in must round-trip staged paths containing embedded newlines
scratch-probe-write	{ head -c "$2" /dev/zero > "$scratch/.probe"; } 2>/dev/null	:	FAIL: unwritable RUNTIME_DIRECTORY and /dev/shm scratch must clean up both dirs and exit 1
probe-rules-status73-filter	{ [ "$probe_allow_73" = 1 ] && [ "$probe_status" -eq 73 ] && probe_without_parse_errors "$scratch/probe-errors"; }; then	{ [ "$probe_allow_73" = 1 ] && [ "$probe_status" -eq 73 ]; }; then	FAIL: systemd 255 exclusion probe must reject status 73 with an error <stdin>:N: diagnostic (prefixed)
check-expired-markers-lookup	LC_ALL=C grep -Fzxq -- "$mdir/.tmpcleaner-keep" "$scratch/expired-markers" || expired_rc=$?	{ [ ! -s "$scratch/nested-mounts" ] || ! grep -Fzxq -- "$mdir/.tmpcleaner-keep" "$scratch/nested-mounts"; } && [ ! -L "$mdir" ] && [ ! -L "$mdir/.tmpcleaner-keep" ] && [ -f "$mdir/.tmpcleaner-keep" ] && ! grep -Fzxq -- "$mdir" "$scratch/markers" || expired_rc=$?	FAIL: --check must report an expired marker from the marker walk without sorting expired-markers or re-statting /tmp
mountinfo-tab-refusal	if (index(line, "\t") || mount[1] !~ /^[0-9]+$/	if (0 || mount[1] !~ /^[0-9]+$/	FAIL: a raw tab in mountinfo must fail closed
mountinfo-escape-refusal	if (index(encoded, "\\")) refuse("invalid mountinfo path")	if (0) refuse("invalid mountinfo path")	FAIL: mountinfo failure must stop real before cleanup
dir-atime-selector	if (!match(age, /^([^:]*):/, selector) || selector[1] ~ /[A\\]/ || selector[1] !~ /[BCM]/) {	if (0) {	FAIL: directory-atime selector 12h must refuse before walking (real)
dir-atime-inherit-262	if [ "$dir_atime" = inherit ] && [ "$tmpfiles_version" -ge 262 ]; then	if [ "$dir_atime" = inherit ] && [ "$tmpfiles_version" -ge 261 ]; then	FAIL: unaged X under abcmBCM:12h must refuse before walking on systemd 261 (real)
config-check-atime-walk	prepare_walk "$scratch/rules-raw" 2>/dev/null || atime_walk=''	:	FAIL: --check-config must protect directory access times before it lists a wildcard
config-check-atime-fallback	2>/dev/null || atime_walk=''	2>/dev/null || config_check_failed	FAIL: --check-config must stay valid and silent where it cannot protect directory access times
closed-working-directory	[ -x . ] || case $conf in /*) case $conf_d in /*) cd / ;; esac ;; esac	:	FAIL: --print-rules must work from a working directory that the caller may not enter
closed-directory-relative-name	conf=${TMPCLEANER_CONF:-/etc/tmpcleaner/tmpcleaner.conf}	[ -x . ] || cd /; conf=${TMPCLEANER_CONF:-/etc/tmpcleaner/tmpcleaner.conf}	FAIL: TMPCLEANER_CONF must not be looked up below / from a closed working directory
atime-ready-marker	[ -s "$ready" ] || exit 125	:	FAIL: genuine atime-walk failure (unshare-noop) must abort before protection walks
atime-ready-per-invocation	ready=${0%/*}/atime-ready.$$	ready=${0%/*}/atime-ready	FAIL: recursive multi-level X glob under A:1h must succeed for --print-rules
suggest-info-refused-gate	if (priority[1] % 8 != 6) {	if (!($0 in forged)) record_refused($0); if (priority[1] % 8 != 6) {	FAIL: info-priority preview lines must never suppress direct r/R warnings
suggest-direct-r-guard	if (key in direct) {	if (0) {	FAIL: info-priority preview lines must never suppress direct r/R warnings
suggest-refused-root-filter	if (refused_root(root)) continue	if (0) continue	FAIL: --suggest-exclusions must not group entries under a refused aliased d root
check-omit-ancestor-x	if (!((n in ancestor_x) && decode_action($0) ~ /^X/)) next	next	FAIL: --check must attribute child x rule under standalone X (overlap)
check-active-cleanup-unaged	if (!(6 in f) || rule_age(f[6]) == "") next	if (0) next	FAIL: --check must preserve recorded ancestor X rules without re-probing them as drivers
check-glob-fnm-period	for (i = 1; i <= n; i++) if (substr(t[i], 1, 1) == "." && substr(g[i], 1, 1) != ".") return 0	for (i = 1; i <= n; i++) if (0) return 0	FAIL: --check must honour FNM_PERIOD for a leading dot component without probing wildcard globs
check-glob-descending-range	if (substr(set, k + 1, 1) == "-" && substr(set, k, 1) ~ /[0-9]/ && substr(set, k, 1) > substr(set, k + 2, 1)) kept = set	if (0) kept = set	FAIL: --check must skip unsupported bracket sets and give the generic reason without awk errors
check-keep-rule-x-ancestor	if (type ~ /^X/ && p != target) {	if (0 && type ~ /^X/ && p != target) {	FAIL: --check must attribute child x rule under standalone X
check-x-ancestor-record	print i > ENVIRON["ANCESTOR_X"]	0	FAIL: --check must preserve recorded ancestor X rules without re-probing them as drivers
check-nested-mount-precedence	'tmpcleaner: kept by an explicit --exclude-from0 entry') ;;	'tmpcleaner: kept by an explicit --exclude-from0 entry'|[0-9]*|desc-excluded*) ;;	FAIL: --check must keep nested_root precedence over configuration rules
check-desc-excluded-counterfactual	desc-excluded*)	desc-excluded-disabled*)	FAIL: --check must not blame an earlier-sorted existing descendant --exclude-prefix when a young entry keeps the directory
check-config-skip-df	{ [ "${1:-}" = --check-config ] || [ "${1:-}" = --print-missing-exclusions ]; }; then	{ [ "${1:-}" = --print-missing-exclusions ]; }; then	FAIL: --check-config must accept a valid configuration with drop-ins silently and without scans (pressure)
pressure-block-dash-zero	[ "$block_use" != - ] || block_use=0	:	FAIL: '-' blocks and '-' inodes should count as 0 and keep the configured age
pressure-inode-precedence	[ "$inode_use" -le "$usage" ] || usage=$inode_use	:	FAIL: pressure mode should switch to 30m for df line ' 50%   95%'
pressure-threshold-ge	if [ "$usage" -ge "$TMPCLEANER_FULL_PERCENT" ]; then	if [ "$usage" -gt "$TMPCLEANER_FULL_PERCENT" ]; then	FAIL: pressure mode should switch to 30m for df line ' 90%     -'
check-visibility-strict-refusal	if (ENVIRON["TMPCLEANER_REQUIRE_COMPLETE_SCAN"] == "1") failed = 1	if (0 && ENVIRON["TMPCLEANER_REQUIRE_COMPLETE_SCAN"] == "1") failed = 1	FAIL: strict partial-walk cleanup must remove nothing and never invoke cleanup
check-visibility-partial-report	print ENVIRON["WARN_TAG"] "tmpcleaner: incomplete visibility into live processes (" reason ")" > "/dev/stderr"	print "" > "/dev/stderr"	FAIL: a denied live worker must report partial visibility (fd-denied, complete=1)
process-view-pid1-probe	if ((getline line < file) <= 0) {	if (0) {	FAIL: --check must judge the process view (hidepid=ptraceable, complete=
process-view-pid1-denied	if ((getline line < file) <= 0) {	if ((getline line < file) <= 0 && vanished(ERRNO)) {	FAIL: --check must judge the process view (hidepid=ptraceable, complete=
process-view-own-status	if ((getline self < "/proc/self/status") <= 0) failed = 1	getline self < "/proc/self/status"	FAIL: --check must judge the process view (own status unreadable, complete=
process-view-alone	&& alone()) {	&& 0) {	FAIL: --check must judge the process view (wrapper as PID 1, complete=
process-view-alone-without-pid1	if (!(1 in parent)) return 0	if (0) return 0	FAIL: --check must judge the process view (hidepid=ptraceable, complete=
process-view-pid1-refusal	if (run == 1) failed = 1	if (0) failed = 1	FAIL: --check must judge the process view (run as PID 1, complete=
process-view-stale-parent	if (got > 0 && match(info, 	if (match(info, 	FAIL: --check must judge the process view (run as PID 1, complete=
process-view-denied-parent	parent[pid] = 0	0	FAIL: --check must judge the process view (run as PID 1 beside a denied process, complete=
process-view-outer-proc	if (self ~ /\nNSpid:[ \t]+[0-9]+\n/ && alone()) {	if (alone()) {	FAIL: --check must judge the process view (PID namespace on the outer /proc, complete=
process-view-hidepid	if (hidepid != "" && self !~ /\nCapEff:[ \t]+[0-9a-f]*[89a-f][0-9a-f]{4}\n/) {	if (0) {	FAIL: --check must judge the process view (PID 1 without CAP_SYS_PTRACE, hidepid=
process-view-capability	 && self !~ /\nCapEff:[ \t]+[0-9a-f]*[89a-f][0-9a-f]{4}\n/) {	) {	FAIL: --check must judge the process view (all capabilities, hidepid=
socket-relative-fallback	} else keep_sockets = 1	} else keep_sockets = 0	FAIL: cannot reach the relative listener at 
socket-at-basename	ambiguous_basename[path] = 1	path = ""	FAIL: cannot reach the relative listener at 
socket-at-prefix-guard	if (name[k] ~ /^@/) {	if (0) {	FAIL: the next run should remove the closed listener at 
socket-moved-fallback	if (lost[k] && name[k] ~ /\/tmp\//) keep_sockets = 1	if (lost[k] && name[k] ~ /\/tmp\//) keep_sockets += 0	FAIL: cannot reach the moved listener at 
socket-moved-proc-name	/^\/proc\/|\/tmp\//) lost[k] = 1	/\/tmp\//) lost[k] = 1	FAIL: cannot reach the moved listener at 
socket-moved-proc-basename	else keep_basename(name[k])	else k = k	FAIL: cannot reach the moved listener at 
socket-moved-proc-scope	if (lost[k] && name[k] ~ /\/tmp\//) keep_sockets = 1	if (1) keep_sockets = 1	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-moved-name-scope	name[k] ~ /^\/proc\/|\/tmp\//) lost[k] = 1	name[k] ~ /^\//) lost[k] = 1	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-moved-unheld	if (real && !connected[k] && name[k]	if (!connected[k] && name[k]	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-moved-connected	if (real && !connected[k] && name[k]	if (real && name[k]	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-moved-seqpacket	connected[n] = fields[5] ~ /^000[15]$/	connected[n] = fields[5] ~ /^0001$/	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-moved-datagram	connected[n] = fields[5] ~ /^000[15]$/ && fields[6] == "03"	connected[n] = fields[6] == "03"	FAIL: cannot reach the moved datagram socket after cleanup
socket-moved-found	if (sock_outcome[path] == "ok") delete lost[k]	if (0) delete lost[k]	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-denied-kept	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	if (0 && sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	FAIL: a listener in flight must count as in use and has no holder to name (denied)
socket-denied-any-name	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k] && name[k] ~ /\/tmp\//) lost[k] = (inode[k] in holders)	FAIL: a held name that cannot be looked up must keep a socket with its last component
socket-denied-connected	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	if (sock_outcome[chk_path[i]] == "denied" && !(k in found)) lost[k] = (inode[k] in holders)	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-denied-unheld	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k] && (inode[k] in holders)) lost[k] = (inode[k] in holders)	FAIL: a listener in flight must count as in use and has no holder to name (denied)
socket-denied-unheld-scope	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = 1	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-denied-other-file	want(sock_inode[path], group_pid(chk_task[i])); found[k] = 1 }	want(sock_inode[path], group_pid(chk_task[i])) }; if (sock_outcome[path] == "ok") found[k] = 1	FAIL: another file under a held name that cannot be looked up must not settle it
socket-denied-other-view	if (sock_outcome[chk_path[i]] == "denied" && !(k in found) && !connected[k]) lost[k] = (inode[k] in holders)	if (sock_outcome[chk_path[i]] == "denied" && !connected[k]) lost[k] = (inode[k] in holders)	FAIL: a stale socket should go unless a live one can have moved in /tmp
socket-unheld-holder	chk_path[nchecks] = path	chk_path[nchecks] = path; real = 1	FAIL: a listener in flight must count as in use and has no holder to name (found)
socket-moved-found-one	if (sock_outcome[path] == "ok") delete lost[k]	if (sock_outcome[path] == "ok") delete lost	FAIL: cannot reach the moved listener at 
socket-unlisted-scm-fds	if (unix_fdinfo(inode) == 1) return 0	if (0) return 0	FAIL: an open AF_INET socket alongside a listed AF_UNIX socket should allow removing the stale socket
zombie-leader-worker-count	threads[1] <= workers[pid] + 1	threads[1] <= workers[pid] + 2	FAIL: an exited leader with uninspectable workers must report partial visibility (complete=1)
zombie-leader-marked	&& !workers_seen(info, pid)) unreadable["/proc/" pid] = 1	&& 0) unreadable["/proc/" pid] = 1	FAIL: an exited leader with uninspectable workers must report partial visibility (complete=1)
ending-worker-counted	if ((getline line < file) > 0) workers[parts[3]]++	if (0) workers[parts[3]]++	FAIL: strict check must tolerate an unreadable zombie task (leader-ending)
gone-worker-not-counted	if ((getline line < file) > 0) workers[parts[3]]++	workers[parts[3]]++	FAIL: multi-threaded zombie leader check must report partial visibility (complete=1)
exited-leader-not-counted	if (parts[5] == parts[3]) continue	if (0) continue	FAIL: multi-threaded zombie leader check must report partial visibility (complete=1)
process-walk-repeat	[ "$walk_status" -gt 128 ] || break	break	FAIL: a run must repeat an aborted process walk a few times unless it is stopped (once: exit 1, 1 walks)
process-walk-signal-message	report_backend_signal "$walk_status" "find /proc"	:	FAIL: only a repeated or refused process walk may be reported, and a stopped run needs its record (always)
process-walk-trace	> "$scratch/proc-inodes" 2> /dev/null	> "$scratch/proc-inodes" 2>> "$scratch/proc-errors"	FAIL: a run must repeat an aborted process walk a few times unless it is stopped (traced: exit 1, 1 walks)
process-walk-signal-refusal	{ [ "$walk_status" -eq 1 ] && grep -qv '^ERROR: ld\.so: ' "$scratch/proc-errors"; }	[ -s "$scratch/proc-errors" ]	FAIL: a run must repeat an aborted process walk a few times unless it is stopped (denied: exit 0, 5 walks)
process-walk-refusal	{ [ "$walk_status" -eq 1 ] && grep -qv '^ERROR: ld\.so: ' "$scratch/proc-errors"; } || return 1	{ [ "$walk_status" -eq 1 ] && grep -qv '^ERROR: ld\.so: ' "$scratch/proc-errors"; } || :	FAIL: only a repeated or refused process walk may be reported, and a stopped run needs its record (silent)
process-walk-silent-preload	{ [ "$walk_status" -eq 1 ] && grep -qv '^ERROR: ld\.so: ' "$scratch/proc-errors"; }	{ [ "$walk_status" -eq 1 ] && [ -s "$scratch/proc-errors" ]; }	FAIL: a missing preload library must change no answer (FIND_SHIM_PROC_STATUS=1:
proc-batch-silent-preload	grep -qv "^ERROR: ld\.so: " "$errors"	[ -s "$errors" ]	FAIL: a missing preload library must change no answer (STAT_SHIM_FAIL=silent:
preload-line-scan	else if (line !~ /^ERROR: ld\.so: /) failed = 1	else failed = 1	FAIL: a missing preload library must change no answer (--check:
preload-line-verify	if (line ~ /^ERROR: ld\.so: /) continue	if (0) continue	FAIL: a missing preload library must change no answer (--check:
preload-line-path-kind	if (line !~ /^ERROR: ld\.so: / && ++lines == 1) out = line	if (++lines == 1) out = line	FAIL: a missing preload library must change no answer (--check:
preload-line-partial-preview	/^ERROR: ld\.so: / { next }	0 { next }	FAIL: --check must judge only paths unaffected by a partial preview (loader)
scan-exhausted	if (exhausted(line)) { failed = 1; continue }	if (0) { failed = 1; continue }	FAIL: a scan without descriptors or memory must stop the run (Too many open files)
scan-exhausted-system	reason ~ /(^|: )(Too many open files( in system)?|Cannot allocate memory)$/	reason ~ /(^|: )(Too many open files|Cannot allocate memory)$/	FAIL: a scan without descriptors or memory must stop the run (Too many open files in system)
scan-exhausted-memory	reason ~ /(^|: )(Too many open files( in system)?|Cannot allocate memory)$/	reason ~ /(^|: )(Too many open files( in system)?)$/	FAIL: a scan without descriptors or memory must stop the run (Cannot allocate memory)
read-error-exhausted	if (result < 0 && exhausted(ERRNO)) failed = 1	if (0) failed = 1	FAIL: a /proc file that cannot be read for want of descriptors must stop the run
foreign-target	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*: Permission denied$/ && inspectable(task))	(0)	FAIL: a target that only its owner may look at must not count as partial visibility (complete=1)
foreign-target-links	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*: Permission denied$/ && inspectable(task))	(line ~ /^([^:]+\/)?stat: .*: Permission denied$/ && inspectable(task))	FAIL: a denied live worker must report partial visibility (fd-denied, complete=1)
foreign-target-tool	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*: Permission denied$/ && inspectable(task))	(rootlink[task] != "" && line ~ /^([^:]+\/)?(stat|find): .*: Permission denied$/ && inspectable(task))	FAIL: a denied live worker must report partial visibility (fds-denied, complete=1)
foreign-target-reason	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*: Permission denied$/ && inspectable(task))	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*/ && inspectable(task))	FAIL: a descriptor that cannot be read for another reason than a denial must report partial visibility
foreign-target-lost	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*: Permission denied$/ && inspectable(task))	(rootlink[task] != "" && line ~ /^([^:]+\/)?stat: .*: Permission denied$/)	FAIL: a task that can no longer be inspected must report partial visibility
foreign-root-counted	if (match(line, /\/proc\/[0-9]+\/task\/[0-9]+\/root/))	if (line !~ /denied$/ && match(line, /\/proc\/[0-9]+\/task\/[0-9]+\/root/))	FAIL: strict check must tolerate an unreadable zombie task (leader-foreign)
tmpdir-lexical-scope	if (depth > 1 && components[1] == "tmp") {	if (1) {	FAIL: lexical-scope TMPDIR guard must reject /tmp root and /tmp escape candidates
env-file-control-refusal	if (line ~ /[\001-\010\012-\037\177]/) {	if (0) {	FAIL: --env-file must reject control bytes fail-closed (esc-comment)
env-file-double-quote-syntax	if (val ~ /[\\\044\140\t]/) {	if (0) {	FAIL: --env-file must reject malformed or shell-syntax line without executing it (TMPCLEANER_CONF="$HOME/a.conf")
env-file-unquoted-syntax	if (raw ~ /[ \t"\047\\\044\140;&|<>()#]/) {	if (0) {	FAIL: --env-file must reject malformed or shell-syntax line without executing it (TMPCLEANER_CONF=$HOME/a.conf)
exclude-outside-tmp-refusal	*) printf '%stmpcleaner: %s must be under /tmp: %s\n' "$err_tag" "$1" "$excl_shown" >&2; exit "$errstatus" ;;	*) ;;	FAIL: --print-rules --exclude-prefix=/var/x should be rejected with exit 1 before cleaning
from0-batched-outside-tmp	if (excl != "/tmp" && substr(excl, 1, 5) != "/tmp/") {	if (0) {	FAIL: --print-rules --exclude-from0 (outside) should be rejected with exit 1 before cleaning
list-escape-backslash	escapes[sprintf("%c", 92)] = "\\x5c"	escapes[sprintf("%c", 92)] = "\\"	FAIL: listing should log every removed path once with newlines and backslashes escaped
real-counts-walk-gate	if [ -z "$walk_failure" ]; then	if true; then	FAIL: incomplete snapshots must publish zero removal metrics with counts unavailable (after:0)
real-counts-backend-gate	metric_files=$files metric_directories=$directories metric_bytes=$bytes	[ "$backend_status" -ne 0 ] || metric_files=$files metric_directories=$directories metric_bytes=$bytes	FAIL: a backend failure after complete walks must publish the observed removal gauges with unavailable counts
status-config-invalid-exit	status_exit=1 ;;	;;	FAIL: --status must exit 1 and still report the units for an invalid configuration
status-line-mask	printf '%s: %s\n' "$1" "$(mask_controls "$2")"	printf '%s: %s\n' "$1" "$2"	FAIL: --status must report the schedule, a rehearsal and a shadowed command, mask control bytes
status-arg-refusal	validate_mode_args '--json --require-ready --max-run-age' "$@"	validate_mode_args '--json --require-ready --max-run-age --exclude' "$@"	rc 0, want 2 and 'unsupported argument: --exclude-prefix=/tmp/tmpcleaner-check-package'
status-json-requires-status	if [ -n "$has_json" ] && [ -z "$status_json" ]; then	if false; then	rc 2, want 2 and 'tmpcleaner: --json requires --status'
status-json-allow	validate_mode_args '--json --require-ready --max-run-age' "$@"	validate_mode_args '--require-ready --max-run-age' "$@"	FAIL: --status --json must emit one fixed-schema readiness record with exit 0
status-ready-requires-status	if [ -n "$require_ready" ] && [ "${1:-}" != --status ]; then	if false; then	rc 2, want 2 and 'tmpcleaner: --require-ready requires --status'
status-ready-allow	validate_mode_args '--json --require-ready --max-run-age' "$@"	validate_mode_args '--json --max-run-age' "$@"	FAIL: --status --require-ready must exit 0 and preserve the report (live, prose)
status-ready-config	[ "$status_config" != valid ] || [ "$status_systemd" != 1 ]	[ "$status_systemd" != 1 ]	FAIL: --status --require-ready must exit 1 and preserve the report (unchecked-config, prose)
status-ready-systemd	[ "$status_config" != valid ] || [ "$status_systemd" != 1 ]	[ "$status_config" != valid ]	FAIL: --status --require-ready must exit 1 and preserve the report (no-systemd, prose)
status-ready-timer-load	[ "$unit_load" != loaded ] || [ -n "$status_hint" ]	[ -n "$status_hint" ]	FAIL: --status --require-ready must exit 1 and preserve the report (masked-timer, prose)
status-ready-timer-hint	[ "$unit_load" != loaded ] || [ -n "$status_hint" ]	[ "$unit_load" != loaded ]	FAIL: --status --require-ready must exit 1 and preserve the report (timer-hint, prose)
status-ready-schedule	[ -z "$require_ready" ] || [ "$unit_sub" = running ] || status_exit=1	:	FAIL: --status --require-ready must exit 1 and preserve the report (unscheduled-timer, prose)
status-ready-service-exited	[ -z "$status_timer_idle" ] || [ "$unit_sub" != exited ] || status_exit=1	:	FAIL: --status --require-ready must exit 1 and preserve the report (remaining-service, prose)
status-ready-timer-running	[ "$unit_sub" = running ] || status_exit=1	status_exit=1	FAIL: --status --require-ready must exit 0 and preserve the report (running-timer, prose)
status-ready-service-load	[ -z "$require_ready" ] || exit 1	:	FAIL: --status --require-ready must exit 1 and preserve the report (masked-service, prose)
status-ready-rehearsal	[ "$status_rehearsal" != off ] || [ "$status_warned" = 1 ]	[ "$status_warned" = 1 ]	FAIL: --status --require-ready must exit 1 and preserve the report (rehearsal-on, prose)
status-ready-warnings	[ "$status_rehearsal" != off ] || [ "$status_warned" = 1 ]	[ "$status_rehearsal" != off ]	FAIL: --status --require-ready must exit 1 and preserve the report (status-warning, prose)
status-ready-warning-line	[ "$1" != warning ] || status_warned=1	:	FAIL: --status --require-ready must exit 1 and preserve the report (wrong-target, prose)
status-ready-child-warnings	status_warning($0) { found = 1; exit }	0 { found = 1; exit }	FAIL: --status --require-ready must exit 1 and preserve the report (child-warning, prose)
status-ready-spool	if [ -z "$status_json$require_ready" ]; then	if [ -z "$status_json" ]; then	FAIL: --status --require-ready must exit 1 and preserve the report (child-warning, prose)
status-ready-journal-priority	if [ -n "$status_json$require_ready" ]; then	if [ -n "$status_json" ]; then	FAIL: --status --require-ready must exit 1 and preserve the report (journal-warning, prose)
status-json-child-priority	if [ -n "$status_json$require_ready" ]; then	if [ -n "$require_ready" ]; then	FAIL: --status --json must collect a child warning by its priority and keep its stderr line (untagged)
status-child-warning-text	{ return line ~ /^<4>tmpcleaner: / }	{ return line ~ /^<4>tmpcleaner: (warning: |pressure mode needs both )/ }	FAIL: --status --require-ready must exit 1 and preserve the report (unlisted-warning, prose)
status-child-relay-strip	sed 's/^<[34]>tmpcleaner: /tmpcleaner: /' "$scratch/status-diagnostics"	cat -- "$scratch/status-diagnostics"	FAIL: --status --require-ready must exit 1 and preserve the report (child-warning, prose)
status-child-relay-strip-errors	s/^<[34]>tmpcleaner: /tmpcleaner: /	s/^<4>tmpcleaner: /tmpcleaner: /	FAIL: --status --require-ready must exit 1 and preserve the report (invalid-config, prose)
status-child-relay-journal	if [ -n "$warn_tag" ]; then	if false; then	FAIL: --status --require-ready must exit 1 and preserve the report (journal-warning, prose)
status-child-log-target	[ -n "$warn_tag" ] || [ "${SYSTEMD_LOG_TARGET:-auto}" != auto ] || export SYSTEMD_LOG_TARGET=console	:	FAIL: --status --require-ready must exit 1 and preserve the report (child-tool-stderr, prose)
status-child-spool-identity	"$scratch/status-diagnostics") || exit 1	"$scratch/status-diagnostics") || :	FAIL: --status --require-ready must exit 1 when it cannot have child warnings tagged
status-age-requires-status	if [ -n "$has_max_run_age" ] && [ "${1:-}" != --status ]; then	if false; then	rc 0, want 2 and 'tmpcleaner: --max-run-age requires --status'
status-age-allow	validate_mode_args '--json --require-ready --max-run-age' "$@"	validate_mode_args '--json --require-ready' "$@"	rc 2, want 2 and 'invalid --max-run-age: '
status-age-repeat	if [ "$max_run_age_count" -gt 1 ]; then	if false; then	FAIL: --status must reject repeated --max-run-age with exit 2 before probing
status-age-validate	if [ "$max_run_age_count" -ne 0 ]; then	if false; then	and 'invalid --max-run-age: 0'
status-age-duration	if (span !~ /^[0-9]{1,6}(s|m|min|h|d|w)?$/) exit 1	if (0) exit 1	and 'invalid --max-run-age: 1234567s'
status-age-positive	if (timespan_usec <= 0) exit 1	if (0) exit 1	and 'invalid --max-run-age: 0'
status-age-opt-in	if [ -n "$max_run_age" ]; then	if true; then	FAIL: plain --status must keep its report and three original queries (prose)
status-age-systemd	if [ "$status_systemd" = 0 ]; then	if false; then	FAIL: --status --max-run-age must exit 1 and give the expected report (no-systemd, prose)
status-age-service	elif [ "$unit_load" != loaded ]; then	elif false; then	FAIL: --status --max-run-age must exit 1 and give the expected report (masked-service, prose)
status-age-failed-result	if [ "$status_age_active" = failed ] || [ "${status_age_result:-success}" != success ]; then	if [ "$status_age_active" = failed ]; then	FAIL: --status --max-run-age must exit 1 and give the expected report (failed-run, prose)
status-age-failed-state	if [ "$status_age_active" = failed ] || [ "${status_age_result:-success}" != success ]; then	if [ "${status_age_result:-success}" != success ]; then	FAIL: --status --max-run-age must exit 1 and give the expected report (failed-state, prose)
status-age-confirm-result	elif [ "$status_age_result" != success ]; then	elif false; then	FAIL: --status --max-run-age must exit 1 and give the expected report (missing-result, prose)
status-age-running-result	elif [ "$status_age_result" != success ]; then	elif [ "$status_age_result" != success ] && [ "$status_age_active" != activating ]; then	FAIL: --status --max-run-age must exit 1 and give the expected report (running-missing-result, prose)
status-age-running	activating) status_epoch=$status_age_start	disabled) status_epoch=$status_age_start	FAIL: --status --max-run-age must exit 0 and give the expected report (running-recent, prose)
status-age-running-only	activating) status_epoch=$status_age_start	*) status_epoch=$status_age_start	FAIL: --status --max-run-age must preserve the fresh report with one extra Unix timestamp query (prose)
status-age-running-property	activating) status_epoch=$status_age_start	activating) status_epoch=$status_age_exit	FAIL: --status --max-run-age must exit 0 and give the expected report (running-recent, prose)
status-age-running-stale	else if (elapsed > ENVIRON["LIMIT"] + 0)	else if (event != "start" && elapsed > ENVIRON["LIMIT"] + 0)	FAIL: --status --max-run-age must exit 1 and give the expected report (running-old, prose)
status-age-query	if ! status_age_show=$(LC_ALL=C SYSTEMD_COLORS=0 systemctl show --property=ActiveState,Result,ExecMainStartTimestamp,ExecMainExitTimestamp --timestamp=unix -- tmpcleaner.service 2>/dev/null); then	if ! status_age_show=$(LC_ALL=C SYSTEMD_COLORS=0 systemctl show --property=ActiveState,Result,ExecMainStartTimestamp,ExecMainExitTimestamp --timestamp=unix -- tmpcleaner.service 2>/dev/null || :); then	FAIL: --status --max-run-age must exit 1 and give the expected report (failed-query, prose)
status-age-query-event	[ "$unit_active" != activating ] || status_age_event=start	:	FAIL: --status --max-run-age must exit 1 and give the expected report (running-failed-query, prose)
status-age-snapshot-state	case "$status_age_active" in	case "$unit_active" in	FAIL: --status --max-run-age must exit 0 and give the expected report (run-started-mid-report, prose)
status-age-snapshot-failed	if [ "$status_age_active" = failed ] ||	if [ "$unit_active" = failed ] ||	FAIL: --status --max-run-age must exit 1 and give the expected report (run-failed-mid-report, prose)
status-age-snapshot-parse	ActiveState=*) status_age_active=${status_age_line#*=} ;;	ActiveState=*) ;;	FAIL: --status --max-run-age must exit 0 and give the expected report (run-started-mid-report, prose)
status-age-clock-command	status_now=$(date +%s 2>/dev/null) || status_now=	status_now=$(date +%s 2>/dev/null) || :	FAIL: --status --max-run-age must exit 1 and give the expected report (failed-clock, prose)
status-age-clock-format	else if (now !~ /^[0-9]+$/)	else if (0)	FAIL: --status --max-run-age must exit 1 and give the expected report (invalid-clock, prose)
status-age-missing	if (stamp ~ /^(|ExecMain(Exit|Start)Timestamp=(|n\/a|0|@0+))$/)	if (0)	FAIL: --status --max-run-age must exit 1 and give the expected report (never-run, prose)
status-age-boot-allowance	if (event != "completion" || uptime !~ /^[0-9]+(\.[0-9]+)?$/ || uptime + 0 > ENVIRON["LIMIT"] + 0)	if (1)	FAIL: --status --max-run-age must exit 0 and give the expected report (never-run-since-boot, prose)
status-age-boot-uptime-read	read -r status_uptime _ 2>/dev/null < /proc/uptime || status_uptime=	status_uptime=	FAIL: --status --max-run-age must exit 0 and give the expected report (never-run-since-boot, prose)
status-age-boot-completion-only	if (event != "completion" || uptime !~	if (uptime !~	FAIL: --status --max-run-age must exit 1 and give the expected report (running-no-start-since-boot, prose)
status-age-boot-uptime-format	|| uptime !~ /^[0-9]+(\.[0-9]+)?$/ ||	||	FAIL: --status --max-run-age must exit 1 and give the expected report (never-run-uptime-unreadable, prose)
status-age-boot-limit	|| uptime + 0 > ENVIRON["LIMIT"] + 0)	|| 0)	FAIL: --status --max-run-age must exit 1 and give the expected report (never-run-uptime-over-limit, prose)
status-age-boot-inclusive	uptime + 0 > ENVIRON["LIMIT"] + 0)	uptime + 0 >= ENVIRON["LIMIT"] + 0)	FAIL: --status --max-run-age must exit 0 and give the expected report (never-run-uptime-at-limit, prose)
status-age-timestamp-format	else if (stamp !~ /^ExecMain(Exit|Start)Timestamp=@[0-9]+$/)	else if (0)	FAIL: --status --max-run-age must exit 1 and give the expected report (malformed-timestamp, prose)
status-age-future	if (elapsed < 0) print "the " event " timestamp is in the future"	if (0) print "the " event " timestamp is in the future"	FAIL: --status --max-run-age must exit 1 and give the expected report (future-timestamp, prose)
status-age-stale	else if (elapsed > ENVIRON["LIMIT"] + 0)	else if (0)	FAIL: --status --max-run-age must exit 1 and give the expected report (over-limit, prose)
status-age-inclusive	else if (elapsed > ENVIRON["LIMIT"] + 0)	else if (elapsed >= ENVIRON["LIMIT"] + 0)	FAIL: --status --max-run-age must exit 0 and give the expected report (exact-limit, prose)
status-age-compare-failure	|| status_age_reason="the $status_age_event timestamp could not be checked"	|| :	FAIL: --status --max-run-age must exit 1 and give the expected report (failed-comparison, prose)
status-age-warning-guard	if [ -n "$status_age_reason" ]; then	if true; then	FAIL: --status --max-run-age must preserve the fresh report with one extra Unix timestamp query (prose)
status-age-warning	status_line warning "tmpcleaner.service --max-run-age=$max_run_age check failed ($status_age_reason)"	:	FAIL: --status --max-run-age must exit 1 and give the expected report (over-limit, prose)
status-age-warning-exit	status_line warning "tmpcleaner.service --max-run-age=$max_run_age check failed ($status_age_reason)"	status_line warning "tmpcleaner.service --max-run-age=$max_run_age check failed ($status_age_reason)"; exit "$status_exit"	FAIL: --status --max-run-age must exit 1 and give the expected report (over-limit, prose)
status-json-report	if [ -n "$status_json" ] && ! write_status_json; then	if false; then	FAIL: --status --json must emit one fixed-schema readiness record with exit 0
status-version-line	status_line 'tmpcleaner version' "$VERSION"	:	FAIL: --status must report a valid configuration and a freshly installed disabled timer with exit 0
status-json-version	string(ENVIRON["STATUS_RELEASE"])	string(version)	FAIL: --status --json must emit one fixed-schema readiness record with exit 0
status-json-records-open	BEGINFILE { if (ERRNO != "") { failed = 1; exit 1 }; RS = ARGIND == 1 ? "\n" : "\0" }	BEGINFILE { RS = ARGIND == 1 ? "\n" : "\0" }	FAIL: --status --json must exit 1 with one diagnostic and no report for invalid status-records (directory)
status-json-records-terminator	ARGIND == 2 && RT != "\0" { failed = 1; exit 1 }	0 { failed = 1; exit 1 }	FAIL: --status --json must exit 1 with one diagnostic and no report for invalid status-records (truncated-value)
status-json-records-failed	if (failed || pending) exit 1	if (pending) exit 1	FAIL: --status --json must exit 1 with one diagnostic and no report for invalid status-records (truncated-key)
status-json-records-pending	if (failed || pending) exit 1	if (failed) exit 1	FAIL: --status --json must exit 1 with one diagnostic and no report for invalid status-records (unpaired)
status-json-flush	if (fflush("/dev/stdout") != 0) exit 1	exit 0	FAIL: --status --json must exit 1 with one diagnostic when stdout is full
status-json-failure-exit	[ "$exit_status" -ne 0 ] || exit_status=1	:	FAIL: --status --json must exit 1 with one diagnostic when the formatter fails
status-json-preserve-exit	[ "$exit_status" -ne 0 ] || exit_status=1	exit_status=1	FAIL: --status --json must preserve the usage exit status and diagnostic when the formatter fails
status-json-prose-guard	if [ -n "$status_json" ]; then	if [ -n "$status_json" ] || { [ -n "$env_file" ] && [ "${status_val_TMPCLEANER_SUMMARY:-}" = json ]; }; then	FAIL: --status must preserve prose when the service EnvironmentFile= sets TMPCLEANER_SUMMARY=json
status-json-warning-collection	[ "$1" != warning ] || status_record warning "$2"	:	FAIL: --status --json must collect ordered warnings and escape quotes, backslashes, control bytes and malformed UTF-8
status-json-child-warnings	records["warning", ++count["warning"]] = $0	key = ""	FAIL: --status --json must collect ordered warnings and escape quotes, backslashes, control bytes and malformed UTF-8
status-json-journal-priority	JOURNAL_STREAM=$(stat -L -c '%d:%i' "$scratch/status-diagnostics")	JOURNAL_STREAM=	FAIL: --status --json must preserve configuration diagnostics and journal priority on stderr
status-json-string-escapes	if (c in escapes) out = out escapes[c]	if (c in escapes) out = out c	FAIL: --status --json must collect ordered warnings and escape quotes, backslashes, control bytes and malformed UTF-8
status-json-invalid-utf8	} else out = out "\\ufffd"	} else out = out c	FAIL: --status --json must collect ordered warnings and escape quotes, backslashes, control bytes and malformed UTF-8
status-json-systemd-unavailable	if (systemd) {	if (systemd != "") {	FAIL: --status --json must report unavailable systemd and usage with exit 0 and null fields
status-json-last-core	[ "$unit_code" != 3 ] || status_core=1	:	FAIL: --status --json must report ExecMainCode=3 as last_run signal 11 with core_dumped true
status-json-last-core-false	status_core=0	status_core=	FAIL: --status --json must report ExecMainCode=2 as last_run signal 9 with core_dumped false
status-json-last-signal	status_record last_signal "$unit_status" last_core "$status_core" ;;	status_record last_exit "$unit_status" last_core "$status_core" ;;	FAIL: --status --json must report ExecMainCode=2 as last_run signal 9 with core_dumped false
status-json-last-signal-codes	2|3)	3)	FAIL: --status --json must report ExecMainCode=2 as last_run signal 9 with core_dumped false
status-json-last-running	status_last_state=running	status_last_state=succeeded	FAIL: --status --json must report last_run state running with exit 0 while tmpcleaner.service is activating
status-json-backend-cleanup-249	(version >= 249)),	(version >= 250)),	FAIL: --status --json must report the backend capabilities of systemd-tmpfiles 249
status-json-backend-cleanup-248	(version >= 249)),	(version >= 248)),	FAIL: --status --json must report the backend capabilities of systemd-tmpfiles 248
status-json-backend-with-sources-255	(version >= 255))	(version >= 256))	FAIL: --status --json must report the backend capabilities of systemd-tmpfiles 255
status-json-backend-with-sources-254	(version >= 255))	(version >= 254))	FAIL: --status --json must report the backend capabilities of systemd-tmpfiles 254
status-json-backend-preview-256	(version >= 256)),	(version >= 257)),	FAIL: --status --json must report the backend capabilities of systemd-tmpfiles 256
status-json-backend-preview-255	(version >= 256)),	(version >= 255)),	FAIL: --status --json must report the backend capabilities of systemd-tmpfiles 255
status-json-distribution-checked	status_record distribution_checked 1	:	FAIL: --status --json must report both the d and the e /tmp age rules in distribution_cleaner
status-json-distribution-null	if (records["distribution_checked", 1]) {	if (1) {	FAIL: --status --json must report distribution_cleaner null when --cat-config fails
status-json-distribution-separator	distribution_cleaner = distribution_cleaner (i == 1 ? "" : ",")	distribution_cleaner = distribution_cleaner (i == 1 ? "" : "")	FAIL: --status --json must report both the d and the e /tmp age rules in distribution_cleaner
status-json-config-dropin	status_record config_dropin "$status_entry"	:	FAIL: --status --json must list active *.conf drop-ins in C-locale order in config.drop_ins
status-json-service-command	status_record service_command "$exec_argv"	:	FAIL: --status --json must list every ExecStart= command in order in service.commands
status-json-rehearsal-unknown	status_record rehearsal_state unknown	:	FAIL: --status --json must report rehearsal state unknown while an unread EnvironmentFile= may set it
status-failed-run	if [ "$unit_active" = failed ] || { [ -n "$unit_result" ] && [ "$unit_result" != success ]; }; then	if false; then	FAIL: --status must report the schedule, a rehearsal and a shadowed command
status-rehearsal-env-file	if ! env_files_checked; then	if [ -n "$unit_env_files" ] && [ -z "$env_file" ]; then	FAIL: --status must keep rehearsal unknown when --env-file does not match the service EnvironmentFile=
summary-preview-real-run-guard	summary|1)	1)	FAIL: env-summary (default) must omit info lines
summary-stderr-info-filter	if (priority[1] % 8 >= 6) next	if (0) next	FAIL: dry-after (default) must omit info lines
summary-count-prefix-strip	summary_only {	0 {	FAIL: dry-after (default) must omit info lines
status-unit-env-validate	[ "$unit_load" != loaded ] || status_fill_unit_env	:	FAIL: --status must validate TMPCLEANER_* values from tmpcleaner.service Environment= and exit 1 on invalid settings
status-unit-env-precedence	eval "[ -n \"\$status_set_$status_unit_key\" ] || { status_set_$status_unit_key=x; status_val_$status_unit_key=\$status_unit_val; }"	eval "status_set_$status_unit_key=x; status_val_$status_unit_key=\$status_unit_val"	FAIL: --status must let --env-file override tmpcleaner.service Environment=
status-unit-env-cquote	} else if (c == "\"" || c == "\047") { quote = c; i++; continue }	} else if (0) { quote = c; i++; continue }	FAIL: --status must decode C-quoted TMPCLEANER_* values from service Environment= and ignore non-allowlisted variables
status-timer-shadow	warn_shadowed_unit tmpcleaner.timer	:	FAIL: --status must warn once for shadowed tmpcleaner.timer and tmpcleaner.service unit files
status-shadow-precedence	[ "$shadow_seen" = 1 ] || continue	:	FAIL: --status must honor systemd directory precedence when checking shadowed units
status-rehearsal-file-clears	elif [ -n "$env_files_read" ] && [ "$status_file_preview_set" = 1 ]; then	elif false; then	FAIL: --status must let a matched --env-file clearing TMPCLEANER_PREVIEW= override Environment=TMPCLEANER_PREVIEW=1
status-rehearsal-unmatched-clear	elif [ -n "$env_files_read" ] && [ "$status_file_preview_set" = 1 ]; then	elif [ "$status_file_preview_set" = 1 ]; then	FAIL: --status must keep Environment=TMPCLEANER_PREVIEW=1 when an unmatched --env-file clears TMPCLEANER_PREVIEW=
status-rehearsal-file-precedence	if ! env_files_checked; then	if [ "$status_unit_preview" = 1 ]; then status_line rehearsal 'on (TMPCLEANER_PREVIEW=1 in Environment=): timer runs remove nothing'; elif ! env_files_checked; then	FAIL: --status must keep rehearsal unknown when Environment= sets TMPCLEANER_PREVIEW=1 but an EnvironmentFile= is unread
status-rehearsal-preview-before-check	if ! env_files_checked; then	if [ "$status_file_preview" = 1 ] || [ "$status_file_preview" = summary ]; then status_line rehearsal "on (TMPCLEANER_PREVIEW=$status_file_preview in $env_file): timer runs remove nothing"; elif ! env_files_checked; then	FAIL: --status must keep rehearsal unknown for TMPCLEANER_PREVIEW=1 when --env-file does not match EnvironmentFile=
status-rehearsal-unmatched-preview	elif [ -n "$env_files_read" ] && [ "$status_file_preview_set" = 1 ]; then	elif { [ -n "$env_files_read" ] || [ "$status_file_preview" = 1 ] || [ "$status_file_preview" = summary ]; } && [ "$status_file_preview_set" = 1 ]; then	FAIL: --status must ignore TMPCLEANER_PREVIEW=1 in --env-file when tmpcleaner.service has no EnvironmentFile=
status-rehearsal-dry-run	if [ -n "$exec_dry_run" ] && [ -z "$exec_cleans" ]; then	if false; then	FAIL: --status --json must report --dry-run in ExecStart= as a rehearsal without a warning about a matching --env-file
status-rehearsal-dry-run-every	if [ -n "$exec_dry_run" ] && [ -z "$exec_cleans" ]; then	if [ -n "$exec_dry_run" ]; then	FAIL: --status must keep rehearsal off while an ExecStart= command runs tmpcleaner without --dry-run (second-command)
status-rehearsal-dry-run-option	[ "$exec_word" != --dry-run ] || exec_dry=$exec_run	exec_dry=$exec_run	FAIL: --status must keep rehearsal off while an ExecStart= command runs tmpcleaner without --dry-run (second-command)
status-rehearsal-dry-run-order	[ "$exec_word" != --dry-run ] || exec_dry=$exec_run	[ "$exec_word" != --dry-run ] || exec_dry=1	FAIL: --status must keep rehearsal off while an ExecStart= command runs tmpcleaner without --dry-run (other-program)
status-rehearsal-dry-run-shell	*tmpcleaner*[\;\&\|]*) exec_cleans=1 ;;	*tmpcleaner*[\;\&\|]*) ;;	FAIL: --status must keep rehearsal off while an ExecStart= command runs tmpcleaner without --dry-run (shell-and)
status-rehearsal-dry-run-program	*/tmpcleaner"$nl"*) exec_run=1 ;;	*/tmpcleaner"$nl"*) ;;	FAIL: --status must report a rehearsal when every ExecStart= command that runs tmpcleaner has --dry-run (missing-program)
status-rehearsal-dry-run-hidden	if { [ -f "$exec_word" ] && [ -x "$exec_word" ]; } || path_hidden "$exec_word"; then	if [ -f "$exec_word" ] && [ -x "$exec_word" ]; then	FAIL: --status must report a rehearsal when every ExecStart= command that runs tmpcleaner has --dry-run (hidden-argument)
status-rehearsal-dry-run-directory	if { [ -f "$exec_word" ] && [ -x "$exec_word" ]; } || path_hidden "$exec_word"; then	if [ -x "$exec_word" ] || path_hidden "$exec_word"; then	FAIL: --status must report a rehearsal when every ExecStart= command that runs tmpcleaner has --dry-run (directory-argument)
status-rehearsal-dry-run-env-file	env_files_checked || : # only for env_files_read	env_files_read=	FAIL: --status --json must report --dry-run in ExecStart= as a rehearsal without a warning about a matching --env-file
status-env-file-optional-skip	! env_file_absent "${status_env_entry%% *}" "$status_env_path" || continue	:	FAIL: --status must report rehearsal from Environment= when the only EnvironmentFile= is a missing optional file
status-env-file-optional-read	elif [ -n "$env_files_read" ] && [ "$status_file_preview_set" = 1 ]; then	elif [ -n "$unit_env_files" ] && [ "$status_file_preview_set" = 1 ]; then	FAIL: --status must not let --env-file override Environment= when the only EnvironmentFile= is a missing optional file
status-env-file-optional-flag	[ "$1" = yes ] || return 1	:	FAIL: --status must keep rehearsal unknown for a missing required EnvironmentFile=
status-env-file-optional-wildcard	''|[!/]*|*'*'*|*'?'*|*'['*|*'\'*) return 1 ;;	''|[!/]*) return 1 ;;	FAIL: --status must keep rehearsal unknown for an optional EnvironmentFile= it cannot prove missing (wildcard)
status-env-file-optional-symlink	[ ! -e "$2" ] && [ ! -L "$2" ] || return 1	[ ! -e "$2" ] || return 1	FAIL: --status must keep rehearsal unknown for an optional EnvironmentFile= it cannot prove missing (dangling)
status-env-file-unread-warning	if [ -n "$env_file" ] && [ -z "$env_files_read" ]; then	if false; then	FAIL: --status must warn once when --env-file names a file that tmpcleaner.service does not read (prose)
status-env-file-unread-read	if [ -n "$env_file" ] && [ -z "$env_files_read" ]; then	if [ -n "$env_file" ]; then	FAIL: --status must not warn about an unread --env-file (matched)
status-env-file-unread-set	if [ -n "$env_file" ] && [ -z "$env_files_read" ]; then	if [ -z "$env_files_read" ]; then	FAIL: --status must not warn about an unread --env-file (no-env-file)
status-env-file-optional-search	[ -d "$nearest_dir" ] && [ -x "$nearest_dir" ]	[ -d "$nearest_dir" ]	FAIL: --status must keep rehearsal unknown for an optional EnvironmentFile= it cannot prove missing (unsearchable)
status-private-tmp-warning	*) status_line warning "tmpcleaner.service has PrivateTmp=$unit_private_tmp; the service cleans a private /tmp instead of the real /tmp" ;;	*) ;;	FAIL: --status must warn once with exit 0 when tmpcleaner.service has PrivateTmp=
status-config-dropins-list	[ -z "$status_dropins" ] || status_line 'config drop-ins' "$status_dropins"	:	FAIL: --status must list active *.conf drop-ins in C-locale order
status-dropin-ignored-warning	status_line warning "$status_entry is ignored; only *.conf drop-ins are read"	:	FAIL: --status must list active *.conf drop-ins in C-locale order and warn on ignored
status-pending-defaults-warning	status_line warning "$status_pending exists; merge new defaults into $status_conf; review it with: $status_review"	:	FAIL: --status must warn with exit 0 when $status_conf.new exists
status-pending-review-command	into $status_conf; review it with: $status_review"	into $status_conf"	FAIL: --status --json must name the review command for each pending default copy
status-pending-review-suffix	--review-defaults=${status_pending##*.}"	--review-defaults=new"	FAIL: --status must warn with exit 0 for both $status_conf.new and $status_conf.pacnew
status-pending-review-conf	if [ "$status_conf" != /etc/tmpcleaner/tmpcleaner.conf ]; then	if false; then	FAIL: --status must warn with exit 0 when $status_conf.new exists
status-pending-review-default	if [ "$status_conf" != /etc/tmpcleaner/tmpcleaner.conf ]; then	if true; then	FAIL: --status must omit TMPCLEANER_CONF from the review command for the built-in configuration path
status-pending-review-quote	*[![:alnum:]/._-]*)	'')	FAIL: --status must quote the configuration path in the review command for the shell
status-pending-review-quote-escape	gsub(/\047/, "\047\\\047\047", word)	word = word	FAIL: --status must quote the configuration path in the review command for the shell
status-next-date	${status_next:-$unit_next_boot}	$unit_next_boot	FAIL: --status must give the date of a run planned as a time since boot (list-timers: Wed 2026-12-16 02:15:00 +03, format: --json)
status-next-date-prose	[ -z "$status_next" ] || unit_next_boot="$status_next ($unit_next_boot)"	:	FAIL: --status must give the date of a run planned as a time since boot (list-timers: Wed 2026-12-16 02:15:00 +03, format: prose)
status-next-date-none	s/^([A-Z][a-z]{2} [0-9-]+ [0-9:]+ [^ ]+) .*/\1/p	s/^([^ ]+ +[^ ]+ [^ ]+ [^ ]+) .*tmpcleaner.*/\1/p	FAIL: --status must give the date of a run planned as a time since boot (list-timers: -, format: prose)
status-next-both-clocks	unit_next=${status_next:-$unit_next}	:	FAIL: --status must give the earlier run of a timer with a calendar time and a time since boot (prose)
status-timer-start-hint	[ "$unit_active" = active ] || status_hint='; start it with: systemctl start tmpcleaner.timer'	:	FAIL: --status must suggest systemctl start tmpcleaner.timer for an enabled inactive timer
status-timer-active-no-hint	[ "$unit_active" = active ] || status_hint='; start it with: systemctl start tmpcleaner.timer'	status_hint='; start it with: systemctl start tmpcleaner.timer'	FAIL: --status must omit the timer hint for a non-enableable active timer (static)
status-timer-static-hint	enabled|enabled-runtime|static|generated|transient)	enabled|enabled-runtime|generated|transient)	FAIL: --status must suggest systemctl start tmpcleaner.timer for a non-enableable inactive timer (static)
status-timer-generated-hint	enabled|enabled-runtime|static|generated|transient)	enabled|enabled-runtime|static|transient)	FAIL: --status must suggest systemctl start tmpcleaner.timer for a non-enableable inactive timer (generated)
status-timer-transient-hint	enabled|enabled-runtime|static|generated|transient)	enabled|enabled-runtime|static|generated)	FAIL: --status must suggest systemctl start tmpcleaner.timer for a non-enableable inactive timer (transient)
status-timer-linked-hint	enabled|enabled-runtime|static|generated|transient)	enabled|enabled-runtime|linked|static|generated|transient)	FAIL: --status must suggest systemctl enable tmpcleaner.timer for an active linked timer (linked)
status-timer-linked-runtime-hint	enabled|enabled-runtime|static|generated|transient)	enabled|enabled-runtime|linked-runtime|static|generated|transient)	FAIL: --status must suggest systemctl enable tmpcleaner.timer for an active linked timer (linked-runtime)
status-timer-enable-hint	if [ "$unit_active" = active ]; then	if false; then	FAIL: --status must suggest systemctl enable tmpcleaner.timer for an active disabled timer
status-timer-enable-now-hint	if [ "$unit_active" = active ]; then	if true; then	FAIL: --status must report a valid configuration and a freshly installed disabled timer with exit 0
status-exec-missing-warning	if [ ! -f "$exec_path" ] || [ ! -x "$exec_path" ]; then	if false; then	FAIL: --status must warn with exit 0 when the service command is missing
status-exec-nonexec-warning	if [ ! -f "$exec_path" ] || [ ! -x "$exec_path" ]; then	if [ ! -f "$exec_path" ]; then	FAIL: --status must warn with exit 0 when the service command is not executable
status-exec-search	find_exec "$exec_path"	exec_program=$exec_path	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (bare-program)
status-exec-search-file	[ ! -f "$exec_program" ] || [ ! -x "$exec_program" ] || return 0	[ ! -x "$exec_program" ] || return 0	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (bare-program)
status-exec-search-executable	[ ! -f "$exec_program" ] || [ ! -x "$exec_program" ] || return 0	[ ! -f "$exec_program" ] || return 0	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (bare-program)
status-exec-search-argument	[ "$exec_word" != tmpcleaner ] || { find_exec tmpcleaner; exec_word=$exec_program; }	:	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (bare-argument)
status-exec-hidden	path_hidden "$exec_path" ||	false ||	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (hidden-program)
suggest-tmp-age-mask	own_age = masked(own_age)	own_age = own_age	FAIL: --suggest-exclusions should mask control bytes in both the age and rule fields of /tmp age warnings
summary-only-dry-run-guard	if [ -n "$summary_only" ] && { [ "$cleanup_run" != 1 ] || [ -z "$has_dry_run" ]; }; then	if false; then	FAIL: tmpcleaner --summary-only (): rc 2, want 2 and 'tmpcleaner: --summary-only requires --dry-run'
drop-in-regular-readable	if [ ! -f "$dropin_file" ] || [ ! -r "$dropin_file" ]; then	if false; then	want 1 and '--drop-in requires a readable regular file:
env-file-double-quote-malformed	if (raw !~ /^"[^"]*"$/) {	if (0) {	FAIL: --env-file must reject malformed or shell-syntax line without executing it (TMPCLEANER_AGE="unterminated)
env-file-single-quote-malformed	if (raw !~ /^\047[^\047]*\047$/) {	if (0) {	FAIL: --env-file must reject malformed or shell-syntax line without executing it (TMPCLEANER_AGE='unterminated)
env-file-single-quote-backslash	if (val ~ /[\\\t]/) {	if (val ~ /[\t]/) {	FAIL: --env-file must reject malformed or shell-syntax line without executing it (TMPCLEANER_CONF='/tmp/a\b.conf')
env-file-single-quote-tab	if (val ~ /[\\\t]/) {	if (val ~ /[\\]/) {	FAIL: --env-file must reject malformed or shell-syntax line without executing it (TMPCLEANER_CONF='/tmp/tab
status-shadow-dedup	case "$shadow_hidden" in *"$nl$resolved_path$nl"*) continue ;; esac	:	FAIL: --status must warn once for shadowed tmpcleaner.timer and tmpcleaner.service unit files
status-confd-subdir-skip	[ -f "$status_entry" ] || continue	[ -e "$status_entry" ] || continue	FAIL: --status must omit config drop-ins: and warnings when the drop-in directory holds only subdirectories
status-service-shadow	warn_shadowed_unit tmpcleaner.service	:	FAIL: --status must warn once for shadowed tmpcleaner.timer and tmpcleaner.service unit files
status-systemctl-empty	[ -s "$scratch/show-$1" ]	:	FAIL: --status --json must report systemd_available false when systemctl prints nothing
status-unit-env-utf8-nul	if (cp <= 0 || cp > 1114111 || (cp >= 55296 && cp <= 57343)) return ""	if (0 || cp > 1114111 || (cp >= 55296 && cp <= 57343)) return ""	FAIL: --status must keep invalid surrogate, out-of-range, and zero escapes literal in service Environment=
status-unit-env-utf8-range	if (cp <= 0 || cp > 1114111 || (cp >= 55296 && cp <= 57343)) return ""	if (cp <= 0 || (cp >= 55296 && cp <= 57343)) return ""	FAIL: --status must keep invalid surrogate, out-of-range, and zero escapes literal in service Environment=
status-unit-env-utf8-surrogate	if (cp <= 0 || cp > 1114111 || (cp >= 55296 && cp <= 57343)) return ""	if (cp <= 0 || cp > 1114111) return ""	FAIL: --status must keep invalid surrogate, out-of-range, and zero escapes literal in service Environment=
status-unit-env-utf8-1byte	if (cp < 128) return sprintf("%c", cp)	if (0) return sprintf("%c", cp)	FAIL: --status must decode 1-, 2-, 3-, and 4-byte UTF-8 Unicode escapes in service Environment=
status-unit-env-utf8-2byte	if (cp < 2048) return sprintf("%c%c", 192 + int(cp / 64), 128 + (cp % 64))	if (0) return sprintf("%c%c", 192 + int(cp / 64), 128 + (cp % 64))	FAIL: --status must decode 1-, 2-, 3-, and 4-byte UTF-8 Unicode escapes in service Environment=
status-unit-env-utf8-3byte	if (cp < 65536) return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + (int(cp / 64) % 64), 128 + (cp % 64))	if (0) return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + (int(cp / 64) % 64), 128 + (cp % 64))	FAIL: --status must decode 1-, 2-, 3-, and 4-byte UTF-8 Unicode escapes in service Environment=
status-unit-env-unicode-4byte	if (seq ~ /^[uU]/) {	if (seq ~ /^u/) {	FAIL: --status must decode 1-, 2-, 3-, and 4-byte UTF-8 Unicode escapes in service Environment=
status-unit-env-octal-decode	if (match(substr(s, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(s, i, 9), /^(x[[:xdigit:]]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --status must decode octal, escaped-space, unknown, and trailing-backslash escapes in service Environment=
status-unit-env-octal-range	if (match(substr(s, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(s, i, 9), /^(x[[:xdigit:]]{2}|0[0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --status must decode octal, escaped-space, unknown, and trailing-backslash escapes in service Environment=
status-unit-env-octal-base	value = strtonum(seq ~ /^[0-3]/ ? "0" seq : "0x" substr(seq, 2))	value = strtonum(seq ~ /^[0-3]/ ? seq : "0x" substr(seq, 2))	FAIL: --status must decode octal, escaped-space, unknown, and trailing-backslash escapes in service Environment=
status-unit-env-byte-nul	} else if (value > 0) {	} else if (value >= 0) {	FAIL: --status must keep invalid surrogate, out-of-range, and zero escapes literal in service Environment=
status-unit-env-escape-s	idx = index("abfnrtvs\\\"\047 ", esc)	idx = index("abfnrtvX\\\"\047 ", esc)	FAIL: --status must decode octal, escaped-space, unknown, and trailing-backslash escapes in service Environment=
status-unit-env-ctrl-escapes	idx = index("abfnrtvs\\\"\047 ", esc)	idx = index("XXXXXXXs\\\"\047 ", esc)	FAIL: --status must decode control C-escapes in service Environment= to exact config paths and mask them on stdout
status-unit-env-unknown-escape	word = word (idx ? substr("\a\b\f\n\r\t\v \\\"\047 ", idx, 1) : "\\" esc)	word = word (idx ? substr("\a\b\f\n\r\t\v \\\"\047 ", idx, 1) : esc)	FAIL: --status must decode octal, escaped-space, unknown, and trailing-backslash escapes in service Environment=
status-unit-env-trailing-bs	if (i == n) { word = word "\\"; i++; break }	if (i == n) { i++; break }	FAIL: --status must decode octal, escaped-space, unknown, and trailing-backslash escapes in service Environment=
status-unit-env-single-quote	} else if (c == "\"" || c == "\047") { quote = c; i++; continue }	} else if (c == "\"") { quote = c; i++; continue }	FAIL: --status must decode single-quoted TMPCLEANER_* assignments (including 'TMPCLEANER_AGE=6h') in service Environment=
status-result-failed-run	elif [ "$unit_active" = failed ] || { [ -n "$unit_result" ] && [ "$unit_result" != success ]; }; then	elif [ "$unit_active" = failed ]; then	FAIL: --status must report a failed last run and exit 1 when ActiveState=inactive and Result=timeout
status-unit-path-trailing-colon	*:) shadow_dirs="${SYSTEMD_UNIT_PATH}${status_default_unit_dirs}" ;;	*:) shadow_dirs=$status_default_unit_dirs ;;	FAIL: --status must warn about shadowed units when SYSTEMD_UNIT_PATH ends with a colon
with-sources-mode-guard	if [ -n "$with_sources" ] && [ "${1:-}" != --print-rules ] && [ "${1:-}" != --check ]; then	if false; then	FAIL: JOURNAL_STREAM matching stderr should prefix --with-sources error with <3> (clean)
with-reasons-mode-guard	if [ -n "$with_reasons" ] && [ "${1:-}" != --check0 ]; then	if false; then	FAIL: clean should reject --with-reasons with exit 2 before config or scratch setup
require-kept-mode-guard	if [ -n "$require_kept" ] && [ "${1:-}" != --check0 ]; then	if false; then	FAIL: clean should reject --require-kept with exit 2 before config or scratch setup
check0-require-kept-allow	validate_mode_args '--with-reasons --require-kept --exclude --drop-in' "$@"	validate_mode_args '--with-reasons --exclude --drop-in' "$@"	FAIL: --check0 --require-kept must exit 2 with the empty input diagnostic
prefix-dot-component-refusal	case "$arg" in */./*|*/.|*/../*|*/..) ;; *) flag=--prefix ;; esac ;;	flag=--prefix ;;	FAIL: --prefix=/tmp/a/../b should be rejected with exit 2 and keep old.txt
drop-in-name-refusal	.*|*/*|*"$nl"*) ;;	dropin-name-disabled) ;;	FAIL: --check-config must reject invalid --drop-in argument with exit 2 (--drop-in=.hidden.conf=/tmp/x)
standalone-extra-arg-refusal	[ "$#" -eq 1 ] || { printf '%s\n' "${err_tag}tmpcleaner: $arg accepts no other arguments" >&2; exit 2; }	:	rc 1, want 2 and 'tmpcleaner: --print-expired-markers0 accepts no other arguments'
exclude-from0-stdin-repeat	if [ "$from0_stdin" -gt 1 ]; then	if false; then	FAIL: TMPCLEANER_PREVIEW=1 with invalid CLI argument dup-from0 must exit 2 without notice, JSON, metrics, or cleanup
metrics-path-newline-guard	/.prom|*/.prom|*"$nl"*) return 1 ;;	metrics-path-disabled) return 1 ;;	FAIL: an invalid metrics path must leave existing metrics untouched
env-value-nul-newline	if printf '%s\0' "$2" | LC_ALL=C grep -zEq "$3"; then	if printf '%s\n' "$2" | LC_ALL=C grep -Eq "$3"; then	FAIL: invalid scan age must stop before cleaning with the usual error status
stat-error-prefixed-prog	if (!sub(/^([^:]+\/)?stat: cannot statx? /, "", line)) return 0	if (!sub(/^stat: cannot statx? /, "", line)) return 0	FAIL: strict cleanup must parse ANSI-C literals, quote/backslash escapes, and prefixed stat diagnostics
stat-error-non-statx	if (!sub(/^([^:]+\/)?stat: cannot statx? /, "", line)) return 0	if (!sub(/^([^:]+\/)?stat: cannot statx /, "", line)) return 0	FAIL: strict cleanup must parse ANSI-C literals, quote/backslash escapes, and prefixed stat diagnostics
stat-error-double-quote	if (substr(line, 1, 1) == "\"") {	if (0) {	fixture: tmpcleaner exited 1: tmpcleaner: cannot scan processes in use; nothing was removed
stat-error-colon-break	if (c == ":") break	if (0) break	fixture: tmpcleaner exited 1: tmpcleaner: cannot scan processes in use; nothing was removed
stat-error-single-quote	if (c == "\047") {	if (0) {	fixture: tmpcleaner exited 1: tmpcleaner: cannot scan processes in use; nothing was removed
stat-error-escaped-squote	} else if (substr(line, i, 2) == "\\\047") {	} else if (0) {	FAIL: strict cleanup must tolerate a missing TMPDIR candidate (escaped-squote)
stat-error-ansi-c-quote	} else if (substr(line, i, 2) == "$\047") {	} else if (0) {	FAIL: strict cleanup must tolerate a missing TMPDIR candidate (ansi-c-ctrl)
stat-error-octal-decode	if (match(substr(line, i, 3), /^[0-3][0-7]{2}/)) {	if (0) {	FAIL: strict cleanup must tolerate a missing TMPDIR candidate (ansi-c-ctrl)
stat-error-octal-range	if (match(substr(line, i, 3), /^[0-3][0-7]{2}/)) {	if (match(substr(line, i, 3), /^[0-1][0-7]{2}/)) {	FAIL: strict cleanup must tolerate a missing TMPDIR candidate (ansi-c-bytes)
stat-error-octal-base	path = path sprintf("%c", strtonum("0" oct))	path = path sprintf("%c", strtonum(oct))	FAIL: strict cleanup must tolerate a missing TMPDIR candidate (ansi-c-ctrl)
stat-error-ctrl-escapes	} else if ((idx = index("abfnrtv\\\"\047", esc))) {	} else if ((idx = index("XXXXXXX\\\"\047", esc))) {	FAIL: strict cleanup must tolerate a missing TMPDIR candidate (ansi-c-ctrl)
stat-error-quote-escapes	} else if ((idx = index("abfnrtv\\\"\047", esc))) {	} else if ((idx = index("abfnrtv", esc))) {	FAIL: strict cleanup must parse ANSI-C literals, quote/backslash escapes, and prefixed stat diagnostics
stat-error-colon-space	if (path == "" || substr(line, i, 2) != ": ") return 0	if (path == "" || substr(line, i, 1) != ":") return 0	FAIL: malformed or unexpected verify() diagnostic must fail closed (no-colon-space)
stat-error-empty-reason	return out["reason"] != ""	return 1	FAIL: malformed or unexpected verify() diagnostic must fail closed (empty-reason)
stat-error-truncated	if (RT != "\n" || !parse_stat_error(line, parsed)) {	if (!parse_stat_error(line, parsed)) {	FAIL: malformed or unexpected verify() diagnostic must fail closed (truncated)
stat-error-unexpected	if (!(path in expected) || seen[path] + err_seen[path] >= expected[path]) {	if (0) {	FAIL: malformed or unexpected verify() diagnostic must fail closed (unexpected)
walk-gaps-preload	if (index(line, "ERROR: ld.so: ") == 1) continue	if (0) continue	FAIL: strict cleanup must work beside a mount point that find cannot look at (preload all
walk-gaps-preload-only	if (index(line, "ERROR: ld.so: ") == 1) continue	if (index(line, "ERROR: ld.so: ") == 1) { lines++; continue }	FAIL: strict cleanup must refuse a walk that missed something else (only-preload inode
walk-gaps-cut-line	if (RT != "" &&	if (1 &&	FAIL: strict cleanup must refuse a walk that missed something else (cut-line inode
walk-gaps-loop	?find: File system loop detected; [^	?find: File system loop found; [^	FAIL: strict cleanup must work beside a mount point that find cannot look at (loop all
walk-gaps-loop-words	loop detected; [^\047]*\047	loop detected; .*\047	FAIL: strict cleanup must refuse a walk that missed something else (other-words inode
walk-gaps-mount-point	m[2] in nested) hidden	1) hidden	FAIL: strict cleanup must refuse a walk that missed something else (no-mount inode
walk-gaps-literal	?find: \047([^\\\047[:cntrl:]]+)\047: .+$/	?find: \047(.+)\047: .+$/	FAIL: a run must tolerate a walk that missed something else and give no counts (quoted-memory all
walk-gaps-silent	(got || !lines) && !gaps ? 1	got && !gaps ? 1	FAIL: strict cleanup must refuse a walk that missed something else (silent inode
walk-gaps-exhausted	else if (exhausted(line) && !index(line, "\\")) gaps = 2	else if (0) gaps = 2	FAIL: a run must refuse a walk without descriptors or memory (exhausted inode
walk-gaps-exhausted-then	else if (!gaps) gaps = 1	else gaps = 1	FAIL: a run must refuse a walk without descriptors or memory (exhausted inode
walk-gaps-exhausted-inode	status > 1 || gaps == 2 ||	status > 1 ||	FAIL: a run must refuse a walk without descriptors or memory (exhausted inode
walk-gaps-exhausted-marker	exit gaps	exit !!gaps	FAIL: a run must refuse a walk without descriptors or memory (exhausted marker
walk-gaps-exhausted-mount	if (RT != "" &&	if (RT != "" && !exhausted(line) &&	FAIL: strict cleanup must work beside a mount point that find cannot look at (memory all
walk-gaps-exhausted-quoted	 && !index(line, "\\")) gaps = 2	) gaps = 2	FAIL: a run must tolerate a walk that missed something else and give no counts (quoted-memory all
walk-gaps-inode-gauge	if (walked && status == 1 && gaps) print 1	if (walked && status == 1) print 1	FAIL: a run must count what it removed beside a mount point that find cannot look at (denied all
walk-gaps-inode-messages	2>\"$WALK_ERRORS\"	2>>\"$WALK_ERRORS\"	FAIL: strict cleanup must work beside a mount point that find cannot look at (moved all
walk-gaps-marker-messages	2> "$scratch/marker-errors"	2>> "$scratch/marker-errors"	FAIL: strict cleanup must work beside a mount point that find cannot look at (moved all
walk-gaps-marker	walk_missed_nothing "$scratch/marker-errors" || capture_status=$?	capture_status=1	FAIL: strict cleanup must work beside a mount point that find cannot look at (denied all
walk-gaps-marker-verdict	walk_missed_nothing "$scratch/marker-errors" || capture_status=$?	:	FAIL: strict cleanup must refuse a walk that missed something else (silent marker
walk-gaps-marker-status	if [ "$capture_status" -eq 1 ]; then	if [ "$capture_status" -ge 1 ]; then	FAIL: a run must refuse a walk for markers that ends with another status
walk-gaps-snapshot	walk_missed_nothing "$scratch/snapshot-errors" "$snapshot_mount" || snap	snap	FAIL: --print-removable0 must list what a run removes beside a mount point that find cannot look at (denied all
walk-gaps-snapshot-verdict	walk_missed_nothing "$scratch/snapshot-errors" "$snapshot_mount" || snap	: || snap	FAIL: --print-removable0 must refuse a walk that missed something else (silent snapshot
walk-gaps-snapshot-messages	: > "$scratch/snapshot-errors" || exit 1	:	FAIL: --print-removable0 must judge each walk by its own messages
walk-gaps-snapshot-mount	snapshot_mount='m ' &&	:;	FAIL: --print-removable0 must list what a run removes beside a mount point that find cannot look at (denied all
snapshot-walk-killed	[ "$?" -eq 1 ] || exit 1	:	FAIL: --dry-run must refuse if find cannot start beside many mounts at long paths
status-exec-wrapper-match	case "$exec_word" in /*) exec_files=$exec_files$exec_word$nl ;; *) continue ;; esac	case "$exec_word" in /*) ;; *) continue ;; esac	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (wrapper)
status-exec-any-command	exec_files=$exec_files$exec_path$nl	exec_files=$exec_path$nl	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (second-command)
status-exec-installed-copy	if [ -f "$status_copy" ] && ! service_runs "$status_copy" &&	if [ -f "$status_copy" ] &&	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (other-copy)
status-exec-names-copy	exec_copy=${exec_copy:-$exec_first}	exec_copy=$exec_first	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (wrapped-other-copy)
status-exec-no-command	if [ -n "$exec_first" ]; then	if true; then	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (no-command)
status-exec-names-first-program	[ -n "$exec_first" ] || exec_first=$exec_path	exec_first=$exec_path	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (renamed-copy)
status-exec-names-first-copy	if [ -z "$exec_copy" ] && [ -f "$exec_word" ] && [ -x "$exec_word" ]; then	if [ -f "$exec_word" ] && [ -x "$exec_word" ]; then	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (two-other-copies)
status-exec-names-file	if [ -z "$exec_copy" ] && [ -f "$exec_word" ] && [ -x "$exec_word" ]; then	if [ -z "$exec_copy" ] && [ -x "$exec_word" ]; then	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (wrapped-other-copy)
status-exec-names-executable	if [ -z "$exec_copy" ] && [ -f "$exec_word" ] && [ -x "$exec_word" ]; then	if [ -z "$exec_copy" ] && [ -f "$exec_word" ]; then	FAIL: --status must warn once about a tmpcleaner copy only when no ExecStart= command runs it (wrapped-other-copy)
status-path-mismatch-warning	if [ -n "$path_copy" ] && ! service_runs "$path_copy"; then	if false; then	FAIL: --status must report the schedule, a rehearsal and a shadowed command, mask control bytes and exit 1 after a failed run
status-path-same-file	if [ -n "$path_copy" ] && ! service_runs "$path_copy"; then	if [ -n "$path_copy" ]; then	FAIL: --status must report a valid configuration and a freshly installed disabled timer with exit 0
tmp-mount-superblock-opts	print $5, $6, $NF	print $5, $6, "rw"	FAIL: superblock ro /tmp mount must satisfy A:12h without invoking unshare
tmp-mount-ro-per-mount	case ",$tmp_mnt_opts,$tmp_sb_opts," in *,ro,*) return 0 ;; *) return 1 ;; esac	case ",$tmp_sb_opts," in *,ro,*) return 0 ;; *) return 1 ;; esac	FAIL: --status must warn on read-only /tmp mount (per-mount)
tmp-mount-ro-superblock	case ",$tmp_mnt_opts,$tmp_sb_opts," in *,ro,*) return 0 ;; *) return 1 ;; esac	case ",$tmp_mnt_opts," in *,ro,*) return 0 ;; *) return 1 ;; esac	FAIL: --status must warn on read-only /tmp mount (superblock)
tmp-mount-ro-comma-delim	case ",$tmp_mnt_opts,$tmp_sb_opts," in *,ro,*) return 0 ;; *) return 1 ;; esac	case ",$tmp_mnt_opts,$tmp_sb_opts," in *ro*) return 0 ;; *) return 1 ;; esac	FAIL: --status must not warn on writable /tmp with errors=remount-ro
atime-superblock-ro	case ",$mnt_opts,$sb_opts," in *,noatime,*|*,nodiratime,*|*,ro,*) return 0 ;; *) return 1 ;; esac	case ",$mnt_opts," in *,noatime,*|*,nodiratime,*|*,ro,*) return 0 ;; *) return 1 ;; esac	FAIL: superblock ro /tmp mount must satisfy A:12h without invoking unshare
status-ro-tmp-warning	status_line warning '/tmp is mounted read-only; cleanup cannot remove entries'	:	FAIL: --status must warn on read-only /tmp mount (per-mount)
real-ro-tmp-refusal	if [ "$previewing" = 0 ] && tmp_mount_ro; then	if false; then	FAIL: real cleanup on read-only /tmp must fail fast before scanning (per-mount)
status-metrics-dir-warning	if [ ! -d "$status_mdir" ]; then	if false; then	FAIL: --status must warn when the metrics collector directory is missing or not a directory
status-metrics-dir-hidden	! status_unit_creates_mdir && ! path_hidden "$status_mdir"	! status_unit_creates_mdir	FAIL: --status must not call a metrics directory missing that the caller cannot look up
status-path-hidden-resolved	resolve_path -m -- "$1" || return 1	resolved_path=$1	FAIL: --status must not call a metrics directory missing that the caller cannot look up
status-path-hidden-parent	[ -d "$nearest_dir" ] && [ ! -x "$nearest_dir" ]	[ ! -x "$nearest_dir" ]	FAIL: --status must warn when the metrics collector directory is missing or not a directory
status-path-hidden-search	[ -d "$nearest_dir" ] && [ ! -x "$nearest_dir" ]	[ -d "$nearest_dir" ]	FAIL: --status must warn when the metrics collector directory is missing or not a directory
status-metrics-target-warning	if [ -d "$status_metrics" ]; then	if false; then	FAIL: --status must warn when the metrics .prom target is a directory or symlink to a directory
status-metrics-lock-warning	if [ -L "$status_mlock" ] || { [ -e "$status_mlock" ] && [ ! -d "$status_mlock" ]; }; then	if false; then	FAIL: --status must warn when the metrics .lck path is a symlink or not a directory
cleanup-timeout-validation	env_value_ok TMPCLEANER_CLEANUP_TIMEOUT "$TMPCLEANER_CLEANUP_TIMEOUT" '^[0-9]{1,6}$' '^0+$'	:	want 1 and 'invalid TMPCLEANER_CLEANUP_TIMEOUT: 0'
cleanup-timeout-wrap	set -- env LC_ALL=C timeout --foreground -k 10 "$TMPCLEANER_CLEANUP_TIMEOUT" systemd-tmpfiles --clean "$@" -	set -- env LC_ALL=C systemd-tmpfiles --clean "$@" -	FAIL: hung cleanup exceeding TMPCLEANER_CLEANUP_TIMEOUT must exit 124, log timeout, report backend failure, run accounting, and remove scratch
cleanup-timeout-kill-after	set -- env LC_ALL=C timeout --foreground -k 10 "$TMPCLEANER_CLEANUP_TIMEOUT" systemd-tmpfiles --clean "$@" -	set -- env LC_ALL=C timeout --foreground "$TMPCLEANER_CLEANUP_TIMEOUT" systemd-tmpfiles --clean "$@" -	FAIL: TMPCLEANER_CLEANUP_TIMEOUT must invoke timeout --foreground -k 10 with the configured limit and handle 137 escalation
cleanup-timeout-log-gate	if [ -n "${TMPCLEANER_CLEANUP_TIMEOUT:-}" ] && { [ "$backend_status" -eq 124 ] || [ "$backend_status" -eq 137 ]; }; then	if [ "$backend_status" -eq 124 ] || [ "$backend_status" -eq 137 ]; then	FAIL: unset TMPCLEANER_CLEANUP_TIMEOUT must not invoke timeout or log a timeout diagnostic
cleanup-timeout-log-124	if [ -n "${TMPCLEANER_CLEANUP_TIMEOUT:-}" ] && { [ "$backend_status" -eq 124 ] || [ "$backend_status" -eq 137 ]; }; then	if [ -n "${TMPCLEANER_CLEANUP_TIMEOUT:-}" ] && [ "$backend_status" -eq 137 ]; then	FAIL: hung cleanup exceeding TMPCLEANER_CLEANUP_TIMEOUT must exit 124, log timeout, report backend failure, run accounting, and remove scratch
cleanup-timeout-log-137	if [ -n "${TMPCLEANER_CLEANUP_TIMEOUT:-}" ] && { [ "$backend_status" -eq 124 ] || [ "$backend_status" -eq 137 ]; }; then	if [ -n "${TMPCLEANER_CLEANUP_TIMEOUT:-}" ] && [ "$backend_status" -eq 124 ]; then	FAIL: TMPCLEANER_CLEANUP_TIMEOUT must invoke timeout --foreground -k 10 with the configured limit and handle 137 escalation
config-change-refusal	if ! config_after=$(config_checksum) || [ "$config_before" != "$config_after" ]; then	if false; then	FAIL: real run must refuse cleanup when configuration changes during preparation (edit-conf)
config-change-cmp	if ! config_after=$(config_checksum) || [ "$config_before" != "$config_after" ]; then	if ! config_after=$(config_checksum); then	FAIL: real run must refuse cleanup when configuration changes during preparation (edit-conf)
config-change-dropins	LC_ALL=C stat -L --printf '%d:%i:%s:%y:%z:%n\0' -- "$@" 2>/dev/null	LC_ALL=C stat -L --printf '%d:%i:%s:%y:%z:%n\0' -- "$conf" 2>/dev/null	FAIL: real run must refuse cleanup when configuration changes during preparation (add-dropin)
config-change-subdir-skip	[ ! -d "$dropin" ] && [ -e "$dropin" ] && set -- "$@" "$dropin"	[ -e "$dropin" ] && set -- "$@" "$dropin"	FAIL: real run must ignore changes inside *.conf subdirectories during preparation
backend-signal-threshold	[ "$signal_status" -gt 128 ] || return 0	[ "$signal_status" -ge 128 ] || return 0	FAIL: non-signal backend exit 128 must not log a signal diagnostic
backend-signal-err-tag	printf '%s\n' "${err_tag}tmpcleaner: $signal_cmd terminated by signal $((signal_status - 128))" >&2	printf '%s\n' "tmpcleaner: $signal_cmd terminated by signal $((signal_status - 128))" >&2	FAIL: JOURNAL_STREAM matching stderr must prefix backend signal diagnostic with <3>
backend-signal-real-gate	report_backend_signal "$backend_status" 'systemd-tmpfiles --clean'	:	FAIL: signal-terminated systemd-tmpfiles --clean must log signal diagnostic
backend-signal-timeout-precedence	elif [ "$backend_status" -gt 128 ]; then	fi; if [ "$backend_status" -gt 128 ]; then	FAIL: TMPCLEANER_CLEANUP_TIMEOUT must invoke timeout --foreground -k 10 with the configured limit and handle 137 escalation
backend-signal-suggest-gate	report_backend_signal "$capture_status" 'systemd-tmpfiles --clean --dry-run'	:	FAIL: signal-terminated --suggest-exclusions must log signal diagnostic
backend-signal-preview-gate	report_backend_signal "$status" 'systemd-tmpfiles --clean --dry-run'	:	FAIL: signal-terminated preview must log signal diagnostic
backend-signal-probe-gate	report_backend_signal "$probe_status" "systemd-tmpfiles --create${*:+ $*}"	:	FAIL: signal-terminated rule probe must log signal diagnostic (--check-config, SEGV)
backend-signal-probe-dryrun	report_backend_signal "$probe_status" "systemd-tmpfiles --create${*:+ $*}"	report_backend_signal "$probe_status" 'systemd-tmpfiles --create --dry-run'	FAIL: signal-terminated rule probe must log signal diagnostic (--print-rules-255, SEGV)
backend-signal-check-gate	report_backend_signal "$check_status" 'systemd-tmpfiles --clean --dry-run'	:	FAIL: --check must judge only paths unaffected by a partial preview (signal-empty)
backend-signal-check-threshold	if [ "$check_status" -gt 128 ]; then	if [ "$check_status" -ge 128 ]; then	FAIL: --check must judge only paths unaffected by a partial preview (empty-128)
backend-signal-check-partial	if [ "$check_status" -gt 128 ]; then	if [ -z "$preview" ] && [ "$check_status" -gt 128 ]; then	FAIL: --check must judge only paths unaffected by a partial preview (signal-partial)
backend-signal-check-empty-precedence	elif [ -z "$reason" ]; then	fi; if [ -z "$reason" ]; then	FAIL: --check must judge only paths unaffected by a partial preview (signal-empty)
status-load-exec-main-code	ExecMainCode=*) unit_code=$unit_value ;;	ExecMainCode=*) ;;	FAIL: --status must report ExecMainCode=2 as signal instead of exit status
status-exec-main-code-killed	2) status_term="signal ${unit_status:-unknown}" ;;	2) status_term='' ;;	FAIL: --status must report ExecMainCode=2 as signal instead of exit status
status-exec-main-code-dumped	3) status_term="signal ${unit_status:-unknown}, core dumped" ;;	3) status_term="signal ${unit_status:-unknown}" ;;	FAIL: --status must report ExecMainCode=3 as signal with core dumped
status-exec-main-code-none	''|0) status_term='main process not started' ;;	''|0) status_term='' ;;	FAIL: --status must report ExecMainCode=0 as a main process that was not started
status-exec-main-pid	*) status_term='main process still running' ;;	*) status_term='main process not started' ;;	FAIL: --status must report an unfinished main process as still running
status-load-exec-main-pid	ExecMainPID=*) unit_pid=$unit_value ;;	ExecMainPID=*) ;;	FAIL: --status must report an unfinished main process as still running
status-exec-main-code-none-json	[ "$unit_code" = 0 ] || status_record last_exit "$unit_status"	status_record last_exit "$unit_status"	FAIL: --status --json must report a null last_run exit_code for ExecMainCode=0
status-load-timeout-start	TimeoutStartUSec=*) unit_timeout_start=$unit_value ;;	TimeoutStartUSec=*) ;;	FAIL: --status must warn with exit 0 when TMPCLEANER_CLEANUP_TIMEOUT exceeds TimeoutStartUSec
status-timeout-conflict-ge	exit ((cleanup + 0) * 1e6 >= timespan_usec ? 0 : 1)	exit ((cleanup + 0) * 1e6 > timespan_usec ? 0 : 1)	FAIL: --status must warn with exit 0 when TMPCLEANER_CLEANUP_TIMEOUT equals TimeoutStartUSec
status-timeout-conflict-zero	if (!finite_timespan(ENVIRON["TIMEOUT_START"]) || timespan_usec <= 0) exit 1	if (!finite_timespan(ENVIRON["TIMEOUT_START"])) exit 1	FAIL: --status must ignore unset, infinity, zero, and unparseable TimeoutStartUSec
status-timeout-conflict-invalid	if (cleanup !~ /^[0-9]{1,6}$/ || cleanup ~ /^0+$/) exit 1	if (0) exit 1	FAIL: --status must skip timeout conflict warning for invalid TMPCLEANER_CLEANUP_TIMEOUT
status-timeout-conflict-warning	status_line warning "TMPCLEANER_CLEANUP_TIMEOUT=${status_cleanup_timeout}s is not shorter than tmpcleaner.service TimeoutStartSec=$unit_timeout_start; systemd may stop the service before cleanup times out"	:	FAIL: --status must warn with exit 0 when TMPCLEANER_CLEANUP_TIMEOUT exceeds TimeoutStartUSec
judge-check-seen-dedup	if (!maybe_cut && seen[path]++) next	if (0) next	FAIL: --check must keep an old directory holding a young child despite duplicate announcements (shim)
judge-check-track-removed	if (removed) any_removed = 1	if (removed) any_removed = 0	FAIL: --check0 --require-kept must exit 1 on a mixed batch and preserve verdict records
judge-check-require-kept-result	result = ENVIRON["REQUIRE_KEPT"] != "" ? any_removed : any_kept	result = any_kept	FAIL: --check0 --require-kept must judge staged --drop-in batches (all-kept)
judge-check-contains-mount	removed = !nested && !contains_mount && ((path in files) || ((path in directories) && inside[path] >= entries + 0))	removed = !nested && ((path in files) || ((path in directories) && inside[path] >= entries + 0))	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
judge-check-entries-complete	((path in files) || ((path in directories) && inside[path] >= entries + 0))	((path in files) || (path in directories))	FAIL: --check must name the first held descendant in sorted order (a b, walk)
judge-check-entries-ge	inside[path] >= entries + 0	inside[path] > entries + 0	FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules (an old directory at its own aged R root)
judge-check-desc-mount	if (!(path in mounts) && ((path in files) || (path in directories))) continue	if ((path in files) || (path in directories)) continue	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
judge-check-cut-length	maybe_cut = (length($0) >= 2047)	maybe_cut = (length($0) > 2047)	FAIL: --check must not call a directory kept because the preview cut a name below it (directory:2023)
judge-check-cut-short-line	maybe_cut = (length($0) >= 2047)	maybe_cut = 1	FAIL: --check must keep an old directory holding a young child despite duplicate announcements (rules)
judge-check-cut-unclosed	!(entry["closed"] || maybe_cut)	!entry["closed"]	FAIL: --check must not call a directory kept because the preview cut a name below it (directory:2023)
judge-check-cut-quoted-name	if (maybe_cut) {	if (maybe_cut && !entry["closed"]) {	FAIL: --check0 must judge a path whose name the preview cut, its parents and unrelated paths (quote:0)
judge-check-cut-raw-name	name = substr($0, index($0, "\"") + 1)	name = path	FAIL: --check must keep a directory that holds a young entry beside a path whose name the preview cut (directory:2022)
judge-check-cut-repeat	if (!maybe_cut && seen[path]++) next	if (seen[path]++) next	FAIL: --check must not call a directory kept because the preview cut a name below it (equal:0)
judge-check-cut-prefix	if (substr(path, 1, size) in cut) files[path] = 1	if (path in cut) files[path] = 1	FAIL: --check0 must judge a path whose name the preview cut, its parents and unrelated paths (file:3900)
judge-check-cut-verdict	add_cut_match(checked_path)	0	FAIL: --check0 must judge a path whose name the preview cut, its parents and unrelated paths (file:3900)
judge-check-cut-reason	add_cut_match(path)	0	FAIL: --check must keep a directory that holds a young entry beside a path whose name the preview cut (file:3900)
check0-reasons-inuse	else if (path in inuse) reason = "in-use"	else if (0 && (path in inuse)) reason = "in-use"	FAIL: --check0 --with-reasons should add an empty reason to removed records and a reason token to kept ones
check0-reasons-holds-inuse	else if (path in holds_inuse) reason = "holds-in-use"	else if (0 && (path in holds_inuse)) reason = "holds-in-use"	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-inside-inuse	else if (inside(path, inuse)) reason = "inside-in-use"	else if (0 && inside(path, inuse)) reason = "inside-in-use"	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-exact-marker	else if ((path in markers) || (path in holds_marker) || inside(path, markers)) reason = "marker"	else if ((path in holds_marker) || inside(path, markers)) reason = "marker"	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-inside-marker	else if ((path in markers) || (path in holds_marker) || inside(path, markers)) reason = "marker"	else if ((path in markers) || (path in holds_marker)) reason = "marker"	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-exclude-both	if (excluded[path] > from0[path]) only_from0 = 0	if (!(path in from0)) only_from0 = 0	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-exclude-from0-gt	if (excluded[path] > from0[path]) only_from0 = 0	if (excluded[path] >= from0[path]) only_from0 = 0	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-nested-mount	else if (entries == "nested") reason = "nested-mount"	else if (0 && entries == "nested") reason = "nested-mount"	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-holds-mount	else if (entries == "contains-mount") reason = "holds-mount"	else if (0 && entries == "contains-mount") reason = "holds-mount"	FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path
check0-reasons-inuse-precedence	else if (path in inuse) reason = "in-use"	else if (path in holds_inuse) reason = "holds-in-use"; else if (path in inuse) reason = "in-use"	FAIL: --check0 --with-reasons must prefer in-use, holds-in-use, and inside-in-use over markers and exclusions
check0-reasons-holds-inuse-precedence	else if (path in holds_inuse) reason = "holds-in-use"	else if (inside(path, inuse)) reason = "inside-in-use"; else if (path in holds_inuse) reason = "holds-in-use"	FAIL: --check0 --with-reasons must prefer in-use, holds-in-use, and inside-in-use over markers and exclusions
check0-reasons-inside-inuse-precedence	else if (inside(path, inuse)) reason = "inside-in-use"	else if ((path in markers) || (path in holds_marker) || inside(path, markers)) reason = "marker"; else if (inside(path, inuse)) reason = "inside-in-use"	FAIL: --check0 --with-reasons must prefer in-use, holds-in-use, and inside-in-use over markers and exclusions
check0-reasons-marker-precedence	else if ((path in markers) || (path in holds_marker) || inside(path, markers)) reason = "marker"	else if ((reason = exclusion(path)) != "") ; else if ((path in markers) || (path in holds_marker) || inside(path, markers)) reason = "marker"	FAIL: --check0 --with-reasons must yield marker for a parent directory of a marked subdirectory
check0-reasons-exclusion-precedence	else if ((reason = exclusion(path)) != "") ;	else if (entries == "nested") reason = "nested-mount"; else if (entries == "contains-mount") reason = "holds-mount"; else if ((reason = exclusion(path)) != "") ;	FAIL: --check0 --with-reasons must prefer exclude-prefix over nested-mount and holds-mount
import-modifier-allowlist	if (!index(allowed, c) || seen[c]++) return 0	if (seen[c]++) return 0	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
import-modifier-duplicate	if (!index(allowed, c) || seen[c]++) return 0	if (!index(allowed, c)) return 0	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
below-tmp-dot-prefix	if (!sub(/^\/+(\.\/+)*tmp\/+/, "", path)) return 0	if (!sub(/^\/+tmp\/+/, "", path)) return 0	FAIL: --print-rules --with-sources should label configured, package and generated blocks in order and escape control bytes
below-tmp-prefix	if (!sub(/^\/+(\.\/+)*tmp\/+/, "", path)) return 0	if (!sub(/^\/+(\.\/+)*tmp\/+/, "", path) && path ~ /^\/+(\.\/+)*tmp$/) return 0	FAIL: generated rules must not exclude /tmp itself or non-/tmp paths
below-tmp-dotdot-underflow	if (!depth) return 0	if (0) return 0	FAIL: --print-rules --with-sources should label configured, package and generated blocks in order and escape control bytes
below-tmp-dotdot-depth	} else depth++	} else depth += 2	FAIL: --print-rules --with-sources should label configured, package and generated blocks in order and escape control bytes
below-tmp-depth-positive	return depth > 0	return depth >= 0	FAIL: generated rules must not exclude /tmp itself or non-/tmp paths
keep-rule-escaped-dispatch	if (index(rule, "\\")) {	if (0) {	FAIL: --check must name an escaped exclusion rule printed by --suggest-exclusions
keep-rule-escaped-quoted	if (quoted == "") continue	if (0) continue	FAIL: --check must skip escaped exclusion rules that are not double-quoted and reject invalid C/glob escapes
keep-rule-c-escape-bs	if (c == "\\" || c == "\"") { decoded = decoded c; j++ }	if (c == "\"") { decoded = decoded c; j++ }	FAIL: --check must name an escaped exclusion rule printed by --suggest-exclusions
keep-rule-c-escape-quote	if (c == "\\" || c == "\"") { decoded = decoded c; j++ }	if (c == "\\") { decoded = decoded c; j++ }	FAIL: --check must name an escaped exclusion rule printed by --suggest-exclusions
keep-rule-c-escape-ctrl	else if (substr(rule, j + 1, 3) in ctrl) { decoded = decoded ctrl[substr(rule, j + 1, 3)]; j += 3 }	else if (0) { decoded = decoded ctrl[substr(rule, j + 1, 3)]; j += 3 }	FAIL: --check must name an escaped exclusion rule with control bytes, brackets, question marks and backslashes
keep-rule-c-escape-unknown	else break	else continue	FAIL: --check must skip escaped exclusion rules that are not double-quoted and reject invalid C/glob escapes
keep-rule-glob-escape-eof	if (c == "" || !index("[]*?\\", c)) break	if (!index("[]*?\\", c)) break	FAIL: --check must skip escaped exclusion rules that are not double-quoted and reject invalid C/glob escapes
keep-rule-glob-escape-allow	if (c == "" || !index("[]*?\\", c)) break	if (c == "") break	FAIL: --check must skip escaped exclusion rules that are not double-quoted and reject invalid C/glob escapes
keep-rule-glob-escape-star	if (c == "" || !index("[]*?\\", c)) break	if (c == "" || !index("[]?\\", c)) break	FAIL: --check must name an escaped exclusion rule printed by --suggest-exclusions
keep-rule-glob-escape-bracket	if (c == "" || !index("[]*?\\", c)) break	if (c == "" || !index("*?\\", c)) break	FAIL: --check must name an escaped exclusion rule with control bytes, brackets, question marks and backslashes
keep-rule-glob-escape-qmark	if (c == "" || !index("[]*?\\", c)) break	if (c == "" || !index("[]*\\", c)) break	FAIL: --check must name an escaped exclusion rule with control bytes, brackets, question marks and backslashes
keep-rule-glob-escape-bs	if (c == "" || !index("[]*?\\", c)) break	if (c == "" || !index("[]*?", c)) break	FAIL: --check must name an escaped exclusion rule with control bytes, brackets, question marks and backslashes
keep-rule-glob-unescaped-meta	} else if (index("[*?", c)) break	} else if (0) break	FAIL: --check must skip escaped exclusion rules that are not double-quoted and reject invalid C/glob escapes
keep-rule-escaped-literal	escaped = 1	escaped = 0	FAIL: --check must name an escaped exclusion rule with control bytes, brackets, question marks and backslashes
cleanup-timeout-atime-walk	set -- env LC_ALL=C timeout --foreground -k 10 "$TMPCLEANER_CLEANUP_TIMEOUT" systemd-tmpfiles --clean "$@" -	set -- env LC_ALL=C timeout --foreground -k 10 "$TMPCLEANER_CLEANUP_TIMEOUT" systemd-tmpfiles --clean "$@" -; atime_walk=	FAIL: TMPCLEANER_CLEANUP_TIMEOUT inside atime-walk must preserve exit 124 and readiness cleanup (timeout)
status-metrics-syntax-guard	if metrics_path_ok "$status_metrics"; then	if [ -n "$status_metrics" ]; then	FAIL: --status must skip destination warnings for invalid TMPCLEANER_METRICS syntax
decode-action-trailing-bs	if (++i > length(line)) return ""	if (++i > length(line)) break	FAIL: --dry-run must reject trailing backslash in action before exclusion probing
decode-action-hex	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^([0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-octal	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-octal-range	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|0[0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-octal-upper	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --dry-run must reject malformed action spelling before exclusion probing (x\401
decode-action-u4	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-u8	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4})/)) {	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-u8-len	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 8), /^(x[[:xdigit:]]{2}|[0-3][0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-octal-base	value = strtonum(esc ~ /^[0-3]/ ? "0" esc : "0x" substr(esc, 2))	value = strtonum(esc ~ /^[0-3]/ ? esc : "0x" substr(esc, 2))	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-nul	if (value <= 0) return ""	if (value < 0) return ""	FAIL: --dry-run must reject malformed action spelling before exclusion probing (x\x00
decode-action-nul-skip	if (value <= 0) return ""	if (value <= 0) continue	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-nonascii-clamp	c = value < 128 ? sprintf("%c", value) : "\200"	c = sprintf("%c", value)	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-nonascii-drop	c = value < 128 ? sprintf("%c", value) : "\200"	c = value < 128 ? sprintf("%c", value) : ""	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-escape-s	idx = index("abfnrtvs\\\"\047", esc)	idx = index("abfnrtvX\\\"\047", esc)	FAIL: --dry-run must pass escaped-space action spelling to exclusion probing
decode-action-ctrl-escapes	idx = index("abfnrtvs\\\"\047", esc)	idx = index("XXXXXXXs\\\"\047", esc)	FAIL: --dry-run must pass C-escaped action spelling to exclusion probing (x\t
decode-action-quote-escapes	idx = index("abfnrtvs\\\"\047", esc)	idx = index("abfnrtvs", esc)	FAIL: --dry-run must pass C-escaped action spelling to exclusion probing (x\"
decode-action-unknown-escape	if (!idx) return ""	if (!idx) continue	FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones
decode-action-ws-break	} else if (c ~ /[ \t]/) break	} else if (0) break	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
decode-action-unclosed-quote	return quote == "" ? action : ""	return action	FAIL: --dry-run must reject malformed action spelling before exclusion probing ("x
path-field-leading-ws	if (!sub(/^[ \t]*[^ \t]+[ \t]+/, "", line)) return ""	if (!sub(/^[^ \t]+[ \t]+/, "", line)) return ""	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-esc-advance	esc = substr(line, ++i, 1)	esc = substr(line, i + 1, 1)	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-hex	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^([0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-octal	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-octal-range	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|0[0-7]{2}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-u4	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-u8	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4})/)) {	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-u8-len	if (match(substr(line, i, 9), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	if (match(substr(line, i, 8), /^(x[[:xdigit:]]{2}|[0-7]{3}|u[[:xdigit:]]{4}|U[[:xdigit:]]{8})/)) {	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-octal-base	value = strtonum(esc ~ /^[0-7]/ ? "0" esc : "0x" substr(esc, 2))	value = strtonum(esc ~ /^[0-7]/ ? esc : "0x" substr(esc, 2))	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-nonascii-clamp	c = value > 0 && value < 128 ? sprintf("%c", value) : "\\" esc	c = value > 0 ? sprintf("%c", value) : "\\" esc	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-nonascii-keep	c = value > 0 && value < 128 ? sprintf("%c", value) : "\\" esc	c = value > 0 && value < 128 ? sprintf("%c", value) : ""	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-unknown-escape-bs	} else c = (esc in escapes) ? escapes[esc] : "\\" esc	} else c = (esc in escapes) ? escapes[esc] : esc	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-unknown-escape-drop	} else c = (esc in escapes) ? escapes[esc] : "\\" esc	} else c = (esc in escapes) ? escapes[esc] : ""	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
path-field-ws-break	} else if (c ~ /[[:space:]]/) break	} else if (0) break	FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp
timespan-scale-us	if (unit ~ /^(usec|us|\316\274s|\302\265s)$/) scale = 1	if (unit ~ /^(usec|us|\316\274s|\302\265s)$/) scale = 1e3	FAIL: pressure mode must leave overflowing d/D ages untouched while overriding valid finite ages
timespan-unit-usec	if (unit ~ /^(usec|us|\316\274s|\302\265s)$/) scale = 1	if (unit ~ /^(us|\316\274s|\302\265s)$/) scale = 1	FAIL: --status must warn at 1s for subsecond TimeoutStartUSec (usec: 1000000usec)
timespan-unit-greek-mu	if (unit ~ /^(usec|us|\316\274s|\302\265s)$/) scale = 1	if (unit ~ /^(usec|us|\302\265s)$/) scale = 1	FAIL: --status must warn at 1s for subsecond TimeoutStartUSec (greek-mu:
timespan-unit-micro-sign	if (unit ~ /^(usec|us|\316\274s|\302\265s)$/) scale = 1	if (unit ~ /^(usec|us|\316\274s)$/) scale = 1	FAIL: --status must warn at 1s for subsecond TimeoutStartUSec (micro-sign:
timespan-scale-ms-down	else if (unit ~ /^ms/) scale = 1e3	else if (unit ~ /^ms/) scale = 1	FAIL: --status must not warn at 1s above 1s TimeoutStartUSec (ms: 1001ms)
timespan-scale-ms-up	else if (unit ~ /^ms/) scale = 1e3	else if (unit ~ /^ms/) scale = 1e6	FAIL: --status must warn when TMPCLEANER_CLEANUP_TIMEOUT exceeds subsecond TimeoutStartUSec (500ms)
timespan-scale-s-down	else if (unit ~ /^s/) scale = 1e6	else if (unit ~ /^s/) scale = 1e3	FAIL: --status must not warn when TMPCLEANER_CLEANUP_TIMEOUT is below compound TimeoutStartUSec (89s < 1min 30s)
timespan-scale-s-up	else if (unit ~ /^s/) scale = 1e6	else if (unit ~ /^s/) scale = 6e7	FAIL: --status must parse compound TimeoutStartUSec timespans (1min 30s at 90s)
timespan-scale-month-down	else if (unit ~ /^mo/ || unit == "M") scale = 2.6298e12	else if (unit ~ /^mo/ || unit == "M") scale = 6e7	FAIL: pressure mode must leave overflowing d/D ages untouched while overriding valid finite ages
timespan-scale-month-up	else if (unit ~ /^mo/ || unit == "M") scale = 2.6298e12	else if (unit ~ /^mo/ || unit == "M") scale = 3.15576e13	FAIL: pressure mode must leave overflowing d/D ages untouched while overriding valid finite ages
timespan-unit-month-word	else if (unit ~ /^mo/ || unit == "M") scale = 2.6298e12	else if (unit == "M") scale = 2.6298e12	FAIL: --status must not warn below TimeoutStartUSec boundary (0.1month at 262979s)
timespan-unit-month-M	else if (unit ~ /^mo/ || unit == "M") scale = 2.6298e12	else if (unit ~ /^mo/) scale = 2.6298e12	FAIL: pressure mode must leave overflowing d/D ages untouched while overriding valid finite ages
timespan-scale-m-down	else if (unit ~ /^m/) scale = 6e7	else if (unit ~ /^m/) scale = 1e6	FAIL: --status must not warn when TMPCLEANER_CLEANUP_TIMEOUT is shorter than TimeoutStartUSec
timespan-scale-m-up	else if (unit ~ /^m/) scale = 6e7	else if (unit ~ /^m/) scale = 3.6e9	FAIL: --status must warn with exit 0 when TMPCLEANER_CLEANUP_TIMEOUT equals TimeoutStartUSec (600)
timespan-scale-h-down	else if (unit ~ /^h/) scale = 3.6e9	else if (unit ~ /^h/) scale = 6e7	FAIL: --status must not warn below TimeoutStartUSec boundary (1h at 3599s)
timespan-scale-h-up	else if (unit ~ /^h/) scale = 3.6e9	else if (unit ~ /^h/) scale = 8.64e10	FAIL: --status must honor TimeoutStartUSec boundary (1h at 3600s)
timespan-scale-d-down	else if (unit ~ /^d/) scale = 8.64e10	else if (unit ~ /^d/) scale = 3.6e9	FAIL: --status must not warn below TimeoutStartUSec boundary (1d at 86399s)
timespan-scale-d-up	else if (unit ~ /^d/) scale = 8.64e10	else if (unit ~ /^d/) scale = 6.048e11	FAIL: --status must honor TimeoutStartUSec boundary (1d at 86400s)
timespan-scale-w-down	else if (unit ~ /^w/) scale = 6.048e11	else if (unit ~ /^w/) scale = 8.64e10	FAIL: --status must not warn below TimeoutStartUSec boundary (1w at 604799s)
timespan-scale-w-up	else if (unit ~ /^w/) scale = 6.048e11	else if (unit ~ /^w/) scale = 2.6298e12	FAIL: --status must honor TimeoutStartUSec boundary (1w at 604800s)
timespan-scale-y-down	else scale = 3.15576e13	else scale = 2.6298e12	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
timespan-scale-y-up	else scale = 3.15576e13	else scale = 4e13	FAIL: pressure mode must leave overflowing d/D ages untouched while overriding valid finite ages
timespan-suffix-unseparated	} else if (span != "" && !ws) return 0	} else if (0) return 0	FAIL: --status must ignore unset, infinity, zero, and unparseable TimeoutStartUSec (10+5)
timespan-suffix-whitespace	} else if (span != "" && !ws) return 0	} else if (span != "") return 0	FAIL: --status must honor TimeoutStartUSec boundary (10 5s at 15s)
timespan-suffix-bare-eof	} else if (span != "" && !ws) return 0	} else if (!ws) return 0	FAIL: age override should set field 6 of: d
timespan-ws-assign	ws = sub(/^[ \t]+/, "", span)	ws = 0; sub(/^[ \t]+/, "", span)	FAIL: --status must honor TimeoutStartUSec boundary (10 5s at 15s)
timespan-scale-bare-down	else scale = 1e6	else scale = 1e3	FAIL: --status must not warn below TimeoutStartUSec boundary (600 at 599s)
timespan-scale-bare-up	else scale = 1e6	else scale = 6e7	FAIL: --status must honor TimeoutStartUSec boundary (600 at 600s)
timespan-compound-add	total += value * scale	total = value * scale	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
config-checksum-cksum	config_fingerprint > "$scratch/config-inventory" && LC_ALL=C cksum < "$scratch/config-inventory"	config_fingerprint > "$scratch/config-inventory" && { LC_ALL=C cksum < "$scratch/config-inventory" || :; }	FAIL: real run must refuse cleanup when cksum exits non-zero in config_checksum()
config-checksum-fingerprint	config_fingerprint > "$scratch/config-inventory" && LC_ALL=C cksum < "$scratch/config-inventory"	config_fingerprint > "$scratch/config-inventory"; LC_ALL=C cksum < "$scratch/config-inventory"	FAIL: real run must refuse cleanup when config_fingerprint fails in config_checksum()
config-before-check	if [ "$previewing" = 0 ] && ! config_before=$(config_checksum); then	if [ "$previewing" = 0 ] && ! config_before=$(config_checksum) && false; then	FAIL: real run must refuse cleanup with failure="config" when config_before fails before rules() reads configuration
config-before-preview-skip	if [ "$previewing" = 0 ] && ! config_before=$(config_checksum); then	if ! config_before=$(config_checksum); then	FAIL: read-only mode must ignore cksum failures during preparation
check-denials-nested-skip	if (entries == "nested" || entries == "contains-mount") next	if (entries == "contains-mount") next	FAIL: --check must judge only paths unaffected by a partial preview (mounted)
check-denials-contains-mount-skip	if (entries == "nested" || entries == "contains-mount") next	if (entries == "nested") next	FAIL: --check must judge only paths unaffected by a partial preview (mount-parent)
check-denials-max-depth	if ($0 ~ /^Reached max depth on "\/tmp\//) next	if (0) next	FAIL: --check must judge only paths unaffected by a partial preview (max-depth)
check-denials-max-depth-cut	if ($0 ~ /^Reached max depth on "\/tmp\//) next	if ($0 ~ /^Reached max depth on "\/tmp\/.*"\.$/) next	FAIL: --check must judge only paths unaffected by a partial preview (max-depth-cut)
check-refusal-info-lines	reason=$(preview_diagnostics "$scratch/preview") || reason=$preview	reason=$preview	FAIL: --check must judge only paths unaffected by a partial preview (prefixed-unsafe)
check-denials-sev6-filter	if (priority[1] % 8 == 6) next	if (priority[1] == 6) next	FAIL: --check must judge only paths unaffected by a partial preview (prefixed-info)
check-denials-sev6-warn-skip	if (priority[1] % 8 == 6) next	if (priority[1] % 8 > 3) next	FAIL: --check must judge only paths unaffected by a partial preview (prefixed-unsafe)
check-denials-noncanon-dotdot	path ~ /\/\.\.?($|\/)|\/\/|\/$/	path ~ /\/\.($|\/)|\/\/|\/$/	FAIL: --check must judge only paths unaffected by a partial preview (noncanon-dotdot)
check-denials-noncanon-dot	path ~ /\/\.\.?($|\/)|\/\/|\/$/	path ~ /\/\.\.($|\/)|\/\/|\/$/	FAIL: --check must judge only paths unaffected by a partial preview (noncanon-dot)
check-denials-noncanon-dot-end	path ~ /\/\.\.?($|\/)|\/\/|\/$/	path ~ /\/\.\.?\/|\/\/|\/$/	FAIL: --check must judge only paths unaffected by a partial preview (noncanon-dotdot)
check-denials-noncanon-dot-mid	path ~ /\/\.\.?($|\/)|\/\/|\/$/	path ~ /\/\.\.?$|\/\/|\/$/	FAIL: --check must judge only paths unaffected by a partial preview (noncanon-dot)
check-denials-noncanon-slash	path ~ /\/\.\.?($|\/)|\/\/|\/$/	path ~ /\/\.\.?($|\/)|\/$/	FAIL: --check must judge only paths unaffected by a partial preview (noncanon-slash)
check-denials-noncanon-trailing	path ~ /\/\.\.?($|\/)|\/\/|\/$/	path ~ /\/\.\.?($|\/)|\/\//	FAIL: --check must judge only paths unaffected by a partial preview (noncanon-trailing)
check-denials-mounted-realpath	if (mount == "" || path !~ mount) denied[path] = 1	denied[path] = 1	FAIL: --check must judge only paths unaffected by a partial preview (mount-unrelated)
check-denials-unexplained-73	if (uncertain || (length(targets) && !explained)) exit 1	if (uncertain) exit 1	FAIL: --check must judge only paths unaffected by a partial preview (unexplained)
check-denials-uncertain-exit	if (uncertain || (length(targets) && !explained)) exit 1	if (length(targets) && !explained) exit 1	FAIL: --check must judge only paths unaffected by a partial preview (unsafe)
check-denials-empty-targets	if (uncertain || (length(targets) && !explained)) exit 1	if (uncertain || !explained) exit 1	FAIL: --check must judge only paths unaffected by a partial preview (mounted)
check-requested-tmp-prefix	*) check_error "requires an absolute path under /tmp${check0:+: $shown}" ;;	*) return 0 ;;	FAIL: --check0 should exit 2 with empty stdout and name invalid path (relative)
check-parent-split	''|.|..) parent=$requested base= ;;	*) parent=${requested%/*} ;;	FAIL: --check should reject file-slash before printing a verdict, naming its mode
check-dangling-symlink	[ -L "$check" ] || [ -e "$check" ] || check_path_missing "${check%/*}"	[ -e "$check" ] || check_path_missing "${check%/*}"	FAIL: --check should handle leaf symlink broken-old.lnk
check-resolved-line-break	reject_check_line_breaks "$check"	:	FAIL: --check should reject resolved-lf before printing a verdict, naming its mode
check-resolved-tmp-prefix	*) check_error "path must be under /tmp: $shown" ;;	*) ;;	FAIL: --check should reject outside-slash before printing a verdict, naming its mode
check-missing-unsearchable	if [ -d "$1" ] && [ ! -x "$1" ]; then	if false; then	FAIL: --check under a non-searchable directory should report it as unreadable
check-missing-dir-only	if [ -d "$1" ] && [ ! -x "$1" ]; then	if [ ! -x "$1" ]; then	FAIL: --check through a regular file should report the path as missing
check-nested-mount-ancestors	while (cur != "" && cur != "/tmp") {	if (cur != "" && cur != "/tmp") {	FAIL: --check must treat nested mount target as kept without foreign walk
check-nested-mount-outermost	if (cur in is_mount) best = cur	if (cur in is_mount) return cur	FAIL: --check must treat nested mount target as kept without foreign walk
snapshot-root-missing-eacces	1:*': No such file or directory'|1:*': Not a directory') return 0 ;;	1:*) return 0 ;;	FAIL: losing search permission above a d snapshot root must withhold removals and preserve status 0
snapshot-root-missing-enoent	1:*': No such file or directory'|1:*': Not a directory') return 0 ;;	1:*': Not a directory') return 0 ;;	FAIL: repeated prefixes must walk and account for only the selected roots when a sibling file disappears
snapshot-parent-root-mismatch	if (r1 != r2) exit 2	if (0) exit 2	FAIL: malformed root-map comparison (root-mismatch, status 0) must report snapshot comparison failure and preserve backend status
snapshot-parent-before-outside	if (p1 != p2 || s1 == "outside" || s2 == "outside" ||	if (p1 != p2 || s2 == "outside" ||	FAIL: parent_mappings_unchanged() must reject before-outside even when resolved parents match
snapshot-parent-after-outside	if (p1 != p2 || s1 == "outside" || s2 == "outside" ||	if (p1 != p2 || s1 == "outside" ||	FAIL: parent_mappings_unchanged() must reject after-outside even when resolved parents match
snapshot-parent-empty	((s1 == "ok" || s2 == "ok") && (p1 == "" || p2 == ""))) {	0) {	FAIL: parent_mappings_unchanged() must reject empty-parent even when resolved parents match
snapshot-parent-trailing-record	if (!changed && (getline s2 < after) != 0) exit 2	if (0) exit 2	FAIL: final symlink standalone x target must remain harmless even when its target is inaccessible
snapshot-outside-tmp-skip	case "$resolved" in	case /tmp in	FAIL: redirecting a parent symlink outside /tmp (status 0) must skip walking outside and withhold counts
preview-snapshot-removable0-complete	if [ "$1" = --print-removable0 ] && [ "$walk_state" != complete ]; then	if false; then	FAIL: --print-removable0 must withhold all records when the walk before the preview is incomplete
parse-errors-priority-filter	if (substr($0, 2, RLENGTH - 2) % 8 > 3) next	if (0) next	FAIL: duplicate valid aged x rules must not be reported as parse failures alongside an invalid rule
parse-errors-priority-modulo	if (substr($0, 2, RLENGTH - 2) % 8 > 3) next	if (substr($0, 2, RLENGTH - 2) + 0 > 3) next	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
parse-errors-priority-threshold	if (substr($0, 2, RLENGTH - 2) % 8 > 3) next	if (substr($0, 2, RLENGTH - 2) % 8 >= 3) next	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
parse-errors-stdin-map	if (n in lines) {	if (0) {	FAIL: TMPCLEANER_AGE must leave invalid d/D age untouched for --check-config
parse-errors-stdin-bounds	if (n in lines) {	if (1) {	FAIL: --check-config must mask control bytes in unmapped backend parse diagnostics
parse-errors-reason-extract	reason = prefixed && reason != "" ? " (" masked(reason) ")" : ""	reason = ""	FAIL: --print-rules must reject malformed imported /tmp exclusion (
parse-errors-reason-prefixed	reason = prefixed && reason != "" ? " (" masked(reason) ")" : ""	reason = reason != "" ? " (" masked(reason) ")" : ""	FAIL: systemd 255 exclusion probe must reject status 73 with an error <stdin>:N: diagnostic (unprefixed)
parse-errors-reason-mask	reason = prefixed && reason != "" ? " (" masked(reason) ")" : ""	reason = prefixed && reason != "" ? " (" reason ")" : ""	FAIL: systemd 255 exclusion probe must reject status 73 with an error <stdin>:N: diagnostic (mixed)
parse-errors-unmapped-mask	END { if (!mapped) for (i = 1; i <= count; i++) print masked(diagnostics[i]) }	END { if (!mapped) for (i = 1; i <= count; i++) print diagnostics[i] }	FAIL: unmapped exclusion parse diagnostics must mask control bytes as ?
parse-errors-unmapped-fallback	END { if (!mapped) for (i = 1; i <= count; i++) print masked(diagnostics[i]) }	END { if (0) for (i = 1; i <= count; i++) print masked(diagnostics[i]) }	FAIL: JOURNAL_STREAM matching stderr must prefix rule probe signal diagnostic with <3>
tmp-age-boot-only-skip	if (action !~ /^[dDevqQC][-!=~^+$?]*$/ || action ~ /!/) next	if (action !~ /^[dDevqQC][-!=~^+$?]*$/) next	FAIL: --suggest-exclusions should print exclusions and warn only for a winning aged C /tmp rule (boot-only)
tmp-age-expand-tmp	path = expand_tmp(path)	path = path	FAIL: --suggest-exclusions must not print partial /tmp age warnings after a failed %T lookup
tmp-age-expand-result	path = expand_tmp(path)	expand_tmp(path)	FAIL: --suggest-exclusions should warn for winning %T /tmp age rules
tmp-age-e-separate	if (substr(action, 1, 1) == "e") {	if (0) {	FAIL: --suggest-exclusions should print exclusions and warn only for a winning aged C /tmp rule (winning)
tmp-age-e-first-wins	if (!seen_e++) {	if (1) {	FAIL: --suggest-exclusions should not warn when an unaged e line precedes an aged e line
tmp-age-own-first-wins	} else if (!seen_own++) {	} else if (1) {	FAIL: --suggest-exclusions should print exclusions and warn only for a winning aged C /tmp rule (shadowed)
tmp-age-e-age-mask	e_age = masked(e_age)	e_age = e_age	FAIL: --suggest-exclusions should mask control bytes in both the age and rule fields of /tmp age warnings
tmp-age-own-line-mask	own_line = masked(own_line)	own_line = own_line	FAIL: --suggest-exclusions should mask control bytes in the quoted aged /tmp rule
tmp-age-e-line-mask	e_line = masked(e_line)	e_line = e_line	FAIL: --suggest-exclusions should mask control bytes in both the age and rule fields of /tmp age warnings
removable0-fragments-cr-split	n = split(path, lines, /[\r\n]/)	n = split(path, lines, /\n/)	FAIL: --print-removable0 must skip CR and LF fragments and still export an unambiguous direct removal
removable0-fragments-lf-split	n = split(path, lines, /[\r\n]/)	n = split(path, lines, /\r/)	FAIL: --print-removable0 must skip preview lines a name with a newline could forge
removable0-fragments-first-line	for (prefix in removal_type) forged[prefix lines[1]] = 1	for (prefix in removal_type) forged[lines[1]] = 1	FAIL: --print-removable0 must skip CR and LF fragments and still export an unambiguous direct removal
removable0-fragments-quote-suffix	forged[lines[n] "\""] = 1	forged[lines[n]] = 1	FAIL: --print-removable0 must skip preview lines a name with a newline could forge
removable0-fragments-dotted-suffix	forged[lines[n] "\"."] = 1	forged[lines[n] "."] = 1	FAIL: --print-removable0 must skip CR and LF fragments and still export an unambiguous direct removal
suggest-unverified-path-filter	else if (!(path in before)) {	else if (0) {	FAIL: suggestions must warn about ambiguous and unverifiable preview lines and emit only the verified exclusion
removable0-cut-name-warning	if (!entry["closed"]) unverified++	if (!entry["closed"]) { if (suggesting) unverified++ }	FAIL: --print-removable0 must warn when the preview cut a name (directory:2023)
removable0-cut-quoted-name	(suggesting || length($0) >= 2047)	suggesting	FAIL: --print-removable0 must warn when the preview cut a name (quote:0)
removable0-cut-length	(suggesting || length($0) >= 2047)	(suggesting || length($0) > 2047)	FAIL: --print-removable0 must warn when the preview cut a name (quote:0)
removable0-cut-short-line	(suggesting || length($0) >= 2047)	1	FAIL: --print-removable0 must list the longest path that the preview names in full (directory:2022)
removable0-before-stable-parent-block	if ((path in files) || (path in dirs)) continue	continue	FAIL: --print-removable0 must export sorted NUL records for removable paths without removing files or writing metrics
removable0-before-stable-removable-file	if ((path in files) || (path in dirs)) continue	if ((path in dirs)) continue	FAIL: --print-removable0 must export sorted NUL records for removable paths without removing files or writing metrics
load-owners-missing-path	if (RT != "\0" || (getline path < file) != 1 || RT != "\0") { failed = 1; exit 1 }	if (RT != "\0" || (getline path < file) < 0 || RT != "\0") { failed = 1; exit 1 }	FAIL: --dry-run must fail closed with one diagnostic and no summary on loader error (owners-trunc-owner, --dry-run)
load-owners-unterminated-path	if (RT != "\0" || (getline path < file) != 1 || RT != "\0") { failed = 1; exit 1 }	if (RT != "\0" || (getline path < file) != 1 || 0) { failed = 1; exit 1 }	FAIL: --dry-run must fail closed with one diagnostic and no summary on loader error (owners-trunc-path, --dry-run)
load-owners-stable-path	owners[stable_path(path)] = owner	0	FAIL: --dry-run with TMPCLEANER_TOP_GROUP=owner must match aliased cleanup paths to their snapshot owners
top-cap-eleven	for (i = 1; i <= 10; i++) {	for (i = 1; i <= 11; i++) {	FAIL: --dry-run breakdown should break ties by count then name and show at most 10 groups (TMPCLEANER_TOP=unset)
top-cap-nine	for (i = 1; i <= 10; i++) {	for (i = 1; i < 10; i++) {	FAIL: --dry-run breakdown should break ties by count then name and show at most 10 groups (TMPCLEANER_TOP=unset)
top-count-rank-order	} else if (group[g] > group[best] || (group[g] == group[best] && g < best)) best = g	} else if (group[g] < group[best] || (group[g] == group[best] && g < best)) best = g	FAIL: preview should list top-level /tmp entries in descending count order and mask control bytes
top-name-tie-break	} else if (group[g] > group[best] || (group[g] == group[best] && g < best)) best = g	} else if (group[g] > group[best] || (group[g] == group[best] && g > best)) best = g	FAIL: TMPCLEANER_TOP_DEPTH should form own groups for shallower paths and match TMPCLEANER_TOP_GROUP=path in --dry-run (TMPCLEANER_TOP=entries)
top-path-control-mask	if (ENVIRON["GROUP"] != "owner") shown = "under " masked(best)	if (ENVIRON["GROUP"] != "owner") shown = "under " best	FAIL: preview should list top-level /tmp entries in descending count order and mask control bytes
top-owner-control-mask	else shown = "owned by " masked(substr(best, 2))	else shown = "owned by " substr(best, 2)	FAIL: --dry-run with TMPCLEANER_TOP_GROUP=owner must order tied owners in byte order before unknown owner, mask control bytes and ignore TMPCLEANER_TOP_DEPTH
dot-root-prefix-precedence	parent = canonical_parent = resolved_leaf = ""	parent = canonical_parent = resolved_leaf = ""; if (path ~ /(^|\/)\.\.?($|\/)/) for (prefix in prefixes) if (under(lexical, prefix) || under(canonical, prefix)) return 0	FAIL: --check-config must refuse excluded dot-component roots before cleanup
emit-config-eof-bare-cr	else if (text ~ /\015$/) printf "%s\015\n", text	else if (0) printf "%s\015\n", text	FAIL: raw CR before CRLF or at EOF must stop plain with masked refusal (eof-x-cr)
emit-config-eof-newline	else printf "%s\n", text	else printf "%s", text	FAIL: --print-rules must parse a config whose last line has no newline
emit-config-crlf-rt-guard	if (RT == "\n") sub(/\015$/, "")	sub(/\015$/, "")	FAIL: raw CR before CRLF or at EOF must stop age with masked refusal (eof-d-cr)
emit-config-raw-passthrough	action !~ /^[dD][-!=~^+$?]*$/ || $0 ~ /\015/ { emit_record(raw, RT); next }	action !~ /^[dD][-!=~^+$?]*$/ || $0 ~ /\015/ { emit_record($0, RT); next }	FAIL: raw CR before CRLF or at EOF must stop age with masked refusal (x-double-cr)
emit-config-embedded-cr-skip	action !~ /^[dD][-!=~^+$?]*$/ || $0 ~ /\015/ { emit_record(raw, RT); next }	action !~ /^[dD][-!=~^+$?]*$/ { emit_record(raw, RT); next }	FAIL: raw CR before CRLF or at EOF must stop age with masked refusal (d-space-double-cr)
json-bytes-int64-overflow	"%s_files":%s,"%s_directories":%s,"%s_bytes":%s	"%s_files":%d,"%s_directories":%d,"%s_bytes":%d	FAIL: JSON preview and run records must emit apparent byte totals above INT64_MAX without printf errors or clamping
dir-atime-inherit-x-glob	if (p ~ /[%\\]|[[*?]|(^|\/)\.\.?($|\/)/) { print "inherit"; exit }	if (p ~ /[%\\]|(^|\/)\.\.?($|\/)/) { print "inherit"; exit }	FAIL: globbed unaged X (deeper-star) must refuse before walking on systemd 261
dir-atime-inherit-owner-dot	for (p in owner) if (p ~ /[%\\]|(^|\/)\.\.?($|\/)/) { print "inherit"; exit }	for (p in owner) if (0) { print "inherit"; exit }	FAIL: noncanonical owner (dot) with unaged X must refuse before walking on systemd 261
nonzero-exit-counts-reset	if [ "$exit_status" -ne 0 ]; then	if false; then	FAIL: late signal after accounting on JSON metrics run must clear summary counts and publish counts_available 0
check-entries-newline-no-preview-dump	check_error "cannot judge a directory holding names with newlines or carriage returns${check0:+: $shown}"	check_note "cannot judge a directory holding names with newlines or carriage returns${check0:+: $shown}"; refuse_check	FAIL: --check under backend status 73 must reject newline/CR directories with only its diagnostic
same-pattern-shadowed	if (shadowed) next	if (0) next	FAIL: of two lines with one pattern the first must decide (x ROOT/job-*/cache, then x ROOT/job-*/cache - - - mM:1h): removed, not kept
same-pattern-spelling	? simplify(expand_tmp(pattern, 1)) : ""	? expand_tmp(pattern, 1) : ""	FAIL: of two lines with one pattern the first must decide (x "ROOT//job-*/cache/", then x ROOT/job-*/cache - - - mM:1h): removed, not kept
same-pattern-first	if (!(pattern in first_settings)) first_settings[pattern] = settings	first_settings[pattern] = settings	FAIL: of two lines with one pattern the first must decide (x ROOT/job-*/cache, then x ROOT/job-*/cache - - - mM:1h): removed, not kept
same-pattern-boot-only	if (type ~ /^[xX]$/ && !boot_only && (pattern	if (type ~ /^[xX]$/ && (pattern	FAIL: of two lines with one pattern the first must decide (x! ROOT/job-*/cache, then x ROOT/job-*/cache - - - mM:1h): kept, not removed
x-targets-fnm-period	if (substr(part, 1, 1) != ".") cmd = cmd " ! -name " quote(".*")	if (0) cmd = cmd " ! -name " quote(".*")	FAIL: --print-rules must honour FNM_PERIOD when narrowing X globs
x-targets-leading-dot	if (substr(part, 1, 1) != ".") cmd = cmd " ! -name " quote(".*")	if (1) cmd = cmd " ! -name " quote(".*")	FAIL: --print-rules must honour FNM_PERIOD when narrowing X globs
ambiguous-owner-same-depth	if (nparts < depth) return 0	if (nparts <= depth) return 0	FAIL: narrowing an unaged X glob must not cross a same-depth unaged d rule
ambiguous-owner-unaged-same-depth	if (!state && (!unaged || nparts != depth)) return 0	if (!state) return 0	FAIL: narrowing an unaged X glob must not cross a same-depth unaged d rule
ambiguous-owner-unaged-ancestor	if (!state && (!unaged || nparts != depth)) return 0	if (!state && !unaged) return 0	FAIL: first-wins unaged strict-ancestor duplicate d (dash) must allow narrowing X glob
ambiguous-owner-wildcard-above	return wildcard	return 1	FAIL: --check must identify the original X glob and its source after protected matches are suppressed
failure-category-known-class	*:config|*:protection|*:stale-snapshot|*:backend|*:signal) failure_class=$failure ;;	*:config|*:protection|*:stale-snapshot|*:backend) failure_class=$failure ;;	FAIL: a TERM-killed run must exit 143, publish status 143 with success timestamp 0, and remove its scratch directory
failure-category-fallback-error	*) failure_class=error ;;	*) failure_class='' ;;	FAIL: df error should report failure "error" in the JSON summary (
finish-ignore-signals	trap '' HUP INT TERM	:	FAIL: TERM during finalization must preserve the backend status and JSON record, publish metrics, and remove scratch
finish-write-metrics-ready-gate	if [ -n "$metrics_ready" ] && [ "$previewing" = 0 ] && [ -n "${TMPCLEANER_METRICS:-}" ]; then	if [ "$previewing" = 0 ] && [ -n "${TMPCLEANER_METRICS:-}" ]; then	FAIL: clean must reject --summary-only with exit 2 before config or scratch setup
finish-write-metrics-preview-gate	if [ -n "$metrics_ready" ] && [ "$previewing" = 0 ] && [ -n "${TMPCLEANER_METRICS:-}" ]; then	if [ -n "$metrics_ready" ] && [ -n "${TMPCLEANER_METRICS:-}" ]; then	FAIL: raw inventory must be unique sorted NUL records with exact held paths and no synthetic exclusions
signal-trap-hup	trap 'failure=signal; exit 129' HUP	:	FAIL: a HUP-killed run must exit 129, report signal failure in metrics and JSON, and remove its scratch directory
signal-trap-int	trap 'failure=signal; exit 130' INT	:	FAIL: a INT-killed run must exit 130, report signal failure in metrics and JSON, and remove its scratch directory
check-override-note-block-above	if (length(best_root) < length(blocked_root)) {	if (0) {	FAIL: --check override note must ignore a parent d rule blocked by an unaged child d rule
check-override-note-under-keep	if (keeps[i] == "" || !under(root, keeps[i])) continue	if (keeps[i] == "") continue	FAIL: --check --with-sources must tag a print_cleanup_source %T failure without partial rule or scratch diagnostics
check-override-note-unaged-only	if (!(6 in f) || rule_age(f[6]) == "") keeps[++configured] = literal_path(f[2])	keeps[++configured] = literal_path(f[2])	FAIL: --check must not treat an aged x ancestor as a protective exclusion (
check-multi-driver-gate	if [ "$driver_count" -gt 1 ]; then	if false; then	FAIL: --check must attribute the blocking aged x rule when multiple active aged x drivers are retained
check-multi-driver-single-retained	if [ "$retained_count" -eq 1 ]; then	if false; then	FAIL: --check --with-sources must attribute a longer nested aged x rule under standalone aged x
check-multi-driver-subset-retained	elif [ "$retained_count" -gt 1 ]; then	elif false; then	FAIL: --check must attribute the blocking aged x rule when multiple active aged x drivers are retained
config-fingerprint-stat-deref	LC_ALL=C stat -L --printf '%d:%i:%s:%y:%z:%n\0' -- "$@" 2>/dev/null	LC_ALL=C stat --printf '%d:%i:%s:%y:%z:%n\0' -- "$@" 2>/dev/null	FAIL: real run must refuse cleanup when configuration changes during preparation (edit-link-dropin)
config-fingerprint-conf-d-dir	set -- "$@" "$conf_d"	:	FAIL: real run must refuse cleanup when configuration changes during preparation (remove-confd-env)
status-timer-need-reload	warn_need_reload tmpcleaner.timer	:	FAIL: --status must warn with exit 0 when tmpcleaner.timer has NeedDaemonReload=yes
status-timer-target-loaded	loaded:*)	*)	FAIL: --status must ignore the target when the timer is not loaded
status-timer-target-known	loaded:|loaded:n/a|loaded:unknown) ;;	loaded:) ;;	FAIL: --status must preserve prose for the expected timer target, an alias or an unavailable target (unknown)
status-timer-target-aliases	case " tmpcleaner.service $status_service_names " in	case " tmpcleaner.service " in	FAIL: --status must preserve prose for the expected timer target, an alias or an unavailable target (cleaner-alias.service)
status-timer-target-exact	*" $unit_target "*)	*"$unit_target"*)	FAIL: --status must warn about a different timer target with exit 0 (enabled:active)
status-timer-target-hint	if [ "$unit_load" = loaded ] && [ -z "$status_timer_target" ]; then	if [ "$unit_load" = loaded ]; then	FAIL: --status must omit the hint for a timer targeting a different unit (disabled:inactive)
status-timer-target-warning	if [ -n "$status_timer_target" ]; then	if false; then	FAIL: --status --json must collect the timer target warning and omit the hint with exit 0 (enabled:active)
status-service-unit-file-query	show_unit tmpcleaner.service LoadState,UnitFileState,	show_unit tmpcleaner.service LoadState,	FAIL: --status --json must emit one fixed-schema readiness record with exit 0
status-service-sub-state-query	ActiveState,SubState,Result,	ActiveState,Result,	FAIL: --status --json must emit one fixed-schema readiness record with exit 0
status-service-unloaded-states	[ "$unit_load" = loaded ] || unit_file='' unit_sub=''	:	FAIL: --status --json must keep the unit file state and sub state null for a service that is not loaded (masked)
status-service-need-reload	warn_need_reload tmpcleaner.service	:	FAIL: --status must warn with exit 0 when tmpcleaner.service has NeedDaemonReload=yes
status-sandbox-path-modifier-colon	sub(/^[-+:]+/, "", p)	sub(/^[-+]+/, "", p)	FAIL: --status must accept ReadWritePaths=:/tmp as covering /tmp under ProtectSystem=strict
status-sandbox-path-modifier-minus	sub(/^[-+:]+/, "", p)	sub(/^[+:]+/, "", p)	FAIL: --status must accept ReadWritePaths=-/tmp as covering /tmp under ProtectSystem=strict
status-sandbox-path-whole-component	return target == entry || substr(target, 1, length(entry) + 1) == entry "/"	return target == entry || substr(target, 1, length(entry)) == entry	FAIL: --status must enforce whole-component matching for /dev under ProtectSystem=strict
status-sandbox-tmp-protect-system	} else if (ps == "strict" && tmp_rw == 0) {	} else if (0 && ps == "strict" && tmp_rw == 0) {	FAIL: --status must warn when ProtectSystem=strict lacks ReadWritePaths= covering /tmp ()
status-sandbox-tmp-readonly-paths	if (tmp_ro > tmp_rw) {	if (0 && tmp_ro > tmp_rw) {	FAIL: --status must warn when ReadOnlyPaths=/tmp covers /tmp without ReadWritePaths=
status-sandbox-same-path-readonly-paths	for (i = 1; i <= ro_n; i++) read_only[ro_paths[i]] = 1	for (i = 1; i <= 0; i++) read_only[ro_paths[i]] = 1	FAIL: --status --require-ready must let ReadOnlyPaths= win over ReadWritePaths= for the same path (/tmp|/tmp)
status-sandbox-same-path-strict	if (ps == "strict") read_only["/"] = 1	if (0) read_only["/"] = 1	FAIL: --status must warn when ProtectSystem=strict lacks ReadWritePaths= covering /tmp (/)
status-sandbox-same-path-full	if (ps == "full") read_only["/etc"] = 1	if (0) read_only["/etc"] = 1	FAIL: --status must let ProtectSystem=full win over ReadWritePaths=/etc for the metrics directory
status-sandbox-same-path-full-only	if (ps == "full") read_only["/etc"] = 1	read_only["/etc"] = 1	FAIL: --status must let ReadWritePaths=/etc lift ProtectSystem=strict for metrics directory /etc/metrics
status-sandbox-same-path-yes	if (ps == "full" || ps == "yes") read_only["/usr"]	if (ps == "full") read_only["/usr"]	FAIL: --status must let ProtectSystem=yes win over ReadWritePaths=/usr for the metrics directory
status-sandbox-same-path-home	if (ph == "read-only") read_only["/home"]	if (0) read_only["/home"]	FAIL: --status must let ProtectHome=read-only win over ReadWritePaths=/home for the metrics directory
status-sandbox-same-path-unit-dir	drop_read_only()  # the entries added since	# none	FAIL: --status must let ReadOnlyPaths=/run/tmpcleaner win over RuntimeDirectory=tmpcleaner for the metrics directory
status-sandbox-metrics-protect-system	} else if (ps_ro > mdir_rw) {	} else if (0 && ps_ro > mdir_rw) {	FAIL: --status must warn when ProtectSystem=strict blocks metrics directory (/tmp)
status-sandbox-metrics-protect-system-tmp	if (!path_covers("/dev", mdir) &&	if (!path_covers("/tmp", mdir) && !path_covers("/dev", mdir) &&	FAIL: --status must warn when ProtectSystem=strict blocks metrics directory /tmp without ReadWritePaths=
status-sandbox-metrics-strict-home	!path_covers("/home", mdir) && !path_covers("/root", mdir) && !path_covers("/run/user", mdir) &&	1 &&	FAIL: --status must leave metrics directory /home/alice/metrics to ProtectHome=no under ProtectSystem=strict
status-sandbox-metrics-private-tmp	if (ENVIRON["UNIT_PRIVATE_TMP"] != "" && ENVIRON["UNIT_PRIVATE_TMP"] != "no") {	if (0) {	FAIL: --status must not report PrivateTmp=yes metrics under /tmp as blocked by ProtectSystem=strict
status-sandbox-metrics-protect-system-full	} else if (ps == "full") {	} else if (0 && ps == "full") {	FAIL: --status must warn when ProtectSystem=full blocks metrics directory under /etc
status-sandbox-metrics-protect-system-yes	} else if (ps == "yes") {	} else if (0 && ps == "yes") {	FAIL: --status must warn when ProtectSystem=yes blocks metrics directory under /usr
status-sandbox-metrics-readonly-paths	if (mdir_ro > mdir_rw) {	if (0 && mdir_ro > mdir_rw) {	FAIL: --status must warn when ReadOnlyPaths= blocks metrics directory
status-sandbox-metrics-state-dir	rw_n = add_unit_dirs(ENVIRON["UNIT_STATE_DIR"], "/var/lib", rw_paths, rw_n)	rw_n = rw_n	FAIL: --status must treat StateDirectory=node_exporter/textfile_collector as writable for /var/lib/node_exporter/textfile_collector/m.prom
status-sandbox-metrics-dir-symlink-strip	sub(/:.*$/, "", w)	sub(/$/, "", w)	FAIL: --status must treat RuntimeDirectory=tmpcleaner:alias as writable for /run/tmpcleaner/sub/m.prom
status-sandbox-metrics-protect-home	if (home_ro > 0 && (ph != "read-only" || home_ro > mdir_rw)) {	if (0 && home_ro > 0 && (ph != "read-only" || home_ro > mdir_rw)) {	FAIL: --status must warn when ProtectHome=yes blocks metrics directory /home/alice/metrics
status-sandbox-metrics-protect-home-hard	if (home_ro > 0 && (ph != "read-only" || home_ro > mdir_rw)) {	if (home_ro > 0 && home_ro > mdir_rw) {	FAIL: --status must still warn when ProtectHome=yes hides metrics directory even with ReadWritePaths=
status-sandbox-metrics-protect-home-ro-override	if (home_ro > 0 && (ph != "read-only" || home_ro > mdir_rw)) {	if (home_ro > 0) {	FAIL: --status must let ReadWritePaths= override ProtectHome=read-only for metrics directory
status-metrics-runtime-dir-warning	if (ENVIRON["UNIT_RUNTIME_PRESERVE"] != "yes" && max_cover(rt_dirs, rt_n, mdir) > 0) {	if (0 && ENVIRON["UNIT_RUNTIME_PRESERVE"] != "yes" && max_cover(rt_dirs, rt_n, mdir) > 0) {	FAIL: --status must warn when the metrics directory is in RuntimeDirectory= (shipped, RuntimeDirectoryPreserve=no)
status-metrics-runtime-dir-preserve	if (ENVIRON["UNIT_RUNTIME_PRESERVE"] != "yes" && max_cover(rt_dirs, rt_n, mdir) > 0) {	if (max_cover(rt_dirs, rt_n, mdir) > 0) {	FAIL: --status must not warn about RuntimeDirectory= metrics with RuntimeDirectoryPreserve=yes
status-metrics-runtime-dir-preserve-parse	RuntimeDirectoryPreserve=*) unit_runtime_preserve=$unit_value ;;	RuntimeDirectoryPreserve=*) ;;	FAIL: --status must not warn about RuntimeDirectory= metrics with RuntimeDirectoryPreserve=yes
status-metrics-runtime-dir-early-return	{ [ -z "$status_mdir" ] || [ -z "$unit_runtime_dir" ] || [ "$unit_runtime_preserve" = yes ]; }; then	:; then	FAIL: --status must warn when the metrics directory is in RuntimeDirectory= (bare, RuntimeDirectoryPreserve=no)
status-metrics-runtime-dir-cover	rt_n = add_unit_dirs(ENVIRON["UNIT_RUNTIME_DIR"], "/run", rt_dirs, 0)	rt_n = add_unit_dirs(ENVIRON["UNIT_RUNTIME_DIR"], "/", rt_dirs, 0)	FAIL: --status must warn when the metrics directory is in RuntimeDirectory= (shipped, RuntimeDirectoryPreserve=no)
status-metrics-dir-unit-created	if ! status_unit_creates_mdir && ! path_hidden "$status_mdir"; then	if :; then	FAIL: --status --require-ready must accept a missing metrics directory that StateDirectory=tmpcleaner-status-fixture creates
status-metrics-dir-unit-absent	[ ! -e "$status_mdir" ] && [ ! -L "$status_mdir" ] || return 1	:	FAIL: --status must still call a metrics directory missing when no tmpcleaner.service *Directory= creates it (ConfigurationDirectory=passwd, /etc/passwd/m.prom)
status-metrics-dir-unit-systemd	[ "$status_systemd" = 1 ] || return 1	:	FAIL: --status must warn on a missing metrics collector directory from --env-file even without systemd
status-metrics-dir-unit-loaded	[ "$unit_load" = loaded ] || return 1	:	FAIL: --status must still call a metrics directory missing when no tmpcleaner.service *Directory= creates it (LoadState=masked, /var/lib/tmpcleaner-status-fixture/m.prom)
status-metrics-dir-unit-parent	if (path_covers(mdir, dirs[i]) || path_covers(mdir_real, dirs[i])) return 1	if (mdir == dirs[i] || mdir_real == dirs[i]) return 1	FAIL: --status --require-ready must accept a missing metrics directory that CacheDirectory=tmpcleaner-status-fixture/textfile creates
status-metrics-dir-unit-runtime	if (creates(ENVIRON["UNIT_RUNTIME_DIR"], "/run") ||	if (0 ||	FAIL: --status --require-ready must accept a missing metrics directory that a preserved RuntimeDirectory=tmpcleaner-status-fixture creates
status-metrics-dir-unit-state	creates(ENVIRON["UNIT_STATE_DIR"], "/var/lib") ||	0 ||	FAIL: --status --require-ready must accept a missing metrics directory that StateDirectory=tmpcleaner-status-fixture creates
status-metrics-dir-unit-cache	creates(ENVIRON["UNIT_CACHE_DIR"], "/var/cache") ||	0 ||	FAIL: --status --require-ready must accept a missing metrics directory that CacheDirectory=tmpcleaner-status-fixture/textfile creates
status-metrics-dir-unit-logs	creates(ENVIRON["UNIT_LOGS_DIR"], "/var/log") ||	0 ||	FAIL: --status --require-ready must accept a missing metrics directory that LogsDirectory="tmpcleaner-status-fixture/a b" creates
status-metrics-dir-unit-config	creates(ENVIRON["UNIT_CONFIG_DIR"], "/etc"))	0)	FAIL: --status --require-ready must accept a missing metrics directory that ConfigurationDirectory=other tmpcleaner-status-fixture:alias creates
status-metrics-dir-unit-resolved	mdir_real = norm_path(ENVIRON["STATUS_MDIR_REAL"])	mdir_real = mdir	FAIL: --status --require-ready must accept a missing metrics directory /var/run/tmpcleaner-status-fixture that a preserved RuntimeDirectory=tmpcleaner-status-fixture creates
status-sandbox-metrics-resolved	status_mdir_real=$resolved_path	:	FAIL: --status must warn when ProtectSystem=full blocks a metrics directory reached through a symlink to /etc
status-sandbox-metrics-cover-real	best = max_cover(list, count, mdir)	best = 0	cover a metrics directory reached through a symlink
status-sandbox-metrics-cover-lex	lex = max_cover(list, count, mdir_lex)	lex = 0	cover a metrics directory reached through a symlink
status-sandbox-metrics-home-real	if (path_covers("/home", mdir) || path_covers("/root", mdir) ||	if (0 ||	FAIL: --status must warn when ProtectHome=yes blocks a metrics directory reached through a symlink to /root
status-dynamic-user-warning	if [ "$unit_dynamic_user" = yes ]; then	if false; then	FAIL: --status must warn with exit 0 when tmpcleaner.service has DynamicUser=yes
status-nonroot-user-warning	*) status_line warning "tmpcleaner.service has User=$unit_user; running as a non-root user hides other users' open files from in-use protection" ;;	*) ;;	FAIL: --status must warn with exit 0 when tmpcleaner.service has non-root User=tmpcleaner
status-private-pids-warning	if [ "$unit_private_pids" = yes ]; then	if false; then	FAIL: --status must warn once with exit 0 when tmpcleaner.service has PrivatePIDs=yes
status-private-users-warning	if [ "$unit_private_users" = yes ]; then	if false; then	FAIL: --status must warn once with exit 0 when tmpcleaner.service has PrivateUsers=yes
status-no-ptrace-warning	if [ -n "$unit_lacks_ptrace" ]; then	if false; then	FAIL: --status must warn once with exit 0 when tmpcleaner.service has CapabilityBoundingSet=
status-no-ptrace-test	*' cap_sys_ptrace '*) ;;	'') ;;	FAIL: --status --require-ready must accept tmpcleaner.service with CapabilityBoundingSet=cap_sys_ptrace
early-write-message	tmpcleaner: cannot write a scratch file	tmpcleaner:	FAIL: --check must exit 2 with empty stdout when early scratch write fails (full-scratch-paths)
check-verdict-removed-write	printf 'would be removed: %s\n' "$shown" || check_error 'cannot write the verdict'	printf 'would be removed: %s\n' "$shown" || exit 2	FAIL: --check must exit 2 when it cannot publish the verdict for
check-verdict-kept-write	printf 'kept: %s\n' "$shown" || check_error 'cannot write the verdict'	printf 'kept: %s\n' "$shown" || exit 2	FAIL: --check must exit 2 when it cannot publish the verdict for
in-use-list-write	cat "$scratch/export-sorted"	cat "$scratch/export-sorted" || :	FAIL: --print-in-use0 must exit 1 when it cannot write its list
markers-list-write	cat "$scratch/markers-sorted"	cat "$scratch/markers-sorted" || :	FAIL: --print-markers0 must exit 1 when it cannot write its list
expired-markers-list-write	cat "$scratch/expired-markers-sorted"	cat "$scratch/expired-markers-sorted" || :	FAIL: --print-expired-markers0 must exit 1 when it cannot write its list
holders-list-write	cat "$scratch/holders-sorted"	cat "$scratch/holders-sorted" || :	FAIL: --print-holders0 must exit 1 when it cannot write its list
rules-list-write	cat "$scratch/rules"	cat "$scratch/rules" || :	FAIL: --print-rules must exit 1 when it cannot write its list
removable-list-write	cat "$scratch/removable"	cat "$scratch/removable" || :	FAIL: --print-removable0 must exit 1 when it cannot write its list
reasons-list-write	cat "$scratch/reasons" || exit 2	cat "$scratch/reasons" || :	FAIL: --check0 --with-reasons must exit 2 when it cannot write its list
status-record-write	"$scratch/status-records" || scratch_write_failed	"$scratch/status-records" || exit 1	FAIL: --status --json must exit 1 and name the failed scratch write when its records cannot be stored
status-report-write	cannot write the --status report	cannot write	FAIL: --status must exit 1 and name the failed report write when stdout is full
finish-unwritable-stderr	[ "$exit_status" -ne 1 ] || exit_status=$errstatus	:	FAIL: --check must exit 2 when stderr cannot take its diagnostic (no-conf)
early-check-errstatus	--check|--check0) errstatus=2 ;; esac	--check0) errstatus=2 ;; esac	FAIL: --check must exit 2 when stderr cannot take its diagnostic (wrong-option)
check0-verdict-status	errstatus=1 # 1 is the verdict of --check0 here.	:	FAIL: --check0 must still exit 1 for a kept path when stderr is full
check-verdict-status	errstatus=1 # 1 is the verdict of --check here.	:	FAIL: --check must report a link with a rule of its own as kept while its target is in use
pressure-percent-only-full-stderr	ignoring TMPCLEANER_FULL_PERCENT" >&2 || :	ignoring TMPCLEANER_FULL_PERCENT" >&2	FAIL: --check must give its verdict when stderr cannot take the pressure message (TMPCLEANER_FULL_PERCENT=40)
pressure-age-only-full-stderr	ignoring TMPCLEANER_FULL_AGE" >&2 || :	ignoring TMPCLEANER_FULL_AGE" >&2	FAIL: --check must give its verdict when stderr cannot take the pressure message (TMPCLEANER_FULL_AGE=1h)
pressure-below-full-stderr	keeping the configured age" >&2 || :	keeping the configured age" >&2	FAIL: --check must give its verdict when stderr cannot take the pressure message (TMPCLEANER_FULL_PERCENT=60 TMPCLEANER_FULL_AGE=1h)
pressure-active-full-stderr	using age $TMPCLEANER_AGE" >&2 || :	using age $TMPCLEANER_AGE" >&2	FAIL: a run must clean when stderr cannot take the pressure message (TMPCLEANER_FULL_PERCENT=40 TMPCLEANER_FULL_AGE=1h)
status-exec-condition-skipped	if [ "$unit_active" != failed ] && [ "$unit_result" = exec-condition ]; then	if false; then	FAIL: --status must report a run that ExecCondition= skipped as skipped unless the unit failed (inactive)
status-exec-condition-failed-unit	if [ "$unit_active" != failed ] && [ "$unit_result" = exec-condition ]; then	if [ "$unit_result" = exec-condition ]; then	FAIL: --status must report a run that ExecCondition= skipped as skipped unless the unit failed (failed)
status-age-exec-condition	Result=exec-condition) status_age_result= ;;	Result=exec-condition) status_age_result=exec-condition ;;	FAIL: --status --max-run-age must not call a run that ExecCondition= skipped failed unless the unit failed (inactive)
cleanup-timeout-foreground	set -- env LC_ALL=C timeout --foreground -k 10 "$TMPCLEANER_CLEANUP_TIMEOUT"	set -- env LC_ALL=C timeout -k 10 "$TMPCLEANER_CLEANUP_TIMEOUT"	FAIL: Ctrl-C must stop a cleanup under TMPCLEANER_CLEANUP_TIMEOUT before it removes anything
filter-protected-link-rule	else if (lexical != canonical && action !~ /!/) emit("x " quoted_target(lexical, "cleanup rule path"))	else if (0) emit("")	FAIL: a run must keep a link that has a L rule of its own (busy target)
filter-protected-link-boot-only	else if (lexical != canonical && action !~ /!/) emit("x " quoted_target(lexical, "cleanup rule path"))	else if (lexical != canonical) emit("x " quoted_target(lexical, "cleanup rule path"))	FAIL: a run must keep exactly the links that have a rule of their own outside the boot (busy target)
filter-protected-link-quoting	else if (lexical != canonical && action !~ /!/) emit("x " quoted_target(lexical, "cleanup rule path"))	else if (lexical != canonical && action !~ /!/) emit("x " quote_tmpfiles(lexical))	FAIL: a run must keep exactly the links that have a rule of their own outside the boot (busy target)
EOF
}

selected() {
	candidate=$1
	shift
	[ "$#" -eq 0 ] && return 0
	for arg do
		[ "$arg" != "$candidate" ] || return 0
	done
	return 1
}

# Succeed when one line of the suite output both starts with "FAIL: " and holds
# the expected text. The text on any other line proves nothing: a diagnostic
# that tmpcleaner printed is not a check that failed on it.
expected_fail_line() {
	grep -aF -- "$expect" "$copy/suite.out" | grep -aq '^FAIL: '
}

# Print tmpcleaner with $old replaced by $new. Fail when $old does not match
# exactly once.
print_mutant() {
	OLD=$old NEW=$new LC_ALL=C gawk '
		BEGIN {
			old = ENVIRON["OLD"]
			rep = ENVIRON["NEW"]
			if (old == "") exit 2
		}
		{
			buf = buf $0 "\n"
		}
		END {
			pos = index(buf, old)
			if (!pos) exit 2
			rest = substr(buf, pos + length(old))
			if (index(rest, old)) exit 3
			printf "%s%s%s", substr(buf, 1, pos - 1), rep, rest
		}
	' "$workdir/tree/tmpcleaner"
}

# Start the suite of $copy in the background, so that a signal can end it. The
# arguments go to env.
start_suite() {
	# On a busy host run_mutated_suite can read this file before the job has created it.
	: > "$copy/suite.out"
	# The shell starts a background job with INT and QUIT ignored; reset them so
	# the suite's signal checks see what a foreground run sees.
	starting=1
	(cd "$copy" && [ ! -e "$workdir/stop" ] && exec env --default-signal=INT,QUIT "$@" sh tests/test.sh) \
		< /dev/null > "$copy/suite.out" 2>&1 &
	suite_pid=$!
	note_job
}

# Wait for that suite and set suite_status.
finish_suite() {
	suite_status=0
	wait "$suite_pid" || suite_status=$?
	pids=
}

# Run the mutated suite and set suite_status. Once it has printed the expected
# FAIL line, give it about two seconds to end by itself and then end it with
# TERM, which still runs its cleanup trap. That line alone settles a non-zero
# exit: the suite sets fail=1 or exits 1 wherever it prints one. The expected
# text on any other line proves nothing, so such a suite runs to its end.
run_mutated_suite() {
	start_suite TMPCLEANER_MUTATING=1
	grace=10
	while kill -0 "$suite_pid" 2>/dev/null; do
		if expected_fail_line; then
			if [ "$grace" -eq 0 ]; then
				kill -TERM "$suite_pid" 2>/dev/null || :
				break
			fi
			grace=$((grace - 1))
		fi
		sleep 0.2
	done
	finish_suite
}

# End the background jobs of this shell and wait for their cleanup. A job that
# has just been forked can still have the traps of this shell and lose the
# signal, so each job looks for the stop mark before it goes to work. The shell
# reaps a job as soon as it ends, and its process ID can then go to another
# program: signal only the processes that are still children of this shell.
end_jobs() {
	trap '' HUP INT QUIT TERM
	children=
	for pid in $pids; do
		! grep -qx "PPid:$tab$self" "/proc/$pid/status" 2>/dev/null || children="$children $pid"
	done
	pids=$children
	[ -n "$pids" ] || return 0
	mkdir "$workdir/stop" 2>/dev/null || :
	# shellcheck disable=SC2086 # a list of process IDs
	{ kill -TERM $pids 2>/dev/null || :; wait $pids 2>/dev/null || :; }
}

# Exit on a signal, but not between the start of a job and the note of its
# process ID, or end_jobs would miss that job; note_job exits then.
on_signal() {
	stopped=$1
	[ -n "$starting" ] || exit "$1"
}

note_job() {
	pids="$pids $!"
	starting=
	[ -z "$stopped" ] || exit "$stopped"
}

# Make $1 the action at the end of this shell, and end it on a signal.
set_traps() {
	pids=
	starting=
	stopped=
	# $$ is the process ID of the driver in its background jobs too.
	read -r self _ < /proc/self/stat
	# shellcheck disable=SC2064 # $1 is the action itself
	trap "$1" EXIT
	trap 'on_signal 129' HUP
	trap 'on_signal 130' INT
	trap 'on_signal 131' QUIT
	trap 'on_signal 143' TERM
}

# Run every $jobs-th selected row, from row $1 on, in a copy of the tree. The
# other arguments are the selected names. This is a background job: a subshell
# has no traps of its own, so set them, or a stopped driver leaves a suite behind.
run_rows() {
	set_traps end_jobs
	[ ! -e "$workdir/stop" ] || exit 1
	job=$1
	shift
	copy=$workdir/$job
	cp -R -- "$workdir/tree" "$copy"
	row=0
	killed=0
	survived=0
	errors=0
	while IFS=$tab read -r name old new expect; do
		[ -n "$name" ] || continue
		selected "$name" "$@" || continue
		row=$((row + 1))
		[ $((row % jobs)) -eq $((job % jobs)) ] || continue
		# A driver that was killed ran no trap, and nobody reads the verdicts any more.
		kill -0 "$$" 2>/dev/null || exit 1
		replace_status=0
		print_mutant > "$copy/tmpcleaner" || replace_status=$?
		if [ "$replace_status" -ne 0 ]; then
			echo "ERROR $name: replacement anchor did not match exactly once (status $replace_status)"
			errors=$((errors + 1))
			continue
		fi

		run_mutated_suite
		if [ "$suite_status" -eq 0 ]; then
			echo "SURVIVED $name: suite exited 0 (expected: $expect)"
			survived=$((survived + 1))
		elif expected_fail_line; then
			echo "KILLED $name: $expect"
			killed=$((killed + 1))
		else
			reason="first failure: $(grep -a -m1 '^FAIL: ' "$copy/suite.out")" ||
				reason="last output: $(tail -n 1 "$copy/suite.out")"
			# Not echo: that line may hold backslashes, which some shells expand.
			printf '%s\n' "ERROR $name: suite exited $suite_status without expected failure: $expect; $reason"
			errors=$((errors + 1))
		fi
	done < "$workdir/cases"
	echo "$killed $survived $errors" > "$workdir/$job.counts"
}

jobs=1
if [ "${1-}" = -j ]; then
	case ${2-} in
		'' | 0* | *[!0-9]* | ?????*)
			echo 'usage: test-mutations.sh [-j JOBS] [NAME...], JOBS is a whole number from 1 to 9999' >&2
			exit 2
			;;
	esac
	jobs=$2
	shift 2
fi

# When the driver itself is stopped, end its jobs before removing their copies.
workdir=$(mktemp -d)
set_traps 'end_jobs; rm -rf "$workdir"'

cases > "$workdir/cases"
# read takes two tabs in a row for one, so an empty field would move those after it.
if LC_ALL=C grep -avE "^([^$tab]+(${tab}[^$tab]+){3})?\$" "$workdir/cases" >&2; then
	echo 'test-mutations.sh: a row needs four fields that are not empty' >&2
	exit 2
fi

total=0
killed=0
survived=0
errors=0

for arg do
	found=0
	while IFS=$tab read -r name _ _ _; do
		[ -n "$name" ] || continue
		if [ "$name" = "$arg" ]; then
			found=1
			break
		fi
	done < "$workdir/cases"
	if [ "$found" -eq 0 ]; then
		echo "ERROR $arg: unknown mutation case"
		total=$((total + 1))
		errors=$((errors + 1))
	fi
done

# Every suite runs in a copy of this tree, so an edit during the run reaches none.
mkdir "$workdir/tree"
(
	cd "$here" &&
	git ls-files -z | xargs -0 cp --parents -t "$workdir/tree" --
)

# Count the selected rows here: a job that dies must not lower the total.
rows=0
applies=0
while IFS=$tab read -r name old new expect; do
	[ -n "$name" ] || continue
	selected "$name" "$@" || continue
	rows=$((rows + 1))
	[ "$applies" -eq 1 ] || ! print_mutant > /dev/null || applies=1
done < "$workdir/cases"
total=$((total + rows))

if [ "$applies" -eq 1 ]; then
	copy=$workdir/control
	cp -R -- "$workdir/tree" "$copy"
	start_suite -u TMPCLEANER_MUTATING
	finish_suite
	if [ "$suite_status" -ne 0 ]; then
		cat "$copy/suite.out" >&2
		echo 'test-mutations.sh: control suite failed on unchanged copy' >&2
		exit 1
	fi
fi

job=0
while [ "$job" -lt "$jobs" ] && [ "$job" -lt "$rows" ]; do
	job=$((job + 1))
	starting=1
	run_rows "$job" "$@" &
	note_job
done
for pid in $pids; do
	wait "$pid" || echo 'test-mutations.sh: a job ended early; its rows are not counted' >&2
done
pids=
while [ "$job" -gt 0 ]; do
	if [ -f "$workdir/$job.counts" ]; then
		read -r job_killed job_survived job_errors < "$workdir/$job.counts"
		killed=$((killed + job_killed))
		survived=$((survived + job_survived))
		errors=$((errors + job_errors))
	fi
	job=$((job - 1))
done

echo "summary: $killed/$total killed, $survived survived, $errors errors"
[ "$total" -gt 0 ] && [ "$killed" -eq "$total" ] && [ "$survived" -eq 0 ] && [ "$errors" -eq 0 ]
