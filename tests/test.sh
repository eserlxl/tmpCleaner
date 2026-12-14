#!/bin/sh
# Runs tmpcleaner with tmpcleaner.conf retargeted from /tmp to a scratch dir
# under /tmp (in-use detection only looks at /tmp paths). Birth and ctime
# cannot be backdated, so the test drops b/B/c/C from the age-by field and
# keeps the rest as configured. Fixtures for unrelated features select directory
# timestamps explicitly so they can also run without private mount privileges.
set -eu
unset TMPCLEANER_CONF_D TMPCLEANER_AGE TMPCLEANER_MARKER_AGE TMPCLEANER_MARKER_DEPTH TMPCLEANER_PROTECT_TMPDIR TMPCLEANER_REQUIRE_COMPLETE_SCAN TMPCLEANER_PREVIEW TMPCLEANER_MAX_SCAN_AGE TMPCLEANER_FULL_PERCENT TMPCLEANER_FULL_AGE TMPCLEANER_LIST TMPCLEANER_TOP TMPCLEANER_TOP_DEPTH TMPCLEANER_TOP_GROUP TMPCLEANER_SUMMARY TMPCLEANER_METRICS TMPCLEANER_INSTALL_ROOT JOURNAL_STREAM RUNTIME_DIRECTORY
here=$(cd "$(dirname "$0")/.." && pwd -P)
dir=
cfg=
dir2=
pids=
bindpoint=
detachpoint=
sockalias=
shmdir=
scope_outside=
ctrl_top=
marker_top=
suggest_plain=
suggest_awkward=
suggest_kept=
lowscratch=
failscratch=
preview_root=
rt_dir=
private_tmp_top=
tie_tops=
trap 'kill $pids 2>/dev/null || :; wait $pids 2>/dev/null || :; chmod -R u+rwX -- ${dir:+"$dir"} ${cfg:+"$cfg"} 2>/dev/null || :; rm -rf "$dir" "$cfg" "$dir2" "$bindpoint" "$detachpoint" "$sockalias" "$shmdir" "$scope_outside" "$ctrl_top" "$marker_top" "$suggest_plain" "$suggest_awkward" "$suggest_kept" "$lowscratch" "$failscratch" "$preview_root" "$rt_dir" "$private_tmp_top" $tie_tops' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

dir=$(mktemp -d /tmp/tmpcleaner-test.XXXXXX)
can_execute() { "$@" >/dev/null 2>&1; }
# The PATH shims and compiled helpers need a private directory that permits exec.
for base in "${TMPDIR:-}" /tmp /var/tmp "${XDG_RUNTIME_DIR:-}" /dev/shm "${HOME:-}"; do
	[ -n "$base" ] || continue
	base=$(realpath -e -- "$base" 2>/dev/null) || continue
	case "$base" in "$here"|"$here"/*) continue ;; esac
	cfg=$(mktemp -d -- "$base/tmpcleaner-tools.XXXXXX" 2>/dev/null) || continue
	if printf '#!/bin/sh\nexit 0\n' > "$cfg/probe" && chmod +x "$cfg/probe" &&
		can_execute "$cfg/probe"; then
		rm "$cfg/probe"
		break
	fi
	rm -rf -- "$cfg"
	cfg=
done
[ -n "$cfg" ] || { echo 'FAIL: cannot create executable temporary files for fixture tools'; exit 1; }
conf=$cfg/conf
shimdir=$cfg/bin
noawkdir=$cfg/no-awk
mkdir "$shimdir" "$noawkdir"
# Fail immediately if anything in the suite invokes bare awk instead of gawk.
cat > "$noawkdir/awk" <<'SHIM'
#!/bin/sh
: > "${0%/awk}/called"
echo 'non-GNU awk should not be invoked' >&2
exit 1
SHIM
chmod +x "$noawkdir/awk"
PATH=$noawkdir:$PATH
export PATH

# Run the package smoke test before installing the developer suite's PATH shims.
if ! pkg_check_out=$(sh "$here/tests/check-package.sh" 2>&1) || [ "$pkg_check_out" != PASS ]; then
	[ -z "$pkg_check_out" ] || printf '%s\n' "$pkg_check_out"
	echo 'FAIL: package smoke check must pass before PATH shims are installed'
	exit 1
fi
pkg_check_dir=$cfg/pkg-check
mkdir -p "$pkg_check_dir/tests"
cp -- "$here/tests/check-package.sh" "$pkg_check_dir/tests/check-package.sh"
cp -- "$here/tmpcleaner.conf" "$pkg_check_dir/tmpcleaner.conf"
for pkg_case in exclude-in-options exclude-moved-to-options exclude-from0-missing exclude-in-top-options prefix-in-filters prefix-missing-from-options; do
	if ! PKG_CASE=$pkg_case LC_ALL=C gawk '
		BEGIN { mode = ENVIRON["PKG_CASE"] }
		mode == "exclude-in-options" && /^  --prefix=PATH / {
			print
			print "  --exclude-extra=PATH     Misplaced exclusion option"
			mutated = 1
			next
		}
		mode == "exclude-moved-to-options" && /^  --exclude-prefix=PATH / {
			saved = $0
			next
		}
		mode == "exclude-moved-to-options" && /^  --prefix=PATH / && saved != "" {
			print
			print saved
			mutated = 1
			next
		}
		mode == "exclude-from0-missing" && /^  --exclude-from0=FILE / {
			mutated = 1
			next
		}
		mode == "exclude-in-top-options" && /^  --check0 / {
			print
			print "  --exclude-extra=PATH     Misplaced exclusion option"
			mutated = 1
			next
		}
		mode == "prefix-in-filters" && /^  --exclude-prefix=PATH / {
			print
			print "  --prefix=PATH            Misplaced prefix option"
			mutated = 1
			next
		}
		mode == "prefix-missing-from-options" && /^  --prefix=PATH / {
			mutated = 1
			next
		}
		{ print }
		END { exit !mutated }
	' "$here/tmpcleaner" > "$pkg_check_dir/tmpcleaner"; then
		echo "FAIL: could not construct misplaced-option help fixture ($pkg_case)"
		exit 1
	fi
	if pkg_check_out=$(sh "$pkg_check_dir/tests/check-package.sh" 2>&1) ||
		! printf '%s\n' "$pkg_check_out" | grep -Fq 'misclassified --prefix or --exclude-*'; then
		[ -z "$pkg_check_out" ] || printf '%s\n' "$pkg_check_out"
		echo "FAIL: package smoke check must reject misplaced help option ($pkg_case)"
		exit 1
	fi
done
rm -rf "$pkg_check_dir"

outside_tmpdir() {
	for base in /var/tmp /dev/shm "${TMPDIR:-}" "${XDG_RUNTIME_DIR:-}" "$cfg"; do
		[ -n "$base" ] || continue
		base=$(realpath -e -- "$base" 2>/dev/null) || continue
		case "$base" in /tmp|/tmp/*|"$here"|"$here"/*) continue ;; esac
		mktemp -d -- "$base/$1.XXXXXX" 2>/dev/null && return 0
	done
	echo 'FAIL: cannot create a temporary fixture outside /tmp' >&2
	return 1
}

forget_pid() {
	remaining_pids=
	for tracked_pid in $pids; do
		[ "$tracked_pid" = "$1" ] || remaining_pids="$remaining_pids $tracked_pid"
	done
	pids=$remaining_pids
}

gawk '$1 == "d" { gsub(/[bcBC]/, "", $6) } { print }' "$here/tmpcleaner.conf" |
	sed "s#/tmp#$dir#" > "$conf"
printf '%s' "$(cat "$conf")" > "$conf"

# df, stat, find, mktemp, and systemd-tmpfiles shims: every pressure or
# scan-failure test runs with $shimdir first on PATH. DF_SHIM_OUT holds the
# data line, DF_SHIM_STATUS the exit; STAT_SHIM_FAIL, FIND_SHIM_FAIL,
# MKTEMP_SHIM_FAIL, and CAT_SHIM_FAIL select which step fails; CAT_SHIM_OUT
# answers --cat-config and --tldr from a file.
cat > "$shimdir/df" <<'SHIM'
#!/bin/sh
[ "$*" = "--output=pcent,ipcent /tmp" ] || { echo "df shim: unexpected arguments: $*" >&2; exit 64; }
echo 'Use% IUse%'
cat "$DF_SHIM_OUT"
exit "${DF_SHIM_STATUS:-0}"
SHIM
cat > "$shimdir/stat" <<SHIM
#!/bin/sh
case "\${STAT_SHIM_FAIL:-}:\$*" in
	tmp:"-c %d /tmp"|cached:*--cached=always*) exit 1 ;;
	# Only the socket/TMPDIR check in verify(): the in-use batch prints %n before %F.
	verify:*"%d %i %F"*) exit 1 ;;
	verify-silent:*"%d %i %F"*) "$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /; exit 1 ;;
	# A successful exit must still account for every queued path.
	verify-short:*"%d %i %F"*) "$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /; exit 0 ;;
	verify-malformed:*"%d %i %F"*)
		"$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /
		if [ -n "\${STAT_SHIM_VERIFY_LINE:-}" ]; then
			printf '%s\n' "\$STAT_SHIM_VERIFY_LINE" >&2
		else
			printf "stat: cannot statx '/tmp/unclosed: No such file or directory\n" >&2
		fi
		exit 1 ;;
	verify-truncated:*"%d %i %F"*)
		"$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /
		printf '%s' "\${STAT_SHIM_VERIFY_LINE:-}" >&2
		exit 1 ;;
	verify-unexpected:*"%d %i %F"*)
		"$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /
		printf "stat: cannot statx '/tmp/unexpected-verify-path': No such file or directory\n" >&2
		exit 1 ;;
	verify-duplicate:*"%d %i %F"*)
		"$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /
		printf "stat: cannot statx '%s': No such file or directory\nstat: cannot statx '%s': No such file or directory\n" "\$STAT_SHIM_VERIFY_TARGET" "\$STAT_SHIM_VERIFY_TARGET" >&2
		exit 1 ;;
	verify-killed:*"%d %i %F"*) "$(command -v stat)" -L --cached=always --printf '%d %i %F %u %n\0' -- /; kill -KILL \$\$ ;;
	# A sentinel alone cannot explain a silent nonzero exit.
	silent:*"%n %F"*) "$(command -v stat)" -L --cached=always --printf '%d %i %n %F\0' -- /; exit 1 ;;
	# A batch cut after its sentinel, as an OOM kill would leave it.
	killed:*"%n %F"*) "$(command -v stat)" -L --cached=always --printf '%d %i %n %F\0' -- /; kill -KILL \$\$ ;;
esac
case "\$*" in
	*"%n %F"*) [ -z "\${STAT_SHIM_INUSE_DELAY:-}" ] || sleep "\$STAT_SHIM_INUSE_DELAY" ;;
	*"%d %i %F %u %n"*) [ -z "\${STAT_SHIM_VERIFY_LOG:-}" ] || printf '%s\0' "\$@" >> "\$STAT_SHIM_VERIFY_LOG" ;;
esac
if [ -n "\${STAT_SHIM_WORKER:-}" ]; then
	worker_task=/proc/\$STAT_SHIM_WORKER/task/\$STAT_SHIM_WORKER
	denied=
	for arg do
		shift
		if [ "\$arg" = "\$worker_task/fd/8" ]; then
			case "\$STAT_SHIM_VISIBILITY" in
				denied|denied-exited)
					printf "stat: cannot statx '%s': %s\n" "\$arg" "\${STAT_SHIM_VERIFY_REASON:-Permission denied}" >&2
					denied=1 ;;
			esac
			case "\$STAT_SHIM_VISIBILITY" in
				closed|exited|denied-exited)
					printf '%s\n' "\$STAT_SHIM_VISIBILITY" > "\$STAT_SHIM_COMMAND"
					tries=0
					# The parent shell may still have an exited worker to reap.
					while [ -L "\$arg" ] || { [ "\$STAT_SHIM_VISIBILITY" != closed ] &&
						[ -d "\$worker_task" ] && ! grep -Eq '^State:[[:space:]]+[ZX] ' "\$worker_task/status" 2>/dev/null; }; do
						tries=\$((tries + 1)); [ "\$tries" -lt 100 ] || exit 1
						sleep 0.01
					done ;;
			esac
			[ -z "\$denied" ] || continue
		fi
		set -- "\$@" "\$arg"
	done
	if [ "\$denied" = 1 ]; then "$(command -v stat)" "\$@"; exit 1; fi
fi
if [ -n "\${STAT_SHIM_VERIFY_DENY:-}" ]; then
	case "\$*" in
		*"%d %i %F %u %n"*)
			verify_denied=
			for arg do
				shift
				case "\$arg" in
					"\$STAT_SHIM_VERIFY_DENY"|/proc/"\${STAT_SHIM_VERIFY_WORKER:-}"/task/"\${STAT_SHIM_VERIFY_WORKER:-}"/root"\$STAT_SHIM_VERIFY_DENY")
						if [ -z "\${STAT_SHIM_VERIFY_ROOT_ONLY:-}" ] || [ "\$arg" != "\$STAT_SHIM_VERIFY_DENY" ]; then
							if [ -n "\${STAT_SHIM_VERIFY_LINE:-}" ]; then
								printf '%s\n' "\$STAT_SHIM_VERIFY_LINE" >&2
							else
								printf "stat: cannot statx '%s': %s\n" "\$arg" "\${STAT_SHIM_VERIFY_REASON:-Permission denied}" >&2
							fi
							verify_denied=1
							continue
						fi ;;
				esac
				set -- "\$@" "\$arg"
			done
			if [ "\$verify_denied" = 1 ]; then
				if [ -n "\${STAT_SHIM_VERIFY_COMMAND:-}" ] && [ -n "\${STAT_SHIM_VERIFY_WORKER:-}" ]; then
					verify_task=/proc/\$STAT_SHIM_VERIFY_WORKER/task/\$STAT_SHIM_VERIFY_WORKER
					printf 'exited\n' > "\$STAT_SHIM_VERIFY_COMMAND"
					tries=0
					while [ -d "\$verify_task" ] && ! grep -Eq '^State:[[:space:]]+[ZX] ' "\$verify_task/status" 2>/dev/null; do
						tries=\$((tries + 1)); [ "\$tries" -lt 100 ] || exit 1
						sleep 0.01
					done
				fi
				stat_rc=0
				"$(command -v stat)" "\$@" || stat_rc=\$?
				[ "\$stat_rc" -le 1 ] || exit "\$stat_rc"
				exit 1
			fi ;;
	esac
fi
if [ -n "\${STAT_SHIM_HIDE_TASKS:-}" ]; then
	for arg do
		case "\$arg" in
			/proc/"\$STAT_SHIM_HIDE_TASKS"/task/*) ;;
			*) set -- "\$@" "\$arg" ;;
		esac
		shift
	done
fi
if [ -n "\${STAT_SHIM_FOREIGN_DIR:-}" ]; then
	case "\$*" in
		*"%d %i %F %u %n"*)
			exec 4>&1
			awk_rc=0
			stat_rc=\$(
				{ { "$(command -v stat)" "\$@" 3>&- 4>&-; printf '%s\n' \$? >&3; } | LC_ALL=C "$(command -v gawk)" '
					BEGIN {
						RS = "\0"
						ORS = "\0"
						target = ENVIRON["STAT_SHIM_FOREIGN_DIR"]
						uid = ENVIRON["STAT_SHIM_FOREIGN_UID"]
					}
					{
						path = \$0
						sub(/^[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ /, "", path)
						if (split(\$0, f, " ") >= 5 && f[3] == "directory" && (path == target || (index(path, "/proc/") == 1 && length(path) > length(target) && substr(path, length(path) - length(target) + 1) == target && substr(path, 1, length(path) - length(target)) ~ "^/proc/[0-9]+(/task/[0-9]+)?/root$"))) {
							\$0 = f[1] " " f[2] " " f[3] " " uid " " path
						}
						print
					}
				' 3>&- >&4; } 3>&1
			) || awk_rc=\$?
			exec 4>&-
			[ "\$awk_rc" -eq 0 ] || exit "\$awk_rc"
			exit "\${stat_rc:-1}" ;;
	esac
fi
exec "$(command -v stat)" "\$@"
SHIM
cat > "$shimdir/find" <<SHIM
#!/bin/sh
if [ "\$1" = /proc ]; then
	[ -z "\${FIND_SHIM_PROC_LOG:-}" ] || printf '%s\n' /proc >> "\$FIND_SHIM_PROC_LOG"
	# Scan the test shell and its descendants, including nested socket holders.
	# Unrelated host processes may deny inspection even on an otherwise idle host.
	proc_tree() {
		printf '%s|' "\$1"
		children=
		read -r children 2>/dev/null < "/proc/\$1/task/\$1/children" || :
		for child in \$children; do proc_tree "\$child"; done
	}
	shift
	groups=\$(proc_tree "\$FIND_SHIM_TEST_PID")
	set -- -regex '/proc/[0-9]+' ! -regex "/proc/(\${groups%|})" -prune -o "\$@"
	if [ -n "\${FIND_SHIM_DENIED_DIR:-}" ]; then
		"$(command -v find)" /proc -nowarn -regextype posix-extended -path "\$FIND_SHIM_DENIED_DIR" -prune -o "\$@"
		printf "find: '%s': Permission denied\n" "\$FIND_SHIM_DENIED_DIR" >&2
		exit 1
	fi
	exec "$(command -v find)" /proc -nowarn -regextype posix-extended "\$@"
fi
case "\${FIND_SHIM_FAIL:-}:\$*" in
	snapshot-*-partial:*"-samefile"*)
		# The backend marker separates the walks even when both use the same find arguments.
		phase=before depth=1
		if [ -s "\$CLEAN_SHIM_MARKER" ]; then phase=after depth=0; fi
		case "\$FIND_SHIM_FAIL" in
			snapshot-"\$phase"-partial|snapshot-both-partial)
				walk_root=\$1; shift
				"$(command -v find)" "\$walk_root" -maxdepth "\$depth" "\$@"
				exit 1 ;;
		esac ;;
	markers:*"-name .tmpcleaner-keep"*) exit 2 ;;
	markers-partial:*"-maxdepth 3 "*"-name .tmpcleaner-keep"*) printf '%s\0' "\$FIND_SHIM_PARTIAL_MARKER"; exit 1 ;;
	markers-warn-fail:*"-maxdepth 6 "*"-name .tmpcleaner-keep"*) exit 2 ;;
	killed:/proc/self/ns/mnt*) "$(command -v find)" /proc/self/ns/mnt -maxdepth 0 -type l -printf '%p\0%l\0'; kill -KILL \$\$ ;;
	netns-fallback:/proc/self/ns/mnt*)
		for arg do
			case "\$arg" in
				/proc/*/ns/net)
					[ "\$(readlink "\$arg" 2>/dev/null)" = "\$FIND_SHIM_NETNS" ] || set -- "\$@" "\$arg" ;;
				*) set -- "\$@" "\$arg" ;;
			esac
			shift
		done
		"$(command -v find)" "\$@"
		printf '/proc/999999999/task/999999999/ns/net\0%s\0/proc/%s/task/%s/ns/net\0%s\0' "\$FIND_SHIM_NETNS" "\$FIND_SHIM_PID" "\$FIND_SHIM_PID" "\$FIND_SHIM_NETNS"
		exit 0 ;;
esac
if [ -n "\${FIND_SHIM_EXTRA_LINKS:-}" ] && [ "\${1:-}" = /proc/self/ns/mnt ]; then
	find_rc=0
	"$(command -v find)" "\$@" || find_rc=\$?
	cat "\$FIND_SHIM_EXTRA_LINKS" || exit 2
	exit "\$find_rc"
fi
# Complete-walk controls must not inherit unreadable host /tmp subtrees.
if [ "\$1" = /tmp ]; then
	shift
	walk_root=/tmp
	case "\$*" in
		*"-printf %D:%i %y %p\0")
			case "\${FIND_SHIM_FAIL:-}" in
				walk) exit 1 ;;
				walk-partial|walk-killed)
					"$(command -v find)" /tmp -maxdepth 0 -printf '%D:%i %y %p\0'
					[ -z "\${FIND_SHIM_WALK_ERR:-}" ] || printf '%s\n' "\$FIND_SHIM_WALK_ERR" >&2
					[ "\$FIND_SHIM_FAIL" != walk-killed ] || kill -KILL \$\$
					exit 1 ;;
			esac
			walk_root=\${FIND_SHIM_ROOT:-/tmp}
			if [ "\$walk_root" != /tmp ]; then
				"$(command -v find)" /tmp -maxdepth 0 -printf '%D:%i %y %p\0' || exit \$?
			fi
			if [ -n "\${FIND_SHIM_FOREIGN_PATH:-}" ]; then
				# Keep the held inode number, but report it on a different device.
				device=\$($(command -v stat) -c %d /tmp)
				set -- -nowarn -path "\$FIND_SHIM_FOREIGN_PATH" -printf "\$((device + 1)):%i %y %p\0" -o "\$@"
			fi ;;
		*"-maxdepth "[3-6]" "*"! -path /tmp/.tmpcleaner-keep -name .tmpcleaner-keep"*)
			walk_root=\${FIND_SHIM_ROOT:-/tmp}
			# A fixture root is already one level below /tmp.
			previous=
			for arg do
				case "\$previous" in
					-maxdepth) [ "\$walk_root" = /tmp ] || arg=\$((arg - 1)) ;;
				esac
				previous=\$arg
				shift; set -- "\$@" "\$arg"
			done ;;
		*"-name .tmpcleaner-keep -type f "*"-path /tmp/.tmpcleaner-keep "*"-print0")
			[ "\${FIND_SHIM_DEPTH_ONE_MARKER:-}" != 1 ] || printf '%s\0' /tmp/.tmpcleaner-keep ;;
	esac
	# Reading the host marker as a directory could change its access time.
	if [ "\$walk_root" = /tmp ]; then
		set -- -nowarn -path /tmp/.tmpcleaner-keep -prune -o "\$@"
	fi
	set -- "\$walk_root" "\$@"
fi
case "\${FIND_SHIM_FAIL:-}:\$*" in
	markers-unreadable:*"-name .tmpcleaner-keep"*) "$(command -v find)" "\$@"; exit 1 ;;
esac
# Age a marker right after each marker walk, as if its age crossed the limit mid-run.
if [ -n "\${FIND_SHIM_MARKER_AGE_AFTER:-}" ]; then
	case "\$*" in
		*"! -path /tmp/.tmpcleaner-keep -name .tmpcleaner-keep"*)
			marker_rc=0
			"$(command -v find)" "\$@" || marker_rc=\$?
			printf 'marker walk\n' >> "\$FIND_SHIM_MARKER_LOG" || exit 2
			"$(command -v touch)" -m -d '2 hours ago' -- "\$FIND_SHIM_MARKER_AGE_AFTER" || exit 2
			exit "\$marker_rc" ;;
	esac
fi
case "\$*" in
	*-fprintf*) [ -z "\${FIND_SHIM_FPRINTF_MARKER:-}" ] || : > "\$FIND_SHIM_FPRINTF_MARKER" ;;
esac
case "\$*" in
	*"-samefile"*) [ -z "\${FIND_SHIM_SNAPSHOT_DELAY:-}" ] || sleep "\$FIND_SHIM_SNAPSHOT_DELAY" ;;
esac
if [ -n "\${FIND_SHIM_CHECK_LOG:-}" ] && [ "\$1" != /tmp ] && [ "\$1" != /proc/self/ns/mnt ]; then
	printf '%s\n' "\$1" >> "\$FIND_SHIM_CHECK_LOG"
fi
if [ -n "\${FIND_SHIM_RACE:-}" ]; then
	"$(command -v find)" "\$@" || exit \$?
	for arg do
		[ "\$arg" != -ignore_readdir_race ] || exit 0
	done
	echo "find: '\$1/vanished': No such file or directory" >&2
	exit 1
fi
if [ -n "\${FIND_SHIM_XDEV_CHECK:-}" ] && [ "\$1" = "\$FIND_SHIM_XDEV_CHECK" ]; then
	for arg do
		if [ "\$arg" = -xdev ]; then
			exec "$(command -v find)" "\$@"
		fi
	done
	echo "find: missing -xdev for \$1" >&2
	exit 2
fi
if [ -n "\${FIND_SHIM_GLOB_BASE:-}" ] && [ "\${1:-}" = -H ] && [ "\${2:-}" = "\$FIND_SHIM_GLOB_BASE" ]; then
	[ -z "\${FIND_SHIM_GLOB_NO_SEARCH:-}" ] || chmod a-x -- "\$FIND_SHIM_GLOB_NO_SEARCH" || exit 2
	[ -z "\${FIND_SHIM_GLOB_REMOVE:-}" ] || rmdir -- "\$FIND_SHIM_GLOB_REMOVE" || exit 2
fi
exec "$(command -v find)" "\$@"
SHIM
cat > "$shimdir/mktemp" <<SHIM
#!/bin/sh
case "\${MKTEMP_SHIM_FAIL:-}:\$*" in
	primary:-d|both:-d|both:"-d -p /dev/shm") exit 1 ;;
	primary:"-d -p /dev/shm"|readonly:"-d -p /dev/shm") ;;
	primary:"-d -p "*|both:"-d -p "*) exit 1 ;;
	readonly:-d|readonly:"-d -p "*)
		d=\$("$(command -v mktemp)" "\$@") || exit 1
		printf '%s\n' "\$d" > "\$MKTEMP_SHIM_PARTIAL"
		mkdir "\$d/excludes"
		printf '%s\n' "\$d"
		exit 0
		;;
	full-scratch-paths:-d|full-scratch-paths:"-d -p "*)
		d=\$("$(command -v mktemp)" "\$@") || exit 1
		ln -s /dev/full "\$d/scratch-paths" || exit 1
		printf '%s\n' "\$d"
		exit 0
		;;
	full-excludes:-d|full-excludes:"-d -p "*)
		d=\$("$(command -v mktemp)" "\$@") || exit 1
		ln -s /dev/full "\$d/excludes" || exit 1
		printf '%s\n' "\$d"
		exit 0
		;;
	full-preview:-d|full-preview:"-d -p "*)
		d=\$("$(command -v mktemp)" "\$@") || exit 1
		ln -s /dev/full "\$d/preview" || exit 1
		printf '%s\n' "\$d"
		exit 0
		;;
	full-suggest-out:-d|full-suggest-out:"-d -p "*)
		d=\$("$(command -v mktemp)" "\$@") || exit 1
		ln -s /dev/full "\$d/suggest-out" || exit 1
		printf '%s\n' "\$d"
		exit 0
		;;
	no-suggest-spill:-d|no-suggest-spill:"-d -p "*)
		d=\$("$(command -v mktemp)" "\$@") || exit 1
		mkdir "\$d/suggest-comments" "\$d/suggest-paths" "\$d/suggest-rules" || exit 1
		printf '%s\n' "\$d"
		exit 0
		;;
esac
exec "$(command -v mktemp)" "\$@"
SHIM
cat > "$shimdir/systemd-tmpfiles" <<SHIM
#!/bin/sh
if [ -n "\${TMPFILES_SHIM_255_PROBE:-}" ]; then
	[ "\$*" != --version ] || { echo 'systemd 255'; exit 0; }
	for arg do
		[ "\$arg" != --dry-run ] || { echo "systemd-tmpfiles: unrecognized option '--dry-run'" >&2; exit 1; }
	done
	if [ "\$*" = "--create -" ]; then
		cat > "\$TMPFILES_SHIM_255_PROBE" || exit 1
		exec < "\$TMPFILES_SHIM_255_PROBE"
	fi
fi
if [ "\$*" = --version ]; then
	[ -z "\${TMPFILES_SHIM_VERSION:-}" ] || { printf '%s\n' "\$TMPFILES_SHIM_VERSION"; exit 0; }
	exec "$(command -v systemd-tmpfiles)" "\$@"
fi
if [ "\$*" = --cat-config ] || [ "\$*" = --tldr ]; then
	[ -z "\${CAT_SHIM_FAIL:-}" ] || exit 1
	if [ -n "\${CAT_SHIM_ROOT:-}" ]; then
		exec "$(command -v systemd-tmpfiles)" --root="\$CAT_SHIM_ROOT" "\$@"
	fi
	# Like the real tool, SYSTEMD_COLORS=1 wraps the file headers in escapes.
	if [ "\${SYSTEMD_COLORS:-}" = 1 ]; then
		esc=\$(printf '\\033')
		sed "s|^# /|\${esc}[0;1;34m&|" "\$CAT_SHIM_OUT"
	else
		cat "\$CAT_SHIM_OUT"
	fi
	exit 0
fi
# Rule validation uses --create.
case "\$*" in
	"--create --dry-run -"|"--create -")
		[ -z "\${KEEP_SHIM_ERR:-}" ] || printf '%s\n' "\$KEEP_SHIM_ERR" >&2
		[ -z "\${KEEP_SHIM_STATUS:-}" ] || exit "\$KEEP_SHIM_STATUS"
		exec "$(command -v systemd-tmpfiles)" "\$@" ;;
esac
# The aged X tests exercise real keep-only probes unless the caller explicitly
# substitutes a cleanup status or post-cleanup hook (as for fixtures outside /tmp).
if [ "\$*" = "--clean -" ] && [ -z "\${CLEAN_SHIM_STATUS:-}" ] &&
	[ -z "\${CLEAN_SHIM_POST_STATUS:-}" ] && [ -z "\${CLEAN_SHIM_POST_UNLINK:-}" ] &&
	[ -z "\${CLEAN_SHIM_POST_REDIRECT_LINK:-}" ]; then
	shim_in=\$(mktemp)
	cat > "\$shim_in"
	exec < "\$shim_in"
	if LC_ALL=C "$(command -v gawk)" '\$1 !~ /^[xX]/ && NF { exit 1 }' "\$shim_in"; then
		rm -f "\$shim_in"
		exec "$(command -v systemd-tmpfiles)" "\$@"
	fi
	rm -f "\$shim_in"
fi
[ -z "\${CLEAN_SHIM_MARKER:-}" ] || printf '%s\n' "\$*" >> "\$CLEAN_SHIM_MARKER"
[ -z "\${CLEAN_SHIM_DELAY:-}" ] || sleep "\$CLEAN_SHIM_DELAY"
# Simulate a successful preview until the check drops this exclusion rule.
if [ -n "\${CLEAN_SHIM_KEEP_RULE:-}" ] && grep -Fxq -- "\$CLEAN_SHIM_KEEP_RULE"; then exit 0; fi
[ -z "\${CLEAN_SHIM_STDOUT:-}" ] || printf '%s\n' "\$CLEAN_SHIM_STDOUT"
[ -z "\${CLEAN_SHIM_STDERR:-}" ] || printf '%s\n' "\$CLEAN_SHIM_STDERR" >&2
[ -z "\${CLEAN_SHIM_STATUS:-}" ] || exit "\$CLEAN_SHIM_STATUS"
if [ -n "\${CLEAN_SHIM_POST_STATUS:-}" ]; then
	"$(command -v systemd-tmpfiles)" "\$@" || exit \$?
	[ -z "\${CLEAN_SHIM_POST_NO_SEARCH:-}" ] || chmod a-x -- "\$CLEAN_SHIM_POST_NO_SEARCH" || exit 1
	if [ -n "\${CLEAN_SHIM_POST_REDIRECT_LINK:-}" ]; then
		if [ -n "\${CLEAN_SHIM_POST_REDIRECT_TARGET:-}" ]; then
			ln -sfn -- "\$CLEAN_SHIM_POST_REDIRECT_TARGET" "\$CLEAN_SHIM_POST_REDIRECT_LINK" || exit 1
		else
			rm -f -- "\$CLEAN_SHIM_POST_REDIRECT_LINK" || exit 1
		fi
	fi
	exit "\$CLEAN_SHIM_POST_STATUS"
fi
if [ -n "\${CLEAN_SHIM_POST_REDIRECT_LINK:-}" ]; then
	shim_rc=0
	"$(command -v systemd-tmpfiles)" "\$@" || shim_rc=\$?
	if [ -n "\${CLEAN_SHIM_POST_REDIRECT_TARGET:-}" ]; then
		ln -sfn -- "\$CLEAN_SHIM_POST_REDIRECT_TARGET" "\$CLEAN_SHIM_POST_REDIRECT_LINK" || exit 1
	else
		rm -f -- "\$CLEAN_SHIM_POST_REDIRECT_LINK" || exit 1
	fi
	exit "\$shim_rc"
fi
if [ -n "\${CLEAN_SHIM_POST_UNLINK:-}" ]; then
	shim_rc=0
	"$(command -v systemd-tmpfiles)" "\$@" || shim_rc=\$?
	rm -f -- "\$CLEAN_SHIM_POST_UNLINK" || exit 1
	if [ "\${CLEAN_SHIM_POST_RECREATE:-}" = 1 ]; then
		: > "\$CLEAN_SHIM_POST_UNLINK"
	fi
	exit "\$shim_rc"
fi
exec "$(command -v systemd-tmpfiles)" "\$@"
SHIM
cat > "$shimdir/date" <<SHIM
#!/bin/sh
[ -z "\${DATE_SHIM_FAIL:-}" ] || exit 1
[ -z "\${DATE_SHIM_VALUE:-}" ] || { printf '%s\n' "\$DATE_SHIM_VALUE"; exit 0; }
exec "$(command -v date)" "\$@"
SHIM
cat > "$shimdir/gawk" <<SHIM
#!/bin/sh
[ -z "\${AWK_SHIM_MARKER:-}" ] || printf '.\n' >> "\$AWK_SHIM_MARKER"
if [ "\${ACCOUNTING_SHIM_FAIL:-}" = report ] && [ -n "\${COUNTS:-}" ]; then
	# Fail the final counts write after the formatter has seen the removals.
	export COUNTS=/dev/full
fi
if [ "\${ACCOUNTING_SHIM_FAIL:-}" = list ] && [ -n "\${COUNTS:-}" ]; then
	# Fail stdout writes from the real-run accounting formatter.
	exec > /dev/full
fi
if [ "\${AWK_SHIM_FULL_VERDICTS:-}" = 1 ] && [ "\${CHECK0:-}" = 1 ]; then
	# Send only the verdict scratch writes to the full device.
	exec > /dev/full
fi
if [ "\${AWK_SHIM_FULL_REASONS:-}" = 1 ] && [ -n "\${VERDICTS:-}" ]; then
	# Send only the --with-reasons scratch writes to the full device.
	exec > /dev/full
fi
if [ "\${AWK_SHIM_UNREADABLE_SNAPSHOT:-}" = 1 ]; then
	# Pass the scratch directory where the parser expects its second snapshot.
	for arg do
		shift
		case "\$arg" in */after-preview) arg=\${arg%/*} ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_INUSE:-}" ] && { [ -n "\${CANONICAL_SCRATCH:-}" ] || { [ -n "\${CHECK:-}" ] && [ -n "\${KEEP_RULES:-}" ]; }; }; then
	for arg do
		shift
		case "\$arg" in */inuse) arg=\$AWK_SHIM_INUSE ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ "\${AWK_SHIM_NO_HOLDERS:-}" = 1 ] && [ -n "\${HOLDERS:-}" ] && [ -n "\${SYMLINKS:-}" ]; then
	# Let the in-use scan record no holder, so it never writes the holders file.
	export HOLDERS=
fi
if [ -n "\${AWK_SHIM_HOLDERS:-}" ] && [ -n "\${HOLDERS:-}" ]; then
	if [ -n "\${CHECK:-}" ] && [ -n "\${KEEP_RULES:-}" ]; then
		export HOLDERS="\$AWK_SHIM_HOLDERS"
	else
		case "\$*" in
			*/export-sorted) export HOLDERS="\$AWK_SHIM_HOLDERS" ;;
		esac
	fi
fi
if [ -n "\${AWK_SHIM_BEFORE:-}" ] && [ -n "\${BEFORE:-}" ] && { [ -n "\${ROOTS_MAP:-}" ] || [ -n "\${COUNTS:-}" ]; }; then
	export BEFORE="\$AWK_SHIM_BEFORE"
fi
if [ -n "\${AWK_SHIM_BEFORE_MAP:-}" ] && [ -n "\${BEFORE_MAP:-}" ]; then
	export BEFORE_MAP="\$AWK_SHIM_BEFORE_MAP"
fi
if [ -n "\${AWK_SHIM_AFTER_MAP:-}" ] && [ -n "\${AFTER_MAP:-}" ]; then
	export AFTER_MAP="\$AWK_SHIM_AFTER_MAP"
fi
if [ -n "\${AWK_SHIM_SIZES:-}" ] && [ -n "\${SIZES:-}" ] && { [ -n "\${ROOTS_MAP:-}" ] || [ -n "\${COUNTS:-}" ]; }; then
	export SIZES="\$AWK_SHIM_SIZES"
fi
if [ -n "\${AWK_SHIM_OWNERS:-}" ] && [ -n "\${OWNERS:-}" ] && { [ -n "\${ROOTS_MAP:-}" ] || [ -n "\${COUNTS:-}" ]; }; then
	export OWNERS="\$AWK_SHIM_OWNERS"
fi
if [ -n "\${AWK_SHIM_DISAPPEARED:-}" ] && [ -n "\${COUNTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */disappeared) arg=\$AWK_SHIM_DISAPPEARED ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_WALK_ROOTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */walk-roots) arg=\$AWK_SHIM_WALK_ROOTS ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_KEEP_RULES:-}" ] && [ -n "\${CHECK:-}" ]; then
	if [ -n "\${KEEP_RULES:-}" ]; then
		export KEEP_RULES="\$AWK_SHIM_KEEP_RULES"
	else
		for arg do
			shift
			case "\$arg" in */keep-rules) arg=\$AWK_SHIM_KEEP_RULES ;; esac
			set -- "\$@" "\$arg"
		done
	fi
fi
if [ -n "\${AWK_SHIM_CHECK_KEEP_LOG:-}" ] && [ -n "\${CHECK:-}" ]; then
	keep_seen=
	if [ -n "\${KEEP_RULES:-}" ]; then
		keep_seen=\$KEEP_RULES
	else
		for arg do
			case "\$arg" in */keep-rules) keep_seen=\$arg ;; esac
		done
	fi
	if [ -n "\$keep_seen" ]; then
		sorted_seen=
		[ -z "\${SORTED:-}" ] || sorted_seen=env
		for arg do
			case "\$arg" in */sorted) sorted_seen=\${sorted_seen:+\$sorted_seen,}arg ;; esac
		done
		printf 'sorted=%s\n' "\$sorted_seen" >> "\$AWK_SHIM_CHECK_KEEP_LOG"
		cat -- "\$keep_seen" >> "\$AWK_SHIM_CHECK_KEEP_LOG"
	fi
fi
if [ -n "\${AWK_SHIM_MOUNTS:-}" ] && [ -n "\${MOUNTS:-}" ]; then
	# Only the nested-mount matcher reads a *-resolved target list.
	case "\$*" in *-resolved) export MOUNTS="\$AWK_SHIM_MOUNTS" ;; esac
fi
if [ -n "\${AWK_SHIM_JUDGE_MOUNTS:-}" ] && [ -n "\${MOUNTS:-}" ] && [ -n "\${CHECK_RESULT:-}" ]; then
	export MOUNTS="\$AWK_SHIM_JUDGE_MOUNTS"
fi
if [ -n "\${AWK_SHIM_CHECK_ENTRIES:-}" ] && [ -n "\${CHECK_RESULT:-}" ]; then
	for arg do
		shift
		case "\$arg" in */check-entries) arg=\$AWK_SHIM_CHECK_ENTRIES ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_REASONS_VERDICTS:-}" ] && [ -n "\${VERDICTS:-}" ]; then
	export VERDICTS="\$AWK_SHIM_REASONS_VERDICTS"
fi
if [ -n "\${AWK_SHIM_REASONS_EXCLUDES:-}" ] && [ -n "\${VERDICTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */excludes) arg=\$AWK_SHIM_REASONS_EXCLUDES ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_REASONS_FROM0:-}" ] && [ -n "\${VERDICTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */excludes-from0) arg=\$AWK_SHIM_REASONS_FROM0 ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_REASONS_INUSE:-}" ] && [ -n "\${VERDICTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */inuse) arg=\$AWK_SHIM_REASONS_INUSE ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_REASONS_MARKERS:-}" ] && [ -n "\${VERDICTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */markers) arg=\$AWK_SHIM_REASONS_MARKERS ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_REASONS_ENTRIES:-}" ] && [ -n "\${VERDICTS:-}" ]; then
	for arg do
		shift
		case "\$arg" in */check-entries) arg=\$AWK_SHIM_REASONS_ENTRIES ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_DESCENDANTS:-}" ] && [ -n "\${DESCENDANTS:-}" ]; then
	export DESCENDANTS="\$AWK_SHIM_DESCENDANTS"
fi
if [ -n "\${AWK_SHIM_MOUNT_PATTERN:-}" ] && [ -n "\${WALK_ROOT:-}" ] && [ -n "\${REAL_ROOT:-}" ]; then
	for arg do
		shift
		case "\$arg" in */nested-mounts) arg=\$AWK_SHIM_MOUNT_PATTERN ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_X_EXCLUDES:-}" ]; then
	case "\$*" in
		*'-v form=literal '*)
			for arg do
				shift
				case "\$arg" in */excludes|*/excludes-without) arg=\$AWK_SHIM_X_EXCLUDES ;; esac
				set -- "\$@" "\$arg"
			done ;;
	esac
fi
if [ -n "\${AWK_SHIM_X_SORTED:-}" ]; then
	case "\$*" in
		*'-v form=rule '*)
			for arg do
				shift
				case "\$arg" in */sorted|*/sorted-without) arg=\$AWK_SHIM_X_SORTED ;; esac
				set -- "\$@" "\$arg"
			done ;;
	esac
fi
if [ -n "\${AWK_SHIM_PROTECTED:-}" ] && [ -n "\${PROTECTED:-}" ]; then
	export PROTECTED="\$AWK_SHIM_PROTECTED"
fi
if [ -n "\${AWK_SHIM_FILTER_MOUNTS:-}" ] && [ -n "\${PROTECTED:-}" ] && [ -n "\${MOUNTS:-}" ]; then
	export MOUNTS="\$AWK_SHIM_FILTER_MOUNTS"
fi
if [ -n "\${AWK_SHIM_SYMLINKS:-}" ] && [ -n "\${PROTECTED:-}" ] && [ -n "\${SYMLINKS:-}" ]; then
	export SYMLINKS="\$AWK_SHIM_SYMLINKS"
fi
if [ -n "\${AWK_SHIM_INCLUDE_PREFIXES:-}" ] && [ -n "\${PROTECTED:-}" ] && [ -n "\${INCLUDE_PREFIXES:-}" ]; then
	export INCLUDE_PREFIXES="\$AWK_SHIM_INCLUDE_PREFIXES"
fi
if [ -n "\${AWK_SHIM_RULES_RAW:-}" ] && [ -n "\${PROTECTED:-}" ]; then
	for arg do
		shift
		case "\$arg" in */rules-raw) arg=\$AWK_SHIM_RULES_RAW ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_EXCL:-}" ] && [ -n "\${PROTECTED:-}" ]; then
	for arg do
		shift
		case "\$arg" in */excl|*/excl-without) arg=\$AWK_SHIM_EXCL ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_KEEP_PROBE_RULES_RAW:-}" ] && [ -n "\${KEEP_RULES:-}" ] && [ -z "\${CHECK:-}" ]; then
	for arg do
		shift
		case "\$arg" in */rules-raw) arg=\$AWK_SHIM_KEEP_PROBE_RULES_RAW ;; esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_KEEP_PROBE_EXCL:-}" ] && [ -n "\${KEEP_RULES:-}" ] && [ -z "\${CHECK:-}" ]; then
	for arg do
		shift
		case "\$arg" in */excl) arg=\$AWK_SHIM_KEEP_PROBE_EXCL ;; esac
		set -- "\$@" "\$arg"
	done
fi
metrics_shim_hit=0
if [ -n "\${AWK_SHIM_METRICS_PROTECTED:-}" ] && [ -z "\${HOLDERS:-}" ]; then
	for arg do
		shift
		case "\$arg" in
			*/export-sorted)
				arg=\$AWK_SHIM_METRICS_PROTECTED
				metrics_shim_hit=1
				;;
		esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_METRICS_MARKED:-}" ]; then
	for arg do
		shift
		case "\$arg" in
			*/markers-sorted)
				arg=\$AWK_SHIM_METRICS_MARKED
				metrics_shim_hit=1
				;;
		esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${AWK_SHIM_METRICS_EXPIRED:-}" ]; then
	for arg do
		shift
		case "\$arg" in
			*/expired-markers-sorted)
				arg=\$AWK_SHIM_METRICS_EXPIRED
				metrics_shim_hit=1
				;;
		esac
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${MOUNTINFO_SHIM_FILE:-}" ]; then
	case "\$1" in
		*'getline line < "/proc/self/mountinfo"'*)
			program=\$(printf '%s' "\$1" | sed "s@/proc/self/mountinfo@\$MOUNTINFO_SHIM_FILE@g")
			shift; set -- "\$program" "\$@" ;;
	esac
	for arg do
		[ "\$arg" != /proc/self/mountinfo ] || arg=\$MOUNTINFO_SHIM_FILE
		shift
		set -- "\$@" "\$arg"
	done
fi
if [ -n "\${PROC_SHIM_ROOT:-}" ]; then
	for arg do
		shift
		case "\$arg" in
			*'function check_visibility('*)
				arg=\$(PROC_SHIM_PROG=\$arg "$(command -v gawk)" '
					function sub_all(str, old, rep, pos, out) {
						while ((pos = index(str, old)) > 0) {
							out = out substr(str, 1, pos - 1) rep
							str = substr(str, pos + length(old))
							hits++
						}
						return out str
					}
					BEGIN {
						prog = ENVIRON["PROC_SHIM_PROG"]
						q = sprintf("%c", 34)
						nl = sprintf("%c", 10)
						helper = "function proc_shim_file(path) { "
						helper = helper "if (index(path, " q "/proc/999999" q ") == 1) return ENVIRON[" q "PROC_SHIM_ROOT" q "] substr(path, 6); "
						helper = helper "return path }" nl
						n = split("status maps environ net/unix", names, " ")
						for (i = 1; i <= n; i++) {
							hits = 0
							old = "file = task " q "/" names[i] q
							rep = "file = proc_shim_file(task " q "/" names[i] q ")"
							prog = sub_all(prog, old, rep)
							if (!hits) exit 1
						}
						printf "%s%s", helper, prog
					}
				') || exit 1 ;;
		esac
		set -- "\$@" "\$arg"
	done
fi
case "\$*" in
	*'-v form=rule '*)
		[ "\${AWK_SHIM_ESCAPE_FAIL:-}" != 1 ] || exit 1 ;;
	*'-v mode=--suggest-exclusions '*)
		[ "\${AWK_SHIM_ESCAPE_FAIL:-}" != suggest ] || exit 1 ;;
	*'elapsed = int(finish * 100'*)
		# One uptime helper serves both intervals: INTERVAL=scan marks the scan-age check.
		if [ "\${INTERVAL:-}" = scan ]; then
			[ -z "\${SCAN_AGE_SHIM_MARKER:-}" ] || : > "\$SCAN_AGE_SHIM_MARKER"
			[ -z "\${SCAN_AGE_SHIM_FAIL:-}" ] || exit 1
		else
			[ -z "\${DURATION_SHIM_MARKER:-}" ] || : > "\$DURATION_SHIM_MARKER"
			[ -z "\${DURATION_SHIM_SIGNAL_PID:-}" ] || kill -TERM "\$DURATION_SHIM_SIGNAL_PID"
			[ -z "\${DURATION_SHIM_FAIL:-}" ] || exit 1
		fi ;;
esac
if [ "\$metrics_shim_hit" = 1 ] && [ -n "\${AWK_SHIM_METRICS_STATUS:-}" ]; then
	rc=0
	"$(command -v gawk)" "\$@" || rc=\$?
	printf '%s\n' "\$rc" > "\$AWK_SHIM_METRICS_STATUS"
	exit "\$rc"
fi
exec "$(command -v gawk)" "\$@"
SHIM
cat > "$shimdir/realpath" <<SHIM
#!/bin/sh
if [ -n "\${REALPATH_SHIM_LOG:-}" ] && [ "\${1:-}" = -e ]; then
	printf '%s\n' "\$*" >> "\$REALPATH_SHIM_LOG"
fi
# REALPATH_SHIM_TMP_LINK=1 reports /tmp as a symlink to /private/tmp.
if [ "\${REALPATH_SHIM_TMP_LINK:-}" = 1 ] && [ "\$*" = '-ez -- /tmp' ]; then
	printf '/private/tmp\0'
	exit 0
fi
exec "$(command -v realpath)" "\$@"
SHIM
chmod +x "$shimdir/df" "$shimdir/stat" "$shimdir/find" "$shimdir/mktemp" "$shimdir/systemd-tmpfiles" "$shimdir/date" "$shimdir/gawk" "$shimdir/realpath"
dfout=$shimdir/out
catout=$shimdir/cat
printf ' 50%%     -\n' > "$dfout"
printf 'X %s/distro-* - - - amM:12h\nx "%s/quoted dir"\nx /tmp\nx /tmp/\nx /var/tmp/other\n' "$dir" "$dir" > "$catout"
export DF_SHIM_OUT="$dfout" CAT_SHIM_OUT="$catout" FIND_SHIM_TEST_PID=$$
PATH=$shimdir:$PATH
export PATH
shim() { PATH=$shimdir:$PATH "$@"; }
setdf() { printf '%s\n' "$1" > "$dfout"; DF_SHIM_STATUS=${2:-0}; export DF_SHIM_STATUS; }

old() { touch -d '13 hours ago' "$@"; }
failure_metrics_ok() {
	grep -Fxq 'tmpcleaner_removed_files 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_removed_directories 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_removed_bytes 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_counts_available 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_protected_paths 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_marked_directories 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_last_success_timestamp_seconds 0' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_last_exit_status 1' "$cfg/failure.prom" &&
	[ "$(grep -Ec '^tmpcleaner_last_failure\{category="(config|protection|stale-snapshot|backend|signal|error)"\} 1$' "$cfg/failure.prom")" = 1 ] &&
	[ "$(grep -Ec '^tmpcleaner_last_failure\{category="(config|protection|stale-snapshot|backend|signal|error)"\} 0$' "$cfg/failure.prom")" = 5 ] &&
	grep -Fxq "tmpcleaner_pressure_mode_active ${1:-0}" "$cfg/failure.prom" &&
	grep -Eq '^tmpcleaner_last_run_duration_seconds (NaN|[0-9]+[.][0-9][0-9])$' "$cfg/failure.prom" &&
	grep -Fxq 'tmpcleaner_scan_duration_seconds NaN' "$cfg/failure.prom" &&
	grep -Eq '^tmpcleaner_last_run_timestamp_seconds [1-9][0-9]*$' "$cfg/failure.prom"
}
mkdir -p "$dir/emptydir" "$dir/freshdir" "$dir/olddir" "$dir/.X11-unix" "$dir/systemd-private-abc/tmp" "$dir/workdir" "$dir/quoted dir"
touch "$dir/old.txt" "$dir/new.txt" "$dir/olddir/f" "$dir/.X11-unix/X0" \
      "$dir/.X0-lock" "$dir/systemd-private-abc/tmp/f" "$dir/open a%b.txt" \
      "$dir/workdir/f" "$dir/krb5cc_1000" "$dir/distro-auth" "$dir/quoted dir/f"
old "$dir/old.txt" "$dir/olddir/f" "$dir/.X11-unix/X0" "$dir/.X0-lock" \
    "$dir/systemd-private-abc/tmp/f" "$dir/open a%b.txt" "$dir/workdir/f" "$dir/krb5cc_1000" "$dir/distro-auth" "$dir/quoted dir/f"
old "$dir/olddir" "$dir/.X11-unix" "$dir/systemd-private-abc/tmp" \
    "$dir/systemd-private-abc" "$dir/workdir" "$dir/quoted dir"

# An old empty dir that was just listed goes; a just-created empty one stays.
touch -m -d '13 hours ago' "$dir/emptydir"
# An old directory still holding a fresh file: announced by the preview, but kept.
mkdir "$dir/mixed"
touch "$dir/mixed/fresh"
touch -m -d '13 hours ago' "$dir/mixed"
touch -a "$dir/emptydir"

# Open files with hostile names must protect only themselves. Missing escapes
# in "*", "we[i]rd?" or "back\slash" could keep old.txt, weirdX or backslash.
nl='
'
cr=$(printf '\r') tab=$(printf '\t')
star="$dir/*" glob="$dir/we[i]rd?" bs="$dir/back\\slash" newline="$dir/new${nl}line"
carriage="$dir/c${cr}d" tabbed="$dir/t${tab}b" quote="$dir/q\"uote"
forged="$dir/old${nl}<0>forged"
# Directory names that make the preview print a fake line for "$dir/ghost",
# a path that never exists (a name cannot hold "/", so the chain spells it).
ghostly="$dir/q\"${nl}Would remove \"$dir/ghost"
mkdir -p "${ghostly%/*}"
touch "$star" "$glob" "$bs" "$bs*" "$newline" "$carriage" "$tabbed" "$quote" \
      "$dir/weirdX" "$dir/backslash" "$forged" "$ghostly"
old "$star" "$glob" "$bs" "$bs*" "$newline" "$carriage" "$tabbed" "$quote" \
    "$dir/weirdX" "$dir/backslash" "$forged" "$ghostly"

python_can_unshare() {
	can_execute unshare "$1" python3 -c 'import os, sys; os.unshare(getattr(os, sys.argv[1]))' "$2"
}

# The unshare utility can work even when Python lacks a name the listener uses after binding.
if command -v python3 >/dev/null; then
	(
		unshare() { shift; "$@"; }
		python3() {
			probe=$2
			shift 2
			command python3 -c "import os
os.unshare = lambda flags: None
os.CLONE_NEWNS = 1
vars(os).pop('$missing', None)
$probe" "$@"
		}
		missing=
		if ! python_can_unshare -rmn CLONE_NEWNS; then
			echo 'FAIL: socket protection should accept Python with mount namespace support'
			exit 1
		fi
		for missing in unshare CLONE_NEWNS; do
			if python_can_unshare -rmn CLONE_NEWNS; then
				echo "FAIL: socket protection should skip Python without os.$missing"
				exit 1
			fi
		done
	)
fi

# Sockets listening in another network namespace, which systemd-tmpfiles
# cannot see, are still reached through their paths: one with a newline in
# its name, one bound through ".." and one through a bind mount outside /tmp
# that only the binding process sees (another process of the namespace runs
# in our mount namespace). A name that forges a record for a regular file
# must not keep that file.
sock_running=0
nlsock="$dir/sock
nl"
forged="$dir/f
0: 2 0 10000 1 1 1 $dir/victim"
# shellcheck disable=SC2016 # expanded by the inner sh
binder='mount --bind "$1/sockdir" "$2"
MOUNTPOINT=$2 MARKER=$6 exec python3 "$3" "$1/sock" "$4" "$5" "$2/s" "/var/..$1/dotsock"'
if python_can_unshare -rmn CLONE_NEWNS; then
	sockalias=$(outside_tmpdir tmpcleaner-sock)
	# The forged line holds slashes, so the forging name needs real directories.
	mkdir -p "$dir/sockdir" "${forged%/*}"
	# A directory: its type is one word, like "socket", in stat's output.
	mkdir "$dir/victim"
	touch "$dir/victim/f"
	old "$dir/victim/f"
	# After binding, the process forks: the child keeps the sockets where the
	# bind mount is, while the parent, scanned first, leaves for a mount
	# namespace without it.
	cat > "$cfg/listen.py" <<'PY'
import os, signal, socket, subprocess, sys, time
socks = []
for path in sys.argv[1:]:
    sock = socket.socket(socket.AF_UNIX)
    sock.bind(path)
    sock.listen()
    socks.append(sock)
parent = os.getpid()
if os.fork() == 0:
    while os.getppid() == parent:
        time.sleep(0.1)
    sys.exit()
os.unshare(os.CLONE_NEWNS)
subprocess.run(["umount", os.environ["MOUNTPOINT"]], check=True)
open(os.environ["MARKER"], "w").close()
signal.pause()
PY
	# The namespace's first process stays in our mount namespace; only the
	# binder, started after it, sees the bind mount.
	# shellcheck disable=SC2016 # the positional parameters are expanded by the inner sh
	unshare -rn sh -ec '
		binder=$1
		shift
		unshare -m sh -ec "$binder" sh "$@" &
		child=$!
		trap "kill $child" TERM
		wait
	' sh "$binder" "$dir" "$sockalias" "$cfg/listen.py" "$nlsock" "$forged" "$cfg/split" &
	pids="$pids $!"
	waited=0
	until [ -e "$cfg/split" ] && [ -S "$dir/sock" ] && [ -S "$nlsock" ] && [ -S "$forged" ] && [ -S "$dir/sockdir/s" ] && [ -S "$dir/dotsock" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the socket"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	# touch -h sets the times without opening the socket.
	# The forging socket stays fresh: its own name is cut at the forged line.
	touch -h -d '13 hours ago' "$dir/sock" "$nlsock" "$dir/sockdir/s" "$dir/dotsock"
	sock_running=1
else
	echo "SKIP: socket protection (needs unshare -rmn and Python os.unshare with CLONE_NEWNS)"
fi

# A socket bound before chroot still has its name outside the new root. Its
# mount namespace is private; two chrooted processes share the listener while a
# separate child that dropped it stays unconfined for pathname lookup.
chrootsock_running=0
if command -v python3 >/dev/null && unshare -rmn true 2>/dev/null; then
	mkdir "$dir/sockjail"
	rm -f "$cfg/chrootsock.pids" "$cfg/chrootsock.pids.tmp"
	unshare -rmn python3 -c '
import os, signal, socket, sys, time
sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[1])
sock.listen()
parent = os.getpid()
r, w = os.pipe()
lookup = os.fork()
if lookup == 0:
    os.close(r)
    sock.close()
    os.close(w)
    while os.getppid() == parent:
        time.sleep(0.1)
    sys.exit()
os.close(w)
os.read(r, 1)
os.close(r)
peer = os.fork()
if peer == 0:
    os.chroot(sys.argv[2])
    os.chdir("/")
    while os.getppid() == parent:
        time.sleep(0.1)
    sys.exit()
tmp = sys.argv[3] + ".tmp"
with open(tmp, "w") as out:
    out.write(f"{peer} {lookup}\n")
os.replace(tmp, sys.argv[3])
os.chroot(sys.argv[2])
os.chdir("/")
signal.pause()
' "$dir/chrootsock" "$dir/sockjail" "$cfg/chrootsock.pids" &
	chrootsock_pid=$!
	pids="$pids $chrootsock_pid"
	waited=0
	chrootsock_peer_pid=
	chrootsock_lookup_pid=
	until [ -S "$dir/chrootsock" ] && [ -s "$cfg/chrootsock.pids" ] &&
	      read -r chrootsock_peer_pid chrootsock_lookup_pid < "$cfg/chrootsock.pids" &&
	      [ -n "$chrootsock_peer_pid" ] && [ -n "$chrootsock_lookup_pid" ] &&
	      [ "$(readlink "/proc/$chrootsock_pid/root" 2>/dev/null)" = "$dir/sockjail" ] &&
	      [ "$(readlink "/proc/$chrootsock_peer_pid/root" 2>/dev/null)" = "$dir/sockjail" ] &&
	      [ "$(readlink "/proc/$chrootsock_lookup_pid/root" 2>/dev/null)" = / ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the chrooted socket holders"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	rm -f "$cfg/chrootsock.pids"
	old "$dir/chrootsock"
	chrootsock_running=1
else
	echo "SKIP: chrooted socket protection (python3 or unshare -rmn is unavailable)"
fi

# Host-namespace sockets cover quote() on "'" and the 200-path verify() batch
# plus remainder even when unshare -rmn is refused.
sockbatch_running=0
if command -v python3 >/dev/null; then
	# Scope the process and /tmp walks so other listeners cannot keep the stale socket.
	rel_root=$(mktemp -d "$dir/relative.XXXXXX")
	# Connecting to the listener can refresh its access time.
	printf 'd %s - - - mM:12h\n' "$rel_root" > "$cfg/relative.conf"
	old "$rel_root/old"
	TMPCLEANER_CONF=$cfg/relative.conf FIND_SHIM_ROOT=$rel_root python3 - "$here/tmpcleaner" "$rel_root" <<'PY'
import os, socket, subprocess, sys
cleaner, root = sys.argv[1:]
os.environ["FIND_SHIM_TEST_PID"] = str(os.getpid())
# Keep an abstract socket open across both runs. Its table entry also starts with @.
with socket.socket(socket.AF_UNIX) as abstract:
    abstract.bind(b"\0" + os.fsencode(root))
    abstract.listen()
    for name in ("listener", "@listener"):
        path = root + "/" + name
        os.chdir(root)
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(name)
            listener.listen()
            os.chdir("/")
            os.utime(path, (1, 1))
            subprocess.run(["sh", cleaner], check=True)
            with socket.socket(socket.AF_UNIX) as client:
                try:
                    client.connect(path)
                except OSError as err:
                    sys.exit(f"FAIL: cannot reach the relative listener at {path} after cleanup: {err}")
            if os.path.exists(root + "/old"):
                sys.exit("FAIL: an old regular file beside the relative listener should be removed")
        subprocess.run(["sh", cleaner], check=True)
        if os.path.exists(path):
            sys.exit(f"FAIL: the next run should remove the closed listener at {path}")
PY
	rmdir "$rel_root"

	# Scope an isolated child (no inherited socket fds) so AF_INET alone tests the
	# fail-safe fallback in unlisted_unix_socket(), and AF_INET plus a listed AF_UNIX
	# socket exercises unix_fdinfo() returning 0 for AF_INET and 1 for AF_UNIX.
	fdinfo_root=$(mktemp -d "$dir/fdinfo.XXXXXX")
	printf 'd %s - - - amM:12h\n' "$fdinfo_root" > "$cfg/fdinfo.conf"
	old "$fdinfo_root/old"
	TMPCLEANER_CONF=$cfg/fdinfo.conf FIND_SHIM_ROOT=$fdinfo_root python3 - "$here/tmpcleaner" "$fdinfo_root" <<'PY'
import os, socket, subprocess, sys
cleaner, root = sys.argv[1:]
child = r"""
import os, socket, subprocess, sys
cleaner, root = sys.argv[1:]
os.environ["FIND_SHIM_TEST_PID"] = str(os.getpid())
stale = root + "/stale"
with socket.socket(socket.AF_UNIX) as sock:
    sock.bind(stale)
os.utime(stale, (1, 1))
with socket.socket(socket.AF_INET) as inet:
    subprocess.run(["sh", cleaner], check=True)
    if not os.path.exists(stale):
        sys.exit("FAIL: an open AF_INET socket with no listed AF_UNIX socket should keep the stale socket")
    if os.path.exists(root + "/old"):
        sys.exit("FAIL: an old regular file beside an open AF_INET socket should be removed")
    with socket.socket(socket.AF_UNIX) as listed:
        with open(f"/proc/self/fdinfo/{listed.fileno()}", "rb") as fdinfo:
            has_scm_fds = b"\nscm_fds:" in fdinfo.read()
        subprocess.run(["sh", cleaner], check=True)
        if has_scm_fds:
            if os.path.exists(stale):
                sys.exit("FAIL: an open AF_INET socket alongside a listed AF_UNIX socket should allow removing the stale socket")
        else:
            if not os.path.exists(stale):
                sys.exit("FAIL: without kernel scm_fds fdinfo, an open AF_INET socket should keep the stale socket")
            os.unlink(stale)
            print("SKIP: fdinfo non-Unix socket skip check (kernel fdinfo lacks scm_fds)")
"""
res = subprocess.run(
    [sys.executable, "-c", child, cleaner, root],
    stdin=subprocess.DEVNULL,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    close_fds=True,
)
if res.stdout:
    sys.stdout.buffer.write(res.stdout)
if res.returncode != 0:
    if res.stderr:
        sys.stderr.buffer.write(res.stderr)
    sys.exit(res.returncode)
PY
	rmdir "$fdinfo_root"

	# Each live socket queues its name both as its holder and as this namespace
	# see it, so 1000 sockets cross the 200-path verify() batch many times, and every
	# batch must keep its sockets and merge their holder. Unbatched, their
	# full-length names would exceed the kernel's limit on one argument (sh -c's
	# command string).
	longsock_root=$(mktemp -d "$dir/longsock.XXXXXX")
	printf 'd %s - - - amM:12h\n' "$longsock_root" > "$cfg/longsock.conf"
	TMPCLEANER_CONF=$cfg/longsock.conf FIND_SHIM_ROOT=$longsock_root python3 - "$here/tmpcleaner" "$longsock_root" <<'PY'
import os, resource, socket, subprocess, sys
cleaner, root = sys.argv[1:]
os.environ["FIND_SHIM_TEST_PID"] = str(os.getpid())
soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
if soft != resource.RLIM_INFINITY and soft < 1100:
    if hard != resource.RLIM_INFINITY and hard < 1100:
        sys.exit(f"FAIL: the batch socket fixture needs 1100 descriptors; the hard limit is {hard}")
    resource.setrlimit(resource.RLIMIT_NOFILE, (1100, hard))
# 107 bytes fill sun_path up to its terminating NUL.
paths = [f"{root}/{i:04d}".ljust(107, "x") for i in range(1000)]
socks = []
try:
    for path in paths:
        sock = socket.socket(socket.AF_UNIX)
        socks.append(sock)
        sock.bind(path)
        sock.listen()
        os.utime(path, (1, 1))
    # The holder PID reaches a socket only through its batch's merged outcome.
    records = subprocess.run(["sh", cleaner, "--print-holders0"], check=True, stdout=subprocess.PIPE).stdout.split(b"\0")
    holders = dict(zip(records[0::2], records[1::2]))
    pid = str(os.getpid()).encode()
    unheld = [path for path in paths if pid not in holders.get(os.fsencode(path), b"").split()]
    if unheld:
        sys.exit(f"FAIL: --print-holders0 should name PID {os.getpid()} for all {len(paths)} live sockets across verify() batches; {len(unheld)} lack it, such as {unheld[0]}")
    subprocess.run(["sh", cleaner], check=True)
    removed = [path for path in paths if not os.path.exists(path)]
    if removed:
        sys.exit(f"FAIL: cleaning should keep all {len(paths)} live sockets across verify() batches; {len(removed)} removed, such as {removed[0]}")
finally:
    for sock in socks:
        sock.close()
# Closed, the same aged sockets are removed, so the kept ones were not kept by age.
subprocess.run(["sh", cleaner], check=True)
left = [path for path in paths if os.path.exists(path)]
if left:
    sys.exit(f"FAIL: the next run should remove all {len(paths)} closed sockets; {len(left)} left, such as {left[0]}")
PY
	rmdir "$longsock_root"
	rm -f "$cfg/longsock.conf"

	python3 -c '
import signal, socket, sys
root = sys.argv[1]
paths = [f"{root}/s\x271"] + [f"{root}/b{i}" for i in range(1, 206)]
socks = []
for path in paths:
    sock = socket.socket(socket.AF_UNIX)
    sock.bind(path)
    sock.listen()
    socks.append(sock)
signal.pause()
	' "$dir" &
	sockbatch_pid=$!
	pids="$pids $sockbatch_pid"
	waited=0
	until [ -S "$dir/s'1" ] && [ -S "$dir/b205" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the host-namespace socket batch"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	touch -h -d '13 hours ago' "$dir/s'1" "$dir"/b[0-9]*
	sockbatch_running=1
else
	echo "SKIP: host socket tests (python3 is unavailable)"
fi

# A name holding an invalid UTF-8 byte and a space, held open: under a UTF-8
# locale the escaping must still quote all of it (the run below uses one).
utf8="$dir/u$(printf '\377') x"
touch "$utf8"
old "$utf8"
# shellcheck disable=SC2217 # sleep only holds these files open for the in-use scan
sleep infinity < "$utf8" 3<"$bs*" & utf8_pid=$!
pids="$pids $utf8_pid"
# shellcheck disable=SC2217 # sleep only holds these files open for the in-use scan
sleep infinity < "$dir/open a%b.txt" 3<"$star" 4<"$glob" 5<"$bs" 6<"$newline" 7<"$carriage" 8<"$tabbed" 9<"$quote" & held_pid=$!
pids="$pids $held_pid"
(cd "$dir/workdir" && exec sleep infinity) & workdir_pid=$!
pids="$pids $workdir_pid"

exe_pid=
cp /usr/bin/sleep "$dir/sleep"
if can_execute "$dir/sleep" 0; then
	"$dir/sleep" infinity & exe_pid=$!
	pids="$pids $exe_pid"
else
	rm "$dir/sleep"
	echo 'SKIP: executable protection (/tmp does not permit executing the copied sleep)'
fi

# A data mapping works on noexec mounts. Close even Python's duplicate fd so
# descriptor protection alone cannot keep the mapped file.
map_source=
map_pid=
if command -v python3 >/dev/null; then
	map_source=$cfg/map-data
	printf 'mapped data\n' > "$map_source"
	cat > "$cfg/hold-map" <<'PY'
#!/usr/bin/env python3
import mmap, os, signal, sys
with open(sys.argv[1], "rb") as source:
    region = mmap.mmap(source.fileno(), 0, access=mmap.ACCESS_READ)
os.closerange(3, os.sysconf("SC_OPEN_MAX"))
signal.pause()
PY
elif [ -n "$exe_pid" ]; then
	# Keep the library mapping case on executable mounts without Python.
	map_source=$(ldconfig -p 2>/dev/null | gawk '/libm\.so\.6/ { print $NF; exit }')
	cat > "$cfg/hold-map" <<'SH'
#!/bin/sh
LD_PRELOAD=$1 exec sleep infinity
SH
fi
if [ -f "$map_source" ]; then
	chmod +x "$cfg/hold-map"
	cp "$map_source" "$dir/mapped"
	"$cfg/hold-map" "$dir/mapped" & map_pid=$!
	pids="$pids $map_pid"
else
	echo 'SKIP: mapping protection (need python3 or a loadable libm under /tmp)'
fi

has_mapping() {
	# The pathname starts at the first slash and may contain spaces or backslashes.
	sed 's|^[^/]*||' "$1" 2>/dev/null | grep -Fxq -- "$2"
}
waited=0
until [ "/proc/$workdir_pid/cwd" -ef "$dir/workdir" ] &&
      [ "/proc/$held_pid/fd/0" -ef "$dir/open a%b.txt" ] &&
      [ "/proc/$utf8_pid/fd/0" -ef "$utf8" ] &&
      { [ -z "$exe_pid" ] || [ "/proc/$exe_pid/exe" -ef "$dir/sleep" ]; } &&
      { [ -z "$map_pid" ] || has_mapping "/proc/$map_pid/maps" "$dir/mapped"; }; do
	if [ "$waited" -ge 100 ]; then
		echo "FAIL: timed out waiting for background jobs"
		exit 1
	fi
	waited=$((waited + 1))
	sleep 0.1
done
[ -z "$exe_pid" ] || old "$dir/sleep"
[ -z "$map_pid" ] || old "$dir/mapped"

# A process confined to a root under /tmp protects files outside its cwd.
rootfs_running=0
if [ -n "$exe_pid" ] && unshare -rm true 2>/dev/null; then
	mkdir -p "$dir/rootfs/bin" "$dir/rootfs/data"
	cp /usr/bin/sleep /usr/bin/env "$dir/rootfs/bin"
	ldd /usr/bin/sleep /usr/bin/env |
		gawk '$2 == "=>" && $3 ~ /^\// { print $3 } $1 ~ /^\// && $1 !~ /:$/ { print $1 }' |
		sort -u | while IFS= read -r lib; do
			mkdir -p "$dir/rootfs$(dirname "$lib")"
			cp "$lib" "$dir/rootfs$lib"
		done
	touch "$dir/rootfs/data/state"
	old "$dir/rootfs/data/state"
	unshare -rm chroot "$dir/rootfs" /bin/env -C /bin /bin/sleep infinity &
	rootfs_pid=$!
	pids="$pids $rootfs_pid"
	waited=0
	until [ "$(readlink "/proc/$rootfs_pid/root" 2>/dev/null)" = "$dir/rootfs" ] && \
	      [ "$(readlink "/proc/$rootfs_pid/cwd" 2>/dev/null)" = "$dir/rootfs/bin" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for chrooted process"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	rootfs_running=1
else
	echo 'SKIP: chroot executable fixture (needs executable /tmp and unshare -rm)'
fi

# The same files reached through a bind mount outside /tmp stay protected.
bind_running=0
if unshare -rm true 2>/dev/null; then
	bindpoint=$(outside_tmpdir 'tmpcleaner-test\040')
	mkdir -p "$dir/work/cwd"
	touch "$dir/work/f" "$dir/work/unused" "$dir/work/cwd/f"
	via_bind() {
		# shellcheck disable=SC2016 # the inner shell enters the bind mount
		exec unshare -rm sh -ec '
			mount --bind "$1" "$2"
			cd "$2/cwd"
			exec 0< "$2/f"
			shift 2
			exec "$@"
		' sh "$dir/work" "$bindpoint" "$@"
	}
	bind_sleep=/usr/bin/sleep
	if [ -n "$exe_pid" ]; then
		cp /usr/bin/sleep "$dir/work/sleep"
		bind_sleep=$bindpoint/sleep
	fi
	via_bind "$bind_sleep" infinity &
	bind_pid=$!
	pids="$pids $bind_pid"
	if [ -n "$map_pid" ]; then
		# Reading the direct fixture would refresh its access time.
		cp "$map_source" "$dir/work/mapped"
		via_bind "$cfg/hold-map" "$bindpoint/mapped" & bind_map_pid=$!
		pids="$pids $bind_map_pid"
	fi
	waited=0
	until [ "$(readlink "/proc/$bind_pid/fd/0" 2>/dev/null)" = "$bindpoint/f" ] &&
	      [ "$(readlink "/proc/$bind_pid/cwd" 2>/dev/null)" = "$bindpoint/cwd" ] &&
	      { [ -z "$exe_pid" ] || [ "$(readlink "/proc/$bind_pid/exe" 2>/dev/null)" = "$bind_sleep" ]; } &&
	      { [ -z "$map_pid" ] || has_mapping "/proc/$bind_map_pid/maps" "$bindpoint/mapped"; }; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for bind-mounted process"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	old "$dir/work/f" "$dir/work/unused" "$dir/work/cwd/f" "$dir/work/cwd" "$dir/work"
	[ -z "$exe_pid" ] || old "$dir/work/sleep"
	[ -z "$map_pid" ] || old "$dir/work/mapped"
	bind_running=1
else
	echo "SKIP: bind-mount protection (unshare -rm is not permitted or unavailable)"
fi

# An open fd survives a lazy unmount, but its alias leaves the mount table.
detached_running=0
if unshare -rm true 2>/dev/null; then
	detachpoint=$(outside_tmpdir 'tmpcleaner-test\040')
	mkdir "$dir/detached"
	touch "$dir/detached/f"
	# shellcheck disable=SC2016 # arguments are expanded by the inner sh
	unshare -rm sh -ec '
		mount --bind "$1/detached" "$2"
		exec 0< "$2/f"
		umount -l "$2"
		touch "$3/detached"
		exec sleep infinity
	' sh "$dir" "$detachpoint" "$cfg" &
	detached_pid=$!
	pids="$pids $detached_pid"
	waited=0
	until [ -e "$cfg/detached" ] && \
	      [ "$(stat -Lc '%d %i' "/proc/$detached_pid/fd/0" 2>/dev/null)" = "$(stat -c '%d %i' "$dir/detached/f")" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the lazily unmounted fd"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	old "$dir/detached/f"
	detached_running=1
else
	echo "SKIP: lazy-unmount protection (unshare -rm is not permitted or unavailable)"
fi

# A process chrooted onto a bind mount of a /tmp tree, alone in its namespace,
# lists only that mount, relative to its root.
jail_running=0
if [ "$rootfs_running" = 1 ] && [ "$bind_running" = 1 ]; then
	cp -a "$dir/rootfs" "$dir/jail"
	old "$dir/jail/data/state"
	mkdir "$bindpoint/jail"
	# shellcheck disable=SC2016 # $1 and $2 are expanded by the inner sh
	unshare -rm sh -ec '
		mount --bind "$1/jail" "$2"
		exec chroot "$2" /bin/env -C /bin /bin/sleep infinity
	' sh "$dir" "$bindpoint/jail" &
	jail_pid=$!
	pids="$pids $jail_pid"
	waited=0
	until [ "$(readlink "/proc/$jail_pid/root" 2>/dev/null)" = "$bindpoint/jail" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the bind-mounted chroot"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	jail_running=1
	# Chrooted below a bind mount of its parent, it lists no mount at all; the
	# mount point lies in /tmp, where our own table would name the wrong tree.
	mkdir "$dir/alias" "$dir/aliasview"
	cp -a "$dir/rootfs" "$dir/alias/jail"
	# Copying read the original: age it again, or its check proves nothing.
	old "$dir/alias/jail/data/state" "$dir/rootfs/data/state"
	# shellcheck disable=SC2016 # $1 and $2 are expanded by the inner sh
	unshare -rm sh -ec '
		mount --bind "$1/alias" "$2"
		exec chroot "$2/jail" /bin/env -C /bin /bin/sleep infinity
	' sh "$dir" "$dir/aliasview" &
	alias_pid=$!
	pids="$pids $alias_pid"
	waited=0
	until [ "$(readlink "/proc/$alias_pid/root" 2>/dev/null)" = "$dir/aliasview/jail" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the chroot below a bind mount"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
fi

fail=0
# TMPDIR protects idle job files only when opted in, and only while its holder lives.
tmpdir_root=$dir/tmpdir
mkdir -p "$tmpdir_root/job"
printf 'd %s - - - amM:12h\n' "$tmpdir_root" > "$cfg/tmpdir.conf"
for tmpdir_value in "$tmpdir_root/job" "$tmpdir_root/job/." "$tmpdir_root/job/../job" /tmp /tmp/ /tmp/. /tmp/../tmp job "$tmpdir_root/job/f" "$tmpdir_root/missing"; do
	tmpdir_valid=
	case "$tmpdir_value" in "$tmpdir_root/job"|"$tmpdir_root/job/."|"$tmpdir_root/job/../job") tmpdir_valid=1 ;; esac
	touch "$tmpdir_root/job/f"
	old "$tmpdir_root/job/f"
	(cd / && TMPDIR=$tmpdir_value exec sleep infinity) </dev/null >/dev/null 2>&1 &
	tmpdir_pid=$!
	pids="$pids $tmpdir_pid"
	waited=0
	until TMPDIR_TEST_VALUE=$tmpdir_value LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
		END { exit !found }
	' "/proc/$tmpdir_pid/environ" 2>/dev/null; do
		if [ "$waited" -ge 100 ]; then
			echo 'FAIL: timed out waiting for TMPDIR holder'
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.01
	done
	if [ -n "$tmpdir_valid" ]; then
		for tmpdir_option in unset empty; do
			status=0
			check_out=$(
				[ "$tmpdir_option" != empty ] || export TMPCLEANER_PROTECT_TMPDIR=
				TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" --check "$tmpdir_root/job/f" 2>"$cfg/tmpdir.err"
			) || status=$?
			if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $tmpdir_root/job/f" ]; then
				echo "FAIL: TMPDIR protection must remain off with option $tmpdir_option"
				fail=1
			fi
		done
	fi
	status=0
	check_out=$(TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" \
		--check "$tmpdir_root/job/f" 2>"$cfg/tmpdir.err") || status=$?
	if [ -n "$tmpdir_valid" ]; then
		if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $tmpdir_root/job/f" ] ||
			[ "$(cat "$cfg/tmpdir.err")" != "tmpcleaner: inside an in-use directory: $tmpdir_root/job; used by PID $tmpdir_pid (sleep)" ]; then
			echo 'FAIL: --check must explain the live TMPDIR as an in-use directory'
			fail=1
		fi
		if ! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" ||
			[ ! -e "$tmpdir_root/job/f" ]; then
			echo 'FAIL: a live TMPDIR must keep idle old files during cleaning'
			fail=1
		fi
	elif [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $tmpdir_root/job/f" ]; then
		echo "FAIL: TMPDIR must add no protection for $tmpdir_value"
		fail=1
	fi
	kill "$tmpdir_pid"
	wait "$tmpdir_pid" 2>/dev/null || :
	pids=${pids%" $tmpdir_pid"}
	if [ -n "$tmpdir_valid" ]; then
		status=0
		check_out=$(TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" \
			--check "$tmpdir_root/job/f" 2>"$cfg/tmpdir.err") || status=$?
		if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $tmpdir_root/job/f" ] ||
			! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" ||
			[ -e "$tmpdir_root/job/f" ]; then
			echo 'FAIL: TMPDIR protection must end when its process exits'
			fail=1
		fi
	fi
done
# Each holder queues its own TMPDIR, so 201 holders cross the 200-path verify()
# batch, and every batch must protect its directory.
tmpdir_saved_pids=$pids
tmpdir_batch_pids=
tmpdir_batch_i=1
while [ "$tmpdir_batch_i" -le 201 ]; do
	mkdir "$tmpdir_root/batch$tmpdir_batch_i"
	touch "$tmpdir_root/batch$tmpdir_batch_i/f"
	old "$tmpdir_root/batch$tmpdir_batch_i/f"
	(cd / && TMPDIR=$tmpdir_root/batch$tmpdir_batch_i exec sleep infinity) </dev/null >/dev/null 2>&1 &
	tmpdir_batch_pids="$tmpdir_batch_pids $!"
	pids="$pids $!"
	tmpdir_batch_i=$((tmpdir_batch_i + 1))
done
set --
for tmpdir_pid in $tmpdir_batch_pids; do set -- "$@" "/proc/$tmpdir_pid/environ"; done
waited=0
until TMPDIR_TEST_ROOT=$tmpdir_root LC_ALL=C gawk '
	BEGIN { RS = "\0" }
	index($0, "TMPDIR=" ENVIRON["TMPDIR_TEST_ROOT"] "/batch") == 1 { found++ }
	END { exit found != 201 }
' "$@" 2>/dev/null; do
	if [ "$waited" -ge 100 ]; then
		echo 'FAIL: timed out waiting for the 201 TMPDIR holders'
		exit 1
	fi
	waited=$((waited + 1))
	sleep 0.1
done
tmpdir_batch_listed() {
	TMPDIR_TEST_ROOT=$tmpdir_root LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		{ seen[$0] = 1 }
		END {
			for (i = 1; i <= 201; i++)
				if (!((ENVIRON["TMPDIR_TEST_ROOT"] "/batch" i) in seen)) exit 1
		}
	' "$1"
}
tmpdir_batch_files() {
	tmpdir_batch_i=1
	while [ "$tmpdir_batch_i" -le 201 ]; do
		if [ "$1" = kept ]; then
			[ -e "$tmpdir_root/batch$tmpdir_batch_i/f" ] || return 1
		else
			[ ! -e "$tmpdir_root/batch$tmpdir_batch_i/f" ] || return 1
		fi
		tmpdir_batch_i=$((tmpdir_batch_i + 1))
	done
}
if ! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/tmpdir.inuse-protected" ||
	! tmpdir_batch_listed "$cfg/tmpdir.inuse-protected"; then
	echo 'FAIL: --print-in-use0 must list all 201 live TMPDIRs across verify() batches'
	fail=1
fi
if ! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" ||
	! tmpdir_batch_files kept; then
	echo 'FAIL: all 201 live TMPDIRs must keep their idle old files across verify() batches'
	fail=1
fi
for tmpdir_pid in $tmpdir_batch_pids; do kill "$tmpdir_pid"; done
for tmpdir_pid in $tmpdir_batch_pids; do wait "$tmpdir_pid" 2>/dev/null || :; done
pids=$tmpdir_saved_pids
# Without their holders, the same files are removed, so they were not kept by age.
if ! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" ||
	! tmpdir_batch_files gone; then
	echo 'FAIL: the 201 TMPDIR files must be removed once their holders exit'
	fail=1
fi
rm -rf "$tmpdir_root"/batch*
# Threads share one environment: a two-thread holder stats its TMPDIR once and
# still protects it.
if command -v python3 >/dev/null; then
	touch "$tmpdir_root/job/f"
	old "$tmpdir_root/job/f"
	(cd / && TMPDIR=$tmpdir_root/job exec python3 -c 'import threading, time
threading.Thread(target=time.sleep, args=(3600,), daemon=True).start()
time.sleep(3600)') </dev/null >/dev/null 2>&1 &
	tmpdir_pid=$!
	pids="$pids $tmpdir_pid"
	waited=0
	until TMPDIR_TEST_VALUE=$tmpdir_root/job LC_ALL=C gawk '
		BEGIN { RS = "\0"; status = ARGV[2]; ARGV[2] = "" }
		$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
		END {
			RS = "\n"
			while ((getline line < status) > 0) if (line ~ /^Threads:[ \t]+2$/) threads = 1
			exit !(found && threads)
		}
	' "/proc/$tmpdir_pid/environ" "/proc/$tmpdir_pid/status" 2>/dev/null; do
		if [ "$waited" -ge 100 ]; then
			echo 'FAIL: timed out waiting for the two-thread TMPDIR holder'
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	rm -f "$cfg/tmpdir.stat"
	status=0
	check_out=$(STAT_SHIM_VERIFY_LOG=$cfg/tmpdir.stat TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf \
		sh "$here/tmpcleaner" --check "$tmpdir_root/job/f" 2>"$cfg/tmpdir.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $tmpdir_root/job/f" ]; then
		echo 'FAIL: a two-thread TMPDIR holder must keep its idle old files'
		fail=1
	fi
	if ! TMPDIR_TEST_PREFIX=/proc/$tmpdir_pid/task/ TMPDIR_TEST_SUFFIX=/root$tmpdir_root/job LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		index($0, ENVIRON["TMPDIR_TEST_PREFIX"]) == 1 && substr($0, length($0) - length(ENVIRON["TMPDIR_TEST_SUFFIX"]) + 1) == ENVIRON["TMPDIR_TEST_SUFFIX"] { n++ }
		END { exit n != 1 }
	' "$cfg/tmpdir.stat"; then
		echo 'FAIL: a two-thread TMPDIR holder must have its TMPDIR stat'"'"'ed once'
		fail=1
	fi
	kill "$tmpdir_pid"
	wait "$tmpdir_pid" 2>/dev/null || :
	pids=${pids%" $tmpdir_pid"}
	rm -f "$cfg/tmpdir.stat"
else
	echo 'SKIP: two-thread TMPDIR holder (python3 is unavailable)'
fi
# An unresolvable TMPDIR must not exceed the shell argument limit when quoted.
tmpdir_overlong=$(gawk 'BEGIN { printf "/tmp/"; for (i = 0; i < 40000; i++) printf "%c", 39 }')
touch "$tmpdir_root/job/f"
old "$tmpdir_root/job/f"
(cd / && TMPDIR=$tmpdir_overlong exec sleep infinity) </dev/null >/dev/null 2>&1 &
tmpdir_pid=$!
pids="$pids $tmpdir_pid"
waited=0
until TMPDIR_TEST_VALUE=$tmpdir_overlong LC_ALL=C gawk '
	BEGIN { RS = "\0" }
	$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
	END { exit !found }
' "/proc/$tmpdir_pid/environ" 2>/dev/null; do
	if [ "$waited" -ge 100 ]; then
		echo 'FAIL: timed out waiting for overlong TMPDIR holder'
		exit 1
	fi
	waited=$((waited + 1))
	sleep 0.01
done
status=0
check_out=$(TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" \
	--check "$tmpdir_root/job/f" 2>"$cfg/tmpdir.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $tmpdir_root/job/f" ]; then
	echo 'FAIL: an overlong quoted TMPDIR must be ignored without aborting --check'
	fail=1
fi
kill "$tmpdir_pid"
wait "$tmpdir_pid" 2>/dev/null || :
pids=${pids%" $tmpdir_pid"}
# Long TMPDIR declarations must flush stat batches before the shell argument limit.
tmpdir_long=$tmpdir_root
tmpdir_component=$(printf '%0100d' 0)
while [ "${#tmpdir_long}" -lt 3000 ]; do
	tmpdir_long=$tmpdir_long/$tmpdir_component
done
mkdir -p "$tmpdir_long"
touch "$tmpdir_long/f"
old "$tmpdir_long/f"
tmpdir_long_pids=''
tmpdir_count=0
while [ "$tmpdir_count" -lt 50 ]; do
	(cd / && TMPDIR=$tmpdir_long exec sleep infinity) </dev/null >/dev/null 2>&1 &
	tmpdir_pid=$!
	pids="$pids $tmpdir_pid"
	tmpdir_long_pids="$tmpdir_long_pids $tmpdir_pid"
	waited=0
	until TMPDIR_TEST_VALUE=$tmpdir_long LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
		END { exit !found }
	' "/proc/$tmpdir_pid/environ" 2>/dev/null; do
		if [ "$waited" -ge 100 ]; then
			echo 'FAIL: timed out waiting for long TMPDIR holder'
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.01
	done
	tmpdir_count=$((tmpdir_count + 1))
done
status=0
check_out=$(TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" \
	--check "$tmpdir_long/f" 2>"$cfg/tmpdir.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $tmpdir_long/f" ]; then
	echo 'FAIL: --check must keep files protected by many long TMPDIR declarations'
	fail=1
fi
if ! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" ||
	[ ! -e "$tmpdir_long/f" ]; then
	echo 'FAIL: many long TMPDIR declarations must not abort cleaning or lose protection'
	fail=1
fi
kill $tmpdir_long_pids 2>/dev/null || :
wait $tmpdir_long_pids 2>/dev/null || :
pids=${pids%"$tmpdir_long_pids"}
# The cleaning run above removed the unprotected old job file the later cases expect.
touch "$tmpdir_root/job/f"
# Declaring another user's TMPDIR must not add that directory to the in-use set.
tmpdir_foreign=''
tmpdir_uid=$(id -ru)
for tmpdir_candidate in /tmp/.X11-unix /tmp/.ICE-unix /tmp/.font-unix; do
	[ -d "$tmpdir_candidate" ] || continue
	tmpdir_owner=$(stat -Lc %u -- "$tmpdir_candidate" 2>/dev/null) || continue
	[ "$tmpdir_owner" != "$tmpdir_uid" ] || continue
	tmpdir_foreign=$tmpdir_candidate
	break
done
if [ -n "$tmpdir_foreign" ]; then
	(cd / && TMPDIR=$tmpdir_foreign exec sleep infinity) </dev/null >/dev/null 2>&1 &
	tmpdir_pid=$!
	pids="$pids $tmpdir_pid"
	waited=0
	until TMPDIR_TEST_VALUE=$tmpdir_foreign LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
		END { exit !found }
	' "/proc/$tmpdir_pid/environ" 2>/dev/null; do
		if [ "$waited" -ge 100 ]; then
			echo 'FAIL: timed out waiting for foreign TMPDIR holder'
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.01
	done
	if ! TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/tmpdir.inuse-default" ||
		! TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/tmpdir.inuse-protected" ||
		! TMPDIR_TEST_VALUE=$tmpdir_foreign LC_ALL=C gawk '
			BEGIN { RS = "\0" }
			$0 == ENVIRON["TMPDIR_TEST_VALUE"] {
				if (FILENAME == ARGV[1]) baseline = 1
				else protected = 1
			}
			END { exit protected && !baseline }
		' "$cfg/tmpdir.inuse-default" "$cfg/tmpdir.inuse-protected"; then
		echo 'FAIL: TMPDIR must not add protection for a directory owned by another UID'
		fail=1
	fi
	kill "$tmpdir_pid"
	wait "$tmpdir_pid" 2>/dev/null || :
	pids=${pids%" $tmpdir_pid"}
fi
(cd / && TMPDIR=$tmpdir_root/job exec sleep infinity) </dev/null >/dev/null 2>&1 &
tmpdir_pid=$!
pids="$pids $tmpdir_pid"
waited=0
until TMPDIR_TEST_VALUE=$tmpdir_root/job LC_ALL=C gawk '
	BEGIN { RS = "\0" }
	$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
	END { exit !found }
' "/proc/$tmpdir_pid/environ" 2>/dev/null; do
	if [ "$waited" -ge 100 ]; then
		echo 'FAIL: timed out waiting for shimmed foreign TMPDIR holder'
		exit 1
	fi
	waited=$((waited + 1))
	sleep 0.01
done
if ! STAT_SHIM_FOREIGN_DIR=$tmpdir_root/job STAT_SHIM_FOREIGN_UID=$((tmpdir_uid + 1)) \
	TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/tmpdir.inuse-default" ||
	! STAT_SHIM_FOREIGN_DIR=$tmpdir_root/job STAT_SHIM_FOREIGN_UID=$((tmpdir_uid + 1)) \
		TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF=$cfg/tmpdir.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/tmpdir.inuse-protected" ||
	! TMPDIR_TEST_VALUE=$tmpdir_root/job LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == ENVIRON["TMPDIR_TEST_VALUE"] {
			if (FILENAME == ARGV[1]) baseline = 1
			else protected = 1
		}
		END { exit protected && !baseline }
	' "$cfg/tmpdir.inuse-default" "$cfg/tmpdir.inuse-protected"; then
	echo 'FAIL: TMPDIR must not add protection for a directory owned by another UID'
	fail=1
fi
kill "$tmpdir_pid"
wait "$tmpdir_pid" 2>/dev/null || :
pids=${pids%" $tmpdir_pid"}
for tmpdir_option in 0 2 yes 01; do
	for tmpdir_mode in clean check; do
		set --
		expected_status=1
		if [ "$tmpdir_mode" = check ]; then
			set -- --check "$tmpdir_root/job/f"
			expected_status=2
		fi
		rm -f "$cfg/tmpdir.clean"
		status=0
		TMPCLEANER_PROTECT_TMPDIR=$tmpdir_option TMPCLEANER_CONF=$cfg/tmpdir.conf CLEAN_SHIM_MARKER=$cfg/tmpdir.clean \
			sh "$here/tmpcleaner" "$@" >"$cfg/tmpdir.out" 2>"$cfg/tmpdir.err" || status=$?
		if [ "$status" -ne "$expected_status" ] || [ -e "$cfg/tmpdir.clean" ] || [ ! -e "$tmpdir_root/job/f" ] ||
			! grep -Fq 'invalid TMPCLEANER_PROTECT_TMPDIR (expected 1 or empty)' "$cfg/tmpdir.err"; then
			echo "FAIL: invalid TMPDIR protection option $tmpdir_option must stop $tmpdir_mode before cleaning"
			fail=1
		fi
	done
done
rm -rf "$tmpdir_root" "$cfg/tmpdir.conf" "$cfg/tmpdir.err" "$cfg/tmpdir.out" "$cfg/tmpdir.clean" "$cfg/tmpdir.inuse-default" "$cfg/tmpdir.inuse-protected"
# Without /proc nothing in use could be protected, so the run must refuse.
# shellcheck disable=SC2016 # $1 and $2 are expanded by the inner sh
if [ "$bind_running" = 1 ]; then
	if unshare -rm sh -c 'mount -t tmpfs tmpfs /proc && TMPCLEANER_CONF=$1 sh "$2" --print-rules' sh "$conf" "$here/tmpcleaner" >/dev/null 2>&1; then
		echo "FAIL: a run without /proc should fail"
		fail=1
	fi
	status=0
	unshare -rm sh -c 'mount -t tmpfs tmpfs /proc && TMPCLEANER_CONF=$1 sh "$2" --check "$3"' sh "$conf" "$here/tmpcleaner" "$dir/old.txt" >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 2 ]; then
		echo "FAIL: --check without /proc should exit 2"
		fail=1
	fi
	printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
	status=0
	# shellcheck disable=SC2016 # arguments are expanded by the inner sh
	unshare -rm sh -c 'mount -t tmpfs tmpfs /proc && TMPCLEANER_CONF=$1 TMPCLEANER_METRICS=$3 sh "$2"' \
		sh "$conf" "$here/tmpcleaner" "$cfg/failure.prom" >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 1 ] || ! failure_metrics_ok; then
		echo 'FAIL: a real run without /proc must refresh failure metrics'
		fail=1
	fi
fi
# Listing an idle directory on strictatime must leave it old for the next run.
if unshare -rm true 2>/dev/null; then
	status=0
	# Keep the script accessible even when the new /tmp hides the checkout.
	# shellcheck disable=SC2016 # the fixture runs inside the private namespace
	unshare -rm sh -ec '
		exec 3< "$1"
		mount -t tmpfs -o strictatime tmpfs /tmp || exit 77
		work=$(mktemp -d /tmp/dir-atime.XXXXXX)
		export TMPDIR=$work TMPCLEANER_CONF=$work/conf PATH=${PATH#*:}
		root="/tmp/age policy"
		idle=$root/idle
		mkdir -p "$idle" "$root/recent" "$work/bin" "$work/conf.d"
		: > "$TMPCLEANER_CONF"
		printf "#!/bin/sh\nexit 1\n" > "$work/bin/unshare"
		chmod +x "$work/bin/unshare"
		touch -a -d "13 hours ago" "$idle"
		before=$(stat -c %x "$idle")
		for age in 12h m:12h A:12h; do
			printf "d \"%s\" - - - %s\n" "$root" "$age" > "$work/conf.d/age.conf"
			rc=0
			PATH=$work/bin:$PATH sh /proc/self/fd/3 --check "$idle" > /dev/null 2> "$work/err" || rc=$?
			[ "$rc" = 2 ] && grep -Fq "cannot preserve directory access time" "$work/err" &&
				[ "$(stat -c %x "$idle")" = "$before" ] || exit 1
			for mode in --print-rules --dry-run; do
				rc=0
				sh /proc/self/fd/3 "$mode" > /dev/null 2> "$work/err" || rc=$?
				[ "$(stat -c %x "$idle")" = "$before" ]
				if [ "$rc" != 0 ]; then
					[ "$rc" = 1 ] && grep -Fq "cannot preserve directory access time" "$work/err" || exit 1
				fi
			done
		done
		rc=0
		sh /proc/self/fd/3 > /dev/null 2> "$work/err" || rc=$?
		if [ "$rc" = 0 ]; then
			[ ! -e "$idle" ]
		else
			[ "$rc" = 1 ] && grep -Fq "cannot preserve directory access time" "$work/err" &&
				[ "$(stat -c %x "$idle")" = "$before" ] || exit 1
		fi
		# A nodiratime mount supports the policy even without unshare.
		mount -o remount,bind,nodiratime /tmp /tmp
		PATH=$work/bin:$PATH
		printf "D /tmp/other - - - 1h\n" > "$TMPCLEANER_CONF"
		TMPCLEANER_AGE=8h sh /proc/self/fd/3 --print-rules > "$work/rules" 2> "$work/err"
		grep -Fxq "D /tmp/other - - - 8h" "$work/rules"
		mkdir -p "$idle"
		touch -a -d "13 hours ago" "$idle"
		sh /proc/self/fd/3 > /dev/null 2> "$work/err"
		[ ! -e "$idle" ] && [ -d "$root/recent" ]
	' sh "$here/tmpcleaner" || status=$?
	case "$status" in
		0) ;;
		77) echo 'SKIP: strictatime directory aging (tmpfs mount over /tmp is not permitted)' ;;
		*) echo 'FAIL: directory access-time policy must age out an idle directory or refuse before walking'; fail=1 ;;
	esac
else
	echo 'SKIP: strictatime directory aging (unshare -rm is not permitted or unavailable)'
fi
# Directory access-time classification and systemd-version X inheritance gating
# must hold on every host without relying on unshare -rm or host mount options.
atime_root=$(mktemp -d "$dir/atime-policy.XXXXXX")
mkdir -p "$atime_root/keep" "$cfg/atime-bin"
touch "$atime_root/fresh" "$atime_root/keep/fresh"
cat > "$cfg/atime-bin/unshare" <<'SHIM'
#!/bin/sh
[ -z "${UNSHARE_SHIM_LOG:-}" ] || printf '%s\n' "$*" >> "$UNSHARE_SHIM_LOG"
exit 1
SHIM
chmod +x "$cfg/atime-bin/unshare"
atime_mnt_id=$(LC_ALL=C gawk '$1 == "mnt_id:" { print $2; exit }' /proc/self/fdinfo/0 < /tmp)
if [ -z "$atime_mnt_id" ]; then
	echo 'FAIL: cannot read /tmp mount ID from /proc/self/fdinfo/0'
	fail=1
fi
printf '%s 1 0:1 / /tmp rw,relatime - tmpfs tmpfs rw\n' "$atime_mnt_id" > "$cfg/atime.relatime"
printf '%s 1 0:1 / /tmp rw,nodiratime - tmpfs tmpfs rw\n' "$atime_mnt_id" > "$cfg/atime.nodiratime"
for atime_age in abcmBCM:12h '~mM:12h' B:12h C:12h; do
	printf 'd %s - - - %s\n' "$atime_root" "$atime_age" > "$cfg/atime.conf"
	for atime_mode in rules dry check check0 real; do
		rm -f "$cfg/atime.unshare" "$cfg/atime.out" "$cfg/atime.err"
		status=0
		case "$atime_mode" in
			rules) set -- --print-rules; expected_status=0 ;;
			dry) set -- --dry-run; expected_status=0 ;;
			check) set -- --check "$atime_root/fresh"; expected_status=1 ;;
			check0) set -- --check0; expected_status=1 ;;
			real) set --; expected_status=0 ;;
		esac
		if [ "$atime_mode" = check0 ]; then
			printf '%s\0' "$atime_root/fresh" |
				PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
				MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 261' \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
		else
			PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
				MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 261' \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
		fi
		if [ "$status" -ne "$expected_status" ] || [ -e "$cfg/atime.unshare" ] ||
			grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
			{ [ "$atime_mode" = rules ] && ! grep -Fq "d $atime_root - - - $atime_age" "$cfg/atime.out"; } ||
			{ [ "$atime_mode" = check ] && [ "$(cat "$cfg/atime.out")" != "kept: $atime_root/fresh" ]; } ||
			{ [ "$atime_mode" = check0 ] && ! printf 'kept\0%s\0' "$atime_root/fresh" | cmp -s - "$cfg/atime.out"; } ||
			[ ! -f "$atime_root/fresh" ]; then
			echo "FAIL: non-atime selector $atime_age must not invoke unshare ($atime_mode)"
			fail=1
		fi
	done
done
# Explicit directory-atime selectors must refuse before walking even on systemd 262.
for atime_age in 12h m:12h A:12h AM:12h 'M\x41:12h'; do
	printf 'd %s - - - %s\n' "$atime_root" "$atime_age" > "$cfg/atime.conf"
	for atime_mode in real dry rules check check0; do
		rm -f "$cfg/atime.unshare" "$cfg/atime.proc" "$cfg/atime.clean" "$cfg/atime.out" "$cfg/atime.err"
		status=0
		case "$atime_mode" in
			real) set --; expected_status=1 ;;
			dry) set -- --dry-run; expected_status=1 ;;
			rules) set -- --print-rules; expected_status=1 ;;
			check) set -- --check "$atime_root/fresh"; expected_status=2 ;;
			check0) set -- --check0; expected_status=2 ;;
		esac
		if [ "$atime_mode" = check0 ]; then
			printf '%s\0' "$atime_root/fresh" |
				PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
				MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 262' \
				FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
		else
			PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
				MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 262' \
				FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
		fi
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/atime.out" ] ||
			! grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
			[ ! -s "$cfg/atime.unshare" ] || [ -e "$cfg/atime.proc" ] || [ -e "$cfg/atime.clean" ]; then
			echo "FAIL: directory-atime selector $atime_age must refuse before walking ($atime_mode)"
			fail=1
		fi
	done
done
# A nodiratime mount satisfies an explicit directory-atime selector without unshare.
printf 'd %s - - - A:12h\n' "$atime_root" > "$cfg/atime.conf"
rm -f "$cfg/atime.unshare" "$cfg/atime.out" "$cfg/atime.err"
status=0
PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
	MOUNTINFO_SHIM_FILE=$cfg/atime.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$cfg/atime.unshare" ] ||
	! grep -Fq "d $atime_root - - - A:12h" "$cfg/atime.out" ||
	grep -Fq 'cannot preserve directory access time' "$cfg/atime.err"; then
	echo 'FAIL: nodiratime mount must satisfy A:12h without invoking unshare'
	fail=1
fi
# Unaged X under d ... abcmBCM:12h inherits default directory atime on systemd < 262
# and inherits the owning selector on systemd >= 262.
printf 'd %s - - - abcmBCM:12h\nX %s/keep\n' "$atime_root" "$atime_root" > "$cfg/atime.conf"
for atime_mode in real dry rules check check0; do
	rm -f "$cfg/atime.unshare" "$cfg/atime.proc" "$cfg/atime.clean" "$cfg/atime.out" "$cfg/atime.err"
	status=0
	case "$atime_mode" in
		real) set --; expected_status=1 ;;
		dry) set -- --dry-run; expected_status=1 ;;
		rules) set -- --print-rules; expected_status=1 ;;
		check) set -- --check "$atime_root/fresh"; expected_status=2 ;;
		check0) set -- --check0; expected_status=2 ;;
	esac
	if [ "$atime_mode" = check0 ]; then
		printf '%s\0' "$atime_root/fresh" |
			PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
			MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 261' \
			FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
			CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	else
		PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
			MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 261' \
			FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
			CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	fi
	if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/atime.out" ] ||
		! grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
		[ ! -s "$cfg/atime.unshare" ] || [ -e "$cfg/atime.proc" ] || [ -e "$cfg/atime.clean" ]; then
		echo "FAIL: unaged X under abcmBCM:12h must refuse before walking on systemd 261 ($atime_mode)"
		fail=1
	fi
done
for atime_mode in rules dry check check0 real; do
	rm -f "$cfg/atime.unshare" "$cfg/atime.out" "$cfg/atime.err"
	status=0
	case "$atime_mode" in
		rules) set -- --print-rules; expected_status=0 ;;
		dry) set -- --dry-run; expected_status=0 ;;
		check) set -- --check "$atime_root/fresh"; expected_status=1 ;;
		check0) set -- --check0; expected_status=1 ;;
		real) set --; expected_status=0 ;;
	esac
	if [ "$atime_mode" = check0 ]; then
		printf '%s\0' "$atime_root/fresh" |
			PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
			MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 262' \
			CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	else
		PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
			MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 262' \
			CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	fi
	if [ "$status" -ne "$expected_status" ] || [ -e "$cfg/atime.unshare" ] ||
		grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
		{ [ "$atime_mode" = rules ] && ! grep -Fq "X $atime_root/keep" "$cfg/atime.out"; } ||
		{ [ "$atime_mode" = check ] && [ "$(cat "$cfg/atime.out")" != "kept: $atime_root/fresh" ]; } ||
		{ [ "$atime_mode" = check0 ] && ! printf 'kept\0%s\0' "$atime_root/fresh" | cmp -s - "$cfg/atime.out"; } ||
		[ ! -f "$atime_root/fresh" ]; then
		echo "FAIL: unaged X under abcmBCM:12h must succeed without unshare on systemd 262 ($atime_mode)"
		fail=1
	fi
done
# Explicit dash age on X and specifier-bearing imported X follow the same 261 vs 262 gate.
printf 'd %s - - - abcmBCM:12h\nX %s/keep - - - -\n' "$atime_root" "$atime_root" > "$cfg/atime.conf"
for atime_ver in 261 262; do
	rm -f "$cfg/atime.unshare" "$cfg/atime.proc" "$cfg/atime.out" "$cfg/atime.err"
	status=0
	PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
		MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION="systemd $atime_ver" \
		FIND_SHIM_PROC_LOG=$cfg/atime.proc CAT_SHIM_OUT=/dev/null \
		FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
		sh "$here/tmpcleaner" --print-rules > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	if [ "$atime_ver" = 261 ]; then
		if [ "$status" -ne 1 ] || [ -s "$cfg/atime.out" ] || [ ! -s "$cfg/atime.unshare" ] ||
			[ -e "$cfg/atime.proc" ] || ! grep -Fq 'cannot preserve directory access time' "$cfg/atime.err"; then
			echo 'FAIL: explicit dash-aged X under abcmBCM:12h must refuse before walking on systemd 261'
			fail=1
		fi
	elif [ "$status" -ne 0 ] || [ -e "$cfg/atime.unshare" ] ||
		! grep -Fq "X $atime_root/keep - - - -" "$cfg/atime.out" ||
		grep -Fq 'cannot preserve directory access time' "$cfg/atime.err"; then
		echo 'FAIL: explicit dash-aged X under abcmBCM:12h must succeed without unshare on systemd 262'
		fail=1
	fi
done
mkdir -p "$atime_root/owned" "$atime_root/other"
printf 'd %s/owned - - - abcmBCM:12h\n' "$atime_root" > "$cfg/atime.conf"
printf 'X %s/spec-%%b/keep\n' "$atime_root" > "$cfg/atime.cat"
for atime_ver in 261 262; do
	rm -f "$cfg/atime.unshare" "$cfg/atime.proc" "$cfg/atime.out" "$cfg/atime.err"
	status=0
	PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
		MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION="systemd $atime_ver" \
		FIND_SHIM_PROC_LOG=$cfg/atime.proc CAT_SHIM_OUT=$cfg/atime.cat \
		FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
		sh "$here/tmpcleaner" --print-rules > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	if [ "$atime_ver" = 261 ]; then
		if [ "$status" -ne 1 ] || [ -s "$cfg/atime.out" ] || [ ! -s "$cfg/atime.unshare" ] ||
			[ -e "$cfg/atime.proc" ] || ! grep -Fq 'cannot preserve directory access time' "$cfg/atime.err"; then
			echo 'FAIL: imported specifier unaged X must refuse before walking on systemd 261'
			fail=1
		fi
	elif [ "$status" -ne 0 ] || [ -e "$cfg/atime.unshare" ] ||
		! grep -Fq "X $atime_root/spec-%b/keep" "$cfg/atime.out" ||
		grep -Fq 'cannot preserve directory access time' "$cfg/atime.err"; then
		echo 'FAIL: imported specifier unaged X must succeed without unshare on systemd 262'
		fail=1
	fi
done
# Unrelated unaged X outside the owning d and boot-only d! rules must not trigger inheritance or atime.
printf 'd %s/owned - - - abcmBCM:12h\nX %s/other\nd! %s/other - - - 12h\n' "$atime_root" "$atime_root" "$atime_root" > "$cfg/atime.conf"
rm -f "$cfg/atime.unshare" "$cfg/atime.out" "$cfg/atime.err"
status=0
PATH="$cfg/atime-bin:$PATH" UNSHARE_SHIM_LOG=$cfg/atime.unshare \
	MOUNTINFO_SHIM_FILE=$cfg/atime.relatime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$cfg/atime.unshare" ] ||
	! grep -Fq "X $atime_root/other" "$cfg/atime.out" ||
	grep -Fq 'cannot preserve directory access time' "$cfg/atime.err"; then
	echo 'FAIL: unrelated unaged X and boot-only d! rule must not invoke unshare on systemd 261'
	fail=1
fi
# Recursive multi-level X and aged x globs under a directory-atime policy must
# scope readiness markers per invocation so overlapping nested walks never
# truncate a parent's marker, while genuine unshare or remount failures still
# exit 125 and abort before protection walks or cleanup.
mkdir -p "$cfg/atime-nested-bin" "$cfg/atime-state" \
	"$atime_root/jobs/a/sub-1" "$atime_root/jobs/b/sub-2" \
	"$atime_root/aged/a/sub-1" "$atime_root/aged/b/sub-2"
cat > "$cfg/atime-nested-bin/mount" <<'SHIM'
#!/bin/sh
[ -z "${MOUNT_SHIM_LOG:-}" ] || printf '%s\n' "$*" >> "$MOUNT_SHIM_LOG"
case "${MOUNT_SHIM_FAIL:-}" in
	1) exit 1 ;;
	noop) exit 0 ;;
esac
case "$*" in
	*-in*"remount,bind,"*",nodiratime"*)
		[ -n "${MOUNTINFO_SHIM_FILE:-}" ] && [ -n "${MOUNTINFO_NODIRATIME:-}" ] &&
			cp -- "$MOUNTINFO_NODIRATIME" "$MOUNTINFO_SHIM_FILE" || exit 1
		exit 0 ;;
esac
exit 1
SHIM
cat > "$cfg/atime-nested-bin/unshare" <<'SHIM'
#!/bin/sh
[ "$1" = --mount ] && [ "$2" = --propagation ] && [ "$3" = private ] || exit 1
shift 3
[ -z "${UNSHARE_SHIM_LOG:-}" ] || printf '%s\n' "$*" >> "$UNSHARE_SHIM_LOG"
[ "${UNSHARE_SHIM_NOOP:-}" != 1 ] || exit 0
case "${UNSHARE_SHIM_FAIL_MARKERS:-}:$*" in
	1:*".tmpcleaner-keep"*) exit 1 ;;
esac
ns_mountinfo=$UNSHARE_SHIM_STATE/mountinfo.$$
cp -- "$MOUNTINFO_SHIM_FILE" "$ns_mountinfo" || exit 1
trap 'rm -f -- "$ns_mountinfo"' EXIT
is_outer=0
is_inner=0
prev=
for arg do
	if [ "$prev" = -H ] && [ -n "${GLOB_OUTER_BASE:-}" ]; then
		case "$arg" in
			"$GLOB_OUTER_BASE") is_outer=1 ;;
			"$GLOB_OUTER_BASE"/*) is_inner=1 ;;
		esac
		break
	fi
	prev=$arg
done
if [ -n "${ATIME_READY_COUNT:-}" ]; then
	case " $* " in
		*" systemd-tmpfiles --clean "*)
			script_dir=${2%/*}
			ready_count=0
			for marker in "$script_dir"/atime-ready*; do
				[ -e "$marker" ] || continue
				ready_count=$((ready_count + 1))
			done
			printf '%s\n' "$ready_count" > "$ATIME_READY_COUNT" ;;
	esac
fi
if [ "$is_outer" = 1 ]; then
	printf '%s\n' "$PPID" > "$UNSHARE_SHIM_STATE/outer-pid"
fi
if [ "$is_inner" = 1 ]; then
	if [ "${MOUNT_SHIM_FAIL_INNER:-}" = 1 ]; then
		rc=0
		MOUNT_SHIM_FAIL=1 MOUNTINFO_SHIM_FILE=$ns_mountinfo "$@" || rc=$?
		: > "$UNSHARE_SHIM_STATE/inner-started"
		exit "$rc"
	fi
	: > "$UNSHARE_SHIM_STATE/inner-started"
	# Delay entering --private until the outer atime-walk shell finishes its
	# readiness check; a shared marker truncated by this nested invocation
	# stays empty during that window and fails the outer walk with exit 125.
	tries=0
	while [ "$tries" -lt 200 ]; do
		if [ -s "$UNSHARE_SHIM_STATE/outer-pid" ]; then
			read -r outer_pid < "$UNSHARE_SHIM_STATE/outer-pid" || outer_pid=
			if [ -n "$outer_pid" ] && { [ ! -e "/proc/$outer_pid/status" ] ||
				grep -Eq '^State:[[:space:]]+[ZX] ' "/proc/$outer_pid/status" 2>/dev/null; }; then
				break
			fi
		fi
		tries=$((tries + 1))
		sleep 0.01
	done
fi
rc=0
MOUNTINFO_SHIM_FILE=$ns_mountinfo "$@" || rc=$?
if [ "$is_outer" = 1 ]; then
	tries=0
	while [ ! -e "$UNSHARE_SHIM_STATE/inner-started" ] && [ "$tries" -lt 200 ]; do
		tries=$((tries + 1))
		sleep 0.01
	done
fi
exit "$rc"
SHIM
chmod +x "$cfg/atime-nested-bin/mount" "$cfg/atime-nested-bin/unshare"
for atime_glob_type in X x; do
	if [ "$atime_glob_type" = X ]; then
		atime_glob_dir=$atime_root/jobs
	else
		atime_glob_dir=$atime_root/aged
	fi
	touch "$atime_glob_dir/a/sub-1/fresh" "$atime_glob_dir/b/sub-2/fresh"
	printf '%s %s/*/sub-* - - - A:1h\n' "$atime_glob_type" "$atime_glob_dir" > "$cfg/atime.conf"
	rm -f "$cfg/atime-state/outer-pid" "$cfg/atime-state/inner-started" \
		"$cfg/atime.unshare" "$cfg/atime.mount" "$cfg/atime.out" "$cfg/atime.err"
	status=0
	PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
		MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
		UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
		GLOB_OUTER_BASE=$atime_glob_dir CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root \
		TMPCLEANER_CONF=$cfg/atime.conf \
		sh "$here/tmpcleaner" --print-rules > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/atime.err" ] ||
		[ ! -e "$cfg/atime-state/inner-started" ] || [ ! -s "$cfg/atime.mount" ] ||
		! grep -Fxq "x $atime_glob_dir/*/sub-*" "$cfg/atime.out" ||
		! grep -Fxq "$atime_glob_type \"$atime_glob_dir/a/sub-1\" - - - A:1h" "$cfg/atime.out" ||
		! grep -Fxq "$atime_glob_type \"$atime_glob_dir/b/sub-2\" - - - A:1h" "$cfg/atime.out"; then
		echo "FAIL: recursive multi-level $atime_glob_type glob under A:1h must succeed for --print-rules"
		fail=1
	fi
	rm -f "$cfg/atime-state/outer-pid" "$cfg/atime-state/inner-started" \
		"$cfg/atime.unshare" "$cfg/atime.mount" "$cfg/atime.ready-count" \
		"$cfg/atime.out" "$cfg/atime.err"
	status=0
	PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
		MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
		UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
		ATIME_READY_COUNT=$cfg/atime.ready-count GLOB_OUTER_BASE=$atime_glob_dir \
		CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
		sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	if [ "$status" -ne 0 ] ||
		grep -Fq 'cannot enumerate' "$cfg/atime.err" ||
		grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
		[ ! -e "$cfg/atime-state/inner-started" ] ||
		! grep -Fq 'systemd-tmpfiles --clean' "$cfg/atime.unshare" ||
		[ ! -s "$cfg/atime.ready-count" ] || [ "$(cat "$cfg/atime.ready-count")" != 1 ] ||
		[ ! -f "$atime_glob_dir/a/sub-1/fresh" ] || [ ! -f "$atime_glob_dir/b/sub-2/fresh" ]; then
		echo "FAIL: recursive multi-level $atime_glob_type glob under A:1h must succeed for cleanup without leaking markers"
		fail=1
	fi
	touch -d '2 hours ago' "$atime_glob_dir/a/sub-1/old" "$atime_glob_dir/b/sub-2/old"
	printf '%s %s/*/sub-* - - - mA:1h\n' "$atime_glob_type" "$atime_glob_dir" > "$cfg/atime.conf"
	rm -f "$cfg/atime-state/outer-pid" "$cfg/atime-state/inner-started" \
		"$cfg/atime.unshare" "$cfg/atime.mount" "$cfg/atime.out" "$cfg/atime.err"
	status=0
	PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
		MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
		UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
		GLOB_OUTER_BASE=$atime_glob_dir CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root \
		TMPCLEANER_CONF=$cfg/atime.conf \
		sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
	if [ "$status" -ne 0 ] ||
		grep -Fq 'cannot enumerate' "$cfg/atime.err" ||
		grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
		! grep -Fq 'tmpcleaner: 2 files and 0 directories disappeared during the run' "$cfg/atime.err" ||
		[ ! -e "$cfg/atime-state/inner-started" ] ||
		[ -e "$atime_glob_dir/a/sub-1/old" ] || [ -e "$atime_glob_dir/b/sub-2/old" ] ||
		[ ! -f "$atime_glob_dir/a/sub-1/fresh" ] || [ ! -f "$atime_glob_dir/b/sub-2/fresh" ]; then
		echo "FAIL: recursive multi-level $atime_glob_type glob under mA:1h must clean aged entries and keep fresh ones"
		fail=1
	fi
done
# Genuine remount or silent-exit-0 unshare failures must still exit 125 and abort before walks.
printf 'd %s - - - A:1h\n' "$atime_root" > "$cfg/atime.conf"
for atime_fail_case in mount-fail mount-noop unshare-noop; do
	rm -f "$cfg/atime.unshare" "$cfg/atime.mount" "$cfg/atime.proc" "$cfg/atime.clean" \
		"$cfg/atime.out" "$cfg/atime.err"
	status=0
	case "$atime_fail_case" in
		mount-fail)
			PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
				MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
				UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
				MOUNT_SHIM_FAIL=1 FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$? ;;
		mount-noop)
			PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
				MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
				UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
				MOUNT_SHIM_FAIL=noop FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$? ;;
		unshare-noop)
			PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
				MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
				UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
				UNSHARE_SHIM_NOOP=1 FIND_SHIM_PROC_LOG=$cfg/atime.proc CLEAN_SHIM_MARKER=$cfg/atime.clean \
				CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
				sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$? ;;
	esac
	if [ "$status" -ne 1 ] || [ -s "$cfg/atime.out" ] ||
		! grep -Fq 'cannot preserve directory access time' "$cfg/atime.err" ||
		[ ! -s "$cfg/atime.unshare" ] || [ -e "$cfg/atime.proc" ] || [ -e "$cfg/atime.clean" ] ||
		{ [ "$atime_fail_case" != unshare-noop ] && [ ! -s "$cfg/atime.mount" ]; }; then
		echo "FAIL: genuine atime-walk failure ($atime_fail_case) must abort before protection walks"
		fail=1
	fi
done
# An unshare exit 1 during the marker walk must still map to exit 125 rather than a partial walk.
rm -f "$cfg/atime.unshare" "$cfg/atime.mount" "$cfg/atime.clean" "$cfg/atime.out" "$cfg/atime.err"
status=0
PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
	MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
	UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
	UNSHARE_SHIM_FAIL_MARKERS=1 CLEAN_SHIM_MARKER=$cfg/atime.clean \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
	sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
if [ "$status" -ne 1 ] || [ -e "$cfg/atime.clean" ] ||
	! grep -Fq 'cannot generate cleanup rules; nothing was removed' "$cfg/atime.err"; then
	echo 'FAIL: unshare failure during marker walk must exit 125 and abort before cleanup'
	fail=1
fi
# A genuine remount failure in a nested glob walk must still fail even while the outer marker is ready.
printf 'X %s/jobs/*/sub-* - - - A:1h\n' "$atime_root" > "$cfg/atime.conf"
rm -f "$cfg/atime-state/outer-pid" "$cfg/atime-state/inner-started" \
	"$cfg/atime.unshare" "$cfg/atime.mount" "$cfg/atime.out" "$cfg/atime.err"
status=0
PATH="$cfg/atime-nested-bin:$PATH" MOUNTINFO_SHIM_FILE=$cfg/atime.relatime \
	MOUNTINFO_NODIRATIME=$cfg/atime.nodiratime UNSHARE_SHIM_STATE=$cfg/atime-state \
	UNSHARE_SHIM_LOG=$cfg/atime.unshare MOUNT_SHIM_LOG=$cfg/atime.mount \
	MOUNT_SHIM_FAIL_INNER=1 GLOB_OUTER_BASE=$atime_root/jobs \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$atime_root TMPCLEANER_CONF=$cfg/atime.conf \
	sh "$here/tmpcleaner" > "$cfg/atime.out" 2> "$cfg/atime.err" || status=$?
if [ "$status" -ne 1 ] || [ ! -e "$cfg/atime-state/inner-started" ] ||
	! grep -Fq 'cannot enumerate X glob' "$cfg/atime.err" ||
	grep -Fq 'systemd-tmpfiles --clean' "$cfg/atime.unshare"; then
	echo 'FAIL: genuine nested remount failure must still abort X glob enumeration before cleanup'
	fail=1
fi
rm -rf "$atime_root" "$cfg/atime-bin" "$cfg/atime-nested-bin" "$cfg/atime-state" \
	"$cfg/atime.relatime" "$cfg/atime.nodiratime" "$cfg/atime.conf" "$cfg/atime.cat" \
	"$cfg/atime.out" "$cfg/atime.err" "$cfg/atime.unshare" "$cfg/atime.mount" \
	"$cfg/atime.ready-count" "$cfg/atime.proc" "$cfg/atime.clean"
# With TMPDIR elsewhere (as the service sets it) a full /tmp still gets cleaned.
if [ "$bind_running" = 1 ]; then
	status=0
	# shellcheck disable=SC2016 # $1 is expanded by the inner sh
	# The script is copied first: the new tmpfs hides it when the tree lies in /tmp (a makepkg build dir).
	TMPDIR=$bindpoint PATH=${PATH#*:} unshare -rm sh -c '
		cp "$1" "$TMPDIR/tmpcleaner" && set -- "$TMPDIR/tmpcleaner"
		mount -t tmpfs -o size=64k,nr_inodes=16 tmpfs /tmp || exit 97
		touch /tmp/stale
		touch -d "13 hours ago" /tmp/stale
		i=0
		while touch "/tmp/f$i" 2>/dev/null; do i=$((i + 1)); done
		printf "d /tmp - - - amM:6h\n" > "$TMPDIR/full.conf"
		TMPCLEANER_CONF=$TMPDIR/full.conf sh "$1" 2>/dev/null && [ ! -e /tmp/stale ]
	' sh "$here/tmpcleaner" || status=$?
	if [ "$status" -eq 97 ]; then
		echo "SKIP: full /tmp case (tmpfs mount over /tmp is not permitted)"
	elif [ "$status" -ne 0 ]; then
		echo "FAIL: a full /tmp should still be cleaned when TMPDIR lies elsewhere"
		fail=1
	fi
fi
# With TMPDIR unset, a full /tmp still gets cleaned by falling back to /dev/shm.
cat > "$shimdir/sort" <<SHIM
#!/bin/sh
previous=
for arg do
	case "\$previous:\$arg" in
		-T:/dev/shm/*) [ -f "\$arg/excludes" ] && exec "$(command -v sort)" -S 1K "\$@" ;;
	esac
	previous=\$arg
done
# Some diagnostic sorts run in best-effort pipelines.
printf 'sort %s\n' "\$*" >> "\$SORT_SHIM_ERRORS"
exit 1
SHIM
chmod +x "$shimdir/sort"
if [ "$bind_running" = 1 ]; then
	status=0
	shmdir=$(mktemp -d -p /dev/shm)
	# Stage both scripts before the mount hides anything under /tmp.
	cp "$here/tmpcleaner" "$shimdir/sort" "$shmdir/"
	# shellcheck disable=SC2016 # $1 is expanded by the inner sh
	(unset TMPDIR; PATH=${PATH#*:} unshare -rm sh -c '
		mount -t tmpfs -o size=64k,nr_inodes=128 tmpfs /tmp || exit 97
		mkdir /tmp/bin && cp "$1/sort" /tmp/bin/ || exit 1
		touch /tmp/stale
		touch -d "13 hours ago" /tmp/stale
		i=0
		while touch "/tmp/f$i" 2>/dev/null; do i=$((i + 1)); done
		printf "d /tmp - - - amM:6h\n" > "$1/full.conf"
		PATH=/tmp/bin:$PATH SORT_SHIM_ERRORS=$1/sort-errors TMPCLEANER_CONF=$1/full.conf \
			sh "$1/tmpcleaner" 2>"$1/full.err" && [ ! -e /tmp/stale ] && [ ! -s "$1/sort-errors" ] || {
			# Show why: this case once failed without a trace.
			sed "s/^/  full \/tmp: /" "$1/full.err" "$1/sort-errors" 2>/dev/null
			exit 1
		}
	' sh "$shmdir") || status=$?
	rm -rf "$shmdir"
	shmdir=
	if [ "$status" -eq 97 ]; then
		echo "SKIP: full /tmp case (tmpfs mount over /tmp is not permitted)"
	elif [ "$status" -ne 0 ]; then
		echo "FAIL: a full /tmp should still be cleaned when TMPDIR is unset"
		fail=1
	fi
fi
# Without unshare, scratch creation still falls back to /dev/shm (and removes
# a partial primary directory when $scratch/excludes cannot be written), and
# aborts when both scratch locations fail.
for mkfail in primary readonly; do
	fbdir=$(mktemp -d "$dir/fb.XXXXXX")
	# Overlapping roots feed the snapshot sort duplicate records across spills.
	mkdir "$fbdir/batch"
	printf 'd %s - - - amM:12h\n' "$fbdir" "$fbdir/batch" > "$cfg/fb.conf"
	gawk -v dir="$fbdir/batch" 'BEGIN { for (i = 1; i <= 128; i++) printf "%s/%03d%c", dir, i, 0 }' > "$cfg/fb.expected"
	xargs -0 touch -d '13 hours ago' -- < "$cfg/fb.expected"
	rm -f "$cfg/partial"
	if ! (
		export MKTEMP_SHIM_FAIL="$mkfail" MKTEMP_SHIM_PARTIAL="$cfg/partial" SORT_SHIM_ERRORS="$cfg/fb.sort-errors"
		export TMPCLEANER_CONF="$cfg/fb.conf" TMPCLEANER_LIST=nul TMPCLEANER_METRICS="$cfg/fb.prom"
		sh "$here/tmpcleaner" --print-markers0 > /dev/null || exit 1
		sh "$here/tmpcleaner" --print-removable0 > "$cfg/fb.out" || exit 1
		cmp -s "$cfg/fb.expected" "$cfg/fb.out" || exit 1
		sh "$here/tmpcleaner" > "$cfg/fb.out"
	) 2>/dev/null || [ -e "$fbdir/batch/001" ] || [ -s "$cfg/fb.sort-errors" ] ||
		! cmp -s "$cfg/fb.expected" "$cfg/fb.out"; then
		echo "FAIL: scratch fallback should sort in /dev/shm and list each removed file once in byte order ($mkfail)"
		[ ! -s "$cfg/fb.sort-errors" ] || cat "$cfg/fb.sort-errors"
		fail=1
	fi
	if [ "$mkfail" = readonly ]; then
		partial=$(cat "$cfg/partial" 2>/dev/null || :)
		if [ -z "$partial" ] || [ -e "$partial" ]; then
			echo "FAIL: partial primary scratch directory should be removed on fallback"
			rm -rf "$partial"
			fail=1
		fi
	fi
	rm -rf "$fbdir" "$cfg/fb.conf" "$cfg/partial" "$cfg/fb.sort-errors" "$cfg/fb.out" "$cfg/fb.expected" "$cfg/fb.prom"
done
rm -f "$shimdir/sort"
noscratch=$(mktemp -d "$dir/noscratch.XXXXXX")
touch "$noscratch/old"
old "$noscratch/old"
sed "s#$dir#$noscratch#" "$conf" > "$cfg/noscratch.conf"
status=0
printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
noscratch_err=$(shim env MKTEMP_SHIM_FAIL=both TMPCLEANER_METRICS=$cfg/failure.prom TMPCLEANER_CONF="$cfg/noscratch.conf" sh "$here/tmpcleaner" 2>&1) || status=$?
if [ "$status" -ne 1 ] || [ ! -e "$noscratch/old" ] ||
	! printf '%s\n' "$noscratch_err" | grep -Fq 'tmpcleaner: cannot create a scratch directory' || ! failure_metrics_ok; then
	echo "FAIL: total scratch failure should exit 1, report error, and keep old files"
	fail=1
fi
status=0
noscratch_check_err=$(shim env MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF="$cfg/noscratch.conf" sh "$here/tmpcleaner" --check "$noscratch/old" 2>&1) || status=$?
if [ "$status" -ne 2 ] || [ ! -e "$noscratch/old" ] ||
	! printf '%s\n' "$noscratch_check_err" | grep -Fq 'tmpcleaner: cannot create a scratch directory'; then
	echo "FAIL: --check on total scratch failure should exit 2, report error, and keep old files"
	fail=1
fi
rm -rf "$noscratch" "$cfg/noscratch.conf"
age_rules=$(TMPCLEANER_AGE=8h TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules)
printf '%s\n' "$age_rules" | grep -Eq "^d $dir - - - amM:8h$" || {
	echo "FAIL: age override should preserve age-by letters and set 8h"
	fail=1
}
printf 'd$ /tmp/a - - - abcmBCM:1h\nD /tmp/b - - - M:1h\n' > "$cfg/purge.conf"
purge_rules=$(TMPCLEANER_AGE=8h TMPCLEANER_CONF=$cfg/purge.conf sh "$here/tmpcleaner" --print-rules | grep -E '^d\$ /tmp/a |^D /tmp/b ')
purge_expected=$(printf 'd$ /tmp/a - - - abcmBCM:8h\nD /tmp/b - - - M:8h')
[ "$purge_rules" = "$purge_expected" ] || {
	echo "FAIL: age override should rewrite d\$ and D rules and keep age-by letters"
	fail=1
}
no_age_rules() {
	printf '%s\n' \
		"d $1/plain - - - -" \
		"d $1/omitted - - -" \
		"d $1/dquoted - - - \"-\"" \
		"d $1/squoted - - - '-'" \
		"d $1/empty - - - \"\"" \
		"d $1/hex - - - \\x2d" \
		"d $1/hex-upper - - - \\x2D" \
		"d $1/oct - - - \\055" \
		"d $1/u16 - - - \\u002d" \
		"d $1/u32 - - - \\U0000002d" \
		"d $1/qhex - - - \"\\x2d\"" \
		"d $1/qoct - - - '\\055'" \
		"D $1/bigd-hex - - - \\x2d" \
		"d $1/aged - - - amM:$2"
}
no_age_root=$(mktemp -d "$dir/no-age.XXXXXX")
no_age_rules "$no_age_root" 6h > "$cfg/no-age.conf"
status=0
age_out=$(TMPCLEANER_AGE=8h TMPCLEANER_CONF="$cfg/no-age.conf" sh "$here/tmpcleaner" --print-rules 2>"$cfg/no-age.err") || status=$?
age_rules=$(printf '%s\n' "$age_out" | grep '^[dD]' || :)
expected=$(no_age_rules "$no_age_root" 8h)
if [ "$status" -ne 0 ] || [ -s "$cfg/no-age.err" ] || [ "$age_rules" != "$expected" ]; then
	echo "FAIL: age override should leave rules without an age unchanged"
	fail=1
fi
for no_age_sub in plain omitted dquoted squoted empty hex hex-upper oct u16 u32 qhex qoct bigd-hex aged; do
	mkdir -p "$no_age_root/$no_age_sub"
	touch "$no_age_root/$no_age_sub/old"
	old "$no_age_root/$no_age_sub/old"
done
status=0
TMPCLEANER_AGE=8h TMPCLEANER_CONF="$cfg/no-age.conf" sh "$here/tmpcleaner" >/dev/null 2>"$cfg/no-age.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$no_age_root/aged/old" ]; then
	echo "FAIL: age override should clean aged directories alongside unaged rules"
	fail=1
fi
for no_age_sub in plain omitted dquoted squoted empty hex hex-upper oct u16 u32 qhex qoct bigd-hex; do
	if [ ! -f "$no_age_root/$no_age_sub/old" ]; then
		echo "FAIL: age override must not enable cleanup for unaged rule ($no_age_sub)"
		fail=1
	fi
done
rm -rf "$no_age_root" "$cfg/no-age.conf" "$cfg/no-age.err"
# Replace only the duration, including when a quoted or partially quoted age contains spaces.
for rule in "d $dir|d $dir" "d $dir - - - amM:6h -|d $dir - - - amM:2h -" \
	"d $dir - - - ~amM:6h|d $dir - - - ~amM:2h" "d- $dir - - - amM:12h|d- $dir - - - amM:2h" \
	"d $dir - - - \"mM:15m\"|d $dir - - - mM:2h" \
	"D? $dir - - - '~amM:1h 30m' -|D? $dir - - - ~amM:2h -" \
	"d $dir - - - mM:\"1h 30m\"|d $dir - - - mM:2h" \
	"d $dir - - - mM:'1h 30m'|d $dir - - - mM:2h" \
	"d $dir - - - ~\"mM:1h 30m\"|d $dir - - - ~mM:2h" \
	"d $dir - - - '-'|d $dir - - - '-'" \
	"d $dir - - - \"-\"|d $dir - - - \"-\"" \
	"d $dir - - - \\x2d -|d $dir - - - \\x2d -" \
	"D $dir - - - \\055|D $dir - - - \\055"; do
	printf '%s\n' "${rule%%|*}" > "$cfg/short.conf"
	status=0
	got_out=$(TMPCLEANER_AGE=2h TMPCLEANER_CONF="$cfg/short.conf" sh "$here/tmpcleaner" --print-rules 2>"$cfg/short.err") || status=$?
	got=$(printf '%s\n' "$got_out" | grep '^[dD]' || :)
	[ "$status" -eq 0 ] && [ ! -s "$cfg/short.err" ] && [ "$got" = "${rule#*|}" ] || {
		echo "FAIL: age override should set field 6 of: ${rule%%|*}"
		fail=1
	}
done
rm -f "$cfg/short.conf" "$cfg/short.err"
# Partially quoted ages must pass systemd-tmpfiles under both TMPCLEANER_AGE and TMPCLEANER_FULL_AGE.
part_age_root=$(mktemp -d "$dir/part-age.XXXXXX")
mkdir -p "$part_age_root/dquot" "$part_age_root/squot" "$part_age_root/tilde"
printf '%s\n' \
	"d $part_age_root/dquot - - - mM:\"1h 30m\"" \
	"d $part_age_root/squot - - - mM:'1h 30m'" \
	"d $part_age_root/tilde - - - ~\"mM:1h 30m\"" > "$cfg/part-age.conf"
part_age_expected=$(printf '%s\n' \
	"d $part_age_root/dquot - - - mM:30m" \
	"d $part_age_root/squot - - - mM:30m" \
	"d $part_age_root/tilde - - - ~mM:30m")
status=0
TMPCLEANER_AGE=30m TMPCLEANER_CONF="$cfg/part-age.conf" sh "$here/tmpcleaner" --dry-run >/dev/null 2>"$cfg/part-age.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'age override skipped for:' "$cfg/part-age.err"; then
	echo "FAIL: TMPCLEANER_AGE --dry-run should accept partially quoted ages"
	fail=1
fi
status=0
part_full_out=$(TMPCLEANER_FULL_PERCENT=50 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$cfg/part-age.conf" \
	sh "$here/tmpcleaner" --print-rules 2>"$cfg/part-age.err") || status=$?
part_full_rules=$(printf '%s\n' "$part_full_out" | grep '^d ' || :)
if [ "$status" -ne 0 ] || [ "$part_full_rules" != "$part_age_expected" ] ||
	[ "$(cat "$cfg/part-age.err")" != 'tmpcleaner: /tmp is 50% full (blocks 50%, inodes 0%), using age 30m' ]; then
	echo "FAIL: TMPCLEANER_FULL_AGE should rewrite partially quoted ages cleanly"
	fail=1
fi
status=0
TMPCLEANER_FULL_PERCENT=50 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$cfg/part-age.conf" \
	sh "$here/tmpcleaner" --dry-run >/dev/null 2>"$cfg/part-age.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'age override skipped for:' "$cfg/part-age.err"; then
	echo "FAIL: TMPCLEANER_FULL_AGE --dry-run should accept partially quoted ages"
	fail=1
fi
rm -rf "$part_age_root" "$cfg/part-age.conf" "$cfg/part-age.err"
# Tabs and trailing whitespace must not leave the old age behind as an extra field.
printf 'd\t%s\t-\t-\t-\tamM:6h \n' "$dir" > "$cfg/ws.conf"
ws_rules=$(TMPCLEANER_AGE=8h TMPCLEANER_CONF=$cfg/ws.conf sh "$here/tmpcleaner" --print-rules)
if ! { [ "$(printf '%s\n' "$ws_rules" | grep -c '^d')" = 1 ] &&
	printf '%s\n' "$ws_rules" | grep -q ' amM:8h$'; }; then
	echo "FAIL: age override should rewrite tab-separated rules with trailing space"
	fail=1
fi
rm -f "$cfg/ws.conf"
# Aged rules whose balanced quoted path holds spaces take the override under both TMPCLEANER_AGE and TMPCLEANER_FULL_AGE.
space_age_root=$(mktemp -d "$dir/space-age.XXXXXX")
mkdir -p "$space_age_root/my dir" "$space_age_root/a' b"
printf '%s\n' \
	"d \"$space_age_root/my dir\" - - - amM:1h" \
	"D \"$space_age_root/a' b\" - - root amM:1h" > "$cfg/space-age.conf"
for space_age_mode in age full; do
	case $space_age_mode in
		age) set -- TMPCLEANER_AGE=8h; space_age_expected_err= ;;
		full) set -- TMPCLEANER_FULL_PERCENT=50 TMPCLEANER_FULL_AGE=8h
			space_age_expected_err='tmpcleaner: /tmp is 50% full (blocks 50%, inodes 0%), using age 8h' ;;
	esac
	status=0
	space_age_out=$(env "$@" TMPCLEANER_CONF="$cfg/space-age.conf" sh "$here/tmpcleaner" --print-rules 2>"$cfg/space-age.err") || status=$?
	space_age_rules=$(printf '%s\n' "$space_age_out" | grep '^[dD] ' || :)
	if [ "$status" -ne 0 ] || [ "$space_age_rules" != "$(printf '%s\n' \
		"d \"$space_age_root/my dir\" - - - amM:8h" \
		"D \"$space_age_root/a' b\" - - root amM:8h")" ] ||
		[ "$(cat "$cfg/space-age.err")" != "$space_age_expected_err" ]; then
		echo "FAIL: $1 should rewrite the age of aged rules whose quoted path holds spaces"
		fail=1
	fi
	status=0
	env "$@" TMPCLEANER_CONF="$cfg/space-age.conf" sh "$here/tmpcleaner" --dry-run >/dev/null 2>"$cfg/space-age.err" || status=$?
	if [ "$status" -ne 0 ] || grep -Fq 'age override skipped for:' "$cfg/space-age.err"; then
		echo "FAIL: $1 --dry-run should accept rewritten ages on quoted paths with spaces"
		fail=1
	fi
done
set --
rm -rf "$space_age_root" "$cfg/space-age.conf" "$cfg/space-age.err"
# Aged rules with unclosed quotes (including mid-field) warn and stay untouched.
for quote_line in \
	"d \"$dir/my dir\" - - - \"-" \
	"d $dir - - - mM:\"1h 30m" \
	"d $dir - - - mM:'1h 30m" \
	"d $dir - - - mM:\"1h 30m\"\"" \
	"d $dir - - - \"mM:1h\\\""; do
	printf '%s\n' "$quote_line" > "$cfg/quote.conf"
	status=0
	quote_rules=$(TMPCLEANER_AGE=8h TMPCLEANER_CONF=$cfg/quote.conf sh "$here/tmpcleaner" --print-rules 2>"$cfg/quote.err") || status=$?
	if [ "$status" -ne 0 ] || ! { printf '%s\n' "$quote_rules" | grep -Fxq -- "$quote_line" &&
		grep -Fxq -- "tmpcleaner: age override skipped for: $quote_line" "$cfg/quote.err"; }; then
		echo "FAIL: age override should leave unclosed rule unchanged and warn: $quote_line"
		fail=1
	fi
done
for quote_line in \
	"d $dir/a\" \"b - - - mM:1h" \
	"d $dir/a\"b - - - mM:1h" \
	"d \"$dir/my dir - - - -"; do
	printf '%s\n' "$quote_line" > "$cfg/quote.conf"
	status=0
	TMPCLEANER_AGE=8h TMPCLEANER_CONF=$cfg/quote.conf sh "$here/tmpcleaner" --print-rules >/dev/null 2>"$cfg/quote.err" || status=$?
	if [ "$status" -ne 1 ] || ! { grep -Fxq -- "tmpcleaner: age override skipped for: $quote_line" "$cfg/quote.err" &&
		grep -Fxq -- "tmpcleaner: cannot safely interpret rule with in-use protection: $quote_line" "$cfg/quote.err"; }; then
		echo "FAIL: age override should skip mid-quoted or unclosed path rule before scope refusal: $quote_line"
		fail=1
	fi
done
# Unaged d and D rules with spaces in quoted paths pass through unchanged with no warning.
for quote_line in \
	"d \"$dir/my dir\" - - - -" \
	"d \"$dir/my dir\" 0755 root root" \
	"D \"$dir/my dir\" - - - -" \
	"D \"$dir/my dir\" 0755 root root" \
	"d '$dir/my dir' - - - '-'" \
	"d \"$dir/my dir\" - - - \\x2d"; do
	printf '%s\n' "$quote_line" > "$cfg/quote.conf"
	status=0
	quote_rules=$(TMPCLEANER_AGE=8h TMPCLEANER_CONF=$cfg/quote.conf sh "$here/tmpcleaner" --print-rules 2>"$cfg/quote.err") || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/quote.err" ] || ! printf '%s\n' "$quote_rules" | grep -Fxq -- "$quote_line"; then
		echo "FAIL: age override should leave unaged quoted-space rule unchanged without warning: $quote_line"
		fail=1
	fi
done
rm -f "$cfg/quote.conf" "$cfg/quote.err"
if TMPCLEANER_AGE='1h; x' TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" ||
	[ "$(cat "$cfg/bad.err")" != 'tmpcleaner: invalid TMPCLEANER_AGE: 1h; x' ]; then
	echo "FAIL: invalid age override should fail with its diagnostic"
	fail=1
fi
rules=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules)
# Raw inventory preserves filename bytes and excludes its own physical scratch
# paths even when TMPDIR reaches them through a symlinked parent.
raw_root=$dir/raw-export
raw_open="$raw_root/open[*]?${nl}"
raw_cwd=$raw_root/cwd
raw_tmp="$raw_root/tmp${nl}"
mkdir -p "$raw_cwd" "$raw_tmp"
printf 'unchanged\n' > "$raw_open"
ln "$raw_open" "$raw_root/other-device"
printf 'unchanged\n' > "$raw_root/closed"
printf 'unchanged\n' > "$raw_root/static"
printf 'd %s - - - amM:12h\nx %s/static\n' "$raw_root" "$raw_root" > "$cfg/raw.conf"
ln -s "$raw_tmp" "$cfg/raw-tmp"
# shellcheck disable=SC2217 # sleep holds the file open for the in-use scan
(cd "$raw_cwd" && exec sleep infinity < "$raw_open") & raw_pid=$!; pids="$pids $raw_pid"
tries=0
until [ "$(readlink "/proc/$raw_pid/cwd")" = "$raw_cwd" ] && [ "/proc/$raw_pid/fd/0" -ef "$raw_open" ]; do
	tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: raw inventory holder did not start'; exit 1; }
	sleep 0.01
done
status=0
FIND_SHIM_FOREIGN_PATH=$raw_root/other-device TMPDIR=$cfg/raw-tmp TMPCLEANER_CONF=$cfg/raw.conf TMPCLEANER_LIST=nul TMPCLEANER_METRICS=$cfg/raw.prom \
	CLEAN_SHIM_MARKER=$cfg/raw.clean sh "$here/tmpcleaner" --print-in-use0 > "$cfg/raw.out" 2> "$cfg/raw.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/raw.err" ] || [ -e "$cfg/raw.prom" ] || [ -e "$cfg/raw.clean" ] ||
	! RAW_OPEN=$raw_open RAW_CWD=$raw_cwd RAW_ROOT=$raw_root LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == ENVIRON["RAW_OPEN"] { opened++ }
		$0 == ENVIRON["RAW_CWD"] { cwd++ }
		$0 == ENVIRON["RAW_ROOT"] "/closed" || $0 == ENVIRON["RAW_ROOT"] "/static" ||
		index($0, ENVIRON["RAW_ROOT"] "/tmp") == 1 { bad++ }
		END { exit !(opened == 1 && cwd == 1 && !bad) }
	' "$cfg/raw.out" || ! LC_ALL=C sort -zcu "$cfg/raw.out" ||
	[ "$(tail -c 1 "$cfg/raw.out" | od -An -tu1 | tr -d ' ')" != 0 ]; then
	echo 'FAIL: raw inventory must be unique sorted NUL records with exact held paths and no synthetic exclusions'
	fail=1
fi
status=0
FIND_SHIM_FOREIGN_PATH=$raw_root/other-device TMPDIR=$cfg/raw-tmp TMPCLEANER_CONF=$cfg/raw.conf TMPCLEANER_LIST=nul TMPCLEANER_METRICS=$cfg/raw.prom \
	CLEAN_SHIM_MARKER=$cfg/raw.clean sh "$here/tmpcleaner" --print-holders0 > "$cfg/holders.out" 2> "$cfg/holders.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/holders.err" ] || [ -e "$cfg/raw.prom" ] || [ -e "$cfg/raw.clean" ] ||
	! RAW_OPEN=$raw_open RAW_CWD=$raw_cwd RAW_ROOT=$raw_root RAW_PID=$raw_pid LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		NR % 2 == 1 {
			path = $0
			if (prev != "" && path <= prev) bad++
			prev = path
			if (path == ENVIRON["RAW_ROOT"] "/closed" || path == ENVIRON["RAW_ROOT"] "/static" ||
				index(path, ENVIRON["RAW_ROOT"] "/tmp") == 1) bad++
			next
		}
		{
			if ($0 !~ /^[0-9]+( [0-9]+)*$/) bad++
			has_pid = (" " $0 " " ~ " " ENVIRON["RAW_PID"] " ")
			if (path == ENVIRON["RAW_OPEN"] && has_pid) opened++
			if (path == ENVIRON["RAW_CWD"] && has_pid) cwd++
		}
		END { exit !(NR >= 4 && NR % 2 == 0 && opened == 1 && cwd == 1 && !bad) }
	' "$cfg/holders.out" ||
	[ "$(tail -c 1 "$cfg/holders.out" | od -An -tu1 | tr -d ' ')" != 0 ]; then
	echo 'FAIL: --print-holders0 must emit byte-sorted PATH\0PIDS\0 pairs with holder PID and no scratch paths'
	fail=1
fi
if grep -Fzxq -- "$raw_root/other-device" "$cfg/raw.out" "$cfg/holders.out"; then
	echo 'FAIL: a matching inode on another device must not acquire the held path or PID'
	fail=1
fi
mkdir "$cfg/export-sort-bin"
cat > "$cfg/export-sort-bin/sort" <<SHIM
#!/bin/sh
for arg do
	case "\$arg" in
		*/export)
			"$(command -v sort)" "\$@" || exit \$?
			exit 2
			;;
	esac
done
exec "$(command -v sort)" "\$@"
SHIM
chmod +x "$cfg/export-sort-bin/sort"
for export_opt in --print-in-use0 --print-holders0; do
	status=0
	PATH="$cfg/export-sort-bin:$PATH" TMPCLEANER_CONF=$cfg/raw.conf TMPCLEANER_METRICS=$cfg/raw.prom \
		CLEAN_SHIM_MARKER=$cfg/raw.clean sh "$here/tmpcleaner" "$export_opt" > "$cfg/export-fail.out" 2> "$cfg/export-fail.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/export-fail.out" ] || [ -e "$cfg/raw.prom" ] || [ -e "$cfg/raw.clean" ] ||
		[ "$(cat "$cfg/export-fail.err")" != 'tmpcleaner: cannot export in-use paths' ]; then
		echo "FAIL: $export_opt must stage sorting, keep stdout empty, and exit 1 on sort failure"
		fail=1
	fi
done
rm -rf "$cfg/export-sort-bin"
printf '%s\0%s' "$raw_open" "$raw_cwd" > "$cfg/inuse-trunc"
for inuse_kind in dir trunc; do
	case "$inuse_kind" in
		dir) inuse_src=$cfg ;;
		trunc) inuse_src=$cfg/inuse-trunc ;;
	esac
	status=0
	AWK_SHIM_INUSE=$inuse_src TMPCLEANER_CONF=$cfg/raw.conf TMPCLEANER_METRICS=$cfg/raw.prom \
		CLEAN_SHIM_MARKER=$cfg/raw.clean sh "$here/tmpcleaner" --print-in-use0 > "$cfg/export-fail.out" 2> "$cfg/export-fail.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/export-fail.out" ] || [ -e "$cfg/raw.prom" ] || [ -e "$cfg/raw.clean" ] ||
		[ "$(cat "$cfg/export-fail.err")" != 'tmpcleaner: cannot export in-use paths' ]; then
		echo "FAIL: --print-in-use0 must withhold output and exit 1 on in-use read failure ($inuse_kind)"
		fail=1
	fi
done
printf '%s\0%s\0%s\0' "$raw_open" "$raw_pid" "$raw_cwd" > "$cfg/holders-odd"
printf '%s\0%s\0%s\0%s' "$raw_open" "$raw_pid" "$raw_cwd" "$raw_pid" > "$cfg/holders-trunc"
for holders_kind in dir odd trunc; do
	case "$holders_kind" in
		dir) holders_src=$cfg ;;
		odd) holders_src=$cfg/holders-odd ;;
		trunc) holders_src=$cfg/holders-trunc ;;
	esac
	status=0
	AWK_SHIM_HOLDERS=$holders_src TMPCLEANER_CONF=$cfg/raw.conf TMPCLEANER_METRICS=$cfg/raw.prom \
		CLEAN_SHIM_MARKER=$cfg/raw.clean sh "$here/tmpcleaner" --print-holders0 > "$cfg/export-fail.out" 2> "$cfg/export-fail.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/export-fail.out" ] || [ -e "$cfg/raw.prom" ] || [ -e "$cfg/raw.clean" ] ||
		[ "$(cat "$cfg/export-fail.err")" != 'tmpcleaner: cannot export in-use holders' ]; then
		echo "FAIL: --print-holders0 must withhold output and exit 1 on holders read failure ($holders_kind)"
		fail=1
	fi
done
status=0
AWK_SHIM_NO_HOLDERS=1 TMPCLEANER_CONF=$cfg/raw.conf TMPCLEANER_METRICS=$cfg/raw.prom \
	CLEAN_SHIM_MARKER=$cfg/raw.clean sh "$here/tmpcleaner" --print-holders0 > "$cfg/export-fail.out" 2> "$cfg/export-fail.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/export-fail.out" ] || [ -s "$cfg/export-fail.err" ]; then
	echo 'FAIL: --print-holders0 must exit 0 with empty output when the scan records no holder'
	cat "$cfg/export-fail.err"
	fail=1
fi
rm -f "$cfg/inuse-trunc" "$cfg/holders-odd" "$cfg/holders-trunc" "$cfg/export-fail.out" "$cfg/export-fail.err"
for raw_file in "$raw_open" "$raw_root/closed" "$raw_root/static"; do
	[ "$(cat "$raw_file")" = unchanged ] || { echo 'FAIL: raw inventory changed a fixture file'; fail=1; }
done
kill "$raw_pid"; wait "$raw_pid" 2>/dev/null || :
forget_pid "$raw_pid"

# The child inherits the listener in the same filesystem view and duplicates its descriptor.
if command -v python3 >/dev/null; then
	if ! TMPCLEANER_CONF=$cfg/raw.conf FIND_SHIM_ROOT=$raw_root python3 - "$here/tmpcleaner" "$raw_root/shared.sock" <<'PY'
import os, socket, subprocess, sys
cleaner, path = sys.argv[1:]
os.environ["FIND_SHIM_TEST_PID"] = str(os.getpid())
with socket.socket(socket.AF_UNIX) as listener:
    listener.bind(path)
    listener.listen()
    child = os.fork()
    if child:
        _, status = os.waitpid(child, 0)
        sys.exit(status != 0)
    with listener.dup():
        output = subprocess.check_output(["sh", cleaner, "--print-holders0"])
fields = output.split(b"\0")
holders = [sorted(map(int, pids.split())) for name, pids in zip(fields[::2], fields[1::2])
           if name == os.fsencode(path)]
expected = sorted((os.getppid(), os.getpid()))
if holders != [expected]:
    sys.exit(f"{path}: expected one record with PIDs {expected}, got {holders}")
PY
	then
		echo 'FAIL: --print-holders0 must report both PIDs once for an inherited listener'
		fail=1
	fi
else
	echo 'SKIP: shared socket holders (python3 is unavailable)'
fi
rm -rf "$raw_root" "$cfg/raw-tmp"

# Two chrooted holders sharing a listener need an unconfined process to resolve
# its pathname; report both holders once without the lookup process and stat
# the fallback path only once.
if [ "$chrootsock_running" = 1 ]; then
	rm -f "$cfg/chrootsock.holders" "$cfg/chrootsock.err" "$cfg/chrootsock.stat"
	status=0
	TMPCLEANER_CONF=$conf FIND_SHIM_ROOT=$dir STAT_SHIM_VERIFY_LOG=$cfg/chrootsock.stat \
		sh "$here/tmpcleaner" --print-holders0 > "$cfg/chrootsock.holders" 2> "$cfg/chrootsock.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/chrootsock.err" ] ||
		! python3 - "$cfg/chrootsock.holders" "$cfg/chrootsock.stat" "$dir/chrootsock" \
			"$chrootsock_pid" "$chrootsock_peer_pid" "$chrootsock_lookup_pid" <<'PY'
import os, sys
holders_file, stat_file, sock, holder1, holder2, lookup = sys.argv[1:]
with open(holders_file, "rb") as fh:
    raw = fh.read()
if not raw.endswith(b"\0"):
    sys.exit("missing trailing NUL in --print-holders0 output")
fields = raw[:-1].split(b"\0")
if len(fields) % 2 != 0:
    sys.exit("odd number of NUL fields in --print-holders0 output")
records = [pids.split() for name, pids in zip(fields[::2], fields[1::2])
           if name == os.fsencode(sock)]
expected = sorted((int(holder1), int(holder2)))
if len(records) != 1:
    sys.exit(f"{sock}: expected one record, got {records}")
pids = [int(pid) for pid in records[0]]
if int(lookup) in pids:
    sys.exit(f"{sock}: lookup helper PID {lookup} appeared in holders {pids}")
if len(pids) != len(set(pids)) or sorted(pids) != expected:
    sys.exit(f"{sock}: expected holder PIDs {expected} once each, got {pids}")
with open(stat_file, "rb") as fh:
    stat_args = fh.read().split(b"\0")
fallback = os.fsencode(f"/proc/{lookup}/task/{lookup}/root{sock}")
lookups = stat_args.count(fallback)
if lookups != 1:
    sys.exit(f"{sock}: expected 1 fallback stat of {fallback!r}, got {lookups}")
PY
	then
		echo 'FAIL: --print-holders0 must report both chrooted holders once, omit the lookup helper, and deduplicate fallback stat'
		fail=1
	fi
	rm -f "$cfg/chrootsock.holders" "$cfg/chrootsock.err" "$cfg/chrootsock.stat"
fi

# CLONE_THREAD without CLONE_FILES or CLONE_FS gives the worker its own
# descriptors and cwd. The shared file is open before the worker starts.
if command -v cc >/dev/null; then
	cc -x c -o "$cfg/thread-holder" - <<'C'
#define _GNU_SOURCE
#include <fcntl.h>
#include <sched.h>
#include <sys/syscall.h>
#include <unistd.h>

static int worker(void *cwd)
{
	if (chdir(cwd) < 0 || open("../fd", O_RDONLY) < 0 || write(1, "ready\n", 6) != 6)
		_exit(1);
	for (;;) pause();
}

int main(int argc, char **argv)
{
	static char stack[65536] __attribute__((aligned(16)));
	if (argc != 4 || open(argv[1], O_RDONLY) < 0 ||
	    clone(worker, stack + sizeof(stack), CLONE_THREAD | CLONE_SIGHAND | CLONE_VM, argv[2]) < 0)
		return 1;
	if (argv[3][0] == 'e') syscall(SYS_exit, 0);
	for (;;) pause();
}
C
	worker_root=$dir/thread-group
	printf 'd %s - - - amM:12h\n' "$worker_root" > "$cfg/thread.conf"
	for leader in live exited; do
		mkdir -p "$worker_root/cwd"
		touch "$worker_root/fd" "$worker_root/shared" "$worker_root/cwd/old" "$worker_root/unused"
		old "$worker_root/fd" "$worker_root/shared" "$worker_root/cwd/old" "$worker_root/cwd" "$worker_root/unused"
		"$cfg/thread-holder" "$worker_root/shared" "$worker_root/cwd" "$leader" > "$cfg/thread.$leader" &
		group_pid=$!
		pids="$pids $group_pid"
		tries=0
		until [ -s "$cfg/thread.$leader" ] && { [ "$leader" = live ] || grep -Eq '^State:[[:space:]]+Z ' "/proc/$group_pid/status"; }; do
			tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo "FAIL: worker with $leader leader did not start"; exit 1; }
			sleep 0.01
		done
		visible=
		for task in /proc/"$group_pid"/task/[0-9]*; do
			if [ "$task/cwd" -ef "$worker_root/cwd" ]; then visible=1; break; fi
		done
		if [ "$leader" = live ] || [ -n "$visible" ]; then
			TMPCLEANER_CONF=$cfg/thread.conf sh "$here/tmpcleaner" --print-holders0 > "$cfg/thread.holders" || fail=1
			for entry in fd cwd shared; do
				if ! LC_ALL=C gawk -v target="$worker_root/$entry" -v pid="$group_pid" '
					BEGIN { RS = "\0" }
					NR % 2 { path = $0; next }
					path == target { count++; if ($0 != pid) bad = 1 }
					END { exit !(count == 1 && !bad) }
				' "$cfg/thread.holders"; then
					echo "FAIL: worker $entry must report the process PID once ($leader leader)"
					fail=1
				fi
			done
			if ! TMPCLEANER_CONF=$cfg/thread.conf sh "$here/tmpcleaner" ||
				[ ! -f "$worker_root/fd" ] || [ ! -f "$worker_root/cwd/old" ] ||
				[ ! -f "$worker_root/shared" ] || [ -e "$worker_root/unused" ]; then
				echo "FAIL: cleanup must keep the worker references and remove the unused file ($leader leader)"
				fail=1
			fi
		fi
		if [ "$leader" = exited ]; then
			# Some kernels still enumerate the worker. Hide its stat records
			# on those kernels to exercise the failed scan before cleanup.
			touch "$worker_root/unused"; old "$worker_root/unused"
			status=0
			STAT_SHIM_HIDE_TASKS=${visible:+$group_pid} CLEAN_SHIM_MARKER=$cfg/thread.clean TMPCLEANER_CONF=$cfg/thread.conf \
				sh "$here/tmpcleaner" > /dev/null 2> "$cfg/thread.err" || status=$?
			if [ "$status" -ne 1 ] || [ -e "$cfg/thread.clean" ] || [ ! -f "$worker_root/unused" ] ||
				! grep -Fq "cannot inspect all workers of PID $group_pid after leader exit" "$cfg/thread.err"; then
				echo 'FAIL: cleanup must stop before deletion when an exited leader has uninspectable workers'
				fail=1
			fi
		fi
		kill "$group_pid"; wait "$group_pid" 2>/dev/null || :
		forget_pid "$group_pid"
	done
	rm -rf "$worker_root"
else
	echo 'SKIP: worker thread protection (cc is unavailable)'
fi

for opt in --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions; do
	for extra in --dry-run --prefix=/tmp --exclude-prefix=/tmp --print-rules --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions --help '' positional; do
		expected_status=2
		expected_err='accepts no other arguments|unsupported argument'
		# --print-removable0 and --suggest-exclusions take trailing filters; they are tested with their output below.
		case "$opt$extra" in
			--print-removable0--prefix=/tmp|--print-removable0--exclude-prefix=/tmp|--suggest-exclusions--exclude-prefix=/tmp)
				expected_status=1
				expected_err="cannot read $cfg/missing.conf"
				;;
		esac
		status=0
		TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" "$opt" "$extra" > "$cfg/raw.out" 2> "$cfg/raw.err" || status=$?
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/raw.out" ] || ! grep -Eq "$expected_err" "$cfg/raw.err"; then
			echo "FAIL: $opt must reject extra arguments before reading configuration"
			fail=1
		fi
	done
done
for list in 0 2 yes "1${nl}"; do
	status=0
	TMPCLEANER_LIST="$list" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 1 ]; then
		echo "FAIL: invalid TMPCLEANER_LIST should exit 1"
		fail=1
	fi
done
empty_list_rules=$(TMPCLEANER_LIST='' TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules)
# Generated exclusions follow whatever other processes on the host hold open,
# so compare only the configured rules.
[ "$(printf '%s\n' "$empty_list_rules" | grep -v '^x "')" = "$(printf '%s\n' "$rules" | grep -v '^x "')" ] || {
	echo "FAIL: empty TMPCLEANER_LIST should leave rules unchanged"
	fail=1
}
if printf '%s\n' "$rules" | grep -Eq '^[xX][!-]*[[:space:]]+"/tmp/*"$|^[xX][!-]*[[:space:]]+/tmp/*$|/var/tmp/other'; then
	echo "FAIL: generated rules must not exclude /tmp itself or non-/tmp paths"
	fail=1
fi
printf '%s\n' "$rules" | grep -Fxq "X $dir/distro-* - - - amM:12h" || {
	echo "FAIL: --print-rules should import /tmp X rules from --cat-config"
	fail=1
}
printf '%s\n' "$rules" | grep -Fxq "x \"$dir/quoted dir\"" || {
	echo "FAIL: --print-rules should import quoted /tmp exclusion with spaces from --cat-config"
	fail=1
}
# Use separate old files so each spelling has to protect its own directory.
import_root=$dir/import
mkdir -p "$import_root/escaped dir" "$import_root/project"
old "$import_root/escaped dir/file" "$import_root/project/file" "$import_root/stale"
printf 'd %s - - - amM:12h\n' "$import_root" > "$cfg/import.conf"
escaped_rule=$(printf 'x "/tm\\x70%s/escaped dir" - - - -' "${import_root#/tmp}")
escaped_rules=$(printf '%s\n' 'x "/tm\x70/project"' "$escaped_rule")
import_expected=$(printf '%s\n' "$escaped_rules" 'x %T/project')
printf '%s\n' "$import_expected" 'x /tmp' 'x "/tmp/\x2f"' 'x "/tm\x70/\056./other"' 'x /var/tmp/other' > "$cfg/import.cat"
import_rules=$(TMPDIR=$import_root CAT_SHIM_OUT=$cfg/import.cat TMPCLEANER_CONF=$cfg/import.conf sh "$here/tmpcleaner" --print-rules)
if [ "$(printf '%s\n' "$import_rules" | grep -Fxf "$cfg/import.cat")" != "$import_expected" ]; then
	echo 'FAIL: --print-rules should import escaped and %T exclusions verbatim only below /tmp'
	fail=1
fi
import_rules=$(env -u TMPDIR -u TMP TEMP=/ CAT_SHIM_OUT="$cfg/import.cat" TMPCLEANER_CONF="$cfg/import.conf" sh "$here/tmpcleaner" --print-rules)
if [ "$(printf '%s\n' "$import_rules" | grep -Fxf "$cfg/import.cat")" != "$escaped_rules" ]; then
	echo 'FAIL: --print-rules should skip %T/project when the temporary directory is outside /tmp'
	fail=1
fi
if ! TMPDIR=$import_root CAT_SHIM_OUT=$cfg/import.cat TMPCLEANER_CONF=$cfg/import.conf sh "$here/tmpcleaner" ||
	[ ! -f "$import_root/escaped dir/file" ] || [ ! -f "$import_root/project/file" ] || [ -e "$import_root/stale" ]; then
	echo 'FAIL: imported escaped and %T exclusions should keep their files while a stale sibling is cleaned'
	fail=1
fi
rm -rf "$import_root" "$cfg/import.conf" "$cfg/import.cat"
# A failed %T lookup names its cause once, and filter_rules adds no END diagnostics
# computed from the rules it had not read yet.
spec_fail_bin=$cfg/spec-fail-bin
spec_fail_root=$dir/spec-fail
spec_fail_line='tmpcleaner: cannot resolve %T: systemd-path temporary failed'
mkdir "$spec_fail_bin" "$spec_fail_root"
printf '#!/bin/sh\nexit 1\n' > "$spec_fail_bin/systemd-path"
chmod +x "$spec_fail_bin/systemd-path"
printf 'X %%T/job-*\n' > "$cfg/spec-fail.conf"
status=0
PATH=$spec_fail_bin:$PATH CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/spec-fail.conf sh "$here/tmpcleaner" \
	--dry-run "--prefix=$spec_fail_root" > /dev/null 2> "$cfg/spec-fail.err" || status=$?
if [ "$status" -ne 1 ] || [ "$(grep -Fxc -- "$spec_fail_line" "$cfg/spec-fail.err")" != 1 ] ||
	grep -Fq -e '--prefix selected no cleanup rule' -e 'cannot narrow' "$cfg/spec-fail.err"; then
	echo 'FAIL: --dry-run --prefix must name a failed %T lookup once without END diagnostics'
	fail=1
fi
touch "$spec_fail_root/old"
old "$spec_fail_root/old"
printf 'd %s - - - amM:12h\nX %%T/job-* - - - amM:1h\n' "$spec_fail_root" > "$cfg/spec-fail.conf"
status=0
PATH=$spec_fail_bin:$PATH CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/spec-fail.conf sh "$here/tmpcleaner" \
	> /dev/null 2> "$cfg/spec-fail.err" || status=$?
if [ "$status" -ne 1 ] || [ "$(grep -Fxc -- "$spec_fail_line" "$cfg/spec-fail.err")" != 1 ] ||
	[ ! -e "$spec_fail_root/old" ]; then
	echo 'FAIL: a cleanup run must name a failed %T lookup once, exit 1 and remove nothing'
	fail=1
fi
status=0
check_out=$(PATH=$spec_fail_bin:$PATH CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/spec-fail.conf sh "$here/tmpcleaner" \
	--check "$spec_fail_root/old" 2> "$cfg/spec-fail.err") || status=$?
if [ "$status" -ne 2 ] || [ -n "$check_out" ] || [ "$(grep -Fxc -- "$spec_fail_line" "$cfg/spec-fail.err")" != 1 ] ||
	[ ! -e "$spec_fail_root/old" ]; then
	echo 'FAIL: --check must name a failed %T lookup once and exit 2 without a verdict'
	fail=1
fi
status=0
check_out=$(printf '%s\0' "$spec_fail_root/old" | PATH=$spec_fail_bin:$PATH CAT_SHIM_OUT=/dev/null \
	TMPCLEANER_CONF=$cfg/spec-fail.conf sh "$here/tmpcleaner" --check0 2> "$cfg/spec-fail.err") || status=$?
if [ "$status" -ne 2 ] || [ -n "$check_out" ] || [ "$(grep -Fxc -- "$spec_fail_line" "$cfg/spec-fail.err")" != 1 ] ||
	[ ! -e "$spec_fail_root/old" ]; then
	echo 'FAIL: --check0 must name a failed %T lookup once and exit 2 without a verdict'
	fail=1
fi
# An unaged x %T/... rule skips filter_rules and hits post-preview --check passes;
# each must report only the journal-tagged specifier failure, with no partial
# attribution lines, no scratch error and empty stdout.
touch "$spec_fail_root/fresh"
printf 'd %s - - - amM:12h\nx %%T/unrelated\n' "$spec_fail_root" > "$cfg/spec-fail.conf"
: > "$cfg/spec-fail.err"
spec_fail_journal=$(stat -L -c '%d:%i' "$cfg/spec-fail.err")
for spec_fail_target in "$spec_fail_root/old" "$spec_fail_root/fresh"; do
	status=0
	check_out=$(JOURNAL_STREAM=$spec_fail_journal PATH=$spec_fail_bin:$PATH CAT_SHIM_OUT=/dev/null \
		TMPCLEANER_CONF=$cfg/spec-fail.conf sh "$here/tmpcleaner" --check "$spec_fail_target" 2> "$cfg/spec-fail.err") || status=$?
	if [ "$status" -ne 2 ] || [ -n "$check_out" ] ||
		[ "$(cat "$cfg/spec-fail.err")" != "<3>$spec_fail_line" ] || [ ! -e "$spec_fail_target" ]; then
		echo "FAIL: --check must fail cleanly on an unaged x %T rule without scratch or partial diagnostics ($spec_fail_target)"
		fail=1
	fi
done
rm -f "$cfg/spec-fail.seen"
cat > "$spec_fail_bin/systemd-path" <<'SHIM'
#!/bin/sh
if [ ! -e "$SPEC_FAIL_SEEN" ]; then
	: > "$SPEC_FAIL_SEEN"
	printf '/tmp\n'
	exit 0
fi
exit 1
SHIM
chmod +x "$spec_fail_bin/systemd-path"
status=0
check_out=$(SPEC_FAIL_SEEN=$cfg/spec-fail.seen JOURNAL_STREAM=$spec_fail_journal PATH=$spec_fail_bin:$PATH \
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/spec-fail.conf sh "$here/tmpcleaner" \
	--check "$spec_fail_root/old" --with-sources 2> "$cfg/spec-fail.err") || status=$?
if [ "$status" -ne 2 ] || [ -n "$check_out" ] || [ ! -e "$cfg/spec-fail.seen" ] ||
	[ "$(cat "$cfg/spec-fail.err")" != "<3>$spec_fail_line" ] || [ ! -e "$spec_fail_root/old" ]; then
	echo 'FAIL: --check --with-sources must tag a print_cleanup_source %T failure without partial rule or scratch diagnostics'
	fail=1
fi
printf '#!/bin/sh\nexit 1\n' > "$spec_fail_bin/systemd-path"
chmod +x "$spec_fail_bin/systemd-path"
printf 'd %s - - - amM:12h\n' "$spec_fail_root" > "$cfg/spec-fail.conf"
printf 'q /tmp 1777 root root 10d\ne %%T - - - 5d\n' > "$cfg/spec-fail.cat"
status=0
PATH=$spec_fail_bin:$PATH CAT_SHIM_OUT=$cfg/spec-fail.cat TMPCLEANER_CONF=$cfg/spec-fail.conf \
	sh "$here/tmpcleaner" --suggest-exclusions > /dev/null 2> "$cfg/spec-fail.err" || status=$?
if [ "$status" -ne 0 ] || [ "$(grep -Fxc -- "$spec_fail_line" "$cfg/spec-fail.err")" != 1 ] ||
	grep -Fq -e 'still removes /tmp' -e 'not long-term storage' "$cfg/spec-fail.err"; then
	echo 'FAIL: --suggest-exclusions must not print partial /tmp age warnings after a failed %T lookup'
	fail=1
fi
rm -rf "$spec_fail_bin" "$spec_fail_root" "$cfg/spec-fail.conf" "$cfg/spec-fail.cat" "$cfg/spec-fail.err" "$cfg/spec-fail.seen"
# Service runs keep scratch under RUNTIME_DIRECTORY without changing %T exclusions,
# while manual callers retain their explicit TMPDIR behavior.
has_scratch_under() {
	SCRATCH_PREFIX=$1 LC_ALL=C gawk '
		BEGIN { prefix = "x \"" ENVIRON["SCRATCH_PREFIX"] "/" }
		index($0, prefix) == 1 && substr($0, length($0)) == "\"" {
			tail = substr($0, length(prefix) + 1, length($0) - length(prefix) - 1)
			if (tail ~ /^tmp\.[^/]+$/) { found = 1; exit }
		}
		END { exit !found }
	'
}
if ! grep -Fxq 'RuntimeDirectory=tmpcleaner' "$here/tmpcleaner.service" ||
	grep -Eq '^Environment=([[:space:]]*|.*[[:space:]"])TMPDIR=' "$here/tmpcleaner.service"; then
	echo 'FAIL: tmpcleaner.service must set RuntimeDirectory=tmpcleaner without exporting TMPDIR'
	fail=1
fi
rt_root=$dir/runtime-t
rt_dir=$(outside_tmpdir tmpcleaner-runtime)
mkdir -p "$rt_root/manual"
printf 'job\n' > "$rt_root/job"
printf 'sibling\n' > "$rt_root/sibling"
old "$rt_root/job" "$rt_root/sibling"
printf 'd %s - - - amM:12h\n' "$rt_root" > "$cfg/rt.conf"
rt_rule="x %T/${rt_root#/tmp/}/job"
printf '%s\n' "$rt_rule" > "$cfg/rt.cat"
rt_preview=$(env -u TMPDIR -u TEMP -u TMP -u RUNTIME_DIRECTORY CAT_SHIM_OUT=$cfg/rt.cat TMPCLEANER_CONF=$cfg/rt.conf \
	sh "$here/tmpcleaner" --dry-run 2>&1) || fail=1
if printf '%s\n' "$rt_preview" | grep -Fq "\"$rt_root/job\"" ||
	! printf '%s\n' "$rt_preview" | TARGET="$rt_root/sibling" LC_ALL=C gawk '
		$0 == "Would remove \"" ENVIRON["TARGET"] "\"" || $0 == "Would remove file \"" ENVIRON["TARGET"] "\"" { found = 1; exit }
		END { exit !found }
	'; then
	echo 'FAIL: default manual preview must protect the %T exclusion and select its sibling'
	fail=1
fi
for rt_env in "$rt_dir" "$rt_dir:/nonexistent-runtime"; do
	rt_rules=$(env -u TMPDIR -u TEMP -u TMP RUNTIME_DIRECTORY="$rt_env" CAT_SHIM_OUT=$cfg/rt.cat TMPCLEANER_CONF=$cfg/rt.conf \
		sh "$here/tmpcleaner" --print-rules) || fail=1
	if ! printf '%s\n' "$rt_rules" | grep -Fxq "$rt_rule" ||
		! printf '%s\n' "$rt_rules" | has_scratch_under "$rt_dir" ||
		[ -n "$(find "$rt_dir" -mindepth 1 -print -quit)" ]; then
		echo "FAIL: RUNTIME_DIRECTORY=$rt_env must place scratch under $rt_dir without dropping %T exclusions"
		fail=1
	fi
done
if ! env -u TMPDIR -u TEMP -u TMP RUNTIME_DIRECTORY="$rt_dir" CAT_SHIM_OUT=$cfg/rt.cat TMPCLEANER_CONF=$cfg/rt.conf \
	sh "$here/tmpcleaner" >/dev/null 2>&1 ||
	[ ! -f "$rt_root/job" ] || [ -e "$rt_root/sibling" ] ||
	[ -n "$(find "$rt_dir" -mindepth 1 -print -quit)" ]; then
	echo 'FAIL: service-like RUNTIME_DIRECTORY cleanup must keep %T/job, remove its sibling, and leave scratch clean'
	fail=1
fi
printf 'manual-job\n' > "$rt_root/manual/job"
printf 'manual-sibling\n' > "$rt_root/manual/sibling"
old "$rt_root/manual/job" "$rt_root/manual/sibling"
printf 'd %s/manual - - - amM:12h\n' "$rt_root" > "$cfg/rt-manual.conf"
printf 'x %%T/job\n' > "$cfg/rt-manual.cat"
rt_manual_rules=$(TMPDIR="$rt_root/manual" RUNTIME_DIRECTORY="$rt_dir" CAT_SHIM_OUT=$cfg/rt-manual.cat TMPCLEANER_CONF=$cfg/rt-manual.conf \
	sh "$here/tmpcleaner" --print-rules) || fail=1
if ! printf '%s\n' "$rt_manual_rules" | grep -Fxq 'x %T/job' ||
	! printf '%s\n' "$rt_manual_rules" | has_scratch_under "$rt_root/manual" ||
	printf '%s\n' "$rt_manual_rules" | has_scratch_under "$rt_dir"; then
	echo 'FAIL: explicit TMPDIR must take precedence over RUNTIME_DIRECTORY for scratch and %T'
	fail=1
fi
if ! TMPDIR="$rt_root/manual" RUNTIME_DIRECTORY="$rt_dir" CAT_SHIM_OUT=$cfg/rt-manual.cat TMPCLEANER_CONF=$cfg/rt-manual.conf \
	sh "$here/tmpcleaner" >/dev/null 2>&1 ||
	[ ! -f "$rt_root/manual/job" ] || [ -e "$rt_root/manual/sibling" ]; then
	echo 'FAIL: explicit TMPDIR cleanup must keep %T/job and clean its sibling'
	fail=1
fi
rt_outside_rules=$(TMPDIR="$rt_dir" RUNTIME_DIRECTORY="$rt_root/manual" CAT_SHIM_OUT=$cfg/rt-manual.cat TMPCLEANER_CONF=$cfg/rt-manual.conf \
	sh "$here/tmpcleaner" --print-rules) || fail=1
if printf '%s\n' "$rt_outside_rules" | grep -Fxq 'x %T/job' ||
	! printf '%s\n' "$rt_outside_rules" | has_scratch_under "$rt_dir"; then
	echo 'FAIL: explicit outside TMPDIR must still control scratch and skip outside %T exclusions'
	fail=1
fi
rt_rel_rules=$(env -u TMPDIR -u TEMP -u TMP RUNTIME_DIRECTORY=relative-runtime CAT_SHIM_OUT=$cfg/rt.cat TMPCLEANER_CONF=$cfg/rt.conf \
	sh "$here/tmpcleaner" --print-rules) || fail=1
if ! printf '%s\n' "$rt_rel_rules" | grep -Fxq "$rt_rule" ||
	! printf '%s\n' "$rt_rel_rules" | has_scratch_under /tmp; then
	echo 'FAIL: relative RUNTIME_DIRECTORY must be ignored in favor of default /tmp scratch'
	fail=1
fi
: > "$cfg/rt-file"
rt_fallback_rules=$(env -u TMPDIR -u TEMP -u TMP RUNTIME_DIRECTORY="$cfg/rt-file" CAT_SHIM_OUT=$cfg/rt.cat TMPCLEANER_CONF=$cfg/rt.conf \
	sh "$here/tmpcleaner" --print-rules) || fail=1
if ! printf '%s\n' "$rt_fallback_rules" | grep -Fxq "$rt_rule" ||
	! printf '%s\n' "$rt_fallback_rules" | has_scratch_under /dev/shm; then
	echo 'FAIL: unusable RUNTIME_DIRECTORY must fall back to /dev/shm while keeping %T exclusions'
	fail=1
fi
rm -f "$cfg/partial"
rt_ro_rules=$(env -u TMPDIR -u TEMP -u TMP RUNTIME_DIRECTORY="$rt_dir" MKTEMP_SHIM_FAIL=readonly MKTEMP_SHIM_PARTIAL="$cfg/partial" \
	CAT_SHIM_OUT=$cfg/rt.cat TMPCLEANER_CONF=$cfg/rt.conf sh "$here/tmpcleaner" --print-rules) || fail=1
rt_partial=$(cat "$cfg/partial" 2>/dev/null || :)
case "$rt_partial" in
	"$rt_dir"/*) rt_partial_in_rt=1 ;;
	*) rt_partial_in_rt=0 ;;
esac
if ! printf '%s\n' "$rt_ro_rules" | grep -Fxq "$rt_rule" ||
	! printf '%s\n' "$rt_ro_rules" | has_scratch_under /dev/shm ||
	[ "$rt_partial_in_rt" -ne 1 ] || [ -e "$rt_partial" ] || [ -n "$(find "$rt_dir" -mindepth 1 -print -quit)" ]; then
	echo 'FAIL: unwritable RUNTIME_DIRECTORY scratch must clean up partial directory and fall back to /dev/shm'
	rm -rf "$rt_partial"
	fail=1
fi
rm -rf "$rt_root" "$rt_dir" "$cfg/rt.conf" "$cfg/rt.cat" "$cfg/rt-manual.conf" "$cfg/rt-manual.cat" "$cfg/rt-file" "$cfg/partial"
rt_dir=
# Valid modified, quoted or C-escaped distribution exclusions protect the same aged files
# as plain x and keep their source attribution; invalid modifiers are not imported.
act_import_root=$dir/import-actions
act_pkg_root=$cfg/import-actions-root
act_pkg1=$act_pkg_root/usr/lib/tmpfiles.d/50-mod.conf
act_pkg2=$act_pkg_root/usr/lib/tmpfiles.d/60-quoted.conf
mkdir -p "$act_import_root/conf dir" "$act_import_root/quoted dir" "$cfg/import-actions.conf.d" "${act_pkg1%/*}"
printf 'd %s - - - amM:12h\n"x" "%s/conf dir"\n' "$act_import_root" "$act_import_root" > "$cfg/import-actions.conf"
printf "'x=' %s/dropin\\n" "$act_import_root" > "$cfg/import-actions.conf.d/50-dropin.conf"
printf '%s\n' \
	"x $act_import_root/plain" \
	"x= $act_import_root/eq" \
	"x- $act_import_root/minus" \
	"x+ $act_import_root/plus" \
	"x~ $act_import_root/tilde" \
	"x=- $act_import_root/combo" \
	"x\$ $act_import_root/bad-dollar" \
	"x-- $act_import_root/bad-dup" \
	"\"x $act_import_root/bad-unclosed" > "$act_pkg1"
printf '%s\n' \
	"\"x\" $act_import_root/dquoted" \
	"'x' $act_import_root/squoted" \
	"\"x=\" \"$act_import_root/quoted dir\"" \
	"\\x78 $act_import_root/hex" \
	"\"X\" $act_import_root/cap-x - - - amM:12h" > "$act_pkg2"
for act_name in plain eq minus plus tilde combo dquoted squoted hex cap-x dropin stale bad-dollar bad-dup bad-unclosed 'conf dir/f' 'quoted dir/f'; do
	printf 'aged\n' > "$act_import_root/$act_name"
	old "$act_import_root/$act_name"
done
old "$act_import_root/conf dir" "$act_import_root/quoted dir"
status=0
act_rules=$(CAT_SHIM_ROOT=$act_pkg_root TMPCLEANER_CONF=$cfg/import-actions.conf sh "$here/tmpcleaner" --print-rules --with-sources) || status=$?
if [ "$status" -ne 0 ] ||
	! printf '%s\n' "$act_rules" | grep -Fxq "# source: $act_pkg1" ||
	! printf '%s\n' "$act_rules" | grep -Fxq "# source: $act_pkg2" ||
	! printf '%s\n' "$act_rules" | grep -Fxq "x= $act_import_root/eq" ||
	! printf '%s\n' "$act_rules" | grep -Fxq "\"x\" $act_import_root/dquoted" ||
	! printf '%s\n' "$act_rules" | grep -Fxq "\"x=\" \"$act_import_root/quoted dir\"" ||
	! printf '%s\n' "$act_rules" | grep -Fxq "\\x78 $act_import_root/hex" ||
	printf '%s\n' "$act_rules" | grep -Eq 'bad-dollar|bad-dup|bad-unclosed'; then
	echo 'FAIL: --print-rules --with-sources should import valid modified and quoted distribution exclusions verbatim with sources and skip invalid ones'
	fail=1
fi
for act_case in \
	"conf dir/f|\"x\" \"$act_import_root/conf dir\"|$cfg/import-actions.conf" \
	"dropin|'x=' $act_import_root/dropin|$cfg/import-actions.conf.d/50-dropin.conf" \
	"plain|x $act_import_root/plain|$act_pkg1" \
	"eq|x= $act_import_root/eq|$act_pkg1" \
	"minus|x- $act_import_root/minus|$act_pkg1" \
	"plus|x+ $act_import_root/plus|$act_pkg1" \
	"tilde|x~ $act_import_root/tilde|$act_pkg1" \
	"combo|x=- $act_import_root/combo|$act_pkg1" \
	"dquoted|\"x\" $act_import_root/dquoted|$act_pkg2" \
	"squoted|'x' $act_import_root/squoted|$act_pkg2" \
	"quoted dir/f|\"x=\" \"$act_import_root/quoted dir\"|$act_pkg2" \
	"hex|\\x78 $act_import_root/hex|$act_pkg2" \
	"cap-x|\"X\" $act_import_root/cap-x - - - amM:12h|$act_pkg2"; do
	act_rel=${act_case%%|*}
	act_rest=${act_case#*|}
	act_rule=${act_rest%%|*}
	act_src=${act_rest#*|}
	status=0
	act_check_out=$(CAT_SHIM_ROOT=$act_pkg_root TMPCLEANER_CONF=$cfg/import-actions.conf sh "$here/tmpcleaner" \
		--check "$act_import_root/$act_rel" --with-sources 2>"$cfg/import-actions.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$act_check_out" != "kept: $act_import_root/$act_rel" ] ||
		[ "$(cat "$cfg/import-actions.err")" != "$(printf 'tmpcleaner: kept by configuration rule: %s\ntmpcleaner: rule source: %s' "$act_rule" "$act_src")" ]; then
		echo "FAIL: --check --with-sources must attribute equivalent exclusion rule and source ($act_rel)"
		fail=1
	fi
done
status=0
CAT_SHIM_ROOT=$act_pkg_root TMPCLEANER_CONF=$cfg/import-actions.conf sh "$here/tmpcleaner" \
	> "$cfg/import-actions.out" 2> "$cfg/import-actions.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$act_import_root/stale" ] ||
	[ -e "$act_import_root/bad-dollar" ] || [ -e "$act_import_root/bad-dup" ] || [ -e "$act_import_root/bad-unclosed" ]; then
	echo 'FAIL: cleanup with valid modified and quoted distribution exclusions must remove unexcluded aged files'
	fail=1
fi
for act_kept in plain eq minus plus tilde combo dquoted squoted hex cap-x dropin 'conf dir/f' 'quoted dir/f'; do
	if [ ! -f "$act_import_root/$act_kept" ]; then
		echo "FAIL: valid modified or quoted distribution exclusion must protect $act_kept"
		fail=1
	fi
done
rm -rf "$act_import_root" "$act_pkg_root" "$cfg/import-actions.conf" "$cfg/import-actions.conf.d" "$cfg/import-actions.out" "$cfg/import-actions.err"
# Under --with-sources a "not old enough" verdict names the deepest literal cleanup
# root above the path and the file that holds its rule; plain --check keeps one line.
clean_src_root=$dir/clean-source
clean_src_conf=$cfg/clean-source.conf
clean_src_dropin=$cfg/clean-source.conf.d/50-deep.conf
clean_src_fallback='tmpcleaner: not old enough, or kept by a configuration rule'
mkdir -p "$clean_src_root/deep" "$clean_src_root/glob-1" "$clean_src_root/keep-x" \
	"$clean_src_root/aged-x-short" "$clean_src_root/aged-x-long" "$clean_src_root/aged-x-blocked" \
	"$dir/clean-source-none" "$dir/clean-source-aged-x" "${clean_src_dropin%/*}"
printf 'd %s - - - amM:12h\nX %s/keep-x\nX %s/clean-source-aged-x - - - amM:1h\n' \
	"$clean_src_root" "$clean_src_root" "$dir" > "$clean_src_conf"
printf 'd %s/deep - - - amM:6h\nd %s/glob-* - - - amM:6h\nX %s/aged-x-short - - - amM:1h\nX %s/aged-x-long - - - amM:7d\nd %s/aged-x-blocked\nX %s/aged-x-blocked - - - amM:1h\n' \
	"$clean_src_root" "$clean_src_root" "$clean_src_root" "$clean_src_root" "$clean_src_root" "$clean_src_root" > "$clean_src_dropin"
for clean_src_name in young deep/young glob-1/young keep-x/young aged-x-short/young aged-x-blocked/young; do
	printf 'young\n' > "$clean_src_root/$clean_src_name"
done
touch -d '2 hours ago' "$clean_src_root/aged-x-short/young"
printf 'young\n' > "$dir/clean-source-none/young"
printf 'young\n' > "$dir/clean-source-aged-x/young"
for clean_src_case in \
	"young|$(printf '%s\ntmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$clean_src_root" "$clean_src_conf")|the shipped-style d rule" \
	"deep/young|$(printf '%s\ntmpcleaner: cleanup rule: d %s/deep - - - amM:6h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$clean_src_root" "$clean_src_dropin")|a deeper drop-in d rule" \
	"keep-x/young|$(printf '%s\ntmpcleaner: cleanup rule: X %s/keep-x\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$clean_src_root" "$clean_src_conf" "$clean_src_root" "$clean_src_conf")|an unaged X and the d rule it inherits from" \
	"aged-x-short/young|$(printf '%s\ntmpcleaner: cleanup rule: X %s/aged-x-short - - - amM:1h\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$clean_src_root" "$clean_src_dropin" "$clean_src_root" "$clean_src_conf")|an aged X governed by an owning d rule" \
	"aged-x-blocked/young|$(printf '%s\ntmpcleaner: cleanup rule: X %s/aged-x-blocked - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$clean_src_root" "$clean_src_dropin")|an aged X whose same-path unaged d suppresses inheritance" \
	"../clean-source-aged-x/young|$(printf '%s\ntmpcleaner: cleanup rule: X %s/clean-source-aged-x - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$dir" "$clean_src_conf")|an aged X with no owning d rule" \
	"glob-1/young|$clean_src_fallback|a deeper glob root" \
	"../clean-source-none/young|$(printf '%s\ntmpcleaner: no selected cleanup rule reaches this path' "$clean_src_fallback")|no cleanup rule"; do
	clean_src_rel=${clean_src_case%%|*}
	clean_src_rest=${clean_src_case#*|}
	clean_src_err=${clean_src_rest%|*}
	clean_src_what=${clean_src_rest##*|}
	clean_src_target=$clean_src_root/$clean_src_rel
	case "$clean_src_rel" in ../*) clean_src_target=$dir/${clean_src_rel#../} ;; esac
	status=0
	clean_src_out=$(TMPCLEANER_CONF=$clean_src_conf sh "$here/tmpcleaner" --check "$clean_src_target" --with-sources 2>"$cfg/clean-source.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$clean_src_out" != "kept: $clean_src_target" ] ||
		[ "$(cat "$cfg/clean-source.err")" != "$clean_src_err" ]; then
		echo "FAIL: --check --with-sources must name the cleanup rule and source behind a fallback verdict ($clean_src_what)"
		fail=1
	fi
	status=0
	clean_src_out=$(TMPCLEANER_CONF=$clean_src_conf sh "$here/tmpcleaner" --check "$clean_src_target" 2>"$cfg/clean-source.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$clean_src_out" != "kept: $clean_src_target" ] ||
		[ "$(cat "$cfg/clean-source.err")" != "$clean_src_fallback" ]; then
		echo "FAIL: plain --check must keep the one fallback line ($clean_src_what)"
		fail=1
	fi
done
# A "would be removed" verdict names the same rule and source on stderr, and nothing
# when a glob may govern the path; stdout, the exit status and plain --check stay.
for clean_src_name in old deep/old glob-1/old keep-x/old aged-x-long/old aged-x-blocked/old; do
	printf 'old\n' > "$clean_src_root/$clean_src_name"
	touch -d '13 hours ago' "$clean_src_root/$clean_src_name"
done
touch -d '2 hours ago' "$clean_src_root/aged-x-blocked/old"
printf 'old\n' > "$dir/clean-source-aged-x/old"
touch -d '13 hours ago' "$dir/clean-source-aged-x/old"
for clean_src_case in \
	"old|$(printf 'tmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' "$clean_src_root" "$clean_src_conf")|the shipped-style d rule" \
	"deep/old|$(printf 'tmpcleaner: cleanup rule: d %s/deep - - - amM:6h\ntmpcleaner: rule source: %s' "$clean_src_root" "$clean_src_dropin")|a deeper drop-in d rule" \
	"keep-x/old|$(printf 'tmpcleaner: cleanup rule: X %s/keep-x\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' "$clean_src_root" "$clean_src_conf" "$clean_src_root" "$clean_src_conf")|an unaged X and the d rule it inherits from" \
	"aged-x-long/old|$(printf 'tmpcleaner: cleanup rule: X %s/aged-x-long - - - amM:7d\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' "$clean_src_root" "$clean_src_dropin" "$clean_src_root" "$clean_src_conf")|an aged X governed by an owning d rule" \
	"aged-x-blocked/old|$(printf 'tmpcleaner: cleanup rule: X %s/aged-x-blocked - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_src_root" "$clean_src_dropin")|an aged X whose same-path unaged d suppresses inheritance" \
	"../clean-source-aged-x/old|$(printf 'tmpcleaner: cleanup rule: X %s/clean-source-aged-x - - - amM:1h\ntmpcleaner: rule source: %s' "$dir" "$clean_src_conf")|an aged X with no owning d rule" \
	"glob-1/old||a deeper glob root"; do
	clean_src_rel=${clean_src_case%%|*}
	clean_src_rest=${clean_src_case#*|}
	clean_src_err=${clean_src_rest%|*}
	clean_src_what=${clean_src_rest##*|}
	clean_src_target=$clean_src_root/$clean_src_rel
	case "$clean_src_rel" in ../*) clean_src_target=$dir/${clean_src_rel#../} ;; esac
	status=0
	clean_src_out=$(TMPCLEANER_CONF=$clean_src_conf sh "$here/tmpcleaner" --check "$clean_src_target" --with-sources 2>"$cfg/clean-source.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$clean_src_out" != "would be removed: $clean_src_target" ] ||
		[ "$(cat "$cfg/clean-source.err")" != "$clean_src_err" ]; then
		echo "FAIL: --check --with-sources must name the cleanup rule and source behind a removal verdict ($clean_src_what)"
		fail=1
	fi
	status=0
	clean_src_out=$(TMPCLEANER_CONF=$clean_src_conf sh "$here/tmpcleaner" --check "$clean_src_target" 2>"$cfg/clean-source.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$clean_src_out" != "would be removed: $clean_src_target" ] || [ -s "$cfg/clean-source.err" ]; then
		echo "FAIL: plain --check must write nothing to stderr for a removal verdict ($clean_src_what)"
		fail=1
	fi
done
rm -rf "$clean_src_root" "$dir/clean-source-none" "$dir/clean-source-aged-x" "$clean_src_conf" "${clean_src_dropin%/*}" "$cfg/clean-source.err"
# The first d/D/v/q/Q/C line for a path wins, as does the first e line, and an
# unaged one keeps every shallower cleanup root out of the paths below it. Aged
# d/D/v/q/Q/C/e rules never remove their own root, and only d/D/v/q/Q pass an age
# on to X. A C rule counts only when its copy source exists. Each case reads only
# its own rules; the backend may warn about the duplicate lines, so only those
# warnings are ignored.
clean_shadow_root=$dir/clean-shadow
clean_shadow_conf=$cfg/clean-shadow.conf
clean_shadow_none='tmpcleaner: no selected cleanup rule reaches this path'
mkdir -p "$clean_shadow_root/dup" "$clean_shadow_root/dup-aged" "$clean_shadow_root/parent/unaged/deep" \
	"$clean_shadow_root/parent/unaged/keep-x" "$clean_shadow_root/parent/unaged/aged-x" \
	"$clean_shadow_root/own" "$clean_shadow_root/factory"
for clean_shadow_name in dup/old dup-aged/old parent/unaged/old parent/unaged/deep/old \
	parent/unaged/keep-x/old parent/unaged/aged-x/old own/old; do
	printf 'old\n' > "$clean_shadow_root/$clean_shadow_name"
	touch -d '13 hours ago' "$clean_shadow_root/$clean_shadow_name"
done
touch -d '13 hours ago' "$clean_shadow_root/own"
clean_shadow_src=$clean_shadow_root/factory
clean_shadow_parent=$(printf 'd %s/parent - - - amM:1h\nd %s/parent/unaged - - - -' "$clean_shadow_root" "$clean_shadow_root")
for clean_shadow_case in \
	"dup/old|$(printf 'd %s/dup - - - -\nd %s/dup - - - amM:1h' "$clean_shadow_root" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an aged d rule shadowed by an earlier unaged duplicate" \
	"dup-aged/old|$(printf 'd %s/dup-aged - - - amM:1h\nd %s/dup-aged - - - -' "$clean_shadow_root" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: d %s/dup-aged - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf")|an aged d rule before a shadowed unaged duplicate" \
	"parent/unaged/old|$clean_shadow_parent|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|a parent d rule blocked by an unaged child d rule" \
	"parent/unaged/deep/old|$(printf '%s\nd %s/parent/unaged/deep - - - amM:6h' "$clean_shadow_parent" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: d %s/parent/unaged/deep - - - amM:6h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf")|an aged d rule below an unaged child d rule" \
	"parent/unaged/keep-x/old|$(printf '%s\nX %s/parent/unaged/keep-x' "$clean_shadow_parent" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: X %s/parent/unaged/keep-x\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s/parent - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf" "$clean_shadow_root" "$clean_shadow_conf")|an unaged X inheriting across an unaged child d rule" \
	"parent/unaged/aged-x/old|$(printf '%s\nX %s/parent/unaged/aged-x - - - amM:1h' "$clean_shadow_parent" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: X %s/parent/unaged/aged-x - - - amM:1h\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s/parent - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf" "$clean_shadow_root" "$clean_shadow_conf")|an aged X governed across an unaged child d rule" \
	"own|$(printf 'd %s/own - - - amM:1h' "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an old directory at its own aged d root" \
	"own|$(printf 'e %s/own - - - amM:1h' "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an old directory at its own aged e root" \
	"own|$(printf 'C %s/own - - - amM:1h %s' "$clean_shadow_root" "$clean_shadow_src")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an old directory at its own aged C root" \
	"own/old|$(printf 'e %s/own - - - amM:1h' "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: e %s/own - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf")|an old file below an aged e root" \
	"own/old|$(printf 'C %s/own - - - amM:1h %s' "$clean_shadow_root" "$clean_shadow_src")|0|$(printf 'tmpcleaner: cleanup rule: C %s/own - - - amM:1h %s\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_src" "$clean_shadow_conf")|an old file below an aged C root" \
	"own/old|$(printf 'C %s/own - - - - %s\nd %s/own - - - amM:1h' "$clean_shadow_root" "$clean_shadow_src" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an aged d rule shadowed by an earlier unaged C rule" \
	"own/old|$(printf 'd %s/own - - - -\nC %s/own - - - amM:1h %s' "$clean_shadow_root" "$clean_shadow_root" "$clean_shadow_src")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an aged C rule shadowed by an earlier unaged d rule" \
	"own/old|$(printf 'e %s/own - - - -\ne %s/own - - - amM:1h' "$clean_shadow_root" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an aged e rule shadowed by an earlier unaged e rule" \
	"parent/unaged/old|$(printf 'd %s/parent - - - amM:1h\nC %s/parent/unaged - - - - %s' "$clean_shadow_root" "$clean_shadow_root" "$clean_shadow_src")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|a parent d rule blocked by an unaged child C rule" \
	"parent/unaged/old|$(printf 'd %s/parent - - - amM:1h\ne %s/parent/unaged - - - -' "$clean_shadow_root" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|a parent d rule blocked by an unaged child e rule" \
	"parent/unaged/keep-x/old|$(printf 'd %s/parent - - - amM:1h\nC %s/parent/unaged - - - - %s\nX %s/parent/unaged/keep-x' "$clean_shadow_root" "$clean_shadow_root" "$clean_shadow_src" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: X %s/parent/unaged/keep-x\ntmpcleaner: rule source: %s\ntmpcleaner: cleanup rule: d %s/parent - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf" "$clean_shadow_root" "$clean_shadow_conf")|an unaged X inheriting across an unaged child C rule"; do
	clean_shadow_target=$clean_shadow_root/${clean_shadow_case%%|*}
	clean_shadow_rest=${clean_shadow_case#*|}
	printf '%s\n' "${clean_shadow_rest%%|*}" > "$clean_shadow_conf"
	clean_shadow_rest=${clean_shadow_rest#*|}
	clean_shadow_status=${clean_shadow_rest%%|*}
	clean_shadow_rest=${clean_shadow_rest#*|}
	clean_shadow_err=${clean_shadow_rest%|*}
	clean_shadow_what=${clean_shadow_rest##*|}
	clean_shadow_verdict="kept: $clean_shadow_target"
	clean_shadow_plain=$clean_src_fallback
	if [ "$clean_shadow_status" -eq 0 ]; then
		clean_shadow_verdict="would be removed: $clean_shadow_target"
		clean_shadow_plain=
	fi
	status=0
	clean_shadow_out=$(TMPCLEANER_CONF=$clean_shadow_conf sh "$here/tmpcleaner" --check "$clean_shadow_target" --with-sources 2>"$cfg/clean-shadow.err") || status=$?
	if [ "$status" -ne "$clean_shadow_status" ] || [ "$clean_shadow_out" != "$clean_shadow_verdict" ] ||
		[ "$(grep -v ': Duplicate line for path ' "$cfg/clean-shadow.err" || :)" != "$clean_shadow_err" ]; then
		echo "FAIL: --check --with-sources must honour first-wins, unaged and root-self d/C/e rules ($clean_shadow_what)"
		fail=1
	fi
	status=0
	clean_shadow_out=$(TMPCLEANER_CONF=$clean_shadow_conf sh "$here/tmpcleaner" --check "$clean_shadow_target" 2>"$cfg/clean-shadow.err") || status=$?
	if [ "$status" -ne "$clean_shadow_status" ] || [ "$clean_shadow_out" != "$clean_shadow_verdict" ] ||
		[ "$(grep -v ': Duplicate line for path ' "$cfg/clean-shadow.err" || :)" != "$clean_shadow_plain" ]; then
		echo "FAIL: plain --check must keep its verdict lines ($clean_shadow_what)"
		fail=1
	fi
done
# A lowercase r rule cleans only its own path, yet keeps shallower roots out of it.
# The first r or R line for a path wins, an unaged R keeps shallower roots out,
# and an aged R also cleans its own path.
clean_shadow_major=$(systemd-tmpfiles --version | gawk 'NR == 1 { print $2 + 0 }')
if [ "$clean_shadow_major" -ge 262 ]; then
	mkdir -p "$clean_shadow_root/job/sub" "$clean_shadow_root/job/tree"
	for clean_shadow_name in job/sub/old job/exact-old job/tree/old; do
		printf 'old\n' > "$clean_shadow_root/$clean_shadow_name"
		touch -d '13 hours ago' "$clean_shadow_root/$clean_shadow_name"
	done
	touch -d '13 hours ago' "$clean_shadow_root/job/tree"
	printf 'young\n' > "$clean_shadow_root/job/sub/young"
	printf 'young\n' > "$clean_shadow_root/job/exact-young"
	clean_shadow_probe=0
	printf 'r %s/job/exact-old - - - amM:1h\n' "$clean_shadow_root" |
		systemd-tmpfiles --clean --dry-run - >/dev/null 2> "$cfg/clean-shadow.probe" || clean_shadow_probe=$?
	if [ "$clean_shadow_probe" -eq 73 ] && grep -Fq 'unsafe path transition' "$cfg/clean-shadow.probe"; then
		echo 'SKIP: r --check --with-sources attribution check (unsafe / -> /tmp transition in user namespace)'
	else
		clean_shadow_job=$(printf 'd %s/job - - - amM:12h' "$clean_shadow_root")
		for clean_shadow_case in \
			"job/sub/old|$(printf '%s\nr %s/job/sub - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an old file beneath an ancestor r rule" \
			"job/sub/young|$(printf '%s\nr %s/job/sub - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|a young file beneath an ancestor r rule" \
			"job/exact-young|$(printf '%s\nr %s/job/exact-young - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root")|1|$(printf '%s\ntmpcleaner: cleanup rule: r %s/job/exact-young - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_src_fallback" "$clean_shadow_root" "$clean_shadow_conf")|a young file at an exact-path r rule" \
			"job/exact-old|$(printf '%s\nr %s/job/exact-old - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: r %s/job/exact-old - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf")|an old file at an exact-path r rule" \
			"job/sub/old|$(printf '%s\nR %s/job/sub - - - -' "$clean_shadow_job" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an old file beneath an unaged R rule" \
			"job/exact-old|$(printf '%s\nR %s/job/exact-old - - - -\nr %s/job/exact-old - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an aged r rule shadowed by an earlier unaged R rule" \
			"job/exact-old|$(printf '%s\nr %s/job/exact-old - - - -\nR %s/job/exact-old - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root" "$clean_shadow_root")|1|$(printf '%s\n%s' "$clean_src_fallback" "$clean_shadow_none")|an aged R rule shadowed by an earlier unaged r rule" \
			"job/tree|$(printf '%s\nR %s/job/tree - - - amM:1h' "$clean_shadow_job" "$clean_shadow_root")|0|$(printf 'tmpcleaner: cleanup rule: R %s/job/tree - - - amM:1h\ntmpcleaner: rule source: %s' "$clean_shadow_root" "$clean_shadow_conf")|an old directory at its own aged R root"; do
			clean_shadow_target=$clean_shadow_root/${clean_shadow_case%%|*}
			clean_shadow_rest=${clean_shadow_case#*|}
			printf '%s\n' "${clean_shadow_rest%%|*}" > "$clean_shadow_conf"
			clean_shadow_rest=${clean_shadow_rest#*|}
			clean_shadow_status=${clean_shadow_rest%%|*}
			clean_shadow_rest=${clean_shadow_rest#*|}
			clean_shadow_err=${clean_shadow_rest%|*}
			clean_shadow_what=${clean_shadow_rest##*|}
			clean_shadow_verdict="kept: $clean_shadow_target"
			clean_shadow_plain=$clean_src_fallback
			if [ "$clean_shadow_status" -eq 0 ]; then
				clean_shadow_verdict="would be removed: $clean_shadow_target"
				clean_shadow_plain=
			fi
			status=0
			clean_shadow_out=$(TMPCLEANER_CONF=$clean_shadow_conf sh "$here/tmpcleaner" --check "$clean_shadow_target" --with-sources 2>"$cfg/clean-shadow.err") || status=$?
			if [ "$status" -ne "$clean_shadow_status" ] || [ "$clean_shadow_out" != "$clean_shadow_verdict" ] ||
				[ "$(grep -v ': Duplicate line for path ' "$cfg/clean-shadow.err" || :)" != "$clean_shadow_err" ]; then
				echo "FAIL: --check --with-sources must limit a lowercase r rule to its own path and honour first-wins and unaged r/R rules ($clean_shadow_what)"
				fail=1
			fi
			status=0
			clean_shadow_out=$(TMPCLEANER_CONF=$clean_shadow_conf sh "$here/tmpcleaner" --check "$clean_shadow_target" 2>"$cfg/clean-shadow.err") || status=$?
			if [ "$status" -ne "$clean_shadow_status" ] || [ "$clean_shadow_out" != "$clean_shadow_verdict" ] ||
				[ "$(grep -v ': Duplicate line for path ' "$cfg/clean-shadow.err" || :)" != "$clean_shadow_plain" ]; then
				echo "FAIL: plain --check must keep its verdict lines ($clean_shadow_what)"
				fail=1
			fi
		done
	fi
fi
rm -rf "$clean_shadow_root" "$clean_shadow_conf" "$cfg/clean-shadow.err" "$cfg/clean-shadow.probe"
configured_age=$(printf '%s\n' "$rules" | grep '^d ')
pr() { shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules; }
setdf ' 50%     -'
status=0; low=$(pr 2>"$cfg/pr.err") || status=$?
[ "$status" = 0 ] && [ "$(printf '%s\n' "$low" | grep '^d ')" = "$configured_age" ] &&
	[ "$(cat "$cfg/pr.err")" = 'tmpcleaner: /tmp is 50% full (blocks 50%, inodes 0%), below 90%; keeping the configured age' ] || {
	echo "FAIL: 50% blocks and '-' inodes should keep the configured age and report usage in --print-rules"
	fail=1
}
rm -f "$cfg/pr.err"
# Unlimited tmpfs and ramfs print '-' for block usage too; it counts as 0.
setdf ' -     -'
status=0; low=$(pr 2>"$cfg/pr.err") || status=$?
[ "$status" = 0 ] && [ "$(printf '%s\n' "$low" | grep '^d ')" = "$configured_age" ] &&
	[ "$(cat "$cfg/pr.err")" = 'tmpcleaner: /tmp is 0% full (blocks 0%, inodes 0%), below 90%; keeping the configured age' ] || {
	echo "FAIL: '-' blocks and '-' inodes should count as 0 and keep the configured age"
	fail=1
}
rm -f "$cfg/pr.err"
setdf ' 50%     -'
shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --dry-run 2>&1 >/dev/null |
	grep -Fxq 'tmpcleaner: /tmp is 50% full (blocks 50%, inodes 0%), below 90%; keeping the configured age' || {
	echo "FAIL: --dry-run should report below-threshold usage"
	fail=1
}
shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --print-in-use0 2>&1 >/dev/null |
	grep -Fxq 'tmpcleaner: /tmp is 50% full (blocks 50%, inodes 0%), below 90%; keeping the configured age' || {
	echo "FAIL: --print-in-use0 should report below-threshold usage"
	fail=1
}
{ shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --check "$dir/old.txt" 2>&1 >/dev/null || :; } |
	grep -Fxq 'tmpcleaner: /tmp is 50% full (blocks 50%, inodes 0%), below 90%; keeping the configured age' || {
	echo "FAIL: --check should report below-threshold usage"
	fail=1
}
lowscratch=$(mktemp -d /tmp/tmpcleaner-low.XXXXXX)
sed "s#$dir#$lowscratch#" "$conf" > "$cfg/low.conf"
low_err=$(shim env TMPCLEANER_METRICS=$cfg/pressure.prom TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$cfg/low.conf" sh "$here/tmpcleaner" 2>&1 >/dev/null)
[ "$low_err" = 'tmpcleaner: 0 files and 0 directories disappeared during the run' ] &&
	grep -Fxq 'tmpcleaner_pressure_mode_active 0' "$cfg/pressure.prom" || {
	echo "FAIL: a real run below the pressure threshold must not log the below-threshold line"
	fail=1
}
for case_ in ' 90%     -' ' 95%     -' ' 50%   95%' ' 95%   50%' ' -   95%'; do
	setdf "$case_"
	status=0; high=$(pr 2>/dev/null) || status=$?
	[ "$status" = 0 ] && printf '%s\n' "$high" | grep -Eq "^d $dir - - - amM:30m$" || {
		echo "FAIL: pressure mode should switch to 30m for df line '$case_'"
		fail=1
	}
	status=0
	shim env TMPCLEANER_METRICS=$cfg/pressure.prom TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m \
		TMPCLEANER_CONF="$cfg/low.conf" sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 0 ] || ! grep -Fxq 'tmpcleaner_pressure_mode_active 1' "$cfg/pressure.prom" ||
		! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/pressure.prom" ||
		! grep -Fxq 'tmpcleaner_removed_files 0' "$cfg/pressure.prom" ||
		! grep -Fxq 'tmpcleaner_removed_directories 0' "$cfg/pressure.prom"; then
		echo "FAIL: pressure metrics must record the selected override ($case_)"
		fail=1
	fi
done
# The JSON run and preview records carry pressure_active, matching the metrics gauge.
for pressure_json_case in '95%|true|1' '50%|false|0'; do
	setdf " ${pressure_json_case%%|*}     -"
	pressure_json_want=${pressure_json_case#*|}
	pressure_json_gauge=${pressure_json_want#*|}
	pressure_json_want=${pressure_json_want%|*}
	pressure_json_tail=",\"counts_available\":true,\"pressure_active\":$pressure_json_want,\"partial_protection_walk\":false}"
	rm -f "$cfg/pressure.prom"
	status=0
	shim env FIND_SHIM_ROOT="$dir" TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/pressure.prom TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m \
		TMPCLEANER_CONF="$cfg/low.conf" sh "$here/tmpcleaner" >/dev/null 2>"$cfg/pressure-json.err" || status=$?
	if [ "$status" -ne 0 ] || ! grep -Fxq "tmpcleaner_pressure_mode_active $pressure_json_gauge" "$cfg/pressure.prom" ||
		[ "$(grep '^[{]' "$cfg/pressure-json.err")" != '{"tmpcleaner":"run","exit_status":0,"failure":null,"removed_files":0,"removed_directories":0,"removed_bytes":0'"$pressure_json_tail" ]; then
		echo "FAIL: the JSON run record must report pressure_active $pressure_json_want like the metrics gauge ($pressure_json_case)"
		fail=1
	fi
	status=0
	shim env FIND_SHIM_ROOT="$dir" TMPCLEANER_SUMMARY=json TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m \
		TMPCLEANER_CONF="$cfg/low.conf" sh "$here/tmpcleaner" --dry-run >/dev/null 2>"$cfg/pressure-json.err" || status=$?
	pressure_json_record=$(grep '^[{]' "$cfg/pressure-json.err" || :)
	case "$pressure_json_record" in
		'{"tmpcleaner":"preview","exit_status":0,"failure":null,'*"$pressure_json_tail") pressure_json_ok=1 ;;
		*) pressure_json_ok=0 ;;
	esac
	if [ "$status" -ne 0 ] || [ "$pressure_json_ok" != 1 ] || [ "$(grep -c '^[{]' "$cfg/pressure-json.err")" -ne 1 ]; then
		echo "FAIL: the JSON preview record must report pressure_active $pressure_json_want ($pressure_json_case)"
		fail=1
	fi
done
rm -f "$cfg/pressure-json.err"
rm -rf "$lowscratch" "$cfg/low.conf"
setdf ' 50%   95%'
pr 2>&1 >/dev/null | grep -Fxq 'tmpcleaner: /tmp is 95% full (blocks 50%, inodes 95%), using age 30m' || {
	echo "FAIL: pressure message should report both values"
	fail=1
}
setdf ' 95%     -'
no_age_root=$(mktemp -d "$dir/no-age-pressure.XXXXXX")
no_age_rules "$no_age_root" 6h > "$cfg/no-age.conf"
status=0
pressure_no_age_out=$(shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$cfg/no-age.conf" \
	sh "$here/tmpcleaner" --print-rules 2>"$cfg/no-age.err") || status=$?
pressure_no_age_rules=$(printf '%s\n' "$pressure_no_age_out" | grep '^[dD]' || :)
pressure_no_age_expected=$(no_age_rules "$no_age_root" 30m)
if [ "$status" -ne 0 ] || [ "$pressure_no_age_rules" != "$pressure_no_age_expected" ] ||
	[ "$(cat "$cfg/no-age.err")" != 'tmpcleaner: /tmp is 95% full (blocks 95%, inodes 0%), using age 30m' ]; then
	echo "FAIL: pressure override should leave rules without an age unchanged"
	fail=1
fi
for no_age_sub in plain omitted dquoted squoted empty hex hex-upper oct u16 u32 qhex qoct bigd-hex aged; do
	mkdir -p "$no_age_root/$no_age_sub"
	touch "$no_age_root/$no_age_sub/old"
	old "$no_age_root/$no_age_sub/old"
done
status=0
shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF="$cfg/no-age.conf" \
	sh "$here/tmpcleaner" >/dev/null 2>"$cfg/no-age.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$no_age_root/aged/old" ]; then
	echo "FAIL: pressure override should clean aged directories alongside unaged rules"
	fail=1
fi
for no_age_sub in plain omitted dquoted squoted empty hex hex-upper oct u16 u32 qhex qoct bigd-hex; do
	if [ ! -f "$no_age_root/$no_age_sub/old" ]; then
		echo "FAIL: pressure override must not enable cleanup for unaged rule ($no_age_sub)"
		fail=1
	fi
done
rm -rf "$no_age_root" "$cfg/no-age.conf" "$cfg/no-age.err"
if shim env TMPCLEANER_AGE=bogus TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" ||
	[ "$(cat "$cfg/bad.err")" != 'tmpcleaner: invalid TMPCLEANER_AGE: bogus' ]; then
	echo "FAIL: invalid TMPCLEANER_AGE should fail under pressure too"
	fail=1
fi
if shim env TMPCLEANER_FULL_PERCENT=101 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" ||
	[ "$(cat "$cfg/bad.err")" != 'tmpcleaner: invalid TMPCLEANER_FULL_PERCENT: 101' ]; then
	echo "FAIL: invalid pressure threshold should fail"
	fail=1
fi
if shim env TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_FULL_AGE='1h; x' TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" ||
	[ "$(cat "$cfg/bad.err")" != 'tmpcleaner: invalid TMPCLEANER_FULL_AGE: 1h; x' ]; then
	echo "FAIL: invalid pressure age should fail"
	fail=1
fi
# The checks are anchored regexes: pin the values just outside and inside them.
for badvar in TMPCLEANER_AGE= TMPCLEANER_FULL_PERCENT=0 TMPCLEANER_FULL_PERCENT=01 TMPCLEANER_FULL_PERCENT= TMPCLEANER_FULL_AGE=; do
	status=0
	shim env "$badvar" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" || status=$?
	if [ "$status" -ne 1 ] || [ "$(cat "$cfg/bad.err")" != "tmpcleaner: invalid ${badvar%%=*}: ${badvar#*=}" ]; then
		echo "FAIL: boundary value $badvar should be rejected"
		fail=1
	fi
done
# systemd-tmpfiles rejects an age that overflows its microsecond counter only
# after the in-use scan; the validator must stop such a value first.
for badvar in TMPCLEANER_AGE=99999999999999999999d TMPCLEANER_FULL_AGE=99999999999999999999d \
	TMPCLEANER_AGE=9000000000000000000us TMPCLEANER_FULL_AGE=9000000000000000000 TMPCLEANER_AGE=14880953w; do
	status=0
	shim env "$badvar" TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" || status=$?
	if [ "$status" -ne 1 ] || [ "$(cat "$cfg/bad.err")" != "tmpcleaner: invalid ${badvar%%=*}: ${badvar#*=}" ]; then
		echo "FAIL: overflowing duration $badvar should be rejected"
		fail=1
	fi
	status=0
	shim env "$badvar" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
	[ "$status" = 2 ] || {
		echo "FAIL: overflowing duration $badvar should make --check exit 2"
		fail=1
	}
done
for goodvar in TMPCLEANER_AGE=999999w TMPCLEANER_FULL_AGE=999999w TMPCLEANER_AGE=8999999999999998976us \
	TMPCLEANER_AGE=00000000000000000000001d TMPCLEANER_AGE=14880952w; do
	status=0
	shim env "$goodvar" TMPCLEANER_FULL_PERCENT=100 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" || status=$?
	if [ "$status" -ne 0 ] || grep -q 'invalid' "$cfg/bad.err"; then
		echo "FAIL: representable duration $goodvar should be accepted"
		fail=1
	fi
done
status=0
shim env TMPCLEANER_FULL_PERCENT=100 TMPCLEANER_FULL_AGE=1800 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" || status=$?
if [ "$status" -ne 0 ] || grep -q 'invalid' "$cfg/bad.err"; then
	echo 'FAIL: TMPCLEANER_FULL_PERCENT=100 with a unitless TMPCLEANER_FULL_AGE should be accepted'
	fail=1
fi
for badvar in "TMPCLEANER_FULL_PERCENT=abc" "TMPCLEANER_FULL_AGE=bogus"; do
	status=0
	shim env "$badvar" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules >/dev/null 2>&1 || status=$?
	[ "$status" = 1 ] || {
		echo "FAIL: lone invalid $badvar should exit 1"
		fail=1
	}
	status=0
	shim env "$badvar" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
	[ "$status" = 2 ] || {
		echo "FAIL: lone invalid $badvar should make --check exit 2"
		fail=1
	}
done
percent_only=$(shim env TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules 2>"$cfg/percent_only.err")
age_only=$(shim env TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules 2>"$cfg/age_only.err")
[ "$(cat "$cfg/percent_only.err")" = 'tmpcleaner: pressure mode needs both TMPCLEANER_FULL_PERCENT and TMPCLEANER_FULL_AGE; ignoring TMPCLEANER_FULL_PERCENT' ] &&
	[ "$(cat "$cfg/age_only.err")" = 'tmpcleaner: pressure mode needs both TMPCLEANER_FULL_PERCENT and TMPCLEANER_FULL_AGE; ignoring TMPCLEANER_FULL_AGE' ] || {
	echo "FAIL: lone pressure variable should print a warning"
	fail=1
}
rm -f "$cfg/percent_only.err" "$cfg/age_only.err"
: > "$cfg/journal.err"
: > "$cfg/journal.other"
journal_stream=$(stat -L -c '%d:%i' "$cfg/journal.err")
journal_other=$(stat -L -c '%d:%i' "$cfg/journal.other")
status=0
JOURNAL_STREAM=$journal_stream TMPCLEANER_LIST=bogus TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-rules >/dev/null 2>"$cfg/journal.err" || status=$?
if [ "$status" -ne 1 ] ||
	[ "$(cat "$cfg/journal.err")" != '<3>tmpcleaner: invalid TMPCLEANER_LIST (expected 1, top, nul or empty)' ]; then
	echo "FAIL: JOURNAL_STREAM matching stderr should prefix errors with <3>"
	fail=1
fi
for journal_sources_mode in clean --dry-run -h --help; do
	case "$journal_sources_mode" in
		clean) set -- ;;
		*) set -- "$journal_sources_mode" ;;
	esac
	status=0
	JOURNAL_STREAM=$journal_stream MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf \
		sh "$here/tmpcleaner" "$@" --with-sources >"$cfg/journal.out" 2>"$cfg/journal.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/journal.out" ] ||
		[ "$(cat "$cfg/journal.err")" != '<3>tmpcleaner: --with-sources requires --print-rules or --check' ]; then
		echo "FAIL: JOURNAL_STREAM matching stderr should prefix --with-sources error with <3> ($journal_sources_mode)"
		fail=1
	fi
done
JOURNAL_STREAM=$journal_stream shim env TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-rules >/dev/null 2>"$cfg/journal.err"
if [ "$(cat "$cfg/journal.err")" != '<4>tmpcleaner: pressure mode needs both TMPCLEANER_FULL_PERCENT and TMPCLEANER_FULL_AGE; ignoring TMPCLEANER_FULL_PERCENT' ]; then
	echo "FAIL: JOURNAL_STREAM matching stderr should prefix warnings with <4>"
	fail=1
fi
status=0
JOURNAL_STREAM=$journal_other TMPCLEANER_LIST=bogus TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-rules >/dev/null 2>"$cfg/journal.err" || status=$?
if [ "$status" -ne 1 ] ||
	[ "$(cat "$cfg/journal.err")" != 'tmpcleaner: invalid TMPCLEANER_LIST (expected 1, top, nul or empty)' ]; then
	echo "FAIL: JOURNAL_STREAM naming another file should not prefix errors"
	fail=1
fi
for journal_sources_mode in clean --help; do
	case "$journal_sources_mode" in
		clean) set -- ;;
		*) set -- "$journal_sources_mode" ;;
	esac
	status=0
	JOURNAL_STREAM=$journal_other MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf \
		sh "$here/tmpcleaner" "$@" --with-sources >"$cfg/journal.out" 2>"$cfg/journal.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/journal.out" ] ||
		[ "$(cat "$cfg/journal.err")" != 'tmpcleaner: --with-sources requires --print-rules or --check' ]; then
		echo "FAIL: JOURNAL_STREAM naming another file should not prefix --with-sources error ($journal_sources_mode)"
		fail=1
	fi
done
JOURNAL_STREAM=$journal_other shim env TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-rules >/dev/null 2>"$cfg/journal.err"
if [ "$(cat "$cfg/journal.err")" != 'tmpcleaner: pressure mode needs both TMPCLEANER_FULL_PERCENT and TMPCLEANER_FULL_AGE; ignoring TMPCLEANER_FULL_PERCENT' ]; then
	echo "FAIL: JOURNAL_STREAM naming another file should not prefix warnings"
	fail=1
fi
rm -f "$cfg/journal.err" "$cfg/journal.other" "$cfg/journal.out"
for partial_rules in "$percent_only" "$age_only"; do
	[ "$(printf '%s\n' "$partial_rules" | grep '^d ')" = "$configured_age" ] || {
		echo "FAIL: pressure mode needs both variables to change the age"
		fail=1
	}
done
# df failures abort every mode: garbage output and a non-zero df status.
for bad in ' x%  y%' ' 50%' ' 50% 20% 3%' '50% -x'; do
	setdf "$bad"
	for mode in --print-rules --dry-run; do
		status=0; pr_out=$(shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" $mode 2>&1) || status=$?
		[ "$status" = 1 ] && printf '%s\n' "$pr_out" | grep -Fq 'cannot read /tmp usage' || {
			echo "FAIL: unparseable df output '$bad' should abort $mode with exit 1"
			fail=1
		}
	done
done
setdf ' 50%     -' 1
for mode in --print-rules --dry-run; do
	status=0; shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" $mode >/dev/null 2>&1 || status=$?
	[ "$status" = 1 ] || {
		echo "FAIL: failing df should abort $mode with exit 1"
		fail=1
	}
done
failscratch=$(mktemp -d /tmp/tmpcleaner-dffail.XXXXXX)
failconf=$cfg/dffail.conf
sed "s#$dir#$failscratch#" "$conf" > "$failconf"
printf '%s' "$(cat "$failconf")" > "$failconf"
touch "$failscratch/old.txt"; old "$failscratch/old.txt"
for badstate in ' 50%     -|1' ' x%  y%|0'; do
	setdf "${badstate%|*}" "${badstate#*|}"
	printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
	status=0; shim env TMPCLEANER_METRICS=$cfg/failure.prom TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$failconf sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
	[ "$status" = 1 ] && [ -e "$failscratch/old.txt" ] && failure_metrics_ok &&
		grep -Fxq 'tmpcleaner_last_failure{category="config"} 0' "$cfg/failure.prom" &&
		grep -Fxq 'tmpcleaner_last_failure{category="protection"} 0' "$cfg/failure.prom" &&
		grep -Fxq 'tmpcleaner_last_failure{category="stale-snapshot"} 0' "$cfg/failure.prom" &&
		grep -Fxq 'tmpcleaner_last_failure{category="backend"} 0' "$cfg/failure.prom" &&
		grep -Fxq 'tmpcleaner_last_failure{category="signal"} 0' "$cfg/failure.prom" &&
		grep -Fxq 'tmpcleaner_last_failure{category="error"} 1' "$cfg/failure.prom" || {
		echo "FAIL: df error should abort the real run and keep old files ($badstate)"
		fail=1
	}
	# An unclassified failure after validation reports the documented "error" class.
	status=0; summary_err=$(shim env TMPCLEANER_SUMMARY=json TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$failconf sh "$here/tmpcleaner" 2>&1 >/dev/null) || status=$?
	[ "$status" = 1 ] && printf '%s\n' "$summary_err" | grep -Fq '{"tmpcleaner":"run","exit_status":1,"failure":"error",' &&
		printf '%s\n' "$summary_err" | grep -Fq '"counts_available":false,"pressure_active":false,"partial_protection_walk":null}' || {
		echo "FAIL: df error should report failure \"error\" in the JSON summary ($badstate)"
		fail=1
	}
	status=0; shim env TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m TMPCLEANER_CONF=$failconf sh "$here/tmpcleaner" --check "$failscratch/old.txt" >/dev/null 2>&1 || status=$?
	[ "$status" = 2 ] || {
		echo "FAIL: df error should make --check exit 2 ($badstate), got $status"
		fail=1
	}
done
rm -rf "$failscratch"
setdf ' 50%     -'
printf '%s\n' "$rules" | grep -Fxq "x \"$dir/open a%%b.txt\"" || {
	echo "FAIL: printed rules should exclude the held file"
	fail=1
}
if [ "$sockbatch_running" = 1 ] && { ! printf '%s\n' "$rules" | grep -Fxq "x \"$dir/s'1\"" ||
	! printf '%s\n' "$rules" | grep -Fxq "x \"$dir/b205\""; }; then
	echo "FAIL: printed rules should exclude the single-quoted socket and a socket past the 200-path flush"
	fail=1
fi
[ -e "$dir/old.txt" ] || {
	echo "FAIL: printing rules should keep old.txt"
	fail=1
}
[ "$fail" = 0 ] || exit 1

# Print the "preview" JSON record that matches the prose summary in $1, with exit
# status $2, failure $3, and optional partial_protection_walk $4 (false by default);
# print nothing unless $1 holds exactly one prose summary.
expected_preview_record() {
	LC_ALL=C gawk -v status="$2" -v failure="$3" -v partial="${4:-false}" '
		match($0, /^tmpcleaner: would remove ([0-9]+) files and ([0-9]+) directories \(about ([0-9]+) bytes\)$/, m) {
			n++; files = m[1]; directories = m[2]; bytes = m[3]
		}
		END {
			if (n == 1)
				printf "{\"tmpcleaner\":\"preview\",\"exit_status\":%d,\"failure\":%s,\"would_remove_files\":%s,\"would_remove_directories\":%s,\"would_remove_bytes\":%s,\"counts_available\":true,\"pressure_active\":false,\"partial_protection_walk\":%s}\n", status, failure, files, directories, bytes, partial
		}
	' "$1"
}

# The service's argument-free invocation can rehearse through its environment,
# and its JSON record carries the would-remove counts of the prose summary.
status=0
FIND_SHIM_ROOT="$dir" TMPCLEANER_PREVIEW=1 TMPCLEANER_METRICS=$cfg/preview.prom TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
preview_record=$(expected_preview_record "$cfg/preview.err" 0 null)
if [ "$status" -ne 0 ] || [ ! -e "$dir/old.txt" ] || [ -e "$cfg/preview.prom" ] ||
	! grep -Fxq 'tmpcleaner: TMPCLEANER_PREVIEW=1: previewing only, nothing is removed' "$cfg/preview.err" ||
	[ "$(grep -Fc 'tmpcleaner: TMPCLEANER_PREVIEW=1:' "$cfg/preview.err")" -ne 1 ] ||
	! grep -Fq "Would remove \"$dir/old.txt\"" "$cfg/preview.err" ||
	! grep -q '^tmpcleaner: would remove [1-9][0-9]* files' "$cfg/preview.err" ||
	[ -z "$preview_record" ] || [ "$(grep '^[{]' "$cfg/preview.err")" != "$preview_record" ] ||
	[ -s "$cfg/preview.out" ]; then
	echo 'FAIL: environment preview must announce dry-run without removals or metrics, and print one preview record matching the summary'
	fail=1
fi
status=0
TMPCLEANER_PREVIEW=1 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" \
	"--prefix=$dir" "--exclude-prefix=$dir/old.txt" \
	>"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dir/old.txt" ] || [ ! -e "$dir/weirdX" ] ||
	grep -Fq "Would remove \"$dir/old.txt\"" "$cfg/preview.err" ||
	! grep -Fq "Would remove \"$dir/weirdX\"" "$cfg/preview.err"; then
	echo 'FAIL: environment preview must preserve prefix and exclusion arguments without removing files'
	fail=1
fi
status=0
TMPCLEANER_PREVIEW=1 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run \
	>"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dir/old.txt" ] ||
	grep -Fq 'TMPCLEANER_PREVIEW=1:' "$cfg/preview.err" ||
	! grep -Fq "Would remove \"$dir/old.txt\"" "$cfg/preview.err" || grep -q '^[{]' "$cfg/preview.err"; then
	echo 'FAIL: environment preview must leave an explicit --dry-run unchanged, without JSON unless requested'
	fail=1
fi
rm -f "$cfg/preview.prom"
for fail_preview_mode in dry preview; do
	status=0
	case "$fail_preview_mode" in
		dry)
			FIND_SHIM_ROOT="$dir" CLEAN_SHIM_STATUS=65 TMPCLEANER_METRICS=$cfg/preview.prom TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --dry-run >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
			;;
		preview)
			FIND_SHIM_ROOT="$dir" CLEAN_SHIM_STATUS=65 TMPCLEANER_PREVIEW=1 TMPCLEANER_METRICS=$cfg/preview.prom TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
			;;
	esac
	if [ "$status" -ne 65 ] || [ ! -e "$dir/old.txt" ] || [ -e "$cfg/preview.prom" ] ||
		grep -Fq 'would remove' "$cfg/preview.err" || [ -s "$cfg/preview.out" ] ||
		[ "$(grep '^[{]' "$cfg/preview.err")" != '{"tmpcleaner":"preview","exit_status":65,"failure":"backend","would_remove_files":0,"would_remove_directories":0,"would_remove_bytes":0,"counts_available":false,"pressure_active":false,"partial_protection_walk":false}' ]; then
		echo "FAIL: non-73 backend failure in $fail_preview_mode must propagate status without a zero-removal summary or metrics, and print a backend preview record without counts"
		fail=1
	fi
done
for partial_preview_mode in dry preview; do
	status=0
	case "$partial_preview_mode" in
		dry)
			FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_STATUS=73 TMPCLEANER_METRICS=$cfg/preview.prom TMPCLEANER_SUMMARY=json \
				TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
			;;
		preview)
			FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_STATUS=73 TMPCLEANER_PREVIEW=1 TMPCLEANER_METRICS=$cfg/preview.prom TMPCLEANER_SUMMARY=json \
				TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
			;;
	esac
	preview_record=$(expected_preview_record "$cfg/preview.err" 73 '"backend"')
	if [ "$status" -ne 73 ] || [ ! -e "$dir/old.txt" ] || [ -e "$cfg/preview.prom" ] ||
		! grep -Fq "Would remove \"$dir/old.txt\"" "$cfg/preview.err" ||
		! grep -q '^tmpcleaner: would remove [1-9][0-9]* files and [0-9][0-9]* directories' "$cfg/preview.err" ||
		[ -z "$preview_record" ] || [ "$(grep '^[{]' "$cfg/preview.err")" != "$preview_record" ] || [ -s "$cfg/preview.out" ]; then
		echo "FAIL: backend status 73 in $partial_preview_mode must keep the partial removal summary, exit 73, write no metrics, and report the counts in a backend preview record"
		fail=1
	fi
done
for preview_path in "$dir/old.txt" "$dir/new.txt"; do
	status=0
	check_out=$(TMPCLEANER_PREVIEW=1 TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$preview_path" \
		2>"$cfg/preview.err") || status=$?
	expected_status=0 expected_out="would be removed: $preview_path"
	if [ "$preview_path" = "$dir/new.txt" ]; then
		expected_status=1 expected_out="kept: $preview_path"
	fi
	if [ "$status" -ne "$expected_status" ] || [ "$check_out" != "$expected_out" ] ||
		[ ! -e "$preview_path" ] || grep -Fq 'TMPCLEANER_PREVIEW=1:' "$cfg/preview.err" || grep -q '^[{]' "$cfg/preview.err"; then
		echo 'FAIL: environment preview must preserve --check verdicts and exit statuses, without a JSON record'
		fail=1
	fi
done
for preview_bad_arg in --bogus --with-sources --print-bogus dup-from0 prefix-in-use0; do
	case "$preview_bad_arg" in
		--with-sources)
			set -- --with-sources
			expected_err='tmpcleaner: --with-sources requires --print-rules or --check'
			;;
		dup-from0)
			set -- --exclude-from0=- --exclude-from0=-
			expected_err='tmpcleaner: --exclude-from0=- may only be specified once'
			;;
		prefix-in-use0)
			set -- --prefix=/tmp --print-in-use0
			expected_err='tmpcleaner: --print-in-use0 accepts no other arguments'
			;;
		*)
			set -- "$preview_bad_arg"
			expected_err="tmpcleaner: unsupported argument: $preview_bad_arg"
			;;
	esac
	rm -f "$cfg/preview.prom" "$cfg/preview.clean"
	status=0
	TMPCLEANER_PREVIEW=1 TMPCLEANER_METRICS=$cfg/preview.prom TMPCLEANER_SUMMARY=json \
		TMPCLEANER_CONF=$conf CLEAN_SHIM_MARKER=$cfg/preview.clean \
		sh "$here/tmpcleaner" "$@" >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
	if [ "$status" -ne 2 ] || [ ! -e "$dir/old.txt" ] || [ -e "$cfg/preview.prom" ] || [ -e "$cfg/preview.clean" ] ||
		[ -s "$cfg/preview.out" ] || [ "$(cat "$cfg/preview.err")" != "$expected_err" ] ||
		grep -Fq 'TMPCLEANER_PREVIEW=1:' "$cfg/preview.err" || grep -q '^[{]' "$cfg/preview.err"; then
		echo "FAIL: TMPCLEANER_PREVIEW=1 with invalid CLI argument $preview_bad_arg must exit 2 without notice, JSON, metrics, or cleanup"
		fail=1
	fi
done
for preview_option in 0 2 yes 01; do
	for preview_mode in clean check; do
		set --
		expected_status=1
		if [ "$preview_mode" = check ]; then
			set -- --check "$dir/old.txt"
			expected_status=2
		fi
		status=0
		TMPCLEANER_PREVIEW=$preview_option TMPCLEANER_CONF=$conf CLEAN_SHIM_MARKER=$cfg/preview.clean \
			sh "$here/tmpcleaner" "$@" >"$cfg/preview.out" 2>"$cfg/preview.err" || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$dir/old.txt" ] || [ -e "$cfg/preview.clean" ] ||
			! grep -Fq 'invalid TMPCLEANER_PREVIEW (expected 1 or empty)' "$cfg/preview.err"; then
			echo "FAIL: invalid preview option $preview_option must stop $preview_mode before cleaning"
			fail=1
		fi
	done
done

status=0
preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run 2>&1) || status=$?
preview_files=$(printf '%s\n' "$preview" | grep -c '^Would remove ".*"$')
preview_dirs=$(printf '%s\n' "$preview" | grep -c '^Would remove directory ".*"$')
# A directory that keeps an entry is announced but not counted, so the summary
# may hold fewer directories than the preview names.
summary_dirs=$(printf '%s\n' "$preview" | sed -n 's/^tmpcleaner: would remove [0-9]* files and \([0-9]*\) directories .*/\1/p')
if [ "$status" -ne 0 ] || ! { [ "$(printf '%s\n' "$preview" | grep -c '^tmpcleaner: would remove [0-9]')" = 1 ] &&
	printf '%s\n' "$preview" | grep -Eq "^tmpcleaner: would remove $(printf '%s\n' "$preview" | grep -c '^Would remove "') files and [0-9]+ directories \(about [0-9]+ bytes\)$" &&
	[ -n "$summary_dirs" ] && [ "$summary_dirs" -le "$preview_dirs" ] &&
	printf '%s\n' "$preview" | grep -Fxq "tmpcleaner:   $((preview_files + summary_dirs)) under $dir"; }; then
	echo "FAIL: preview should exit 0 and announce removal counts"
	fail=1
fi
echo "$preview" | grep -q 'Would remove.*old\.txt' || {
	echo "FAIL: preview should announce removal of old.txt"
	fail=1
}
[ -e "$dir/old.txt" ] || {
	echo "FAIL: old.txt should still exist"
	fail=1
}
status=0
TMPCLEANER_METRICS=$cfg/removable.prom TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 \
	> "$cfg/removable.out" 2> "$cfg/removable.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$cfg/removable.prom" ] ||
	[ ! -e "$dir/old.txt" ] || [ ! -d "$dir/olddir" ] ||
	! DIR=$dir LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["DIR"] }
		$0 == d "/old.txt" { old_file++ }
		$0 == d "/olddir" { old_dir++ }
		$0 == d "/olddir/f" { old_dir_file++ }
		$0 == d "/mixed" || $0 == d "/mixed/fresh" ||
		$0 == d "/open a%b.txt" || $0 == d "/new.txt" || $0 == d "/ghost" { bad++ }
		END { exit !(old_file == 1 && old_dir == 1 && old_dir_file == 1 && !bad) }
	' "$cfg/removable.out" || ! LC_ALL=C sort -zcu "$cfg/removable.out" ||
	[ "$(tail -c 1 "$cfg/removable.out" | od -An -tu1 | tr -d ' ')" != 0 ]; then
	echo 'FAIL: --print-removable0 must export sorted NUL records for removable paths without removing files or writing metrics'
	fail=1
fi
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 "--exclude-prefix=$dir/olddir" \
	> "$cfg/removable-excl.out" 2> "$cfg/removable-excl.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -d "$dir/olddir" ] || [ ! -e "$dir/olddir/f" ] ||
	! DIR=$dir LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["DIR"] }
		$0 == d "/old.txt" { old_file++ }
		$0 == d "/olddir" || index($0, d "/olddir/") == 1 { excluded++ }
		END { exit !(old_file == 1 && !excluded) }
	' "$cfg/removable-excl.out"; then
	echo 'FAIL: --print-removable0 --exclude-prefix must drop the excluded subtree without removing files'
	fail=1
fi
printf 'd %s - - - amM:12h\nd %s/olddir - - - amM:12h\n' "$dir" "$dir" > "$cfg/removable-prefix.conf"
status=0
FIND_SHIM_CHECK_LOG=$cfg/removable-prefix.walks TMPCLEANER_CONF=$cfg/removable-prefix.conf \
	sh "$here/tmpcleaner" --print-removable0 "--prefix=$dir/olddir" \
	> "$cfg/removable-prefix.out" 2> "$cfg/removable-prefix.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dir/old.txt" ] || [ ! -e "$dir/olddir/f" ] ||
	! grep -Fxq "$dir/olddir" "$cfg/removable-prefix.walks" || grep -Fxq "$dir" "$cfg/removable-prefix.walks" ||
	! DIR=$dir LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["DIR"] }
		$0 == d "/olddir/f" { old_dir_file++ }
		$0 != d "/olddir" && index($0, d "/olddir/") != 1 { outside++ }
		END { exit !(old_dir_file == 1 && !outside) }
	' "$cfg/removable-prefix.out"; then
	echo 'FAIL: --print-removable0 --prefix must walk and list only the matching subtree without removing files'
	fail=1
fi
printf '%s\0' "$dir/old.txt" > "$cfg/removable.from0"
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 "--exclude-from0=$cfg/removable.from0" \
	> "$cfg/removable-from0.out" 2> "$cfg/removable-from0.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dir/old.txt" ] || [ ! -d "$dir/olddir" ] || [ ! -e "$dir/olddir/f" ] ||
	! DIR=$dir LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["DIR"] }
		$0 == d "/old.txt" { excluded++ }
		$0 == d "/olddir" { old_dir++ }
		$0 == d "/olddir/f" { old_dir_file++ }
		END { exit !(old_dir == 1 && old_dir_file == 1 && !excluded) }
	' "$cfg/removable-from0.out"; then
	echo 'FAIL: --print-removable0 --exclude-from0 must drop listed paths without removing files'
	fail=1
fi
rm -f "$cfg/removable-prefix.conf" "$cfg/removable-prefix.out" "$cfg/removable-prefix.err" "$cfg/removable-prefix.walks" \
	"$cfg/removable.from0" "$cfg/removable-from0.out" "$cfg/removable-from0.err"
status=0
CLEAN_SHIM_STATUS=65 TMPCLEANER_METRICS=$cfg/removable.prom TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-fail.out" 2> "$cfg/removable-fail.err" || status=$?
if [ "$status" -ne 65 ] || [ -s "$cfg/removable-fail.out" ] || [ -e "$cfg/removable.prom" ] || [ ! -e "$dir/old.txt" ]; then
	echo 'FAIL: --print-removable0 must propagate failing systemd-tmpfiles status without output, removals, or metrics'
	fail=1
fi
# --print-removable0 takes only cleanup filters, and a tolerated status 73 keeps its records.
for extra in --dry-run extra; do
	status=0
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 "$extra" > "$cfg/removable-arg.out" 2> "$cfg/removable-arg.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/removable-arg.out" ] || ! grep -Fq "unsupported argument: $extra" "$cfg/removable-arg.err"; then
		echo "FAIL: --print-removable0 must reject the trailing argument $extra with exit 2"
		fail=1
	fi
done
status=0
CLEAN_SHIM_POST_STATUS=73 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-73.out" 2> "$cfg/removable-73.err" || status=$?
if [ "$status" -ne 73 ] || ! grep -Fq 'tmpcleaner: warning: --print-removable0 is advisory' "$cfg/removable-73.err" ||
	! DIR=$dir LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["DIR"] }
		$0 == d "/old.txt" { old_file++ }
		END { exit !(old_file == 1) }
	' "$cfg/removable-73.out"; then
	echo 'FAIL: --print-removable0 must warn, keep its records and exit 73 when the preview reports status 73'
	fail=1
fi
rm -f "$cfg/removable-arg.out" "$cfg/removable-arg.err" "$cfg/removable-73.out" "$cfg/removable-73.err"
for phase in before after; do
	: > "$cfg/removable.called"
	status=0
	FIND_SHIM_FAIL=snapshot-$phase-partial CLEAN_SHIM_MARKER=$cfg/removable.called \
		CLEAN_SHIM_STDOUT=backend-output CLEAN_SHIM_STDERR="Would remove \"$dir/old.txt\"" CLEAN_SHIM_STATUS=73 \
		TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-partial.out" 2> "$cfg/removable-partial.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/removable-partial.out" ] ||
		! grep -Fq "snapshot $phase the preview is incomplete" "$cfg/removable-partial.err"; then
		echo "FAIL: --print-removable0 must withhold all records when the walk $phase the preview is incomplete"
		fail=1
	fi
done
status=0
AWK_SHIM_UNREADABLE_SNAPSHOT=1 CLEAN_SHIM_STDERR="Would remove \"$dir/old.txt\"" CLEAN_SHIM_STATUS=0 \
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-partial.out" 2> "$cfg/removable-partial.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/removable-partial.out" ]; then
	echo 'FAIL: --print-removable0 must withhold all records when a snapshot cannot be read'
	fail=1
fi
# A snapshot whose sort fails stops every preview mode with a diagnostic. The
# backend marker tells the snapshot before the preview from the one after it.
cat > "$shimdir/sort" <<SHIM
#!/bin/sh
case "\$*" in
	*"-t   -k"*)
		phase=before
		[ ! -s "\$CLEAN_SHIM_MARKER" ] || phase=after
		if [ "\${SORT_SHIM_SNAPSHOT_FAIL:-}" = "\$phase" ]; then
			cat > /dev/null
			exit 1
		fi ;;
esac
if [ "\${SORT_SHIM_REMOVABLE_FAIL:-}" = 1 ]; then
	for arg do
		case "\$arg" in
			*/removable)
				"$(command -v sort)" "\$@" || exit \$?
				exit 2 ;;
		esac
	done
fi
exec "$(command -v sort)" "\$@"
SHIM
chmod +x "$shimdir/sort"
for snapshot_case in --dry-run:before --suggest-exclusions:before --suggest-exclusions:after \
	--print-removable0:before --print-removable0:after; do
	snapshot_mode=${snapshot_case%:*}
	old "$dir/old.txt"
	: > "$cfg/removable.called"
	status=0
	SORT_SHIM_SNAPSHOT_FAIL=${snapshot_case##*:} CLEAN_SHIM_MARKER=$cfg/removable.called \
		CLEAN_SHIM_STDERR="Would remove \"$dir/old.txt\"" CLEAN_SHIM_STATUS=0 \
		TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$snapshot_mode" > "$cfg/removable-partial.out" 2> "$cfg/removable-partial.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/removable-partial.out" ] || [ ! -e "$dir/old.txt" ] ||
		! grep -Fq "tmpcleaner: $snapshot_mode cannot snapshot the cleanup trees" "$cfg/removable-partial.err"; then
		echo "FAIL: $snapshot_mode must exit 1 with a diagnostic when the snapshot ${snapshot_case##*:} the preview fails"
		fail=1
	fi
done
old "$dir/old.txt"
rm -f "$cfg/removable.prom"
status=0
SORT_SHIM_REMOVABLE_FAIL=1 CLEAN_SHIM_STDERR="Would remove \"$dir/old.txt\"" CLEAN_SHIM_STATUS=0 \
	TMPCLEANER_METRICS=$cfg/removable.prom TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-partial.out" 2> "$cfg/removable-partial.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/removable-partial.out" ] || [ -e "$cfg/removable.prom" ] || [ ! -e "$dir/old.txt" ] ||
	[ "$(grep -Ec '^(<[0-9]+>)?tmpcleaner: ' "$cfg/removable-partial.err")" -ne 1 ] ||
	! grep -Fxq 'tmpcleaner: --print-removable0 cannot export removable paths' "$cfg/removable-partial.err"; then
	echo 'FAIL: --print-removable0 must exit 1 with empty stdout and a diagnostic when sorting its export fails'
	fail=1
fi
: > "$cfg/removable-partial.err"
removable_journal=$(stat -L -c '%d:%i' "$cfg/removable-partial.err")
status=0
JOURNAL_STREAM=$removable_journal SORT_SHIM_REMOVABLE_FAIL=1 CLEAN_SHIM_POST_STATUS=73 \
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-partial.out" 2> "$cfg/removable-partial.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/removable-partial.out" ] || [ ! -e "$dir/old.txt" ] ||
	[ "$(grep -c '^<3>tmpcleaner: ' "$cfg/removable-partial.err")" -ne 1 ] ||
	! grep -Fxq '<3>tmpcleaner: --print-removable0 cannot export removable paths' "$cfg/removable-partial.err"; then
	echo 'FAIL: --print-removable0 must tag its export-sort diagnostic and exit 1 even after backend status 73'
	fail=1
fi
rm -f "$shimdir/sort"
rm -f "$cfg/removable.called" "$cfg/removable-partial.out" "$cfg/removable-partial.err" "$cfg/removable.prom"
# A path holding a newline prints a second preview line naming new.txt, which
# is too young to remove: that forged line must never reach the list.
forge_top="$dir/forge${nl}Would remove \""
mkdir -p "$forge_top$dir"
touch "$forge_top$dir/new.txt"; old "$forge_top$dir/new.txt"
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-forge.out" 2> "$cfg/removable-forge.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dir/new.txt" ] ||
	! grep -Fq 'skipped' "$cfg/removable-forge.err" ||
	! DIR=$dir LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["DIR"] }
		$0 == d "/old.txt" { old_file++ }
		$0 == d "/new.txt" { forged++ }
		END { exit !(old_file == 1 && !forged) }
	' "$cfg/removable-forge.out"; then
	echo 'FAIL: --print-removable0 must skip preview lines a name with a newline could forge'
	fail=1
fi
# Only the second snapshot sees the CR name whose first fragment names a fresh
# sibling. The LF name above can also supply the last line of a dotted message.
cr_name="$dir/cr-sibling\".${cr}tail"
touch "$dir/cr-sibling"
removable_lines=$(printf 'Would remove file "%s".\nWould remove "%s".\nWould remove file "%s".\n' \
	"$dir/cr-sibling" "$dir/new.txt" "$dir/old.txt")
status=0
CLEAN_SHIM_MARKER=$cr_name CLEAN_SHIM_STDERR=$removable_lines CLEAN_SHIM_STATUS=0 TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --print-removable0 > "$cfg/removable-forge.out" 2> "$cfg/removable-forge.err" || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\0' "$dir/old.txt" | cmp -s - "$cfg/removable-forge.out" ||
	! grep -Eq 'tmpcleaner: --print-removable0 skipped .*carriage return' "$cfg/removable-forge.err"; then
	echo 'FAIL: --print-removable0 must skip CR and LF fragments and still export an unambiguous direct removal'
	fail=1
fi
rm -f "$dir/cr-sibling" "$cr_name"
# olddir/f has an old mtime and a recent ctime. Even the shipped rule's empty export must warn.
for removable_age in abcmBCM:12h abcmBCM:0 mM:12h; do
	printf 'd %s/olddir - - - %s\n' "$dir" "$removable_age" > "$cfg/removable-adv.conf"
	case "$removable_age" in
		abcmBCM:12h) : > "$cfg/removable-adv.expected" ;;
		*) printf '%s\0' "$dir/olddir/f" > "$cfg/removable-adv.expected" ;;
	esac
	status=0
	TMPCLEANER_CONF=$cfg/removable-adv.conf sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/removable.out" 2> "$cfg/removable.err" || status=$?
	if [ "$status" -ne 0 ] || ! cmp -s "$cfg/removable-adv.expected" "$cfg/removable.out" ||
		[ "$(grep -Fc 'tmpcleaner: warning: --print-removable0 is advisory' "$cfg/removable.err")" -ne 1 ] ||
		! grep -q 'is advisory.*concurrent changes.*never use the list as deletion input' "$cfg/removable.err"; then
		echo "FAIL: --print-removable0 with $removable_age must export the expected NUL records and warn once against using the list as deletion input"
		fail=1
	fi
done
rm -f "$cfg/removable-adv.conf" "$cfg/removable-adv.expected"
rm -rf "$forge_top" "$cfg/removable-forge.out" "$cfg/removable-forge.err"
rm -f "$cfg/removable.out" "$cfg/removable.err" "$cfg/removable-excl.out" "$cfg/removable-excl.err" "$cfg/removable-fail.out" "$cfg/removable-fail.err" "$cfg/removable.prom"
# The byte estimate counts only removable non-directory entries.
size_root=$(mktemp -d "$dir/dry-sizes.XXXXXX")
mkdir "$size_root/olddir"
head -c 1000 /dev/zero > "$size_root/a"
head -c 2345 /dev/zero > "$size_root/olddir/old file"
printf 'kept bytes' > "$size_root/fresh"
old "$size_root/a" "$size_root/olddir/old file" "$size_root/olddir"
printf 'd "%s" - - - amM:12h\n' "$size_root" > "$cfg/dry-size.conf"
status=0
TMPCLEANER_CONF=$cfg/dry-size.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/dry-size.out" 2> "$cfg/dry-size.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/dry-size.out" ] ||
	! grep -Fxq 'tmpcleaner: would remove 2 files and 1 directories (about 3345 bytes)' "$cfg/dry-size.err" ||
	[ ! -f "$size_root/a" ] || [ ! -f "$size_root/olddir/old file" ] || [ ! -f "$size_root/fresh" ]; then
	echo 'FAIL: --dry-run must estimate apparent bytes without deleting files'
	fail=1
fi
printf 'f %s\0%s' "$size_root/a" "f $size_root/fresh" > "$cfg/before-trunc"
printf '1000 f %s\0%s' "$size_root/a" "2345 f $size_root/olddir/old file" > "$cfg/sizes-trunc"
printf 'alice' > "$cfg/owners-trunc-name"
printf 'alice\0' > "$cfg/owners-trunc-owner"
printf 'alice\0%s' "$size_root/a" > "$cfg/owners-trunc-path"
for dry_fail_kind in before-dir before-trunc sizes-dir sizes-trunc owners-dir owners-trunc-name owners-trunc-owner owners-trunc-path; do
	dry_fail_group=
	case "$dry_fail_kind" in
		before-dir) dry_fail_shim=AWK_SHIM_BEFORE=$cfg ;;
		before-trunc) dry_fail_shim=AWK_SHIM_BEFORE=$cfg/before-trunc ;;
		sizes-dir) dry_fail_shim=AWK_SHIM_SIZES=$cfg ;;
		sizes-trunc) dry_fail_shim=AWK_SHIM_SIZES=$cfg/sizes-trunc ;;
		owners-dir) dry_fail_shim=AWK_SHIM_OWNERS=$cfg; dry_fail_group=owner ;;
		owners-trunc-name) dry_fail_shim=AWK_SHIM_OWNERS=$cfg/owners-trunc-name; dry_fail_group=owner ;;
		owners-trunc-owner) dry_fail_shim=AWK_SHIM_OWNERS=$cfg/owners-trunc-owner; dry_fail_group=owner ;;
		owners-trunc-path) dry_fail_shim=AWK_SHIM_OWNERS=$cfg/owners-trunc-path; dry_fail_group=owner ;;
	esac
	# TMPCLEANER_PREVIEW=1 wraps a plain run in the same --dry-run summary; its
	# preview notice is not a failure diagnostic.
	for dry_fail_mode in --dry-run TMPCLEANER_PREVIEW=1; do
		status=0
		if [ "$dry_fail_mode" = --dry-run ]; then
			env "$dry_fail_shim" TMPCLEANER_TOP_GROUP="$dry_fail_group" TMPCLEANER_CONF="$cfg/dry-size.conf" sh "$here/tmpcleaner" --dry-run \
				> "$cfg/dry-size.out" 2> "$cfg/dry-size.err" || status=$?
		else
			env "$dry_fail_shim" TMPCLEANER_TOP_GROUP="$dry_fail_group" TMPCLEANER_PREVIEW=1 TMPCLEANER_CONF="$cfg/dry-size.conf" sh "$here/tmpcleaner" \
				> "$cfg/dry-size.out" 2> "$cfg/dry-size.err" || status=$?
		fi
		if [ "$status" -ne 1 ] || [ -s "$cfg/dry-size.out" ] ||
			grep -Fq 'tmpcleaner: would remove ' "$cfg/dry-size.err" ||
			[ "$(grep '^tmpcleaner: ' "$cfg/dry-size.err" | grep -cvFx 'tmpcleaner: TMPCLEANER_PREVIEW=1: previewing only, nothing is removed')" -ne 1 ] ||
			! grep -Fxq 'tmpcleaner: --dry-run cannot summarize the preview' "$cfg/dry-size.err" ||
			[ ! -f "$size_root/a" ] || [ ! -f "$size_root/olddir/old file" ] || [ ! -f "$size_root/fresh" ]; then
			echo "FAIL: --dry-run must fail closed with one diagnostic and no summary on loader error ($dry_fail_kind, $dry_fail_mode)"
			fail=1
		fi
	done
done
# A preview whose summary fails reports a generic failure without counts, even
# after a backend status 73 that would otherwise keep them.
for dry_fail_status in 0 73; do
	for dry_fail_mode in --dry-run TMPCLEANER_PREVIEW=1; do
		set --
		dry_fail_preview=1
		if [ "$dry_fail_mode" = --dry-run ]; then
			set -- --dry-run
			dry_fail_preview=
		fi
		for dry_fail_shim in "AWK_SHIM_SIZES=$cfg" "AWK_SHIM_OWNERS=$cfg"; do
			dry_fail_group=
			case "$dry_fail_shim" in AWK_SHIM_OWNERS=*) dry_fail_group=owner ;; esac
			status=0
			env "$dry_fail_shim" FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_STATUS=$dry_fail_status TMPCLEANER_SUMMARY=json \
				TMPCLEANER_TOP_GROUP="$dry_fail_group" TMPCLEANER_PREVIEW=$dry_fail_preview \
				TMPCLEANER_CONF=$cfg/dry-size.conf sh "$here/tmpcleaner" "$@" \
				> "$cfg/dry-size.out" 2> "$cfg/dry-size.err" || status=$?
			if [ "$status" -ne 1 ] || [ -s "$cfg/dry-size.out" ] ||
				grep -Fq 'tmpcleaner: would remove ' "$cfg/dry-size.err" ||
				! grep -Fxq 'tmpcleaner: --dry-run cannot summarize the preview' "$cfg/dry-size.err" ||
				[ "$(grep '^[{]' "$cfg/dry-size.err")" != '{"tmpcleaner":"preview","exit_status":1,"failure":"error","would_remove_files":0,"would_remove_directories":0,"would_remove_bytes":0,"counts_available":false,"pressure_active":false,"partial_protection_walk":false}' ] ||
				[ ! -f "$size_root/a" ] || [ ! -f "$size_root/olddir/old file" ] || [ ! -f "$size_root/fresh" ]; then
				echo "FAIL: a failed --dry-run summary must print an error preview record without counts ($dry_fail_shim, backend $dry_fail_status, $dry_fail_mode)"
				fail=1
			fi
		done
	done
done
for dry_fail_kind in dir trunc; do
	case "$dry_fail_kind" in
		dir) dry_fail_src=$cfg ;;
		trunc) dry_fail_src=$cfg/sizes-trunc ;;
	esac
	status=0
	AWK_SHIM_SIZES=$dry_fail_src TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/dry-size.conf sh "$here/tmpcleaner" --suggest-exclusions \
		> "$cfg/dry-size.out" 2> "$cfg/dry-size.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/dry-size.out" ] ||
		! grep -Fxq 'tmpcleaner: cannot generate exclusion suggestions' "$cfg/dry-size.err" ||
		[ ! -f "$size_root/a" ] || [ ! -f "$size_root/olddir/old file" ] || [ ! -f "$size_root/fresh" ]; then
		echo "FAIL: --suggest-exclusions must fail closed on sizes loader error ($dry_fail_kind)"
		fail=1
	fi
done
rm -rf "$size_root" "$cfg/dry-size.conf" "$cfg/dry-size.out" "$cfg/dry-size.err" "$cfg/before-trunc" "$cfg/sizes-trunc" \
	"$cfg/owners-trunc-name" "$cfg/owners-trunc-owner" "$cfg/owners-trunc-path"
# An old directory that keeps a fresh entry stays, so the summary leaves it out.
size_root=$(mktemp -d "$dir/dry-blocked.XXXXXX")
mkdir "$size_root/olddir"
printf 'kept' > "$size_root/olddir/fresh"
old "$size_root/olddir"
printf 'd "%s" - - - amM:12h\n' "$size_root" > "$cfg/dry-size.conf"
status=0
TMPCLEANER_CONF=$cfg/dry-size.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/dry-size.out" 2> "$cfg/dry-size.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/dry-size.err" ||
	grep -q '^tmpcleaner:   [0-9]* under ' "$cfg/dry-size.err" || [ ! -f "$size_root/olddir/fresh" ]; then
	echo 'FAIL: --dry-run must not count a directory that keeps an entry the preview does not remove'
	fail=1
fi
rm -rf "$size_root" "$cfg/dry-size.conf" "$cfg/dry-size.out" "$cfg/dry-size.err"
# A path announced by two rules for the same root counts once.
size_root=$(mktemp -d "$dir/dry-dup.XXXXXX")
head -c 1000 /dev/zero > "$size_root/a"
old "$size_root/a"
printf 'd "%s" - - - amM:12h\ne "%s" - - - amM:12h\n' "$size_root" "$size_root" > "$cfg/dry-dup.conf"
status=0
suggest_out=$(TMPCLEANER_CONF=$cfg/dry-dup.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/dry-dup.err") || status=$?
if [ "$status" -ne 0 ] ||
	[ "$suggest_out" != "$(printf '# 1 entries would be removed under %s\nx "%s"' "$size_root/a" "$size_root/a")" ] ||
	[ ! -f "$size_root/a" ]; then
	echo 'FAIL: --suggest-exclusions must count a file announced by two rules once'
	fail=1
fi
mkdir "$size_root/olddir"
old "$size_root/olddir"
status=0
TMPCLEANER_CONF=$cfg/dry-dup.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/dry-dup.out" 2> "$cfg/dry-dup.err" || status=$?
if [ "$status" -ne 0 ] ||
	[ "$(grep -Fxc "Would remove \"$size_root/a\"" "$cfg/dry-dup.err")" -ne 2 ] ||
	[ "$(grep -Fxc "Would remove directory \"$size_root/olddir\"" "$cfg/dry-dup.err")" -ne 2 ] ||
	! grep -Fxq 'tmpcleaner: would remove 1 files and 1 directories (about 1000 bytes)' "$cfg/dry-dup.err" ||
	! grep -Fxq "tmpcleaner:   2 under $dir" "$cfg/dry-dup.err" ||
	[ ! -f "$size_root/a" ] || [ ! -d "$size_root/olddir" ]; then
	echo 'FAIL: --dry-run must count files and directories announced by two rules once in the counts and the breakdown'
	fail=1
fi
status=0
suggest_out=$(TMPCLEANER_CONF=$cfg/dry-dup.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/dry-dup.err") || status=$?
suggest_expected=$(printf '# 1 entries would be removed under %s\nx "%s"\n' \
	"$size_root/a" "$size_root/a" "$size_root/olddir" "$size_root/olddir")
if [ "$status" -ne 0 ] ||
	[ "$suggest_out" != "$suggest_expected" ] ||
	[ ! -f "$size_root/a" ] || [ ! -d "$size_root/olddir" ]; then
	echo 'FAIL: --suggest-exclusions must count files and directories announced by two rules once'
	fail=1
fi
rm -rf "$size_root" "$cfg/dry-dup.conf" "$cfg/dry-dup.out" "$cfg/dry-dup.err"
# The first line of the split filename looks like a removal of its fresh sibling.
suggest_root=$(mktemp -d "$dir/suggest-newline.XXXXXX")
split_name="$suggest_root/fresh\"${nl}part"
touch "$split_name" "$suggest_root/fresh" "$suggest_root/plain"
old "$split_name" "$suggest_root/plain"
printf 'd "%s" - - - amM:12h\n' "$suggest_root" > "$cfg/suggest-newline.conf"
suggest_lines=$(printf 'Would remove "%s"\nWould remove file "%s"\n' "$suggest_root/missing" "$suggest_root/fresh")
status=0
suggest_out=$(CLEAN_SHIM_STDERR=$suggest_lines TMPCLEANER_CONF=$cfg/suggest-newline.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/suggest-newline.err") || status=$?
if [ "$status" -ne 0 ] ||
	[ "$suggest_out" != "$(printf '# 1 entries would be removed under %s\nx "%s"' "$suggest_root/plain" "$suggest_root/plain")" ] ||
	! grep -Eq 'tmpcleaner: --suggest-exclusions skipped .*newline' "$cfg/suggest-newline.err" ||
	! grep -Fxq 'tmpcleaner: --suggest-exclusions skipped 1 preview line(s) whose path could not be verified against the pre-preview snapshot' "$cfg/suggest-newline.err"; then
	echo 'FAIL: suggestions must warn about ambiguous and unverifiable preview lines and emit only the verified exclusion'
	fail=1
fi
rm -rf "$suggest_root" "$cfg/suggest-newline.conf" "$cfg/suggest-newline.err"
# A saved suggestion must protect its entries even when a nested rule walks them directly.
suggest_root=$(mktemp -d "$dir/suggest.XXXXXX")
cache="$suggest_root/build/cache dir"
mkdir -p "$cache/objects" "$cache/run-1/logs" "$cache-sibling" "$cfg/suggest-nested.conf.d"
touch "$cache/objects/a" "$cache/objects/b" "$cache/old" "$cache-sibling/old" "$cache/run-1/logs/old"
old "$cache/objects/a" "$cache/objects/b" "$cache/old" "$cache-sibling/old" "$cache/run-1/logs/old"
# The X glob starts another walk. Validating it must leave its aged files in place.
printf 'd "%s" - - - amM:12h\nd "%s/" - - - amM:12h\nX "%s/run-*" - - - amM:12h\nd! "%s/objects" - - - amM:12h\n' \
	"$suggest_root" "$cache" "$cache" "$cache" > "$cfg/suggest-nested.conf"
status=0
suggest_out=$(TMPCLEANER_CONF=$cfg/suggest-nested.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/suggest-nested.err") || status=$?
suggest_expected=$(printf '# %d entries would be removed under %s\nx "%s"\n' \
	2 "$cache/objects" "$cache/objects" 1 "$suggest_root/build" "$suggest_root/build" \
	1 "$cache/old" "$cache/old" 1 "$cache/run-1/logs" "$cache/run-1/logs")
if [ "$status" -ne 0 ] || [ "$suggest_out" != "$suggest_expected" ] || [ -s "$cfg/suggest-nested.err" ]; then
	echo 'FAIL: suggestions must group entries under the deepest cleanup root on a component boundary'
	fail=1
fi
printf '%s\n' "$suggest_out" > "$cfg/suggest-nested.conf.d/50-keep.conf"
touch "$cache/unlisted"
old "$cache/unlisted"
status=0
TMPCLEANER_CONF=$cfg/suggest-nested.conf sh "$here/tmpcleaner" --dry-run "--prefix=$cache" \
	> /dev/null 2> "$cfg/suggest-nested.err" || status=$?
if [ "$status" -ne 0 ] || [ "$(grep '^Would remove' "$cfg/suggest-nested.err")" != "Would remove \"$cache/unlisted\"" ] ||
	[ ! -f "$cache/objects/a" ] || [ ! -f "$cache/objects/b" ] || [ ! -f "$cache/old" ] || [ ! -f "$cache/run-1/logs/old" ]; then
	echo 'FAIL: previewing the nested root with the suggested drop-in must omit the selected old files'
	fail=1
fi
# A glob with its own age can also clean outside every configured directory root.
printf 'log' > "$cache/run-1/logs/old"
old "$cache/run-1/logs/old"
printf 'X "%s/run-*" - - - amM:12h\n' "$cache" > "$cfg/suggest-x.conf"
: > "$cfg/suggest-x.preview"
status=0
suggest_out=$(CLEAN_SHIM_MARKER=$cfg/suggest-x.preview TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/suggest-x.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/suggest-nested.err") || status=$?
if [ "$status" -ne 0 ] || [ ! -f "$cache/run-1/logs/old" ] ||
	[ "$(wc -l < "$cfg/suggest-x.preview")" -ne 1 ] ||
	[ "$suggest_out" != "$(printf '# 1 entries (3 bytes) would be removed under %s\nx "%s"' "$cache/run-1/logs" "$cache/run-1/logs")" ]; then
	echo 'FAIL: suggestions must count bytes beneath an independently aged X glob in one preview'
	fail=1
fi
rm -rf "$suggest_root" "$cfg/suggest-nested.conf" "$cfg/suggest-nested.conf.d" "$cfg/suggest-nested.err" "$cfg/suggest-x.conf" "$cfg/suggest-x.preview"
ctrl_top=$(mktemp -d "$(printf '/tmp/tmpcleaner-ctrl-\001\t\177-XXXXXX')")
touch "$ctrl_top/a" "$ctrl_top/b"
old "$ctrl_top/a" "$ctrl_top/b" "$ctrl_top"
printf 'd "%s" - - - amM:12h\nd "%s" - - - amM:12h\n' "$dir" "$ctrl_top" > "$cfg/breakdown.conf"
ctrl_masked=$(printf '%s' "$ctrl_top" | LC_ALL=C tr '\001-\037\177' '[?*]')
breakdown_out=$(TMPCLEANER_CONF=$cfg/breakdown.conf sh "$here/tmpcleaner" --dry-run 2>&1)
rm -rf "$ctrl_top" "$cfg/breakdown.conf"
ctrl_top=
# The breakdown config keeps no x rules, so count its own closed preview lines under $dir.
# Announced directories that keep an entry are left out, as the summary counts them.
summary_dirs=$(printf '%s\n' "$breakdown_out" | sed -n 's/^tmpcleaner: would remove [0-9]* files and \([0-9]*\) directories .*/\1/p')
dir_count=$(printf '%s\n' "$breakdown_out" | gawk -v p="$dir/" -v dirs="${summary_dirs:-0}" '
	/"$/ && index($0, "Would remove \"" p) == 1 { n++ }
	END { print n + dirs }')
if [ "$(printf '%s\n' "$breakdown_out" | grep -c '^tmpcleaner: would remove')" -ne 1 ] || [ "$dir_count" -le 2 ] ||
	[ "$(printf '%s\n' "$breakdown_out" | grep '^tmpcleaner:   ')" != "$(printf 'tmpcleaner:   %d under %s\ntmpcleaner:   2 under %s' "$dir_count" "$dir" "$ctrl_masked")" ]; then
	echo "FAIL: preview should list top-level /tmp entries in descending count order and mask control bytes"
	fail=1
fi
# TMPCLEANER_TOP_DEPTH regroups the preview breakdown below a job root; totals stay the same.
mkdir -p "$dir/jobs/a" "$dir/jobs/b"
printf 'x' > "$dir/jobs/a/1"
printf 'x' > "$dir/jobs/a/2"
printf 'x' > "$dir/jobs/a/3"
printf '0123456789' > "$dir/jobs/b/1"
old "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/a/3" "$dir/jobs/b/1"
printf 'd "%s/jobs" - - - amM:12h\n' "$dir" > "$cfg/top-depth.conf"
# $dir is one component below /tmp, so its job directories sit at depth 3.
for top_mode in entries bytes; do
	status=0
	TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --dry-run \
		> /dev/null 2> "$cfg/top-depth.base" || status=$?
	TMPCLEANER_TOP_DEPTH=1 TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --dry-run \
		> /dev/null 2> "$cfg/top-depth.one" || status=$?
	TMPCLEANER_TOP_DEPTH=3 TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --dry-run \
		> "$cfg/top-depth.out" 2> "$cfg/top-depth.err" || status=$?
	if [ "$top_mode" = bytes ]; then
		base_expected=$(printf 'tmpcleaner:   4 (13 bytes) under %s' "$dir")
		depth_expected=$(printf 'tmpcleaner:   1 (10 bytes) under %s\ntmpcleaner:   3 (3 bytes) under %s' "$dir/jobs/b" "$dir/jobs/a")
	else
		base_expected=$(printf 'tmpcleaner:   4 under %s' "$dir")
		depth_expected=$(printf 'tmpcleaner:   3 under %s\ntmpcleaner:   1 under %s' "$dir/jobs/a" "$dir/jobs/b")
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/top-depth.out" ] ||
		# Backend lines carry each run's access time, so compare only the report lines.
		[ "$(grep '^tmpcleaner: would remove\|^tmpcleaner:   ' "$cfg/top-depth.base")" != \
			"$(grep '^tmpcleaner: would remove\|^tmpcleaner:   ' "$cfg/top-depth.one")" ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-depth.base")" != "$base_expected" ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-depth.err")" != "$depth_expected" ] ||
		[ "$(grep '^tmpcleaner: would remove' "$cfg/top-depth.err")" != "$(grep '^tmpcleaner: would remove' "$cfg/top-depth.base")" ] ||
		[ "$(grep -c '^Would remove' "$cfg/top-depth.err")" -ne 4 ] ||
		[ ! -f "$dir/jobs/a/1" ] || [ ! -f "$dir/jobs/b/1" ]; then
		echo "FAIL: TMPCLEANER_TOP_DEPTH should regroup the --dry-run breakdown by job directory with unchanged totals (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
rm -rf "$dir/jobs" "$cfg/top-depth.conf" "$cfg/top-depth.base" "$cfg/top-depth.one" "$cfg/top-depth.out" "$cfg/top-depth.err"
# Files shallower than TMPCLEANER_TOP_DEPTH form their own group, TMPCLEANER_TOP_GROUP=path keeps
# path grouping, and --suggest-exclusions ignores both TMPCLEANER_TOP_DEPTH and TMPCLEANER_TOP_GROUP.
mkdir -p "$dir/jobs/a/sub" "$dir/jobs/b"
printf 'x' > "$dir/jobs/a/1"
printf 'x' > "$dir/jobs/a/2"
printf '01' > "$dir/jobs/a/sub/1"
printf '01' > "$dir/jobs/a/sub/2"
printf '0123456789' > "$dir/jobs/b/1"
printf '01234567890123456789' > "$dir/jobs/shallow"
old "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/a/sub/1" "$dir/jobs/a/sub/2" "$dir/jobs/b/1" "$dir/jobs/shallow"
printf 'd "%s/jobs" - - - amM:12h\n' "$dir" > "$cfg/top-depth.conf"
for top_mode in entries bytes; do
	status=0
	TMPCLEANER_TOP_DEPTH=4 TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --dry-run \
		> "$cfg/top-depth.out" 2> "$cfg/top-depth.err" || status=$?
	TMPCLEANER_TOP_DEPTH=4 TMPCLEANER_TOP_GROUP=path TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf \
		sh "$here/tmpcleaner" --dry-run > "$cfg/top-depth.path.out" 2> "$cfg/top-depth.path" || status=$?
	TMPCLEANER_TOP_DEPTH=2 TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --dry-run \
		> "$cfg/top-depth.two.out" 2> "$cfg/top-depth.two" || status=$?
	TMPCLEANER_TOP_DEPTH=5 TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --dry-run \
		> "$cfg/top-depth.five.out" 2> "$cfg/top-depth.five" || status=$?
	if [ "$top_mode" = bytes ]; then
		depth_expected=$(printf 'tmpcleaner:   1 (20 bytes) under %s\ntmpcleaner:   1 (10 bytes) under %s\ntmpcleaner:   2 (4 bytes) under %s\ntmpcleaner:   1 (1 bytes) under %s\ntmpcleaner:   1 (1 bytes) under %s' \
			"$dir/jobs/shallow" "$dir/jobs/b/1" "$dir/jobs/a/sub" "$dir/jobs/a/1" "$dir/jobs/a/2")
		depth_two_expected=$(printf 'tmpcleaner:   6 (36 bytes) under %s' "$dir/jobs")
		depth_five_expected=$(printf 'tmpcleaner:   1 (20 bytes) under %s\ntmpcleaner:   1 (10 bytes) under %s\ntmpcleaner:   1 (2 bytes) under %s\ntmpcleaner:   1 (2 bytes) under %s\ntmpcleaner:   1 (1 bytes) under %s\ntmpcleaner:   1 (1 bytes) under %s' \
			"$dir/jobs/shallow" "$dir/jobs/b/1" "$dir/jobs/a/sub/1" "$dir/jobs/a/sub/2" "$dir/jobs/a/1" "$dir/jobs/a/2")
		suggest_expected=$(printf '# 1 entries (20 bytes) would be removed under %s\nx "%s"\n# 1 entries (10 bytes) would be removed under %s\nx "%s"\n# 4 entries (6 bytes) would be removed under %s\nx "%s"' \
			"$dir/jobs/shallow" "$dir/jobs/shallow" "$dir/jobs/b" "$dir/jobs/b" "$dir/jobs/a" "$dir/jobs/a")
	else
		depth_expected=$(printf 'tmpcleaner:   2 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s' \
			"$dir/jobs/a/sub" "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/b/1" "$dir/jobs/shallow")
		depth_two_expected=$(printf 'tmpcleaner:   6 under %s' "$dir/jobs")
		depth_five_expected=$(printf 'tmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s' \
			"$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/a/sub/1" "$dir/jobs/a/sub/2" "$dir/jobs/b/1" "$dir/jobs/shallow")
		suggest_expected=$(printf '# 4 entries would be removed under %s\nx "%s"\n# 1 entries would be removed under %s\nx "%s"\n# 1 entries would be removed under %s\nx "%s"' \
			"$dir/jobs/a" "$dir/jobs/a" "$dir/jobs/b" "$dir/jobs/b" "$dir/jobs/shallow" "$dir/jobs/shallow")
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/top-depth.out" ] || [ -s "$cfg/top-depth.path.out" ] ||
		[ -s "$cfg/top-depth.two.out" ] || [ -s "$cfg/top-depth.five.out" ] ||
		[ "$(grep '^tmpcleaner: would remove' "$cfg/top-depth.err")" != 'tmpcleaner: would remove 6 files and 0 directories (about 36 bytes)' ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-depth.err")" != "$depth_expected" ] ||
		[ "$(grep -E '^tmpcleaner: (would remove|  )' "$cfg/top-depth.path")" != \
			"$(grep -E '^tmpcleaner: (would remove|  )' "$cfg/top-depth.err")" ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-depth.two")" != "$depth_two_expected" ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-depth.five")" != "$depth_five_expected" ]; then
		echo "FAIL: TMPCLEANER_TOP_DEPTH should form own groups for shallower paths and match TMPCLEANER_TOP_GROUP=path in --dry-run (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
	status=0
	suggest_base=$(TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/top-depth.err") || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/top-depth.err" ] || [ "$suggest_base" != "$suggest_expected" ]; then
		echo "FAIL: --suggest-exclusions baseline mismatch for TMPCLEANER_TOP_* check (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
	for suggest_case in '4:' ':owner' '4:owner'; do
		suggest_depth=${suggest_case%:*}
		suggest_group=${suggest_case#*:}
		status=0
		suggest_var=$(TMPCLEANER_TOP_DEPTH=$suggest_depth TMPCLEANER_TOP_GROUP=$suggest_group \
			TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf \
			sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/top-depth.err") || status=$?
		if [ "$status" -ne 0 ] || [ -s "$cfg/top-depth.err" ] || [ "$suggest_var" != "$suggest_base" ]; then
			echo "FAIL: --suggest-exclusions must ignore TMPCLEANER_TOP_DEPTH='$suggest_depth' and TMPCLEANER_TOP_GROUP='$suggest_group' (TMPCLEANER_TOP=$top_mode)"
			fail=1
		fi
	done
done
rm -rf "$dir/jobs" "$cfg/top-depth.conf" "$cfg/top-depth.out" "$cfg/top-depth.err" \
	"$cfg/top-depth.path" "$cfg/top-depth.path.out" "$cfg/top-depth.two" "$cfg/top-depth.two.out" \
	"$cfg/top-depth.five" "$cfg/top-depth.five.out"
# TMPCLEANER_TOP_GROUP=owner groups the preview breakdown by owning user; totals and JSON stay the same.
owner_name=$(id -un)
mkdir -p "$dir/jobs/a" "$dir/jobs/b"
printf 'x' > "$dir/jobs/a/1"
printf 'x' > "$dir/jobs/a/2"
printf '0123456789' > "$dir/jobs/b/1"
old "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/b/1" "$dir/jobs/a" "$dir/jobs/b"
printf 'd "%s/jobs" - - - amM:12h\n' "$dir" > "$cfg/top-group.conf"
for top_mode in entries bytes; do
	status=0
	TMPCLEANER_SUMMARY=json TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-group.conf sh "$here/tmpcleaner" --dry-run \
		> /dev/null 2> "$cfg/top-group.base" || status=$?
	TMPCLEANER_TOP_GROUP=owner TMPCLEANER_SUMMARY=json TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-group.conf \
		sh "$here/tmpcleaner" --dry-run > "$cfg/top-group.out" 2> "$cfg/top-group.err" || status=$?
	group_summary=$(grep '^tmpcleaner: would remove' "$cfg/top-group.err")
	group_n=$(printf '%s\n' "$group_summary" | sed -n 's/^tmpcleaner: would remove \([0-9]*\) files and \([0-9]*\) directories .*/\1 \2/p' |
		gawk '{ print $1 + $2 }')
	if [ "$top_mode" = bytes ]; then
		group_expected=$(printf 'tmpcleaner:   %s (12 bytes) owned by %s' "$group_n" "$owner_name")
	else
		group_expected=$(printf 'tmpcleaner:   %s owned by %s' "$group_n" "$owner_name")
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/top-group.out" ] || [ "${group_n:-0}" -lt 3 ] ||
		[ "$group_summary" != "$(grep '^tmpcleaner: would remove' "$cfg/top-group.base")" ] ||
		[ "$(grep '^[{]' "$cfg/top-group.err")" != "$(grep '^[{]' "$cfg/top-group.base")" ] ||
		[ "$(grep -c '^[{]' "$cfg/top-group.err")" -ne 1 ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-group.err")" != "$group_expected" ] ||
		[ ! -f "$dir/jobs/a/1" ] || [ ! -f "$dir/jobs/b/1" ]; then
		echo "FAIL: TMPCLEANER_TOP_GROUP=owner should group the --dry-run breakdown by owner with unchanged totals (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
# A preview path the owner snapshot never recorded falls into the "with an unknown owner" group.
ghost_line=$(printf 'Would remove "%s/jobs/ghost"' "$dir")
for top_mode in entries bytes; do
	status=0
	CLEAN_SHIM_STDERR=$ghost_line TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-group.conf sh "$here/tmpcleaner" --dry-run \
		> /dev/null 2> "$cfg/top-group.base" || status=$?
	CLEAN_SHIM_STDERR=$ghost_line TMPCLEANER_TOP_GROUP=owner TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-group.conf \
		sh "$here/tmpcleaner" --dry-run > "$cfg/top-group.out" 2> "$cfg/top-group.err" || status=$?
	group_summary=$(grep '^tmpcleaner: would remove' "$cfg/top-group.err")
	group_n=$(printf '%s\n' "$group_summary" | sed -n 's/^tmpcleaner: would remove \([0-9]*\) files and \([0-9]*\) directories .*/\1 \2/p' |
		gawk '{ print $1 + $2 - 1 }')
	if [ "$top_mode" = bytes ]; then
		group_expected=$(printf 'tmpcleaner:   %s (12 bytes) owned by %s\ntmpcleaner:   1 (0 bytes) with an unknown owner' "$group_n" "$owner_name")
	else
		group_expected=$(printf 'tmpcleaner:   %s owned by %s\ntmpcleaner:   1 with an unknown owner' "$group_n" "$owner_name")
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/top-group.out" ] || [ "${group_n:-0}" -lt 3 ] ||
		[ "$group_summary" != "$(grep '^tmpcleaner: would remove' "$cfg/top-group.base")" ] ||
		[ "$(grep '^tmpcleaner:   ' "$cfg/top-group.err")" != "$group_expected" ] ||
		[ -e "$dir/jobs/ghost" ] || [ ! -f "$dir/jobs/a/1" ] || [ ! -f "$dir/jobs/b/1" ]; then
		echo "FAIL: TMPCLEANER_TOP_GROUP=owner should group a preview path missing from the owner snapshot with an unknown owner (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
rm -rf "$dir/jobs" "$cfg/top-group.conf" "$cfg/top-group.base" "$cfg/top-group.out" "$cfg/top-group.err"
# Synthetic multi-owner snapshot: byte-order ties keep owners sorting after "u" ahead of
# "with an unknown owner", control bytes in owner names are masked to ?, and TMPCLEANER_TOP_DEPTH is ignored.
mkdir -p "$dir/owners/alice/sub" "$dir/owners/uid" "$dir/owners/ctrl" "$dir/owners/zoe" "$dir/owners/anon"
printf 'abc' > "$dir/owners/alice-shallow"
printf 'def' > "$dir/owners/alice/sub/2"
printf '0123456789' > "$dir/owners/uid/1"
printf '0123456789' > "$dir/owners/ctrl/1"
printf '0123456789' > "$dir/owners/zoe/1"
printf '0123456789' > "$dir/owners/anon/1"
old "$dir/owners/alice-shallow" "$dir/owners/alice/sub/2" "$dir/owners/uid/1" "$dir/owners/ctrl/1" "$dir/owners/zoe/1" "$dir/owners/anon/1"
printf 'd "%s/owners" - - - amM:12h\n' "$dir" > "$cfg/owners.conf"
ctrl_owner=$(printf 'ctrl\001\t\n\r\037\177')
printf '%s\0%s\0' \
	alice "$dir/owners/alice-shallow" \
	alice "$dir/owners/alice/sub/2" \
	12345 "$dir/owners/uid/1" \
	"$ctrl_owner" "$dir/owners/ctrl/1" \
	zoe "$dir/owners/zoe/1" > "$cfg/owners.map"
for top_mode in entries bytes; do
	if [ "$top_mode" = bytes ]; then
		owners_expected=$(printf 'tmpcleaner:   1 (10 bytes) owned by 12345\ntmpcleaner:   1 (10 bytes) owned by ctrl??????\ntmpcleaner:   1 (10 bytes) owned by zoe\ntmpcleaner:   1 (10 bytes) with an unknown owner\ntmpcleaner:   2 (6 bytes) owned by alice')
	else
		owners_expected=$(printf 'tmpcleaner:   2 owned by alice\ntmpcleaner:   1 owned by 12345\ntmpcleaner:   1 owned by ctrl??????\ntmpcleaner:   1 owned by zoe\ntmpcleaner:   1 with an unknown owner')
	fi
	for depth_setting in '' 4; do
		status=0
		AWK_SHIM_OWNERS=$cfg/owners.map FIND_SHIM_ROOT="$dir" TMPCLEANER_TOP_GROUP=owner TMPCLEANER_TOP_DEPTH=$depth_setting \
			TMPCLEANER_SUMMARY=json TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/owners.conf \
			sh "$here/tmpcleaner" --dry-run > "$cfg/owners.out" 2> "$cfg/owners.err" || status=$?
		if [ "$status" -ne 0 ] || [ -s "$cfg/owners.out" ] ||
			[ "$(grep '^tmpcleaner: would remove' "$cfg/owners.err")" != 'tmpcleaner: would remove 6 files and 0 directories (about 46 bytes)' ] ||
			[ "$(grep '^tmpcleaner:   ' "$cfg/owners.err")" != "$owners_expected" ] ||
			[ "$(grep '^[{]' "$cfg/owners.err")" != '{"tmpcleaner":"preview","exit_status":0,"failure":null,"would_remove_files":6,"would_remove_directories":0,"would_remove_bytes":46,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}' ] ||
			[ ! -f "$dir/owners/alice-shallow" ] || [ ! -f "$dir/owners/zoe/1" ] || [ ! -f "$dir/owners/anon/1" ]; then
			echo "FAIL: --dry-run with TMPCLEANER_TOP_GROUP=owner must order tied owners in byte order before unknown owner, mask control bytes and ignore TMPCLEANER_TOP_DEPTH (TMPCLEANER_TOP=$top_mode, depth='$depth_setting')"
			fail=1
		fi
	done
done
# An aliased cleanup root still matches the walked owner record via its stable pathname.
mkdir -p "$dir/owners-real/sub"
ln -s "$dir/owners-real" "$dir/owners-alias"
printf 'hi' > "$dir/owners-real/sub/file"
old "$dir/owners-real/sub/file"
printf 'd "%s/owners-alias/sub" - - - amM:12h\n' "$dir" > "$cfg/owners-alias.conf"
printf '%s\0%s\0' alice "$dir/owners-alias/sub/file" > "$cfg/owners-alias.map"
status=0
AWK_SHIM_OWNERS=$cfg/owners-alias.map TMPCLEANER_TOP_GROUP=owner TMPCLEANER_TOP=bytes \
	TMPCLEANER_CONF=$cfg/owners-alias.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/owners.out" 2> "$cfg/owners.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/owners.out" ] ||
	[ "$(grep '^tmpcleaner:   ' "$cfg/owners.err")" != 'tmpcleaner:   1 (2 bytes) owned by alice' ] ||
	[ ! -f "$dir/owners-real/sub/file" ]; then
	echo 'FAIL: --dry-run with TMPCLEANER_TOP_GROUP=owner must match aliased cleanup paths to their snapshot owners'
	fail=1
fi
rm -rf "$dir/owners" "$dir/owners-real" "$dir/owners-alias" "$cfg/owners.conf" "$cfg/owners.map" \
	"$cfg/owners-alias.conf" "$cfg/owners-alias.map" "$cfg/owners.out" "$cfg/owners.err"
suggest_plain=$(mktemp -d /tmp/tmpcleaner-suggest-plain.XXXXXX)
suggest_awkward=$(mktemp -d '/tmp/tmpcleaner-suggest *%dir.XXXXXX')
suggest_kept=$(mktemp -d /tmp/tmpcleaner-suggest-kept.XXXXXX)
touch "$suggest_plain/a" "$suggest_plain/b" "$suggest_awkward/c" "$suggest_kept/fresh"
old "$suggest_plain/a" "$suggest_plain/b" "$suggest_plain" "$suggest_awkward/c" "$suggest_awkward" "$suggest_kept"
# These previews walk the real /tmp: a process that unpacks old-dated files there
# during the preview makes tmpcleaner warn about unverifiable lines. Ignore only that.
suggest_err() {
	grep -v '^tmpcleaner: --suggest-exclusions skipped [0-9]* preview line(s) whose path could not be verified against the pre-preview snapshot$' "$cfg/suggest.err" || :
}
# Keep this ranking preview out of the host marker directory and the newline fixtures.
printf 'd /tmp - - - amM:12h\nx /tmp/.tmpcleaner-keep\nx "%s"\n' "$dir" > "$cfg/suggest.conf"
status=0
suggest_out=$(TMPCLEANER_METRICS=$cfg/suggest.prom TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_awkward_escaped=$(printf '%s' "$suggest_awkward" | sed -e 's/[][*?\\]/\\&/g' -e 's/[\\"]/\\&/g' -e 's/%/%%/g')
# ENVIRON, not -v: -v would decode the backslashes the escaped rule must keep.
suggest_filtered=$(printf '%s\n' "$suggest_out" | P=$suggest_plain A=$suggest_awkward AE=$suggest_awkward_escaped K=$suggest_kept gawk '
	BEGIN { p = ENVIRON["P"]; a = ENVIRON["A"]; ae = ENVIRON["AE"]; k = ENVIRON["K"] }
	index($0, k) ||
	$0 == "# 3 entries would be removed under " p || $0 == "x \"" p "\"" ||
	$0 == "# 2 entries would be removed under " a || $0 == "x \"" ae "\"" { print }')
suggest_expected=$(printf '# 3 entries would be removed under %s\nx "%s"\n# 2 entries would be removed under %s\nx "%s"' \
	"$suggest_plain" "$suggest_plain" "$suggest_awkward" "$suggest_awkward_escaped")
if [ "$status" -ne 0 ] || [ -n "$(suggest_err)" ] || [ -e "$cfg/suggest.prom" ] ||
	[ "$suggest_filtered" != "$suggest_expected" ] ||
	[ ! -e "$suggest_plain/a" ] || [ ! -e "$suggest_plain/b" ] || [ ! -e "$suggest_awkward/c" ] || [ ! -e "$suggest_kept/fresh" ]; then
	echo "FAIL: --suggest-exclusions should print candidate x rules in count order without deleting or writing metrics"
	fail=1
fi
# A trailing filter counts as already kept: only the unprotected fixture entry is suggested.
printf '%s\0' "$suggest_plain" > "$cfg/suggest.from0"
for suggest_filter in "--exclude-prefix=$suggest_plain" "--exclude-from0=$cfg/suggest.from0"; do
	status=0
	suggest_filter_out=$(TMPCLEANER_METRICS=$cfg/suggest.prom TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions "$suggest_filter" 2>"$cfg/suggest.err") || status=$?
	suggest_filtered=$(printf '%s\n' "$suggest_filter_out" | P=$suggest_plain A=$suggest_awkward AE=$suggest_awkward_escaped gawk '
		BEGIN { p = ENVIRON["P"]; a = ENVIRON["A"]; ae = ENVIRON["AE"] }
		index($0, p) || $0 == "# 2 entries would be removed under " a || $0 == "x \"" ae "\"" { print }')
	if [ "$status" -ne 0 ] || [ -n "$(suggest_err)" ] || [ -e "$cfg/suggest.prom" ] ||
		[ "$suggest_filtered" != "$(printf '# 2 entries would be removed under %s\nx "%s"' "$suggest_awkward" "$suggest_awkward_escaped")" ] ||
		[ ! -e "$suggest_plain/a" ] || [ ! -e "$suggest_plain/b" ] || [ ! -e "$suggest_awkward/c" ]; then
		echo "FAIL: --suggest-exclusions $suggest_filter should suggest only the entries that filter leaves removable"
		fail=1
	fi
done
rm -f "$cfg/suggest.from0"
status=0
TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions --dry-run > "$cfg/raw.out" 2>/dev/null || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/raw.out" ]; then
	echo "FAIL: --suggest-exclusions --dry-run must exit 2 with empty stdout"
	fail=1
fi
suggest_copy_rule='C /tmp - - - amM:12h /usr/share/factory/tmp'
for suggest_copy_case in winning shadowed boot-only; do
	suggest_copy_expected=
	case "$suggest_copy_case" in
		winning)
			printf '%s\n' 'e /tmp - - - -' "$suggest_copy_rule" > "$cfg/suggest.cat"
			suggest_copy_expected=$(printf '%s\n%s' \
				"tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than amM:12h, kept paths included: $suggest_copy_rule" \
				'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
			;;
		shadowed) printf '%s\n' 'd /tmp 1777 root root -' "$suggest_copy_rule" > "$cfg/suggest.cat" ;;
		boot-only) printf 'C! /tmp - - - amM:12h /usr/share/factory/tmp\n' > "$cfg/suggest.cat" ;;
	esac
	status=0
	suggest_copy_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$(suggest_err)" != "$suggest_copy_expected" ] ||
		printf '%s\n' "$suggest_copy_out" | grep -q '^tmpcleaner:' ||
		! printf '%s\n' "$suggest_copy_out" | grep -Fxq "x \"$suggest_plain\""; then
		echo "FAIL: --suggest-exclusions should print exclusions and warn only for a winning aged C /tmp rule ($suggest_copy_case)"
		fail=1
	fi
done
mkdir -p "$cfg/suggest.conf.d"
printf '%s\n' "$suggest_out" > "$cfg/suggest.conf.d/50-keep.conf"
status=0
suggest_dry=$(TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --dry-run 2>&1) || status=$?
if { [ "$status" -ne 0 ] && [ "$status" -ne 73 ]; } ||
	printf '%s\n' "$suggest_dry" | grep -Fq "$suggest_plain" ||
	printf '%s\n' "$suggest_dry" | grep -Fq "$suggest_awkward" ||
	[ ! -e "$suggest_plain/a" ] || [ ! -e "$suggest_plain/b" ] || [ ! -e "$suggest_awkward/c" ]; then
	echo "FAIL: suggested exclusions written to a drop-in should make --dry-run remove nothing under those entries"
	fail=1
fi
printf 'q /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_aged_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_warn_expected=$(printf '%s\n%s' \
	'tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d, kept paths included: q /tmp 1777 root root 10d' \
	'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_aged_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_warn_expected" ]; then
	echo "FAIL: --suggest-exclusions should warn on stderr when --cat-config ages /tmp and keep stdout clean"
	fail=1
fi
printf 'q\t/tmp 1777 root root 10d \033[2J\n' > "$cfg/suggest.cat"
status=0
suggest_ctrl_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_ctrl_expected=$(printf '%s\n%s' \
	'tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d, kept paths included: q?/tmp 1777 root root 10d ?[2J' \
	'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_ctrl_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_ctrl_expected" ]; then
	echo "FAIL: --suggest-exclusions should mask control bytes in the quoted aged /tmp rule"
	fail=1
fi
printf 'Q /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_bigq_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_bigq_expected=$(printf '%s\n%s' \
	'tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d, kept paths included: Q /tmp 1777 root root 10d' \
	'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_bigq_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_bigq_expected" ]; then
	echo "FAIL: --suggest-exclusions should warn on stderr when --cat-config uses aged Q for /tmp"
	fail=1
fi
printf 'Q /tmp 1777 root root -\nQ /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_bigq_shadowed=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_bigq_shadowed" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo "FAIL: --suggest-exclusions should not warn when an unaged Q /tmp line precedes an aged one"
	fail=1
fi
printf 'D /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_bigd_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_bigd_expected=$(printf '%s\n%s' \
	'tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d, kept paths included: D /tmp 1777 root root 10d' \
	'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_bigd_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_bigd_expected" ]; then
	echo "FAIL: --suggest-exclusions should warn on stderr when --cat-config uses aged D for /tmp"
	fail=1
fi
printf 'D /tmp 1777 root root -\nq /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_bigd_shadowed=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_bigd_shadowed" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo "FAIL: --suggest-exclusions should not warn when an unaged D /tmp line precedes an aged rule"
	fail=1
fi
printf 'q /tmp 1777 root root -\n' > "$cfg/suggest.cat"
status=0
suggest_unaged_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_unaged_out" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo "FAIL: --suggest-exclusions should not warn when the /tmp rule in --cat-config has age -"
	fail=1
fi
printf 'q /tmp 1777 root root -\nq /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_shadowed_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_shadowed_out" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo "FAIL: --suggest-exclusions should not warn when an unaged /tmp line precedes an aged one"
	fail=1
fi
printf 'q! /tmp 1777 root root -\nq /tmp 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_boot_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_boot_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_warn_expected" ]; then
	echo "FAIL: --suggest-exclusions should skip boot-only (!) rules when checking /tmp age"
	fail=1
fi
printf 'q /tmp 1777 root root -\ne /tmp - - - 10d\n' > "$cfg/suggest.cat"
status=0
suggest_e_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_e_warn_expected=$(printf '%s\n%s' \
	'tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d, kept paths included: e /tmp - - - 10d' \
	'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_e_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_e_warn_expected" ]; then
	echo "FAIL: --suggest-exclusions should warn about an aged winning e rule after an unaged ownership rule"
	fail=1
fi
printf 'e /tmp - - - -\ne /tmp - - - 10d\n' > "$cfg/suggest.cat"
status=0
suggest_unaged_e_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_unaged_e_out" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo "FAIL: --suggest-exclusions should not warn when an unaged e line precedes an aged e line"
	fail=1
fi
for dist_unset in '' '-' '"-"' "'-'" '""' '\x2d' '\x2D' '\055' '\u002d' '\U0000002d' '"\x2d"' "'\\055'"; do
	if [ -n "$dist_unset" ]; then
		printf 'q /tmp 1777 root root %s\nq /tmp 1777 root root 10d\ne /tmp - - - %s\ne /tmp - - - 10d\n' \
			"$dist_unset" "$dist_unset" > "$cfg/suggest.cat"
	else
		printf 'q /tmp 1777 root root\nq /tmp 1777 root root 10d\ne /tmp - - -\ne /tmp - - - 10d\n' > "$cfg/suggest.cat"
	fi
	status=0
	suggest_unset_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
	if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_unset_out" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
		echo "FAIL: --suggest-exclusions should not warn when the winning distribution rules have unset age (${dist_unset:-omitted})"
		fail=1
	fi
done
printf 'q "/tmp" 1777 root root -\r\n' > "$cfg/suggest.cat"
status=0
suggest_crlf_unaged=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_crlf_unaged" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo "FAIL: --suggest-exclusions should not warn when a CRLF /tmp rule in --cat-config has age -"
	fail=1
fi
printf 'q "/tmp" 1777 root root 10d\r\n' > "$cfg/suggest.cat"
status=0
suggest_crlf_aged=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
suggest_crlf_expected=$(printf '%s\n%s' \
	'tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d, kept paths included: q "/tmp" 1777 root root 10d' \
	'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_crlf_aged" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_crlf_expected" ]; then
	echo "FAIL: --suggest-exclusions should strip CRLF when warning on a quoted /tmp age rule"
	fail=1
fi
for suggest_quoted_rule in 'q /tmp 1777 root root "10d 12h"' "e /tmp - - - '10d 12h'"; do
	printf '%s\n' "$suggest_quoted_rule" > "$cfg/suggest.cat"
	status=0
	suggest_quoted_out=$(CAT_SHIM_OUT=$cfg/suggest.cat TMPCLEANER_CONF=$cfg/suggest.conf sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
	suggest_quoted_expected=$(printf '%s\n%s' \
		"tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d 12h, kept paths included: $suggest_quoted_rule" \
		'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
	if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_quoted_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_quoted_expected" ]; then
		echo "FAIL: --suggest-exclusions should print the full decoded age for quoted multi-token /tmp durations ($suggest_quoted_rule)"
		fail=1
	fi
done
for suggest_alias in '%T' '//tmp'; do
	printf 'q %s 1777 root root "10d 12h"\ne %s/ - - - 5d\n' "$suggest_alias" "$suggest_alias" > "$cfg/suggest.cat"
	status=0
	suggest_alias_out=$(env -u TMPDIR -u TEMP -u TMP CAT_SHIM_OUT="$cfg/suggest.cat" TMPCLEANER_CONF="$cfg/suggest.conf" sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
	suggest_alias_expected=$(printf '%s\n%s\n%s' \
		"tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 10d 12h, kept paths included: q $suggest_alias 1777 root root \"10d 12h\"" \
		"tmpcleaner: systemd-tmpfiles-clean.timer still removes /tmp entries older than 5d, kept paths included: e $suggest_alias/ - - - 5d" \
		'tmpcleaner: /tmp is not long-term storage; keep anything that must outlive this age outside /tmp')
	if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_alias_out" | grep -Fq 'systemd-tmpfiles-clean' || [ "$(suggest_err)" != "$suggest_alias_expected" ]; then
		echo "FAIL: --suggest-exclusions should warn for winning $suggest_alias /tmp age rules"
		fail=1
	fi
	printf 'q %s 1777 root root -\nq /tmp 1777 root root 10d\ne /tmp - - - -\ne %s - - - 10d\n' "$suggest_alias" "$suggest_alias" > "$cfg/suggest.cat"
	status=0
	suggest_alias_shadow=$(env -u TMPDIR -u TEMP -u TMP CAT_SHIM_OUT="$cfg/suggest.cat" TMPCLEANER_CONF="$cfg/suggest.conf" sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
	if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_alias_shadow" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
		echo "FAIL: --suggest-exclusions should respect shadowing between /tmp and $suggest_alias rules"
		fail=1
	fi
done
printf 'q %%T 1777 root root 10d\n' > "$cfg/suggest.cat"
status=0
suggest_outside_t=$(env -u TMPDIR -u TMP TEMP=/ CAT_SHIM_OUT="$cfg/suggest.cat" TMPCLEANER_CONF="$cfg/suggest.conf" sh "$here/tmpcleaner" --suggest-exclusions 2>"$cfg/suggest.err") || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$suggest_outside_t" | grep -Fq 'systemd-tmpfiles-clean' || [ -n "$(suggest_err)" ]; then
	echo 'FAIL: --suggest-exclusions should not warn for %T when the temporary directory is outside /tmp'
	fail=1
fi
rm -rf "$suggest_plain" "$suggest_awkward" "$suggest_kept" "$cfg/suggest.conf" "$cfg/suggest.conf.d" "$cfg/suggest.cat" "$cfg/suggest.err" "$cfg/suggest.prom"
suggest_plain=
suggest_awkward=
suggest_kept=
[ "$fail" = 0 ] || exit 1

# Source comments label each contributing file and the generated exclusions.
sources_conf=$cfg/$(printf 'sources\n\t\177.conf')
sources_dropin=$(printf '50-keep\r.conf')
mkdir "$sources_conf.d"
printf 'd %s - - - amM:12h' "$dir" > "$sources_conf"
printf 'x %s/source-dropin' "$dir" > "$sources_conf.d/$sources_dropin"
printf '# /usr/lib/tmpfiles.d/ignored.conf\r\nx /tmp\r\nx /tmp/\r\nx "/tmp/"\r\nx /tmp/\r\r\nx /var/tmp/other\r\n# /usr/lib/tmpfiles.d/package\t.conf\r\n# /tmp/.X11-unix is shared\r\nx %s/source-package\r\nX %s/source-second - - - amM:12h\n' \
	"$dir" "$dir" > "$cfg/sources.cat"
sources_expected=$(printf '%s\n' \
	"# source: $cfg/sources???.conf" "d $dir - - - amM:12h" \
	"# source: $cfg/sources???.conf.d/50-keep?.conf" "x $dir/source-dropin" \
	'# source: /usr/lib/tmpfiles.d/package?.conf' "x $dir/source-package" "X $dir/source-second - - - amM:12h" \
	'# source: generated (in-use, markers, --exclude-prefix, --exclude-from0)')
status=0
sources_out=$(CAT_SHIM_OUT=$cfg/sources.cat TMPCLEANER_CONF=$sources_conf sh "$here/tmpcleaner" \
	--print-rules --with-sources "--exclude-prefix=$dir/source-explicit") || status=$?
if [ "$status" -ne 0 ] || [ "$(printf '%s\n' "$sources_out" | sed -n '1,8p')" != "$sources_expected" ] ||
	[ "$(printf '%s\n' "$sources_out" | grep -c '^# source: ')" -ne 4 ] ||
	! printf '%s\n' "$sources_out" | grep -Fxq "x \"$dir/source-explicit\""; then
	echo 'FAIL: --print-rules --with-sources should label configured, package and generated blocks in order and escape control bytes'
	fail=1
fi
status=0
sources_color=$(SYSTEMD_COLORS=1 CAT_SHIM_OUT=$cfg/sources.cat TMPCLEANER_CONF=$sources_conf sh "$here/tmpcleaner" \
	--print-rules --with-sources "--exclude-prefix=$dir/source-explicit") || status=$?
if [ "$status" -ne 0 ] || [ "$(printf '%s\n' "$sources_color" | sed -n '1,8p')" != "$sources_expected" ]; then
	echo 'FAIL: --print-rules --with-sources must label package blocks under SYSTEMD_COLORS=1'
	fail=1
fi
status=0
sources_plain=$(CAT_SHIM_OUT=$cfg/sources.cat TMPCLEANER_CONF=$sources_conf sh "$here/tmpcleaner" \
	--print-rules "--exclude-prefix=$dir/source-explicit") || status=$?
sources_plain_expected=$(printf '%s\n' "$sources_expected" | sed '/^# source: /d')
if [ "$status" -ne 0 ] || [ "$(printf '%s\n' "$sources_plain" | sed -n '1,4p')" != "$sources_plain_expected" ] ||
	printf '%s\n' "$sources_plain" | grep -q '^# source: ' ||
	! printf '%s\n' "$sources_plain" | grep -Fxq "x \"$dir/source-explicit\""; then
	echo 'FAIL: plain --print-rules should preserve configured and package rule bytes without source comments'
	fail=1
fi
printf '# /usr/lib/tmpfiles.d/local keeps.conf\r\n# /tmp/.X11-unix is shared\r\nx %s/source-space\n' "$dir" > "$cfg/sources.cat"
status=0
sources_space_out=$(CAT_SHIM_OUT=$cfg/sources.cat TMPCLEANER_CONF=$sources_conf sh "$here/tmpcleaner" --print-rules --with-sources) || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$sources_space_out" | grep -Fxq '# source: /usr/lib/tmpfiles.d/local keeps.conf' ||
	! printf '%s\n' "$sources_space_out" | grep -Fxq "x $dir/source-space"; then
	echo 'FAIL: --print-rules --with-sources should attribute cat-config headers containing spaces'
	fail=1
fi
status=0
sources_space_plain=$(CAT_SHIM_OUT=$cfg/sources.cat TMPCLEANER_CONF=$sources_conf sh "$here/tmpcleaner" --print-rules) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$sources_space_plain" | grep -q '^# source: ' ||
	! printf '%s\n' "$sources_space_plain" | grep -Fxq "x $dir/source-space"; then
	echo 'FAIL: plain --print-rules should keep rules from space-named cat-config headers without source comments'
	fail=1
fi
printf 'x %s/bad\r\r\n' "$dir" > "$cfg/sources.cat"
status=0
CAT_SHIM_OUT=$cfg/sources.cat TMPCLEANER_CONF=$sources_conf sh "$here/tmpcleaner" \
	--print-rules > "$cfg/sources.out" 2> "$cfg/sources.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/sources.out" ] ||
	! grep -Fxq "tmpcleaner: cannot safely interpret rule with in-use protection: raw CR, FF or VT in rule: x $dir/bad?" "$cfg/sources.err" ||
	[ -n "$(tr -d '\n' < "$cfg/sources.err" | LC_ALL=C tr -dc '\001-\037\177')" ]; then
	echo 'FAIL: --cat-config import must not double-strip an embedded CR before CRLF, and the refusal must mask it'
	fail=1
fi
rm -rf "$sources_conf" "$sources_conf.d" "$cfg/sources.cat" "$cfg/sources.out" "$cfg/sources.err"
for sources_mode in clean --dry-run --prefix=/tmp --check0 --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions --check-config -h --help; do
	case "$sources_mode" in
		clean) set -- ;;
		*) set -- "$sources_mode" ;;
	esac
	status=0
	sources_err=$(MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" "$@" --with-sources 2>&1) || status=$?
	if [ "$status" -ne 2 ] || [ "$sources_err" != 'tmpcleaner: --with-sources requires --print-rules or --check' ]; then
		echo "FAIL: $sources_mode should reject --with-sources with exit 2 before config or scratch setup"
		fail=1
	fi
done
for reasons_mode in clean --dry-run --prefix=/tmp --check --print-rules --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions --check-config -h --help; do
	case "$reasons_mode" in
		clean) set -- ;;
		--check) set -- --check "$dir/old.txt" ;;
		*) set -- "$reasons_mode" ;;
	esac
	status=0
	reasons_err=$(MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" "$@" --with-reasons 2>&1) || status=$?
	if [ "$status" -ne 2 ] || [ "$reasons_err" != 'tmpcleaner: --with-reasons requires --check0' ]; then
		echo "FAIL: $reasons_mode should reject --with-reasons with exit 2 before config or scratch setup"
		fail=1
	fi
done

argdir=$(mktemp -d "$dir/args.XXXXXX")
touch "$argdir/old.txt" "$argdir/held.txt"
old "$argdir/old.txt" "$argdir/held.txt"
# shellcheck disable=SC2217 # sleep only holds held.txt open for the in-use scan
sleep infinity 3<"$argdir/held.txt" & arg_held_pid=$!
pids="$pids $arg_held_pid"
cp "$conf" "$cfg/other.conf"
for arg in --remove --create --purge --boot --root=/ --prefix --prefix= --prefix=tmp --prefix=relative/x --prefix=/tmp/a/../b --prefix=/tmp/./a --prefix=/tmp/a/. --exclude-prefix --exclude-prefix= --exclude-prefix=old.txt --exclude-from0 --exclude-from0=list "$cfg/other.conf"; do
	status=0
	arg_err=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$arg" 2>&1 >/dev/null) || status=$?
	if [ "$status" -ne 2 ] || [ ! -e "$argdir/old.txt" ] || ! printf '%s\n' "$arg_err" | grep -Fq 'unsupported argument'; then
		echo "FAIL: $arg should be rejected with exit 2 and keep old.txt"
		fail=1
	fi
done
for arg in --prefix=tmp --prefix=/tmp/a/../b; do
	status=0
	arg_err=$(MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" --print-removable0 "$arg" 2>&1 >/dev/null) || status=$?
	if [ "$status" -ne 2 ] || [ "$arg_err" != "tmpcleaner: unsupported argument: $arg" ]; then
		echo "FAIL: --print-removable0 should reject $arg with exit 2 before config or scratch setup"
		fail=1
	fi
done
# A prefix that selects no rule warns once and keeps the exit status.
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run "--prefix=$argdir/no-such-rule" > /dev/null 2> "$cfg/prefix-none.err" || status=$?
warned=$(grep -Fxc 'tmpcleaner: --prefix selected no cleanup rule' "$cfg/prefix-none.err") || :
if [ "$status" -ne 0 ] || [ "$warned" != 1 ] || [ ! -e "$argdir/old.txt" ]; then
	echo 'FAIL: --dry-run --prefix selecting no configured rule should warn once and keep exit 0'
	fail=1
fi
# A prefix that selects the configured root must not warn.
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run "--prefix=$dir" > /dev/null 2> "$cfg/prefix-none.err" || :
if grep -Fq 'tmpcleaner: --prefix selected no cleanup rule' "$cfg/prefix-none.err" || [ ! -e "$argdir/old.txt" ]; then
	echo 'FAIL: --dry-run --prefix selecting a configured rule should not warn'
	fail=1
fi
# A prefix that matches only an unaged x rule keeps it but selects no cleanup rule.
{ cat "$conf"; printf '\nx %s\n' "$argdir/old.txt"; } > "$cfg/prefix-x.conf"
status=0
TMPCLEANER_CONF=$cfg/prefix-x.conf sh "$here/tmpcleaner" "--prefix=$argdir/old.txt" > /dev/null 2> "$cfg/prefix-none.err" || status=$?
warned=$(grep -Fxc 'tmpcleaner: --prefix selected no cleanup rule' "$cfg/prefix-none.err") || :
if [ "$status" -ne 0 ] || [ "$warned" != 1 ] || [ ! -e "$argdir/old.txt" ]; then
	echo 'FAIL: --prefix matching only an unaged x rule should warn once that no cleanup rule was selected, keep exit 0 and remove nothing'
	fail=1
fi
# Boot-only, unaged and create-only rules clean nothing under --clean, so they select no cleanup rule.
mkdir "$argdir/rule"
touch "$argdir/rule/old.txt"
old "$argdir/rule/old.txt" "$argdir/rule"
for prefix_rule in 'd! %s - - - 1h' 'd %s' 'f %s/old.txt'; do
	# shellcheck disable=SC2059 # each rule template carries the path placeholder
	{ cat "$conf"; printf "\\n$prefix_rule\\n" "$argdir/rule"; } > "$cfg/prefix-x.conf"
	status=0
	TMPCLEANER_CONF=$cfg/prefix-x.conf sh "$here/tmpcleaner" "--prefix=$argdir/rule" > /dev/null 2> "$cfg/prefix-none.err" || status=$?
	warned=$(grep -Fxc 'tmpcleaner: --prefix selected no cleanup rule' "$cfg/prefix-none.err") || :
	if [ "$status" -ne 0 ] || [ "$warned" != 1 ] || [ ! -e "$argdir/rule/old.txt" ]; then
		echo "FAIL: --prefix selecting only '$prefix_rule' should warn once that no cleanup rule was selected, keep exit 0 and remove nothing"
		fail=1
	fi
done
# Aged d, x, X glob and r rules, and an unaged X that may inherit an age, still select a cleanup rule.
# The ages skip atime, which an unprivileged run cannot preserve; backend status 73 (an unsafe
# path transition in a user namespace) comes after the warning step and still proves no warning.
for prefix_rule in 'd %s - - - mM:1h' 'x %s - - - mM:1h' 'X %s/* - - - mM:1h' 'r %s/old.txt - - - mM:1h' 'X %s'; do
	# shellcheck disable=SC2059 # each rule template carries the path placeholder
	{ cat "$conf"; printf "\\n$prefix_rule\\n" "$argdir/rule"; } > "$cfg/prefix-x.conf"
	status=0
	TMPCLEANER_CONF=$cfg/prefix-x.conf sh "$here/tmpcleaner" --dry-run "--prefix=$argdir/rule" > /dev/null 2> "$cfg/prefix-none.err" || status=$?
	if { [ "$status" -ne 0 ] && [ "$status" -ne 73 ]; } || grep -Fq 'tmpcleaner: --prefix selected no cleanup rule' "$cfg/prefix-none.err" || [ ! -e "$argdir/rule/old.txt" ]; then
		echo "FAIL: --dry-run --prefix selecting '$prefix_rule' should exit 0 without warning"
		fail=1
	fi
done
rm -rf "$cfg/prefix-none.err" "$cfg/prefix-x.conf" "$argdir/rule"
for arg in --dry-run --prefix=/tmp --print-rules --remove --help --exclude-prefix --exclude-prefix= --exclude-prefix=relative --exclude-from0 --exclude-from0=relative extra ''; do
	for with_excl in 0 1; do
		if [ "$with_excl" = 1 ]; then
			set -- --print-rules --exclude-prefix=/tmp/x "$arg"
		else
			set -- --print-rules "$arg"
		fi
		status=0
		arg_err=$(MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" "$@" 2>&1 >/dev/null) || status=$?
		if [ "$status" -ne 2 ] || [ "$arg_err" != "tmpcleaner: unsupported argument: $arg" ] || [ ! -e "$argdir/old.txt" ]; then
			echo "FAIL: --print-rules should reject $arg with exit 2 before config or scratch setup"
			fail=1
		fi
	done
done
for lead_arg in --dry-run --prefix=/tmp --exclude-prefix=/tmp/x; do
	status=0
	arg_err=$(MKTEMP_SHIM_FAIL=both TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" "$lead_arg" --print-rules 2>&1 >/dev/null) || status=$?
	if [ "$status" -ne 2 ] || [ "$arg_err" != 'tmpcleaner: unsupported argument: --print-rules' ] || [ ! -e "$argdir/old.txt" ]; then
		echo "FAIL: trailing --print-rules after $lead_arg should be rejected with exit 2"
		fail=1
	fi
done
status=0
print_excl_rules=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules --exclude-prefix=/tmp/x "--exclude-prefix=$argdir") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$print_excl_rules" | grep -Fxq 'x "/tmp/x"' ||
	! printf '%s\n' "$print_excl_rules" | grep -Fxq "x \"$argdir\"" || [ ! -e "$argdir/old.txt" ]; then
	echo "FAIL: --print-rules --exclude-prefix should include exclusion rules without cleaning"
	fail=1
fi
status=0
excl_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run --exclude-prefix="$dir/old.txt" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$excl_preview" | grep -Fq "$dir/old.txt"; then
	echo "FAIL: --dry-run --exclude-prefix should exit 0 and omit excluded path"
	fail=1
fi
ln -s "$dir" "$dir/excllink"
for excl_arg in "$dir/nonexistent/../old.txt" "$dir/excllink/old.txt"; do
	status=0
	excl_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run --exclude-prefix="$excl_arg" 2>&1) || status=$?
	if [ "$status" -ne 0 ] || printf '%s\n' "$excl_preview" | grep -Fq "$dir/old.txt"; then
		echo "FAIL: --dry-run --exclude-prefix=$excl_arg should canonicalize and omit old.txt"
		fail=1
	fi
done
rm -f "$dir/excllink"
excl_sym=$(mktemp -d "$dir/excl-sym.XXXXXX")
mkdir "$excl_sym/real"
touch "$excl_sym/real/old.txt"
old "$excl_sym/real/old.txt" "$excl_sym/real"
ln -s "$excl_sym/real" "$excl_sym/link"
ln -s /etc "$excl_sym/out"
touch -h -d '13 hours ago' "$excl_sym/link" "$excl_sym/out"
status=0
excl_rules=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$excl_sym/link") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$excl_rules" | grep -Fxq "x \"$excl_sym/link\"" ||
	printf '%s\n' "$excl_rules" | grep -Fxq "x \"$excl_sym/real\""; then
	echo "FAIL: --print-rules --exclude-prefix on bare symlink should protect the symlink itself"
	fail=1
fi
status=0
excl_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run "--exclude-prefix=$excl_sym/link" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$excl_preview" | grep -Fq "$excl_sym/link" ||
	! printf '%s\n' "$excl_preview" | grep -Fq "$excl_sym/real/old.txt"; then
	echo "FAIL: --dry-run --exclude-prefix on bare symlink should protect only the symlink itself"
	fail=1
fi
status=0
excl_rules=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$excl_sym/out") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$excl_rules" | grep -Fxq "x \"$excl_sym/out\""; then
	echo "FAIL: --print-rules --exclude-prefix on bare outside-target symlink should protect the symlink itself"
	fail=1
fi
status=0
excl_check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$excl_sym/link" "--exclude-prefix=$excl_sym/link" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$excl_check_out" != "kept: $excl_sym/link" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: kept by an explicit --exclude-prefix' ]; then
	echo "FAIL: --check on bare symlink with matching --exclude-prefix should report kept"
	fail=1
fi
status=0
excl_check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$excl_sym/link/" "--exclude-prefix=$excl_sym/link" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$excl_check_out" != "would be removed: $excl_sym/link/" ] || [ -s "$cfg/check.err" ]; then
	echo "FAIL: --check on symlink/ with bare --exclude-prefix=symlink should still report target removable"
	fail=1
fi
for excl_arg in "$excl_sym/link/" "$excl_sym/link//"; do
	status=0
	excl_rules=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$excl_arg") || status=$?
	if [ "$status" -ne 0 ] || ! printf '%s\n' "$excl_rules" | grep -Fxq "x \"$excl_sym/real\"" ||
		printf '%s\n' "$excl_rules" | grep -Fxq "x \"$excl_sym/link\""; then
		echo "FAIL: --print-rules --exclude-prefix=$excl_arg should resolve trailing slash to symlink target"
		fail=1
	fi
done
status=0
excl_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run "--exclude-prefix=$excl_sym/link/" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$excl_preview" | grep -Fq "$excl_sym/real" ||
	! printf '%s\n' "$excl_preview" | grep -Fq "$dir/old.txt"; then
	echo "FAIL: --dry-run --exclude-prefix with trailing slash on symlink should protect target and still announce unrelated entries"
	fail=1
fi
status=0
excl_check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$excl_sym/link/" "--exclude-prefix=$excl_sym/link/" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$excl_check_out" != "kept: $excl_sym/link/" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: kept by an explicit --exclude-prefix' ]; then
	echo "FAIL: --check on symlink/ with matching --exclude-prefix=symlink/ should report kept"
	fail=1
fi
status=0
excl_check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$excl_sym/real/old.txt" "--exclude-prefix=$excl_sym/link/" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$excl_check_out" != "kept: $excl_sym/real/old.txt" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: kept by an explicit --exclude-prefix' ]; then
	echo "FAIL: --check on file under target with --exclude-prefix=symlink/ should report kept"
	fail=1
fi
for outside_excl in /var/x /tmp/../var /tmpx / "$excl_sym/out/" "$excl_sym/out//"; do
	for mode in --print-rules --dry-run clean --check; do
		expected_status=1
		case "$mode" in
			clean) set -- ;;
			--check) set -- --check "$dir/old.txt"; expected_status=2 ;;
			*) set -- "$mode" ;;
		esac
		status=0
		outside_err=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" "--exclude-prefix=$outside_excl" 2>&1 >/dev/null) || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$dir/old.txt" ] || [ ! -e "$excl_sym/real/old.txt" ] ||
			[ "$outside_err" != "tmpcleaner: --exclude-prefix must be under /tmp: $outside_excl" ]; then
			echo "FAIL: $mode --exclude-prefix=$outside_excl should be rejected with exit $expected_status before cleaning (got $status: $outside_err)"
			fail=1
		fi
	done
done
rm -rf "$excl_sym"
status=0
print_tmp_rules=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules --exclude-prefix=/tmp/ 2>&1) || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$print_tmp_rules" | grep -Fxq 'x "/tmp"'; then
	echo "FAIL: --print-rules --exclude-prefix=/tmp/ should be accepted as /tmp"
	fail=1
fi
status=0
held_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$held_preview" | grep -Fq "$argdir/held.txt"; then
	echo "FAIL: plain --dry-run should not announce held.txt"
	fail=1
fi
status=0
held_dir_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run --exclude-prefix="$argdir" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$held_dir_preview" | grep -Fq "$argdir/held.txt"; then
	echo "FAIL: --dry-run --exclude-prefix on parent directory should not announce held.txt"
	fail=1
fi
status=0
held_file_preview=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --dry-run --exclude-prefix="$argdir/held.txt" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$held_file_preview" | grep -Fq "$argdir/held.txt"; then
	echo "FAIL: --dry-run --exclude-prefix on held.txt should not announce held.txt"
	fail=1
fi
kill "$arg_held_pid" 2>/dev/null || :
wait "$arg_held_pid" 2>/dev/null || :
forget_pid "$arg_held_pid"
rm -rf "$argdir"
rm -f "$cfg/other.conf"
[ "$fail" = 0 ] || exit 1

# Through a symlinked parent directory --check must still find the real path.
ln -s "$dir" "$dir/selflink"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/selflink/old.txt") || status=$?
if [ "$status" -ne 0 ]; then
	echo "FAIL: --check should resolve a symlinked parent directory"
	fail=1
fi
for name in old.txt 'open a%b.txt' new.txt; do
	status=0
	check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/$name" 2>"$cfg/check.err") || status=$?
	check_err=$(cat "$cfg/check.err")
	if [ "$name" = old.txt ]; then
		expected="would be removed: $dir/$name"
		expected_err=
		expected_status=0
	elif [ "$name" = 'open a%b.txt' ]; then
		expected="kept: $dir/$name"
		expected_err="tmpcleaner: in use by a running process: PID $held_pid (sleep)"
		expected_status=1
	else
		expected="kept: $dir/$name"
		expected_err='tmpcleaner: not old enough, or kept by a configuration rule'
		expected_status=1
	fi
	if [ "$status" -ne "$expected_status" ] || [ "$check_out" != "$expected" ] || [ "$check_err" != "$expected_err" ] || [ ! -e "$dir/$name" ]; then
		echo "FAIL: --check should report $name without deleting it"
		fail=1
	fi
done
# The reason names at most three distinct holder PIDs, in recorded order.
printf '%s\0%s\0' "$dir/open a%b.txt" '99999991 99999991 99999992 99999993 99999994' > "$cfg/check-holders-many"
status=0
check_out=$(AWK_SHIM_HOLDERS=$cfg/check-holders-many TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/open a%b.txt" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/open a%b.txt" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: in use by a running process: PID 99999991 (?), PID 99999992 (?), PID 99999993 (?)' ]; then
	echo 'FAIL: --check must name the first three distinct holder PIDs'
	cat "$cfg/check.err"
	fail=1
fi
rm -f "$cfg/check-holders-many"
# With several candidates, the held-path and marker reasons name the first in sorted
# order, whatever the creation order and so the walk order.
for pair_order in 'a b' 'b a'; do
	pairdir=$(mktemp -d "$dir/check-pair.XXXXXX")
	for name in $pair_order; do
		touch "$pairdir/$name"
	done
	old "$pairdir" "$pairdir/a" "$pairdir/b"
	# shellcheck disable=SC2217 # sleep only holds both files open for the in-use scan
	sleep infinity 3<"$pairdir/a" 4<"$pairdir/b" & pair_pid=$!
	pids="$pids $pair_pid"
	waited=0
	until [ "$(readlink "/proc/$pair_pid/fd/3" 2>/dev/null)" = "$pairdir/a" ] && \
	      [ "$(readlink "/proc/$pair_pid/fd/4" 2>/dev/null)" = "$pairdir/b" ]; do
		if [ "$waited" -ge 100 ]; then
			echo "FAIL: timed out waiting for the held pair"
			exit 1
		fi
		waited=$((waited + 1))
		sleep 0.1
	done
	printf '%s\0%s\0' "$pairdir/b" "$pairdir/a" > "$cfg/check-inuse-pair"
	for pair_case in walk reversed; do
		status=0
		if [ "$pair_case" = walk ]; then
			check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$pairdir" 2>"$cfg/check.err") || status=$?
		else
			check_out=$(AWK_SHIM_INUSE=$cfg/check-inuse-pair TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$pairdir" 2>"$cfg/check.err") || status=$?
		fi
		if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $pairdir" ] ||
			[ "$(cat "$cfg/check.err")" != "tmpcleaner: holds an in-use path: $pairdir/a; used by PID $pair_pid (sleep)" ]; then
			echo "FAIL: --check must name the first held descendant in sorted order ($pair_order, $pair_case)"
			cat "$cfg/check.err"
			fail=1
		fi
	done
	kill "$pair_pid" 2>/dev/null || :
	wait "$pair_pid" 2>/dev/null || :
	forget_pid "$pair_pid"
	rm -rf "$pairdir"
	# Markers count only at /tmp/<a> and /tmp/<a>/<b>, so the marked pair needs its
	# own top directory: one marker there and one in sub, created in either order.
	marker_top=$(mktemp -d /tmp/tmpcleaner-pair.XXXXXX)
	for name in $pair_order; do
		if [ "$name" = a ]; then
			touch "$marker_top/.tmpcleaner-keep"
		else
			mkdir "$marker_top/sub"
			touch "$marker_top/sub/.tmpcleaner-keep"
		fi
	done
	touch "$marker_top/sub/f"
	old "$marker_top/sub/f"
	printf 'd %s - - - amM:12h\n' "$marker_top" > "$cfg/check-mark-pair.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-mark-pair.conf sh "$here/tmpcleaner" --check "$marker_top/sub/f" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $marker_top/sub/f" ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $marker_top" ]; then
		echo "FAIL: --check must name the first marker directory in sorted order ($pair_order)"
		cat "$cfg/check.err"
		fail=1
	fi
	rm -rf "$marker_top"
	marker_top=
done
rm -f "$cfg/check-inuse-pair" "$cfg/check-mark-pair.conf" "$cfg/check.err"
# A partial preview must account for every verdict that depends on it.
check_tree=$(mktemp -d "$dir/check-denied.XXXXXX")
blocked=$check_tree/job/private
readable=$check_tree/job/private-sibling
mkdir -p "$blocked" "$readable"
touch "$blocked/file" "$readable/old" "$readable/fresh"
old "$blocked/file" "$readable/old"
ln -s "$blocked" "$check_tree/alias"
printf 'd %s - - - amM:12h\n' "$check_tree" > "$cfg/check-denied.conf"
printf '1 1 0:1 / %s rw - tmpfs tmpfs rw\n' "$blocked" > "$cfg/check-denied.mounts"
for mode in --check --check0; do
	for check_case in exact ancestor descendant alias unsafe unexplained unrelated \
		mounted mount-parent mount-sibling missing mount-unrelated \
		noncanon-dotdot noncanon-dot noncanon-slash noncanon-trailing \
		prefixed-info prefixed-unsafe restore-time empty-fail empty-73; do
		preview_stdout="Would remove file \"$readable/old\"."
		diagnostic="Opening directory \"$blocked\" failed, ignoring: Permission denied"
		preview_status=73
		expected_status=2
		expected_err=
		mount_info=
		case "$check_case" in
			exact) target=$blocked; diagnostic="Failed to open directory $blocked: Permission denied" ;;
			ancestor) target=$check_tree/alias/file ;;
			descendant) target=$check_tree/job ;;
			alias) target=$blocked/file; diagnostic="Failed to open directory $check_tree/alias: Permission denied" ;;
			unsafe)
				target=$readable/fresh
				diagnostic="$diagnostic
Detected unsafe path transition during canonicalization of $target."
				;;
			unexplained) target=$readable/old; diagnostic= ;;
			unrelated) target=$readable/fresh; expected_status=1 ;;
			mounted) mount_info=$cfg/check-denied.mounts; target=$blocked/file; expected_status=1 ;;
			mount-parent) mount_info=$cfg/check-denied.mounts; target=$check_tree/job; expected_status=1 ;;
			mount-sibling)
				mount_info=$cfg/check-denied.mounts
				target=$readable/fresh
				[ "$mode" != --check0 ] || target=$blocked/file
				diagnostic="$diagnostic
Failed to open directory $readable: Permission denied"
				;;
			missing)
				target=$readable/fresh
				diagnostic="Opening directory \"$blocked/missing/deep\" failed, ignoring: Permission denied"
				;;
			mount-unrelated)
				mount_info=$cfg/check-denied.mounts
				target=$readable/fresh
				diagnostic="Opening directory \"$blocked/missing/deep\" failed, ignoring: Permission denied"
				expected_status=1
				;;
			# Mounted denials skip realpath, so non-canonical spellings must fail in awk.
			noncanon-dotdot)
				mount_info=$cfg/check-denied.mounts
				target=$readable/fresh
				diagnostic="Opening directory \"$blocked/..\" failed, ignoring: Permission denied"
				;;
			noncanon-dot)
				mount_info=$cfg/check-denied.mounts
				target=$readable/fresh
				diagnostic="Opening directory \"$blocked/./sub\" failed, ignoring: Permission denied"
				;;
			noncanon-slash)
				mount_info=$cfg/check-denied.mounts
				target=$readable/fresh
				diagnostic="Opening directory \"$blocked//sub\" failed, ignoring: Permission denied"
				;;
			noncanon-trailing)
				mount_info=$cfg/check-denied.mounts
				target=$readable/fresh
				diagnostic="Opening directory \"$blocked/\" failed, ignoring: Permission denied"
				;;
			prefixed-info)
				target=$readable/fresh
				preview_stdout="<30>Would remove file \"$readable/old\".${nl}<30>Would remove file \"$readable/multi${nl}<30>line\"."
				diagnostic="<28>Opening directory \"$blocked\" failed, ignoring: Permission denied"
				expected_status=1
				;;
			prefixed-unsafe)
				target=$readable/fresh
				preview_stdout="<30>Would remove file \"$readable/old\"."
				diagnostic="$diagnostic${nl}<28>Detected unsafe path transition during canonicalization of $target."
				expected_err="Would remove file \"$readable/old\".${nl}Opening directory \"$blocked\" failed, ignoring: Permission denied${nl}Detected unsafe path transition during canonicalization of $target."
				;;
			restore-time)
				target=$readable/fresh
				preview_stdout="Would remove file \"$readable/old\".${nl}Would restore access and modification time on \"$readable\": 2024-01-01 00:00:00, 2024-01-01 00:00:00"
				expected_status=1
				;;
			empty-fail)
				target=$readable/fresh
				preview_stdout=
				diagnostic=
				preview_status=1
				expected_err='tmpcleaner: systemd-tmpfiles preview exited with status 1'
				;;
			empty-73)
				target=$readable/fresh
				preview_stdout=
				diagnostic=
				expected_err='tmpcleaner: systemd-tmpfiles preview exited with status 73'
				;;
		esac
		set -- "$mode"
		[ "$mode" != --check ] || set -- "$mode" "$target"
		printf '%s\0' "$readable/old" "$target" "$readable/old" > "$cfg/check-denied.paths"
		: > "$cfg/check-denied.expected"
		if [ "$expected_status" -eq 1 ]; then
			if [ "$mode" = --check ]; then
				printf 'kept: %s\n' "$target" > "$cfg/check-denied.expected"
			else
				printf 'removed\0%s\0kept\0%s\0removed\0%s\0' \
					"$readable/old" "$target" "$readable/old" > "$cfg/check-denied.expected"
			fi
		fi
		status=0
		CLEAN_SHIM_STDOUT=$preview_stdout CLEAN_SHIM_STDERR=$diagnostic CLEAN_SHIM_STATUS=$preview_status \
			MOUNTINFO_SHIM_FILE=$mount_info TMPCLEANER_CONF=$cfg/check-denied.conf sh "$here/tmpcleaner" "$@" < "$cfg/check-denied.paths" \
			> "$cfg/check-denied.out" 2> "$cfg/check-denied.err" || status=$?
		err_ok=1
		if [ "$expected_status" = 2 ]; then
			if [ -n "$expected_err" ]; then
				[ "$(cat "$cfg/check-denied.err")" = "$expected_err" ] || err_ok=0
			elif [ -n "$diagnostic" ]; then
				grep -Fxq -- "${diagnostic##*"$nl"}" "$cfg/check-denied.err" || err_ok=0
			fi
		fi
		if [ "$status" -ne "$expected_status" ] || ! cmp -s "$cfg/check-denied.expected" "$cfg/check-denied.out" || [ "$err_ok" -ne 1 ]; then
			echo "FAIL: $mode must judge only paths unaffected by a partial preview ($check_case)"
			fail=1
		fi
	done
done
# The preview without a matching exclusion needs the same evidence before naming the rule.
keep_rule="x $blocked"
printf '%s\n' "$keep_rule" >> "$cfg/check-denied.conf"
for failed_dir in "$blocked" "$readable"; do
	diagnostic="Failed to open directory \"$failed_dir\": Permission denied"
	status=0
	check_out=$(CLEAN_SHIM_KEEP_RULE=$keep_rule CLEAN_SHIM_STDOUT="Would remove \"$blocked/file\"" \
		CLEAN_SHIM_STDERR=$diagnostic CLEAN_SHIM_STATUS=73 TMPCLEANER_CONF=$cfg/check-denied.conf \
		sh "$here/tmpcleaner" --check "$blocked/file" 2> "$cfg/check-denied.err") || status=$?
	if [ "$failed_dir" = "$blocked" ]; then
		if [ "$status" -ne 2 ] || [ -n "$check_out" ] || ! grep -Fxq -- "$diagnostic" "$cfg/check-denied.err"; then
			echo 'FAIL: --check must report a blocked rule probe without a verdict'
			fail=1
		fi
	elif [ "$status" -ne 1 ] || [ "$check_out" != "kept: $blocked/file" ] ||
		[ "$(cat "$cfg/check-denied.err")" != "tmpcleaner: kept by configuration rule: $keep_rule" ]; then
		echo 'FAIL: --check must name the keeping rule when only an unrelated directory blocks its probe'
		fail=1
	fi
done
rm -rf "$check_tree"
rm -f "$cfg/check-denied.conf" "$cfg/check-denied.mounts" "$cfg/check-denied.paths" "$cfg/check-denied.expected" "$cfg/check-denied.out" "$cfg/check-denied.err"

# A separate cleanup root can override an ancestor x exclusion.
override_root=$dir/check-override
override_quoted=$override_root/quoted${tab}keep
override_boot_id=$(tr -d '-' < /proc/sys/kernel/random/boot_id)
override_boot=$override_root/boot-$override_boot_id
override_rel=${override_root#/tmp/}
mkdir -p "$override_root/keep/nested" "$override_root/keep-sibling" "$override_quoted" "$override_boot/nested"
touch "$override_root/keep/old" "$override_root/keep/nested/old" "$override_root/keep-sibling/old" "$override_quoted/old" "$override_boot/nested/old"
old "$override_root/keep/old" "$override_root/keep/nested/old" "$override_root/keep-sibling/old" "$override_quoted/old" "$override_boot/nested/old"
# The file selector defaults to all timestamps, including ctime and birth time.
sleep 2
# An e root at the excluded path honours the x rule, so d, D, v, q, Q and C
# override it there while e overrides an ancestor x rule at a nested path.
mkdir "$cfg/override-source"
for cleanup_type in d D v q Q C; do
	cleanup_arg=
	[ "$cleanup_type" != C ] || cleanup_arg=" $cfg/override-source"
	printf 'x %s/keep\n%s %s/keep - - - M:1s%s\n%s %s/keep-sibling - - - M:1s%s\n' \
		"$override_root" "$cleanup_type" "$override_root" "$cleanup_arg" \
		"$cleanup_type" "$override_root" "$cleanup_arg" > "$cfg/check-override.conf"
	for override_path in keep/old keep/nested/old keep-sibling/old; do
		status=0
		check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/$override_path" \
			2> "$cfg/check-override.err") || status=$?
		expected_err=''
		case "$override_path" in
			keep/*) expected_err="tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep still cleans it" ;;
		esac
		if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/$override_path" ] ||
			[ "$(cat "$cfg/check-override.err")" != "$expected_err" ] || [ ! -e "$override_root/$override_path" ]; then
			echo 'FAIL: --check should advise only when a literal x exclusion is overridden by a cleanup root'
			fail=1
		fi
	done
done
printf 'x %s/keep\ne %s/keep/nested - - - M:1s\n' "$override_root" "$override_root" > "$cfg/check-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
	2> "$cfg/check-override.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
	[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
	echo 'FAIL: --check should name a nested e cleanup root below a literal x exclusion'
	fail=1
fi
# Name the nested root even when an age-less or older-age outer rule comes first.
for outer_age in - M:30d; do
	printf 'x %s/keep\nd %s/keep - - - %s\nd %s/keep/nested - - - M:1s\n' "$override_root" "$override_root" "$outer_age" "$override_root" > "$cfg/check-override.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
		[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
		echo "FAIL: --check should name the deepest cleanup root below the literal x exclusion ($outer_age)"
		fail=1
	fi
done
status=0
printf '%s\0' "$override_root/keep/nested/old" |
	TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check-override.out" 2> "$cfg/check-override.err" || status=$?
printf 'removed\0%s\0' "$override_root/keep/nested/old" > "$cfg/check-override.expected"
if [ "$status" -ne 0 ] || ! cmp -s "$cfg/check-override.expected" "$cfg/check-override.out" || [ -s "$cfg/check-override.err" ]; then
	echo 'FAIL: --check0 should retain its output and omit the overridden-exclusion advisory'
	fail=1
fi
printf 'x %s/keep*\nd %s/keep - - - M:1s\n' "$override_root" "$override_root" > "$cfg/check-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/old" \
	2> "$cfg/check-override.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/old" ] || [ -s "$cfg/check-override.err" ]; then
	echo 'FAIL: --check should omit the overridden-exclusion advisory for glob rules'
	fail=1
fi
printf 'x "%s"\nd "%s" - - - M:1s\n' "$override_quoted" "$override_quoted" > "$cfg/check-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_quoted/old" \
	2> "$cfg/check-override.err") || status=$?
override_shown="$override_root/quoted?keep"
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_shown/old" ] ||
	[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_shown is excluded, but the cleanup rule for $override_shown still cleans it" ]; then
	echo 'FAIL: --check should parse quoted literal rule paths and mask control bytes in its advisory'
	fail=1
fi
for override_type in X x; do
	printf 'x %s/keep\n%s %s/keep/nested - - - amM:12h\n' "$override_root" "$override_type" "$override_root" > "$cfg/check-override.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
		[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
		echo "FAIL: --check should advise when a nested aged $override_type rule overrides a literal x exclusion"
		fail=1
	fi
done
printf 'x %s/keep - - - -\nX %s/keep/nested - - - amM:12h\n' "$override_root" "$override_root" > "$cfg/check-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
	2> "$cfg/check-override.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
	[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
	echo 'FAIL: --check should treat dash-aged x as an unaged exclusion in override notes'
	fail=1
fi
override_backend_major=$(systemd-tmpfiles --version | gawk 'NR == 1 { print $2 + 0 }')
if [ "$override_backend_major" -ge 262 ]; then
	for owner_type in d D v q Q; do
		printf '%s %s - - - amM:12h\nx %s/keep\nX %s/keep/nested\n' \
			"$owner_type" "$override_root" "$override_root" "$override_root" > "$cfg/check-override.conf"
		status=0
		check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
			2> "$cfg/check-override.err") || status=$?
		if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
			[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
			echo "FAIL: --check should advise when an unaged X inherits age from an owning $owner_type rule"
			fail=1
		fi
	done
	# Unaged X with an explicit dash age also inherits from a later owning d rule.
	printf 'x %s/keep\nX %s/keep/nested - - - -\nd %s - - - amM:12h\n' \
		"$override_root" "$override_root" "$override_root" > "$cfg/check-override.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
		[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
		echo 'FAIL: --check should advise when an unaged X inherits age from a later owning d rule'
		fail=1
	fi
fi
printf 'x %%T/%s/keep\nd %s/keep/nested - - - amM:12h\n' "$override_rel" "$override_root" > "$cfg/check-override.conf"
status=0
check_out=$(env -u TMPDIR -u TEMP -u TMP TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
	2> "$cfg/check-override.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
	[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
	echo 'FAIL: --check should expand %T in override-note exclusion rules'
	fail=1
fi
for override_type in X x; do
	printf 'x %%T/%s/boot-%%b\n%s %%T/%s/boot-%%b/nested - - - amM:12h\n' \
		"$override_rel" "$override_type" "$override_rel" > "$cfg/check-override.conf"
	status=0
	check_out=$(env -u TMPDIR -u TEMP -u TMP TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_boot/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_boot/nested/old" ] ||
		[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_boot is excluded, but the cleanup rule for $override_boot/nested still cleans it" ]; then
		echo "FAIL: --check should expand %T and %b in $override_type override-note rules"
		fail=1
	fi
done
if [ "$override_backend_major" -ge 262 ]; then
	printf 'd %s - - - amM:12h\nx %%T/%s/boot-%%b\nX %%T/%s/boot-%%b/nested\n' \
		"$override_root" "$override_rel" "$override_rel" > "$cfg/check-override.conf"
	status=0
	check_out=$(env -u TMPDIR -u TEMP -u TMP TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_boot/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_boot/nested/old" ] ||
		[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_boot is excluded, but the cleanup rule for $override_boot/nested still cleans it" ]; then
		echo 'FAIL: --check should expand %T and %b for inherited-age X override notes'
		fail=1
	fi
fi
for child_rule in \
	"d $override_root/keep/nested - - - amM:12h" \
	"X $override_root/keep/nested - - - amM:12h" \
	"x $override_root/keep/nested - - - amM:12h" \
	''; do
	printf 'x %s/keep - - - amM:12h\n%s\n' "$override_root" "$child_rule" > "$cfg/check-override.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] || [ -s "$cfg/check-override.err" ]; then
		echo "FAIL: --check must not treat an aged x ancestor as a protective exclusion ($child_rule)"
		fail=1
	fi
done
printf 'x %s/keep/nested\nx %s/keep\nX %s/keep/nested - - - amM:12h\nd %s/keep/nested - - - amM:12h\n' \
	"$override_root" "$override_root" "$override_root" "$override_root" > "$cfg/check-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
	2> "$cfg/check-override.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
	[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep/nested is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
	echo 'FAIL: --check should not treat a same-path X shadowed by x as an overriding cleanup root'
	fail=1
fi
for override_type in X x; do
	printf '%s %s/keep/nested - - - amM:12h\nx %s/keep/nested\n' \
		"$override_type" "$override_root" "$override_root" > "$cfg/check-override.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
		[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep/nested is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
		echo "FAIL: --check should advise when an earlier aged same-path $override_type rule overrides a literal x exclusion"
		fail=1
	fi
done
if [ "$override_backend_major" -ge 262 ]; then
	for same_path_order in xX Xx; do
		if [ "$same_path_order" = xX ]; then
			printf 'd %s/keep - - - amM:12h\nx %s/keep/nested\nX %s/keep/nested\n' \
				"$override_root" "$override_root" "$override_root" > "$cfg/check-override.conf"
		else
			printf 'd %s/keep - - - amM:12h\nX %s/keep/nested\nx %s/keep/nested\n' \
				"$override_root" "$override_root" "$override_root" > "$cfg/check-override.conf"
		fi
		status=0
		check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
			2> "$cfg/check-override.err") || status=$?
		if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
			[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep/nested is excluded, but the cleanup rule for $override_root/keep/nested still cleans it" ]; then
			echo "FAIL: --check should advise when an unaged same-path X overrides a literal x exclusion ($same_path_order)"
			fail=1
		fi
	done
fi
# A d rule shadowed by an earlier unaged duplicate, or a parent d rule above an unaged
# child d rule, cleans nothing below it; the aged x glob still removes the file.
for override_rules in \
	"$(printf 'd %s/keep/nested - - - -\nd %s/keep/nested - - - amM:12h' "$override_root" "$override_root")|a d rule shadowed by an unaged duplicate" \
	"$(printf 'd %s/keep - - - amM:12h\nd %s/keep/nested - - - -' "$override_root" "$override_root")|a parent d rule blocked by an unaged child d rule"; do
	printf 'x %s/keep\n%s\nx %s/keep/n* - - - amM:12h\n' "$override_root" "${override_rules%|*}" "$override_root" > "$cfg/check-override.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
		2> "$cfg/check-override.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] ||
		[ -n "$(grep -v ': Duplicate line for path ' "$cfg/check-override.err" || :)" ]; then
		echo "FAIL: --check override note must ignore ${override_rules#*|}"
		fail=1
	fi
done
# A lowercase r rule cleans only its own path, so only an exact-path r rule advises.
if [ "$override_backend_major" -ge 262 ]; then
	override_r_probe=0
	printf 'r %s/keep/old - - - amM:12h\n' "$override_root" |
		systemd-tmpfiles --clean --dry-run - >/dev/null 2> "$cfg/check-override.probe" || override_r_probe=$?
	if [ "$override_r_probe" -eq 73 ] && grep -Fq 'unsafe path transition' "$cfg/check-override.probe"; then
		echo 'SKIP: r --check override-note check (unsafe / -> /tmp transition in user namespace)'
	else
		for override_r_parent in '' "d $override_root/keep - - - amM:12h"; do
			printf 'x %s/keep\n%s\nr %s/keep/nested - - - amM:12h\nx %s/keep/n* - - - amM:12h\n' \
				"$override_root" "$override_r_parent" "$override_root" "$override_root" > "$cfg/check-override.conf"
			status=0
			check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/nested/old" \
				2> "$cfg/check-override.err") || status=$?
			if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/nested/old" ] || [ -s "$cfg/check-override.err" ]; then
				echo "FAIL: --check override note must ignore a non-matching ancestor r rule ($override_r_parent)"
				fail=1
			fi
		done
		printf 'x %s/keep\nr %s/keep/old - - - amM:12h\n' "$override_root" "$override_root" > "$cfg/check-override.conf"
		status=0
		check_out=$(TMPCLEANER_CONF=$cfg/check-override.conf sh "$here/tmpcleaner" --check "$override_root/keep/old" \
			2> "$cfg/check-override.err") || status=$?
		if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $override_root/keep/old" ] ||
			[ "$(cat "$cfg/check-override.err")" != "tmpcleaner: note: $override_root/keep is excluded, but the cleanup rule for $override_root/keep/old still cleans it" ]; then
			echo 'FAIL: --check override note should advise when an exact-path r rule overrides an ancestor x exclusion'
			fail=1
		fi
	fi
	rm -f "$cfg/check-override.probe"
fi
rm -rf "$override_root"

# Retained root aliases cannot produce a reliable path check from backend text.
check_root=$(mktemp -d "$dir/check-roots.XXXXXX")
mkdir "$check_root/keep" "$check_root/fake"
printf 'retained\n' > "$check_root/keep/old"
old "$check_root/keep/old"
ln -s "$check_root/keep" "$check_root/alias"
for alias_root in "$check_root/keep/." "$check_root/fake/../keep" "$check_root//keep" \
	"$check_root/keep/" "$check_root/alias"; do
	printf 'd %s - - - amM:12h\n' "$alias_root" > "$cfg/check-roots.conf"
	alias_error='noncanonical cleanup root in --check'
	case "$alias_root" in
		*/.|*/..|*/./*|*/../*) alias_error='cleanup root has a . or .. component' ;;
	esac
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check "$check_root/keep/old" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq "$alias_error" "$cfg/check-roots.err" || [ ! -e "$check_root/keep/old" ]; then
		echo "FAIL: --check must reject retained noncanonical roots without a verdict or cleanup ($alias_root)"
		fail=1
	fi
	if [ "$alias_error" = 'cleanup root has a . or .. component' ]; then
		for alias_mode in real --dry-run --print-rules --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions --check0 preview; do
			expected_status=1
			alias_preview=
			case "$alias_mode" in
				real) set -- ;;
				preview) set -- ; alias_preview=1 ;;
				--check0) set -- --check0; expected_status=2 ;;
				# --prefix rejects . and .. components, so select the root through its parent.
				--dry-run) set -- --dry-run "--prefix=$check_root" ;;
				*) set -- "$alias_mode" ;;
			esac
			status=0
			printf '%s\0' "$check_root/keep/old" |
				TMPCLEANER_PREVIEW=$alias_preview CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
				TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" "$@" \
				> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
			if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
				! grep -Fq "$alias_error" "$cfg/check-roots.err" || ! grep -Fq "$alias_root" "$cfg/check-roots.err" ||
				[ ! -e "$check_root/keep/old" ]; then
				echo "FAIL: $alias_mode must reject dot-component roots before cleanup ($alias_root)"
				fail=1
			fi
		done
		continue
	fi
	status=0
	TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --dry-run "--prefix=$alias_root" \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 0 ] || [ ! -e "$check_root/keep/old" ]; then
		echo 'FAIL: ordinary preview must continue to accept configured root aliases'
		fail=1
	fi
done
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
	"--exclude-prefix=$check_root/keep" 2> "$cfg/check-roots.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $check_root/keep/old" ] ||
	[ "$(cat "$cfg/check-roots.err")" != 'tmpcleaner: kept by an explicit --exclude-prefix' ]; then
	echo 'FAIL: an excluded alias root must retain a meaningful check verdict'
	fail=1
fi
printf 'd %s/keep - - - amM:12h\n' "$check_root" > "$cfg/check-roots.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
	2> "$cfg/check-roots.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/keep/old" ] ||
	[ -s "$cfg/check-roots.err" ] || [ "$(cat "$check_root/keep/old")" != retained ]; then
	echo 'FAIL: a canonical configured root must retain the positive check verdict without deletion'
	fail=1
fi
# Every directory-type rule continues to reject symlink aliases under --check and --check0.
for rule_type in d D e v q Q C; do
	printf '%s %s/alias - - - amM:12h\n' "$rule_type" "$check_root" > "$cfg/check-roots.conf"
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check "$check_root/keep/old" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
		echo "FAIL: --check must reject $rule_type symlink aliases without a verdict or cleanup"
		fail=1
	fi
	status=0
	printf '%s\0' "$check_root/keep/old" |
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check0 > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
		echo "FAIL: --check0 must reject $rule_type symlink aliases without a verdict or cleanup"
		fail=1
	fi
done
# Final symlinks inside /tmp matching X or aged x globs (including distro-imported
# PrivateTmp rules) must not break --check or --check0, while outside, nested-mount
# and symlinked-parent targets must remain refused.
scope_outside=$(outside_tmpdir tmpcleaner-check-sym)
printf 'untouched\n' > "$scope_outside/sentinel"
mkdir -p "$check_root/box" "$check_root/job-real" "$check_root/svc-1" "$check_root/mnt/sub"
printf 'box\n' > "$check_root/box/old"
printf 'held\n' > "$check_root/box/held"
printf 'job\n' > "$check_root/job-real/old"
old "$check_root/keep/old" "$check_root/box/old" "$check_root/box/held" "$check_root/box" "$check_root/job-real/old" "$check_root/job-real"
ln -s "$check_root/box" "$check_root/job-link"
ln -s "$check_root/missing" "$check_root/job-dangling"
ln -s "$check_root/box" "$check_root/keep/sublink"
ln -s "$check_root/keep" "$check_root/svc-1/alias"
ln -s "$check_root/box" "$scope_outside/back-link"
ln -s "$scope_outside" "$check_root/out-parent"
ln -s "$scope_outside/sentinel" "$check_root/out-link"
ln -s "$check_root/mnt/sub" "$check_root/mnt-link"
touch -h -d '13 hours ago' "$check_root/job-link" "$check_root/job-dangling" "$check_root/keep/sublink"
{
	LC_ALL=C gawk '
		BEGIN { while ((getline < "/proc/self/fdinfo/0") > 0) if ($1 == "mnt_id:") id = $2 }
		$1 == id { print; exit }
	' /proc/self/mountinfo < /tmp
	printf '999999 1 0:1 /source %s/mnt rw - tmpfs tmpfs rw\n' "$check_root"
} > "$cfg/check-roots.mounts"
check_boot_id=$(tr -d '-' < /proc/sys/kernel/random/boot_id)
printf 'X /tmp/systemd-private-%%b-*/tmp\n' > "$cfg/check-roots.cat"
printf 'd %s/keep - - - amM:12h\n' "$check_root" > "$cfg/check-roots.conf"
private_tmp_top=$(mktemp -d "/tmp/systemd-private-${check_boot_id}-tmpcleaner-check.XXXXXX")
for priv_target in "$check_root/box" "$check_root/missing"; do
	ln -sfn "$priv_target" "$private_tmp_top/tmp"
	touch -h -d '13 hours ago' "$private_tmp_top/tmp"
	status=0
	check_out=$(CAT_SHIM_OUT=$cfg/check-roots.cat TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check "$check_root/keep/old" 2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/keep/old" ] || [ -s "$cfg/check-roots.err" ]; then
		echo "FAIL: --check must allow an in-/tmp final symlink matching distro X /tmp/systemd-private-%b-*/tmp ($priv_target)"
		fail=1
	fi
	status=0
	printf '%s\0' "$check_root/keep/old" |
		CAT_SHIM_OUT=$cfg/check-roots.cat TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check0 > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 0 ] || ! printf 'removed\0%s\0' "$check_root/keep/old" | cmp -s - "$cfg/check-roots.out" ||
		[ -s "$cfg/check-roots.err" ]; then
		echo "FAIL: --check0 must allow an in-/tmp final symlink matching distro X /tmp/systemd-private-%b-*/tmp ($priv_target)"
		fail=1
	fi
done
ln -sfn "$scope_outside/sentinel" "$private_tmp_top/tmp"
status=0
CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean CAT_SHIM_OUT=$cfg/check-roots.cat \
	TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
	> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
	! grep -Fq 'cleanup root is outside /tmp' "$cfg/check-roots.err"; then
	echo 'FAIL: --check must still refuse an outside final symlink matching distro X /tmp/systemd-private-%b-*/tmp'
	fail=1
fi
ln -sfn "$check_root/mnt/sub" "$private_tmp_top/tmp"
status=0
MOUNTINFO_SHIM_FILE=$cfg/check-roots.mounts CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
	CAT_SHIM_OUT=$cfg/check-roots.cat TMPCLEANER_CONF=$cfg/check-roots.conf \
	sh "$here/tmpcleaner" --check "$check_root/keep/old" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
	! grep -Fq 'cleanup root crosses a nested /tmp mount' "$cfg/check-roots.err"; then
	echo 'FAIL: --check must still refuse a nested-mount final symlink matching distro X /tmp/systemd-private-%b-*/tmp'
	fail=1
fi
rm -rf "$private_tmp_top"
private_tmp_top="/tmp/systemd-private-${check_boot_id}-tmpcleaner-link-$$"
ln -s "$check_root/svc-1" "$private_tmp_top"
ln -s "$check_root/box" "$check_root/svc-1/tmp"
status=0
CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean CAT_SHIM_OUT=$cfg/check-roots.cat \
	TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
	> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
	! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
	echo 'FAIL: --check must still reject an intermediate symlink matching distro X /tmp/systemd-private-%b-*/tmp'
	fail=1
fi
rm -f "$private_tmp_top" "$check_root/svc-1/tmp"
private_tmp_top=
for rule_type in X x; do
	printf 'd %s/keep - - - amM:12h\n%s %s/job-* - - - mM:1h\n' "$check_root" "$rule_type" "$check_root" > "$cfg/check-roots.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/job-real/old" \
		2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/job-real/old" ] || [ -s "$cfg/check-roots.err" ]; then
		echo "FAIL: --check must succeed when an in-/tmp final symlink matches $rule_type glob"
		fail=1
	fi
	status=0
	printf '%s\0%s\0%s\0' "$check_root/keep/old" "$check_root/job-real/old" "$check_root/box/old" |
		TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check-roots.err" ] ||
		! printf 'removed\0%s\0removed\0%s\0kept\0%s\0' "$check_root/keep/old" "$check_root/job-real/old" "$check_root/box/old" |
			cmp -s - "$cfg/check-roots.out"; then
		echo "FAIL: --check0 must judge files accurately when an in-/tmp final symlink matches $rule_type glob"
		fail=1
	fi
	printf 'd %s - - - mM:1h\n%s %s/job-* - - - mM:1h\n' "$check_root" "$rule_type" "$check_root" > "$cfg/check-roots.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/job-link" \
		2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $check_root/job-link" ] ||
		[ "$(cat "$cfg/check-roots.err")" != "tmpcleaner: kept by configuration rule: $rule_type $check_root/job-* - - - mM:1h" ]; then
		echo "FAIL: --check must report a final symlink kept by $rule_type glob"
		fail=1
	fi
	ln -s "$scope_outside/sentinel" "$check_root/job-outside"
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check "$check_root/keep/old" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq 'cleanup root is outside /tmp' "$cfg/check-roots.err"; then
		echo "FAIL: --check must still refuse an outside final symlink matching $rule_type glob"
		fail=1
	fi
	rm -f "$check_root/job-outside"
	ln -s "$check_root/mnt/sub" "$check_root/job-mount"
	status=0
	MOUNTINFO_SHIM_FILE=$cfg/check-roots.mounts CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
		TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq 'cleanup root crosses a nested /tmp mount' "$cfg/check-roots.err"; then
		echo "FAIL: --check must still refuse a nested-mount final symlink matching $rule_type glob"
		fail=1
	fi
	rm -f "$check_root/job-mount"
done
printf 'X %s/svc-*/alias/sublink - - - mM:1h\n' "$check_root" > "$cfg/check-roots.conf"
status=0
CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
	sh "$here/tmpcleaner" --check "$check_root/keep/old" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
	! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
	echo 'FAIL: --check must still reject a symlinked parent in an X literal suffix even when its leaf is a symlink'
	fail=1
fi
# Literal X (unaged or aged) and aged x rules naming an in-/tmp final symlink
# under a canonical parent must pass --check and --check0 without emitting dead
# alias exclusions, while still protecting the symlink itself and rejecting
# noncanonical parents, slashes, dots, outside-/tmp targets and nested mounts.
for lit_case in X-unaged X-aged x-aged; do
	case "$lit_case" in
		X-unaged) rule_type=X; rule_tail=; parent_type=e ;;
		X-aged) rule_type=X; rule_tail=' - - - mM:1h'; parent_type=d ;;
		x-aged) rule_type=x; rule_tail=' - - - mM:1h'; parent_type=d ;;
	esac
	printf 'd %s/keep - - - amM:12h\n%s %s/job-link%s\n%s %s/job-dangling%s\n' \
		"$check_root" "$rule_type" "$check_root" "$rule_tail" "$rule_type" "$check_root" "$rule_tail" > "$cfg/check-roots.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
		2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/keep/old" ] || [ -s "$cfg/check-roots.err" ]; then
		echo "FAIL: --check must succeed when literal $lit_case names an in-/tmp final symlink"
		fail=1
	fi
	status=0
	printf '%s\0%s\0%s\0%s\0' "$check_root/keep/old" "$check_root/box/old" "$check_root/job-link" "$check_root/job-dangling" |
		TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check-roots.err" ] ||
		! printf 'removed\0%s\0kept\0%s\0kept\0%s\0kept\0%s\0' \
			"$check_root/keep/old" "$check_root/box/old" "$check_root/job-link" "$check_root/job-dangling" |
			cmp -s - "$cfg/check-roots.out"; then
		echo "FAIL: --check0 must judge files accurately when literal $lit_case names an in-/tmp final symlink"
		fail=1
	fi
	printf '%s %s - - - mM:1h\n%s %s/job-link%s\n%s %s/job-dangling%s\n' \
		"$parent_type" "$check_root" "$rule_type" "$check_root" "$rule_tail" "$rule_type" "$check_root" "$rule_tail" > "$cfg/check-roots.conf"
	for lit_link in "$check_root/job-link" "$check_root/job-dangling"; do
		status=0
		check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$lit_link" \
			2> "$cfg/check-roots.err") || status=$?
		if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $lit_link" ] ||
			[ "$(cat "$cfg/check-roots.err")" != "tmpcleaner: kept by configuration rule: $rule_type $lit_link$rule_tail" ]; then
			echo "FAIL: --check must report a final symlink kept by literal $lit_case ($lit_link)"
			fail=1
		fi
	done
	status=0
	printf '%s\0%s\0%s\0' "$check_root/keep/old" "$check_root/job-link" "$check_root/job-dangling" |
		TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check-roots.err" ] ||
		! printf 'removed\0%s\0kept\0%s\0kept\0%s\0' \
			"$check_root/keep/old" "$check_root/job-link" "$check_root/job-dangling" |
			cmp -s - "$cfg/check-roots.out"; then
		echo "FAIL: --check0 must keep final symlinks protected by literal $lit_case under parent cleanup"
		fail=1
	fi
	status=0
	TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$check_root/box/held" \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/check-roots.err" ] ||
		! grep -Fxq "$rule_type $check_root/job-link$rule_tail" "$cfg/check-roots.out" ||
		grep -Fq "$check_root/job-link/held" "$cfg/check-roots.out"; then
		echo "FAIL: literal $lit_case final symlink must emit its exclusion without dead alias rules"
		fail=1
	fi
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/job-link" \
		"--exclude-prefix=$check_root/box/held" 2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $check_root/job-link" ] ||
		[ "$(cat "$cfg/check-roots.err")" != "tmpcleaner: kept by configuration rule: $rule_type $check_root/job-link$rule_tail" ]; then
		echo "FAIL: excluding a child under a symlink target must preserve literal $lit_case attribution"
		fail=1
	fi
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/box/held" \
		"--exclude-prefix=$check_root/box/held" 2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $check_root/box/held" ] ||
		[ "$(cat "$cfg/check-roots.err")" != 'tmpcleaner: kept by an explicit --exclude-prefix' ]; then
		echo "FAIL: --check must keep exact exclusion attribution alongside literal $lit_case final symlinks"
		fail=1
	fi
	for bad_lit in "$check_root/alias/old" "$check_root/alias/sublink" "$check_root//job-link" \
		"$check_root/job-link/" "$check_root/./job-link" "$check_root/fake/../job-link" \
		"$check_root/out-link" "$check_root/out-parent/back-link" "$check_root/mnt-link"; do
		printf 'd %s/keep - - - amM:12h\n%s %s%s\n' "$check_root" "$rule_type" "$bad_lit" "$rule_tail" > "$cfg/check-roots.conf"
		bad_lit_err='noncanonical cleanup root in --check'
		bad_lit_mounts=
		case "$bad_lit" in
			*/.|*/..|*/./*|*/../*) bad_lit_err='cleanup root has a . or .. component' ;;
			*/out-link|*/out-parent/back-link) bad_lit_err='cleanup root is outside /tmp' ;;
			*/mnt-link) bad_lit_err='cleanup root crosses a nested /tmp mount'; bad_lit_mounts=$cfg/check-roots.mounts ;;
		esac
		status=0
		MOUNTINFO_SHIM_FILE=$bad_lit_mounts CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
			TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq "$bad_lit_err" "$cfg/check-roots.err" || [ "$(cat "$scope_outside/sentinel")" != untouched ]; then
			echo "FAIL: --check must reject unsafe or noncanonical literal $lit_case root ($bad_lit)"
			fail=1
		fi
		status=0
		printf '%s\0' "$check_root/keep/old" |
			MOUNTINFO_SHIM_FILE=$bad_lit_mounts CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
			TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq "$bad_lit_err" "$cfg/check-roots.err"; then
			echo "FAIL: --check0 must reject unsafe or noncanonical literal $lit_case root ($bad_lit)"
			fail=1
		fi
	done
done
# Retained glob X and aged x rules with duplicate or trailing slashes must exit 2
# under --check and --check0, while suppressed ones, unaged x exclusions, and
# ordinary previews remain allowed.
mkdir -p "$check_root/slash-base/job-real" "$check_root/slash-base/job-keep" \
	"$check_root/slash-base/svc-1/sub" "$check_root/slash-base/sup/job-only"
printf 'job\n' > "$check_root/slash-base/job-real/old"
printf 'sub\n' > "$check_root/slash-base/svc-1/sub/old"
old "$check_root/slash-base/job-real/old" "$check_root/slash-base/job-real" \
	"$check_root/slash-base/svc-1/sub/old" "$check_root/slash-base/svc-1/sub"
ln -s "$check_root/box" "$check_root/slash-base/svc-1/onlylink"
slash_base_rel=${check_root#/tmp/}/slash-base
for rule_type in X x; do
	for bad_glob in \
		"$check_root//slash-base/job-*" \
		"$check_root/slash-base/job-*/" \
		"$check_root//slash-base/svc-*/sub" \
		"$check_root/slash-base/svc-*//sub" \
		"$check_root/slash-base/svc-*/sub/" \
		"%T//$slash_base_rel/job-*" \
		"%T/$slash_base_rel/job-*/"; do
		printf 'd %s/keep - - - amM:12h\n%s %s - - - amM:12h\n' "$check_root" "$rule_type" "$bad_glob" > "$cfg/check-roots.conf"
		status=0
		env -u TMPDIR -u TEMP -u TMP CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/check-roots.clean" \
			TMPCLEANER_CONF="$cfg/check-roots.conf" sh "$here/tmpcleaner" --check "$check_root/keep/old" \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err" ||
			[ ! -e "$check_root/slash-base/job-real/old" ]; then
			echo "FAIL: --check must reject retained $rule_type glob with duplicate or trailing slashes ($bad_glob)"
			fail=1
		fi
		status=0
		printf '%s\0' "$check_root/keep/old" |
			env -u TMPDIR -u TEMP -u TMP CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/check-roots.clean" \
			TMPCLEANER_CONF="$cfg/check-roots.conf" sh "$here/tmpcleaner" --check0 \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
			echo "FAIL: --check0 must reject retained $rule_type glob with duplicate or trailing slashes ($bad_glob)"
			fail=1
		fi
		status=0
		env -u TMPDIR -u TEMP -u TMP TMPCLEANER_CONF="$cfg/check-roots.conf" sh "$here/tmpcleaner" \
			--dry-run "--prefix=$check_root/slash-base" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 0 ] || [ ! -e "$check_root/slash-base/job-real/old" ]; then
			echo "FAIL: ordinary preview must continue to accept $rule_type glob with duplicate or trailing slashes ($bad_glob)"
			fail=1
		fi
	done
	# Narrowing a noncanonical glob that still retains an unprotected target remains refused.
	for bad_glob in "$check_root//slash-base/job-*" "$check_root/slash-base/job-*/"; do
		printf 'd %s/keep - - - amM:12h\n%s %s - - - amM:12h\n' "$check_root" "$rule_type" "$bad_glob" > "$cfg/check-roots.conf"
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
			sh "$here/tmpcleaner" --check "$check_root/keep/old" "--exclude-prefix=$check_root/slash-base/job-keep" \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
			echo "FAIL: --check must reject narrowed $rule_type glob when a target is still retained ($bad_glob)"
			fail=1
		fi
		status=0
		printf '%s\0' "$check_root/keep/old" |
			CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
			sh "$here/tmpcleaner" --check0 "--exclude-prefix=$check_root/slash-base/job-keep" \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
			echo "FAIL: --check0 must reject narrowed $rule_type glob when a target is still retained ($bad_glob)"
			fail=1
		fi
	done
	# Suppressing the parent or every matching target lets checks succeed.
	for bad_glob in "$check_root/slash-base//sup/job-*" "$check_root/slash-base/sup/job-*/"; do
		printf 'd %s/keep - - - amM:12h\n%s %s - - - amM:12h\n' "$check_root" "$rule_type" "$bad_glob" > "$cfg/check-roots.conf"
		for sup_excl in "$check_root/slash-base/sup" "$check_root/slash-base/sup/job-only"; do
			status=0
			check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
				"--exclude-prefix=$sup_excl" 2> "$cfg/check-roots.err") || status=$?
			if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/keep/old" ] || [ -s "$cfg/check-roots.err" ]; then
				echo "FAIL: --check must allow suppressed $rule_type glob with duplicate or trailing slashes ($bad_glob, $sup_excl)"
				fail=1
			fi
			status=0
			printf '%s\0' "$check_root/keep/old" |
				TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 "--exclude-prefix=$sup_excl" \
				> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
			if [ "$status" -ne 0 ] || ! printf 'removed\0%s\0' "$check_root/keep/old" | cmp -s - "$cfg/check-roots.out" ||
				[ -s "$cfg/check-roots.err" ]; then
				echo "FAIL: --check0 must allow suppressed $rule_type glob with duplicate or trailing slashes ($bad_glob, $sup_excl)"
				fail=1
			fi
		done
	done
done
# Unaged X globs with duplicate or trailing slashes are still cleanup roots, while
# unaged x globs remain keep-only exclusions.
for bad_glob in "$check_root//slash-base/job-*" "$check_root/slash-base/job-*/"; do
	printf 'd %s/keep - - - amM:12h\nX %s\n' "$check_root" "$bad_glob" > "$cfg/check-roots.conf"
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check "$check_root/keep/old" > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
		echo "FAIL: --check must reject retained unaged X glob with duplicate or trailing slashes ($bad_glob)"
		fail=1
	fi
	status=0
	printf '%s\0' "$check_root/keep/old" |
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean TMPCLEANER_CONF=$cfg/check-roots.conf \
		sh "$here/tmpcleaner" --check0 > "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
		! grep -Fq 'noncanonical cleanup root in --check' "$cfg/check-roots.err"; then
		echo "FAIL: --check0 must reject retained unaged X glob with duplicate or trailing slashes ($bad_glob)"
		fail=1
	fi
	printf 'd %s/keep - - - amM:12h\nx %s\n' "$check_root" "$bad_glob" > "$cfg/check-roots.conf"
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
		2> "$cfg/check-roots.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/keep/old" ] || [ -s "$cfg/check-roots.err" ]; then
		echo "FAIL: --check must still allow keep-only unaged x glob with duplicate or trailing slashes ($bad_glob)"
		fail=1
	fi
	status=0
	printf '%s\0' "$check_root/keep/old" |
		TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
	if [ "$status" -ne 0 ] || ! printf 'removed\0%s\0' "$check_root/keep/old" | cmp -s - "$cfg/check-roots.out" ||
		[ -s "$cfg/check-roots.err" ]; then
		echo "FAIL: --check0 must still allow keep-only unaged x glob with duplicate or trailing slashes ($bad_glob)"
		fail=1
	fi
done
# A narrowed noncanonical glob whose only matches are skipped in-/tmp final symlinks
# retains no cleanup root and does not block checks.
printf 'd %s/keep - - - amM:12h\nX %s/slash-base/svc-*/onlylink/ - - - amM:12h\n' "$check_root" "$check_root" > "$cfg/check-roots.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
	2> "$cfg/check-roots.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/keep/old" ] || [ -s "$cfg/check-roots.err" ]; then
	echo 'FAIL: --check must allow a narrowed X glob with a trailing slash when only skipped final symlinks match'
	fail=1
fi
status=0
printf '%s\0' "$check_root/keep/old" |
	TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
if [ "$status" -ne 0 ] || ! printf 'removed\0%s\0' "$check_root/keep/old" | cmp -s - "$cfg/check-roots.out" ||
	[ -s "$cfg/check-roots.err" ]; then
	echo 'FAIL: --check0 must allow a narrowed X glob with a trailing slash when only skipped final symlinks match'
	fail=1
fi
# Aged r/R rules operate on the lexical leaf under a canonical parent, so --check and
# --check0 must judge in-/tmp symlinks while still rejecting noncanonical parents and escapes.
ln -s "$check_root/box" "$check_root/r-link"
ln -s "$check_root/missing" "$check_root/r-dangling"
ln -s "$check_root/box" "$check_root/r-fresh"
touch -h -d '13 hours ago' "$check_root/r-link" "$check_root/r-dangling"
check_backend_major=$(systemd-tmpfiles --version | gawk 'NR == 1 { print $2 + 0 }')
if [ "$check_backend_major" -ge 262 ]; then
	r_sym_probe_status=0
	printf 'r %s/r-link - - - mM:1h\n' "$check_root" |
		systemd-tmpfiles --clean --dry-run - >/dev/null 2> "$cfg/check-roots.probe" || r_sym_probe_status=$?
	if [ "$r_sym_probe_status" -eq 73 ] && grep -Fq 'unsafe path transition' "$cfg/check-roots.probe"; then
		echo 'SKIP: r/R symlink --check verdict check (unsafe / -> /tmp transition in user namespace)'
	else
		for rule_type in r R; do
			printf '%s %s/r-link - - - mM:1h\n%s %s/r-dangling - - - mM:1h\n%s %s/r-fresh - - - mM:1h\n' \
				"$rule_type" "$check_root" "$rule_type" "$check_root" "$rule_type" "$check_root" > "$cfg/check-roots.conf"
			for target in "$check_root/r-link" "$check_root/r-dangling"; do
				status=0
				check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$target" \
					2> "$cfg/check-roots.err") || status=$?
				if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $target" ] ||
					[ -s "$cfg/check-roots.err" ] || [ ! -L "$target" ]; then
					echo "FAIL: --check must judge aged $rule_type removing its own in-/tmp symlink ($target)"
					fail=1
				fi
			done
			for target in "$check_root/r-fresh" "$check_root/box" "$check_root/box/old" "$check_root/r-link/"; do
				status=0
				check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$target" \
					2> "$cfg/check-roots.err") || status=$?
				if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $target" ]; then
					echo "FAIL: --check must report $target kept under aged $rule_type symlink rules"
					fail=1
				fi
			done
			status=0
			printf '%s\0%s\0%s\0%s\0' "$check_root/r-link" "$check_root/r-dangling" "$check_root/r-fresh" "$check_root/box" |
				TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
				> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
			if [ "$status" -ne 1 ] || [ -s "$cfg/check-roots.err" ] ||
				! printf 'removed\0%s\0removed\0%s\0kept\0%s\0kept\0%s\0' \
					"$check_root/r-link" "$check_root/r-dangling" "$check_root/r-fresh" "$check_root/box" |
					cmp -s - "$cfg/check-roots.out"; then
				echo "FAIL: --check0 must judge aged $rule_type symlink targets accurately"
				fail=1
			fi
			status=0
			check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/r-link" \
				"--exclude-prefix=$check_root/box/held" 2> "$cfg/check-roots.err") || status=$?
			if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check_root/r-link" ] || [ -s "$cfg/check-roots.err" ]; then
				echo "FAIL: excluding a child under a symlink target must not suppress aged $rule_type or corrupt --check"
				fail=1
			fi
			status=0
			check_out=$(TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/box/held" \
				"--exclude-prefix=$check_root/box/held" 2> "$cfg/check-roots.err") || status=$?
			if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $check_root/box/held" ] ||
				[ "$(cat "$cfg/check-roots.err")" != 'tmpcleaner: kept by an explicit --exclude-prefix' ]; then
				echo "FAIL: --check must keep exact exclusion attribution alongside aged $rule_type symlink rules"
				fail=1
			fi
		done
	fi
	rm -f "$cfg/check-roots.probe"
fi
for rule_type in r R; do
	for bad_r in "$check_root/alias/old" "$check_root/alias/sublink" "$check_root//r-link" \
		"$check_root/r-link/" "$check_root/./r-link" "$check_root/fake/../r-link" \
		"$check_root/out-link" "$check_root/out-parent/back-link" "$check_root/mnt-link"; do
		printf '%s %s - - - mM:1h\n' "$rule_type" "$bad_r" > "$cfg/check-roots.conf"
		bad_r_err='noncanonical cleanup root in --check'
		bad_r_mounts=
		case "$bad_r" in
			*/.|*/..|*/./*|*/../*) bad_r_err='cleanup root has a . or .. component' ;;
			*/out-link|*/out-parent/back-link) bad_r_err='cleanup root is outside /tmp' ;;
			*/mnt-link) bad_r_err='cleanup root crosses a nested /tmp mount'; bad_r_mounts=$cfg/check-roots.mounts ;;
		esac
		status=0
		MOUNTINFO_SHIM_FILE=$bad_r_mounts CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
			TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check "$check_root/keep/old" \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq "$bad_r_err" "$cfg/check-roots.err" || [ "$(cat "$scope_outside/sentinel")" != untouched ]; then
			echo "FAIL: --check must reject unsafe or noncanonical $rule_type root ($bad_r)"
			fail=1
		fi
		status=0
		printf '%s\0' "$check_root/keep/old" |
			MOUNTINFO_SHIM_FILE=$bad_r_mounts CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/check-roots.clean \
			TMPCLEANER_CONF=$cfg/check-roots.conf sh "$here/tmpcleaner" --check0 \
			> "$cfg/check-roots.out" 2> "$cfg/check-roots.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check-roots.out" ] || [ -e "$cfg/check-roots.clean" ] ||
			! grep -Fq "$bad_r_err" "$cfg/check-roots.err"; then
			echo "FAIL: --check0 must reject unsafe or noncanonical $rule_type root ($bad_r)"
			fail=1
		fi
	done
done
rm -rf "$scope_outside" "$check_root" "$cfg/check-roots.cat" "$cfg/check-roots.mounts"
scope_outside=
# A path check can evaluate the same temporary exclusions as a real run.
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/olddir" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/olddir" ] || [ -s "$cfg/check.err" ]; then
	echo "FAIL: --check should report olddir as removable before testing descendant exclusions"
	fail=1
fi
# An --exclude-from0 entry is named as such unless --exclude-prefix also gives a matching path.
from0_reason='tmpcleaner: kept by an explicit --exclude-from0 entry'
for exclusion_case in exact ancestor descendant multiple symlink dotdot unrelated in-use \
	from0-exact from0-ancestor from0-descendant from0-and-prefix from0-and-prefix-descendant; do
	target=$dir/old.txt
	set -- "--exclude-prefix=$target"
	expected_status=1
	expected_err='tmpcleaner: kept by an explicit --exclude-prefix'
	case "$exclusion_case" in
		ancestor) target=$dir/olddir/f; set -- "--exclude-prefix=$dir/olddir" ;;
		descendant) target=$dir/olddir; set -- "--exclude-prefix=$dir/olddir/f" ;;
		multiple) set -- "--exclude-prefix=$dir/new.txt" "--exclude-prefix=$target" ;;
		symlink) set -- "--exclude-prefix=$dir/selflink/old.txt" ;;
		dotdot) set -- "--exclude-prefix=$dir/nonexistent/../old.txt" ;;
		unrelated) set -- "--exclude-prefix=$dir/new.txt"; expected_status=0; expected_err= ;;
		in-use)
			target=$dir/'open a%b.txt'
			set -- "--exclude-prefix=$target"
			expected_err="tmpcleaner: in use by a running process: PID $held_pid (sleep)"
			;;
		from0-exact)
			printf '%s\0' "$target" > "$cfg/check-src.from0"
			set -- "--exclude-from0=$cfg/check-src.from0"; expected_err=$from0_reason
			;;
		from0-ancestor)
			target=$dir/olddir/f; printf '%s\0' "$dir/olddir" > "$cfg/check-src.from0"
			set -- "--exclude-from0=$cfg/check-src.from0"; expected_err=$from0_reason
			;;
		from0-descendant)
			target=$dir/olddir; printf '%s\0' "$dir/olddir/f" > "$cfg/check-src.from0"
			set -- "--exclude-from0=$cfg/check-src.from0"; expected_err=$from0_reason
			;;
		from0-and-prefix)
			printf '%s\0' "$target" > "$cfg/check-src.from0"
			set -- "--exclude-from0=$cfg/check-src.from0" "--exclude-prefix=$target"
			;;
		from0-and-prefix-descendant)
			target=$dir/olddir; printf '%s\0' "$dir/olddir/f" > "$cfg/check-src.from0"
			set -- "--exclude-prefix=$dir/olddir/f" "--exclude-from0=$cfg/check-src.from0"
			;;
	esac
	status=0
	check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$target" "$@" 2>"$cfg/check.err") || status=$?
	check_err=$(cat "$cfg/check.err")
	if [ "$expected_status" = 0 ]; then expected="would be removed: $target"; else expected="kept: $target"; fi
	if [ "$status" -ne "$expected_status" ] || [ "$check_out" != "$expected" ] ||
		[ "$check_err" != "$expected_err" ] || [ ! -e "$target" ]; then
		echo "FAIL: --check should honor $exclusion_case exclusions without deleting the path or misreporting its holder"
		fail=1
	fi
done
rm -f "$cfg/check-src.from0"
desc_cause=$(mktemp -d "$dir/desc-cause.XXXXXX")
mkdir "$desc_cause/has-young" "$desc_cause/kept" "$desc_cause/young"
touch "$desc_cause/has-young/aaa_old" "$desc_cause/has-young/zzz_fresh" "$desc_cause/kept/old"
old "$desc_cause/has-young/aaa_old" "$desc_cause/has-young" "$desc_cause/kept/old" "$desc_cause/kept"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$desc_cause/has-young" \
	"--exclude-prefix=$desc_cause/has-young/aaa_old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $desc_cause/has-young" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept because it still holds an entry that stays: $desc_cause/has-young/zzz_fresh" ]; then
	echo "FAIL: --check must not blame an earlier-sorted existing descendant --exclude-prefix when a young entry keeps the directory"
	fail=1
fi
printf 'd %s - - - amM:12h\nx %s/kept\n' "$dir" "$desc_cause" > "$cfg/desc-cause.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/desc-cause.conf sh "$here/tmpcleaner" --check "$desc_cause/kept" \
	"--exclude-prefix=$desc_cause/kept/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $desc_cause/kept" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $desc_cause/kept" ]; then
	echo "FAIL: --check must fall through to keeping configuration rule when an existing descendant --exclude-prefix is non-causal"
	fail=1
fi
printf 'x %s/kept/old\nx %s/kept/*\n' "$desc_cause" "$desc_cause" >> "$cfg/desc-cause.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/desc-cause.conf sh "$here/tmpcleaner" --check "$desc_cause/kept" \
	"--exclude-prefix=$desc_cause/kept/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $desc_cause/kept" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $desc_cause/kept" ]; then
	echo "FAIL: --check must identify the sole keeping rule among overlapping x rules after filtering non-causal descendant --exclude-prefix"
	fail=1
fi
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$desc_cause/young" \
	"--exclude-prefix=$desc_cause/young/nonexistent" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $desc_cause/young" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: not old enough, or kept by a configuration rule' ]; then
	echo "FAIL: --check must report age/rule fallback when a descendant --exclude-prefix covers a young directory"
	fail=1
fi
printf 'd %s - - - amM:12h\nx %s/has-young\n' "$dir" "$desc_cause" > "$cfg/desc-x-young.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/desc-x-young.conf sh "$here/tmpcleaner" --check "$desc_cause/has-young" \
	"--exclude-prefix=$desc_cause/has-young/aaa_old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $desc_cause/has-young" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: not old enough, or kept by a configuration rule' ]; then
	echo "FAIL: --check must keep generic fallback when an active x rule also covers a directory holding a young child"
	fail=1
fi
mkdir -p "$desc_cause/overridden/has-young"
touch "$desc_cause/overridden/has-young/aaa_old" "$desc_cause/overridden/has-young/zzz_fresh"
old "$desc_cause/overridden/has-young/aaa_old" "$desc_cause/overridden/has-young" "$desc_cause/overridden"
printf 'd %s - - - amM:12h\nx %s/overridden\nd %s/overridden - - - amM:12h\n' "$dir" "$desc_cause" "$desc_cause" > "$cfg/desc-x-young.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/desc-x-young.conf sh "$here/tmpcleaner" --check "$desc_cause/overridden/has-young" \
	"--exclude-prefix=$desc_cause/overridden/has-young/aaa_old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $desc_cause/overridden/has-young" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept because it still holds an entry that stays: $desc_cause/overridden/has-young/zzz_fresh" ]; then
	echo "FAIL: --check must still name staying child when an x rule is overridden by a deeper cleanup root"
	fail=1
fi
rm -rf "$desc_cause" "$cfg/desc-cause.conf" "$cfg/desc-x-young.conf"
status=0
printf '%s\0' "$dir/old.txt" "$dir/open a%b.txt" "$dir/olddir/f" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 "--exclude-prefix=$dir/olddir/f" \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0kept\0%s\0kept\0%s\0' "$dir/old.txt" "$dir/open a%b.txt" "$dir/olddir/f" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ] ||
	[ ! -e "$dir/old.txt" ] || [ ! -e "$dir/open a%b.txt" ] || [ ! -e "$dir/olddir/f" ]; then
	echo "FAIL: --check0 should emit removed/kept records in input order and exit 1 when any path is kept"
	fail=1
fi
status=0
printf '%s\0' "$dir/old.txt" "$dir/open a%b.txt" "$dir/olddir/f" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 "--exclude-prefix=$dir/olddir/f" --with-reasons \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0\0kept\0%s\0in-use\0kept\0%s\0exclude-prefix\0' "$dir/old.txt" "$dir/open a%b.txt" "$dir/olddir/f" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ] ||
	[ ! -e "$dir/old.txt" ] || [ ! -e "$dir/open a%b.txt" ] || [ ! -e "$dir/olddir/f" ]; then
	echo "FAIL: --check0 --with-reasons should add an empty reason to removed records and a reason token to kept ones"
	fail=1
fi
# Every --check0 --with-reasons token must name the class of the reason --check gives the same path
# (except holds-mount, where --check names the held mount entry that stays).
mkdir -p "$dir/reasons-hold" "$dir/reasons-marked" "$dir/reasons-both-ancestor" "$dir/reasons-mount-parent/sub"
touch "$dir/reasons-hold/held" "$dir/reasons-marked/.tmpcleaner-keep" "$dir/reasons-marked/f" \
	"$dir/reasons-prefix.txt" "$dir/reasons-both.txt" "$dir/reasons-both-ancestor/f" \
	"$dir/reasons-from0.txt" "$dir/reasons-mount-parent/sub/f"
old "$dir/reasons-hold/held" "$dir/reasons-hold" "$dir/reasons-marked/f" "$dir/reasons-marked" \
	"$dir/reasons-prefix.txt" "$dir/reasons-both.txt" "$dir/reasons-both-ancestor/f" "$dir/reasons-both-ancestor" \
	"$dir/reasons-from0.txt" "$dir/reasons-mount-parent/sub/f" "$dir/reasons-mount-parent/sub" "$dir/reasons-mount-parent"
# shellcheck disable=SC2217 # sleep only holds the file open for the in-use scan
sleep infinity < "$dir/reasons-hold/held" & reasons_pid=$!
pids="$pids $reasons_pid"
waited=0
until [ "/proc/$reasons_pid/fd/0" -ef "$dir/reasons-hold/held" ] || [ "$waited" -ge 100 ]; do
	waited=$((waited + 1))
	sleep 0.1
done
cat /proc/self/mountinfo > "$cfg/reasons.mountinfo"
printf '999998 1 0:998 / %s rw,relatime - tmpfs tmpfs rw\n' "$dir/reasons-mount-parent/sub" >> "$cfg/reasons.mountinfo"
printf '%s\0%s\0%s\0' "$dir/reasons-from0.txt" "$dir/reasons-both.txt" "$dir/reasons-both-ancestor/f" > "$cfg/reasons.from0"
set -- "--exclude-prefix=$dir/reasons-prefix.txt" "--exclude-prefix=$dir/reasons-both.txt" \
	"--exclude-prefix=$dir/reasons-both-ancestor" "--exclude-from0=$cfg/reasons.from0"
: > "$cfg/reasons.parity"
: > "$cfg/reasons.paths"
: > "$cfg/check0.expected"
for reasons_spec in \
	"removed|$dir/old.txt|" \
	"kept|$dir/open a%b.txt|in-use" \
	"kept|$dir/reasons-hold|holds-in-use" \
	"kept|$dir/workdir/f|inside-in-use" \
	"kept|$dir/reasons-marked|marker" \
	"kept|$dir/reasons-marked/f|marker" \
	"kept|$dir/reasons-prefix.txt|exclude-prefix" \
	"kept|$dir/reasons-both.txt|exclude-prefix" \
	"kept|$dir/reasons-both-ancestor/f|exclude-prefix" \
	"kept|$dir/reasons-from0.txt|exclude-from0" \
	"kept|$dir/reasons-mount-parent/sub|nested-mount" \
	"kept|$dir/reasons-mount-parent/sub/f|nested-mount" \
	"kept|$dir/reasons-mount-parent|holds-mount" \
	"kept|$dir/new.txt|other"; do
	IFS='|' read -r exp_verdict reasons_path exp_reason <<EOF
$reasons_spec
EOF
	printf '%s\0' "$reasons_path" >> "$cfg/reasons.paths"
	printf '%s\0%s\0%s\0' "$exp_verdict" "$reasons_path" "$exp_reason" >> "$cfg/check0.expected"
	status=0
	MOUNTINFO_SHIM_FILE=$cfg/reasons.mountinfo TMPCLEANER_CONF=$conf \
		sh "$here/tmpcleaner" --check "$reasons_path" "$@" > /dev/null 2> "$cfg/check.err" || status=$?
	case "$status:$(head -n 1 "$cfg/check.err")" in
		0:*) verdict=removed reason_class= ;;
		1:'tmpcleaner: in use by a running process'*) verdict=kept reason_class=in-use ;;
		1:'tmpcleaner: holds an in-use path: '*) verdict=kept reason_class=holds-in-use ;;
		1:'tmpcleaner: inside an in-use directory: '*) verdict=kept reason_class=inside-in-use ;;
		1:'tmpcleaner: kept by a .tmpcleaner-keep marker in '*) verdict=kept reason_class=marker ;;
		1:'tmpcleaner: kept by an explicit --exclude-prefix') verdict=kept reason_class=exclude-prefix ;;
		1:'tmpcleaner: kept by an explicit --exclude-from0 entry') verdict=kept reason_class=exclude-from0 ;;
		1:'tmpcleaner: kept because it is on a nested /tmp mount') verdict=kept reason_class=nested-mount ;;
		1:"tmpcleaner: kept because it still holds an entry that stays: $dir/reasons-mount-parent/sub")
			verdict=kept reason_class=holds-mount ;;
		1:*) verdict=kept reason_class=other ;;
		*) verdict=error reason_class=error ;;
	esac
	printf '%s\0%s\0%s\0' "$verdict" "$reasons_path" "$reason_class" >> "$cfg/reasons.parity"
done
status=0
MOUNTINFO_SHIM_FILE=$cfg/reasons.mountinfo TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --check0 --with-reasons "$@" < "$cfg/reasons.paths" \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/reasons.parity" ||
	! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: each --check0 --with-reasons token should match the class of the reason --check names for that path"
	fail=1
fi
kill "$reasons_pid" 2>/dev/null || :
wait "$reasons_pid" 2>/dev/null || :
rm -rf "$dir/reasons-hold" "$dir/reasons-marked" "$dir/reasons-prefix.txt" "$dir/reasons-both.txt" \
	"$dir/reasons-both-ancestor" "$dir/reasons-from0.txt" "$dir/reasons-mount-parent" \
	"$cfg/reasons.mountinfo" "$cfg/reasons.from0" "$cfg/reasons.parity" "$cfg/reasons.paths"
mkdir -p "$dir/reasons-marked-parent/sub"
touch "$dir/reasons-marked-parent/sub/.tmpcleaner-keep" "$dir/reasons-marked-parent/sub/f"
old "$dir/reasons-marked-parent/sub/.tmpcleaner-keep" "$dir/reasons-marked-parent/sub/f" \
	"$dir/reasons-marked-parent/sub" "$dir/reasons-marked-parent"
status=0
check_out=$(TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" \
	--check "$dir/reasons-marked-parent" 2> "$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/reasons-marked-parent" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $dir/reasons-marked-parent/sub" ]; then
	echo "FAIL: --check must name a child .tmpcleaner-keep marker for its parent directory"
	fail=1
fi
for reasons_mark_excl in '' "--exclude-prefix=$dir/reasons-marked-parent"; do
	set --
	[ -z "$reasons_mark_excl" ] || set -- "$reasons_mark_excl"
	status=0
	printf '%s\0%s\0%s\0' "$dir/old.txt" "$dir/reasons-marked-parent" "$dir/reasons-marked-parent/sub" |
		TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" \
		--check0 --with-reasons "$@" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	printf 'removed\0%s\0\0kept\0%s\0marker\0kept\0%s\0marker\0' \
		"$dir/old.txt" "$dir/reasons-marked-parent" "$dir/reasons-marked-parent/sub" > "$cfg/check0.expected"
	if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
		echo "FAIL: --check0 --with-reasons must yield marker for a parent directory of a marked subdirectory"
		fail=1
	fi
done
rm -rf "$dir/reasons-marked-parent"
status=0
printf '%s\0' "$dir/old.txt" "$dir/olddir/f" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0removed\0%s\0' "$dir/old.txt" "$dir/olddir/f" > "$cfg/check0.expected"
if [ "$status" -ne 0 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 should exit 0 when all paths would be removed"
	fail=1
fi
status=0
printf '%s\0' "$dir/old.txt" "$dir/olddir/f" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 > /dev/full 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ]; then
	echo 'FAIL: --check0 must exit 2 when it cannot publish an all-removable batch'
	fail=1
fi
status=0
printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
	AWK_SHIM_FULL_VERDICTS=1 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ]; then
	echo 'FAIL: --check0 must exit 2 with empty stdout when writing the verdict scratch file fails'
	fail=1
fi
for target in "$dir/old.txt" "$dir/new.txt"; do
	status=0
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$target" > /dev/full 2> "$cfg/check.err" || status=$?
	if [ "$status" -ne 2 ]; then
		echo "FAIL: --check must exit 2 when it cannot publish the verdict for $target"
		fail=1
	fi
done
printf '%s\0' "$dir/old.txt" > "$cfg/check-excl.from0"
for early_case in full-scratch-paths full-excludes-prefix full-excludes-from0; do
	case "$early_case" in
		full-scratch-paths) mkfail=full-scratch-paths; excl_opt= ;;
		full-excludes-prefix) mkfail=full-excludes; excl_opt="--exclude-prefix=$dir/old.txt" ;;
		full-excludes-from0) mkfail=full-excludes; excl_opt="--exclude-from0=$cfg/check-excl.from0" ;;
	esac
	for mode in --check --check0; do
		set -- "$mode"
		[ "$mode" != --check ] || set -- "$mode" "$dir/old.txt"
		[ -z "$excl_opt" ] || set -- "$@" "$excl_opt"
		status=0
		printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
			MKTEMP_SHIM_FAIL=$mkfail TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ]; then
			echo "FAIL: $mode must exit 2 with empty stdout when early scratch write fails ($early_case)"
			fail=1
		fi
	done
done
rm -f "$cfg/check-excl.from0"
cat /proc/self/mountinfo > "$cfg/check-mountinfo"
printf '999999 1 0:999 / %s rw,relatime - tmpfs tmpfs rw\n' "$dir/fake-mnt" >> "$cfg/check-mountinfo"
mkdir "$dir/check-desc-dir"
touch "$dir/check-desc-dir/aaa_old" "$dir/check-desc-dir/zzz_fresh"
old "$dir/check-desc-dir/aaa_old" "$dir/check-desc-dir"
cat /proc/self/mountinfo > "$cfg/check-mountinfo-sub"
printf '999999 1 0:999 / %s rw,relatime - tmpfs tmpfs rw\n' "$dir/check-desc-dir/zzz_fresh" >> "$cfg/check-mountinfo-sub"
printf '%s' "$dir/fake-mnt" > "$cfg/check-mounts-trunc"
printf '%s\0%s\0%s' "$dir/old.txt" "$dir/old.txt" 0 > "$cfg/check-entries-trunc"
printf '%s\0%s\0%s\0%s\0%s\0%s' "$dir/old.txt" "$dir/old.txt" 0 "$dir/new.txt" "$dir/new.txt" 0 > "$cfg/check0-entries-trunc"
printf '%s\0%s' "$dir/check-desc-dir/aaa_old" "$dir/check-desc-dir/zzz_fresh" > "$cfg/check-desc-trunc"
printf '%s' "$dir/open a%b.txt" > "$cfg/check-inuse-trunc"
printf '%s\0' "$dir/open a%b.txt" > "$cfg/check-holders-odd"
printf '%s\0%s' "$dir/open a%b.txt" 1 > "$cfg/check-holders-trunc"
printf 'removed\0%s\0kept\0%s' "$dir/old.txt" "$dir/new.txt" > "$cfg/check0-verdicts-trunc"
printf 'removed\0%s\0' "$dir/old.txt" > "$cfg/check0-verdicts-short"
printf 'removed\0' > "$cfg/check0-verdicts-odd"
printf 'removed\0%s\0kept\0%s\0removed\0%s\0' "$dir/old.txt" "$dir/new.txt" "$dir/old.txt" > "$cfg/check0-verdicts-extra"
printf 'removed\0%s\0kept\0%s\0' "$dir/new.txt" "$dir/old.txt" > "$cfg/check0-verdicts-mismatch"
printf 'bogus\0%s\0kept\0%s\0' "$dir/old.txt" "$dir/new.txt" > "$cfg/check0-verdicts-bad"
printf '%s\0%s' "$dir/old.txt" "$dir/new.txt" > "$cfg/check0-excludes-trunc"
printf '%s\0' "$dir/new.txt" > "$cfg/check0-from0-ok"
printf '%s\0%s' "$dir/new.txt" "$dir/old.txt" > "$cfg/check0-from0-trunc"
printf '%s' "$dir/check-desc-dir" > "$cfg/check0-markers-trunc"
printf '%s\0%s\0' "$dir/old.txt" "$dir/old.txt" > "$cfg/check0-entries-short"
for check_fail_case in \
	nested-dir nested-trunc check0-nested-dir check0-nested-trunc \
	entries-dir entries-trunc check0-entries-dir check0-entries-trunc \
	desc-dir desc-trunc judge-mounts-dir judge-mounts-trunc \
	v0-keep-rules-dir \
	holders-dir holders-odd holders-trunc \
	keep-rules-dir inuse-dir inuse-trunc \
	preview-full check0-preview-full \
	check0-reasons-verdicts-dir check0-reasons-verdicts-trunc \
	check0-reasons-verdicts-short check0-reasons-verdicts-odd \
	check0-reasons-verdicts-extra check0-reasons-verdicts-mismatch \
	check0-reasons-verdicts-bad \
	check0-reasons-excludes-dir check0-reasons-excludes-trunc \
	check0-reasons-from0-dir check0-reasons-from0-trunc \
	check0-reasons-inuse-trunc check0-reasons-markers-trunc \
	check0-reasons-entries-trunc check0-reasons-entries-short \
	check0-reasons-full; do
	status=0
	case "$check_fail_case" in
		nested-dir)
			MOUNTINFO_SHIM_FILE=$cfg/check-mountinfo AWK_SHIM_MOUNTS=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/old.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		nested-trunc)
			MOUNTINFO_SHIM_FILE=$cfg/check-mountinfo AWK_SHIM_MOUNTS=$cfg/check-mounts-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/old.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-nested-dir)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				MOUNTINFO_SHIM_FILE=$cfg/check-mountinfo AWK_SHIM_MOUNTS=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-nested-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				MOUNTINFO_SHIM_FILE=$cfg/check-mountinfo AWK_SHIM_MOUNTS=$cfg/check-mounts-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		entries-dir)
			AWK_SHIM_CHECK_ENTRIES=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/old.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		entries-trunc)
			AWK_SHIM_CHECK_ENTRIES=$cfg/check-entries-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/old.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-entries-dir)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_CHECK_ENTRIES=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-entries-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_CHECK_ENTRIES=$cfg/check0-entries-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		desc-dir)
			AWK_SHIM_DESCENDANTS=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/check-desc-dir" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		desc-trunc)
			AWK_SHIM_DESCENDANTS=$cfg/check-desc-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/check-desc-dir" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		judge-mounts-dir)
			MOUNTINFO_SHIM_FILE=$cfg/check-mountinfo-sub AWK_SHIM_JUDGE_MOUNTS=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/check-desc-dir" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		judge-mounts-trunc)
			MOUNTINFO_SHIM_FILE=$cfg/check-mountinfo-sub AWK_SHIM_JUDGE_MOUNTS=$cfg/check-mounts-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/check-desc-dir" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		v0-keep-rules-dir)
			AWK_SHIM_KEEP_RULES=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/old.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		holders-dir)
			AWK_SHIM_HOLDERS=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/open a%b.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		holders-odd)
			AWK_SHIM_HOLDERS=$cfg/check-holders-odd TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/open a%b.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		holders-trunc)
			AWK_SHIM_HOLDERS=$cfg/check-holders-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/open a%b.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		keep-rules-dir)
			AWK_SHIM_KEEP_RULES=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/new.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		inuse-dir)
			AWK_SHIM_INUSE=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/new.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		inuse-trunc)
			AWK_SHIM_INUSE=$cfg/check-inuse-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/new.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		preview-full)
			MKTEMP_SHIM_FAIL=full-preview TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check "$dir/old.txt" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-preview-full)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				MKTEMP_SHIM_FAIL=full-preview TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-dir)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg/check0-verdicts-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-short)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg/check0-verdicts-short TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-odd)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg/check0-verdicts-odd TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-extra)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg/check0-verdicts-extra TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-mismatch)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg/check0-verdicts-mismatch TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-verdicts-bad)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_VERDICTS=$cfg/check0-verdicts-bad TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-excludes-dir)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_EXCLUDES=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-excludes-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_EXCLUDES=$cfg/check0-excludes-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons "--exclude-prefix=$dir/old.txt" \
				> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-from0-dir)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_FROM0=$cfg TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-from0-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_FROM0=$cfg/check0-from0-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons "--exclude-from0=$cfg/check0-from0-ok" \
				> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-inuse-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_INUSE=$cfg/check-inuse-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-markers-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_MARKERS=$cfg/check0-markers-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-entries-trunc)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_ENTRIES=$cfg/check0-entries-trunc TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-entries-short)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_REASONS_ENTRIES=$cfg/check0-entries-short TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
		check0-reasons-full)
			printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
				AWK_SHIM_FULL_REASONS=1 TMPCLEANER_CONF=$conf \
				sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$? ;;
	esac
	check_fail_mode=--check
	case "$check_fail_case" in check0-*) check_fail_mode=--check0 ;; esac
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		[ "$(grep -c '^tmpcleaner: ' "$cfg/check0.err")" -ne 1 ] ||
		! grep -Fxq "tmpcleaner: $check_fail_mode cannot process its scratch files" "$cfg/check0.err"; then
		echo "FAIL: --check/--check0 must exit 2 with one diagnostic and no verdict on scratch loader error ($check_fail_case)"
		fail=1
	fi
done
rm -rf "$dir/check-desc-dir" "$cfg/check-mountinfo" "$cfg/check-mountinfo-sub" \
	"$cfg/check-mounts-trunc" "$cfg/check-entries-trunc" "$cfg/check0-entries-trunc" \
	"$cfg/check-desc-trunc" "$cfg/check-inuse-trunc" \
	"$cfg/check-holders-odd" "$cfg/check-holders-trunc" \
	"$cfg/check0-verdicts-trunc" "$cfg/check0-verdicts-short" "$cfg/check0-verdicts-odd" \
	"$cfg/check0-verdicts-extra" "$cfg/check0-verdicts-mismatch" "$cfg/check0-verdicts-bad" \
	"$cfg/check0-excludes-trunc" "$cfg/check0-from0-ok" "$cfg/check0-from0-trunc" \
	"$cfg/check0-markers-trunc" "$cfg/check0-entries-short"
# keep-rules must hold only configured and imported exclusions, and neither
# --check verdict awk pass may read $scratch/sorted.
keep_only_root=$(mktemp -d "$dir/check-keep-only.XXXXXX")
mkdir -p "$keep_only_root/overridden" "$keep_only_root/cfg-kept" "$keep_only_root/imp-kept" "$keep_only_root/gen-excl"
touch "$keep_only_root/overridden/old" "$keep_only_root/cfg-kept/old" "$keep_only_root/imp-kept/old" "$keep_only_root/gen-excl/old"
old "$keep_only_root/overridden/old" "$keep_only_root/cfg-kept/old" "$keep_only_root/imp-kept/old" "$keep_only_root/gen-excl/old"
printf 'd %s - - - amM:12h\nx %s/overridden\nd %s/overridden - - - amM:12h\nx %s/cfg-kept\n' \
	"$keep_only_root" "$keep_only_root" "$keep_only_root" "$keep_only_root" > "$cfg/keep-only.conf"
printf '# /usr/lib/tmpfiles.d/keep-only.conf\nx %s/imp-kept\n' "$keep_only_root" > "$cfg/keep-only.cat"
printf 'sorted=\nx %s/overridden\nx %s/cfg-kept\nx %s/imp-kept\n' \
	"$keep_only_root" "$keep_only_root" "$keep_only_root" > "$cfg/keep-only.expected"
for keep_only_case in v0-override v1-cfg v1-imp; do
	rm -f "$cfg/keep-only.log" "$cfg/check.err"
	status=0
	case "$keep_only_case" in
		v0-override)
			target=$keep_only_root/overridden/old
			expected_status=0
			expected_out="would be removed: $target"
			expected_err="tmpcleaner: note: $keep_only_root/overridden is excluded, but the cleanup rule for $keep_only_root/overridden still cleans it"
			check_out=$(AWK_SHIM_CHECK_KEEP_LOG=$cfg/keep-only.log CAT_SHIM_OUT=$cfg/keep-only.cat \
				TMPCLEANER_CONF=$cfg/keep-only.conf sh "$here/tmpcleaner" --check "$target" \
				"--exclude-prefix=$keep_only_root/gen-excl" 2>"$cfg/check.err") || status=$?
			;;
		v1-cfg)
			target=$keep_only_root/cfg-kept/old
			expected_status=1
			expected_out="kept: $target"
			expected_err="tmpcleaner: kept by configuration rule: x $keep_only_root/cfg-kept"
			check_out=$(AWK_SHIM_CHECK_KEEP_LOG=$cfg/keep-only.log CAT_SHIM_OUT=$cfg/keep-only.cat \
				TMPCLEANER_CONF=$cfg/keep-only.conf sh "$here/tmpcleaner" --check "$target" \
				"--exclude-prefix=$keep_only_root/gen-excl" 2>"$cfg/check.err") || status=$?
			;;
		v1-imp)
			target=$keep_only_root/imp-kept/old
			expected_status=1
			expected_out="kept: $target"
			expected_err=$(printf 'tmpcleaner: kept by configuration rule: x %s/imp-kept\ntmpcleaner: rule source: /usr/lib/tmpfiles.d/keep-only.conf' "$keep_only_root")
			check_out=$(AWK_SHIM_CHECK_KEEP_LOG=$cfg/keep-only.log CAT_SHIM_OUT=$cfg/keep-only.cat \
				TMPCLEANER_CONF=$cfg/keep-only.conf sh "$here/tmpcleaner" --check "$target" --with-sources \
				"--exclude-prefix=$keep_only_root/gen-excl" 2>"$cfg/check.err") || status=$?
			;;
	esac
	if [ "$status" -ne "$expected_status" ] || [ "$check_out" != "$expected_out" ] ||
		[ "$(cat "$cfg/check.err")" != "$expected_err" ] ||
		! cmp -s "$cfg/keep-only.expected" "$cfg/keep-only.log"; then
		echo "FAIL: --check must read only configured/imported rules from keep-rules without SORTED ($keep_only_case)"
		fail=1
	fi
done
rm -rf "$keep_only_root" "$cfg/keep-only.conf" "$cfg/keep-only.cat" "$cfg/keep-only.expected" "$cfg/keep-only.log"
# Broken and live leaf symlinks are judged by their own timestamps without disturbing atime.
ln -s "$dir/missing-target" "$dir/broken-old.lnk"
ln -s "$dir/old.txt" "$dir/live-old.lnk"
ln -s "$dir/missing-target" "$dir/broken-new.lnk"
touch -h -d '13 hours ago' "$dir/broken-old.lnk" "$dir/live-old.lnk"
lnk_atime_before=$(stat -c '%n:%X' "$dir/broken-old.lnk" "$dir/live-old.lnk")
for sym_case in broken-old.lnk live-old.lnk broken-new.lnk; do
	status=0
	sym_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/$sym_case" 2>"$cfg/check.err") || status=$?
	sym_err=$(cat "$cfg/check.err")
	if [ "$sym_case" != broken-new.lnk ]; then
		expected="would be removed: $dir/$sym_case"
		expected_err=
		expected_status=0
	else
		expected="kept: $dir/$sym_case"
		expected_err='tmpcleaner: not old enough, or kept by a configuration rule'
		expected_status=1
	fi
	if [ "$status" -ne "$expected_status" ] || [ "$sym_out" != "$expected" ] || [ "$sym_err" != "$expected_err" ] || [ ! -L "$dir/$sym_case" ]; then
		echo "FAIL: --check should handle leaf symlink $sym_case"
		fail=1
	fi
done
status=0
printf '%s\0' "$dir/broken-old.lnk" "$dir/live-old.lnk" "$dir/broken-new.lnk" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0removed\0%s\0kept\0%s\0' "$dir/broken-old.lnk" "$dir/live-old.lnk" "$dir/broken-new.lnk" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ] ||
	[ ! -L "$dir/broken-old.lnk" ] || [ ! -L "$dir/live-old.lnk" ] || [ ! -L "$dir/broken-new.lnk" ]; then
	echo "FAIL: --check0 should judge mixed leaf symlinks accurately"
	fail=1
fi
status=0
printf '%s\0' "$dir/broken-old.lnk" "$dir/live-old.lnk" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0removed\0%s\0' "$dir/broken-old.lnk" "$dir/live-old.lnk" > "$cfg/check0.expected"
if [ "$status" -ne 0 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 should exit 0 when aged leaf symlinks would be removed"
	fail=1
fi
if [ "$(stat -c '%n:%X' "$dir/broken-old.lnk" "$dir/live-old.lnk")" != "$lnk_atime_before" ]; then
	echo "FAIL: --check and --check0 must not modify symlink atime"
	fail=1
fi
rm -f "$dir/broken-old.lnk" "$dir/live-old.lnk" "$dir/broken-new.lnk"
# A fresh link stays, but a trailing slash selects its old directory target.
spellings=$(mktemp -d "$dir/check-spellings.XXXXXX")
mkdir "$spellings/old" "$spellings/target${nl}dir"
touch "$spellings/old/file"
old "$spellings/old/file" "$spellings/old"
ln -s old "$spellings/link"
for target in "$spellings/old/" "$spellings/link//" "$spellings/link"; do
	case "$target" in
		*/) expected_status=0 expected="would be removed: $target" ;;
		*) expected_status=1 expected="kept: $target" ;;
	esac
	status=0
	check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$target" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne "$expected_status" ] || [ "$check_out" != "$expected" ]; then
		echo "FAIL: --check should judge the entry selected by $target"
		fail=1
	fi
done
status=0
printf '%s\0' "$spellings/old/" "$spellings/link//" "$spellings/link" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0removed\0%s\0kept\0%s\0' "$spellings/old/" "$spellings/link//" "$spellings/link" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo 'FAIL: --check0 should distinguish a leaf link from its directory target and preserve each spelling'
	fail=1
fi
ln -s /dev "$spellings/outside"
ln -s old "$spellings/parent${nl}link"
ln -s old "$spellings/parent${cr}link"
ln -s "target${nl}dir" "$spellings/hidden"
for spelling in file-slash outside-slash lf-parent cr-parent resolved-lf; do
	diagnostic='cannot match a path that contains a newline or carriage return'
	case "$spelling" in
		file-slash) target=$spellings/old/file/; diagnostic="path does not exist: $target" ;;
		outside-slash) target=$spellings/outside/; diagnostic="path must be under /tmp: $target" ;;
		lf-parent) target=$spellings/parent${nl}link/file ;;
		cr-parent) target=$spellings/parent${cr}link/missing ;;
		resolved-lf) target=$spellings/hidden/ ;;
	esac
	for mode in --check --check0; do
		set -- "$mode"
		[ "$mode" != --check ] || set -- "$mode" "$target"
		status=0
		printf '%s\0' "$spellings/old/file" "$target" |
			TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] || ! grep -Fq "tmpcleaner: $mode $diagnostic" "$cfg/check0.err"; then
			echo "FAIL: $mode should reject $spelling before printing a verdict, naming its mode"
			fail=1
		fi
	done
done
rm -rf "$spellings"
# --exclude-from0 keeps every NUL-terminated path in its file like --exclude-prefix.
from0=$(mktemp -d "$dir/from0.XXXXXX")
touch "$from0/a b" "$from0/p%q" "$from0/plain" "$from0/gone" "$from0/keep"
old "$from0/a b" "$from0/p%q" "$from0/plain" "$from0/gone" "$from0/keep"
printf 'd %s - - - amM:12h\n' "$from0" > "$cfg/from0.conf"
printf '%s\0' "$from0/a b" "$from0/p%q" "$from0/plain" > "$cfg/from0.list"
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/from0.list") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/a b\"" ||
	! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/p%%q\"" ||
	! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/plain\""; then
	echo "FAIL: --print-rules --exclude-from0 should print an x rule for every listed path"
	fail=1
fi
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --dry-run "--exclude-from0=$cfg/from0.list" 2>&1) || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fq "$from0/gone" ||
	printf '%s\n' "$from0_out" | grep -Fq -e "$from0/a b" -e "$from0/p%q" -e "$from0/plain"; then
	echo "FAIL: --dry-run --exclude-from0 should omit every listed path and still announce the rest"
	fail=1
fi
status=0
printf '%s\0' "$from0/a b" "$from0/gone" "$from0/p%q" |
	TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --check0 "--exclude-from0=$cfg/from0.list" \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'kept\0%s\0removed\0%s\0kept\0%s\0' "$from0/a b" "$from0/gone" "$from0/p%q" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 with stdin should honor --exclude-from0"
	fail=1
fi
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --check "$from0/plain" "--exclude-from0=$cfg/from0.list" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$from0_out" != "kept: $from0/plain" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: kept by an explicit --exclude-from0 entry' ]; then
	echo "FAIL: --check should report a path listed in --exclude-from0 as explicitly excluded"
	fail=1
fi
mkdir "$from0/real"
touch "$from0/real/old.txt"
old "$from0/real/old.txt" "$from0/real"
ln -s "$from0/real" "$from0/link"
ln -s /etc "$from0/out"
touch -h -d '13 hours ago' "$from0/link" "$from0/out"
printf '%s\0' "$from0/link" > "$cfg/from0.sym"
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/from0.sym") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/link\"" ||
	printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/real\""; then
	echo "FAIL: --print-rules --exclude-from0 on bare symlink should protect the symlink itself"
	fail=1
fi
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --dry-run "--exclude-from0=$cfg/from0.sym" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$from0_out" | grep -Fq "$from0/link" ||
	! printf '%s\n' "$from0_out" | grep -Fq "$from0/real/old.txt"; then
	echo "FAIL: --dry-run --exclude-from0 on bare symlink should protect only the symlink itself"
	fail=1
fi
printf '%s\0' "$from0/link/" > "$cfg/from0.sym"
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/from0.sym") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/real\"" ||
	printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/link\""; then
	echo "FAIL: --print-rules --exclude-from0 with trailing slash on symlink should resolve to symlink target"
	fail=1
fi
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --dry-run "--exclude-from0=$cfg/from0.sym" 2>&1) || status=$?
if [ "$status" -ne 0 ] || printf '%s\n' "$from0_out" | grep -Fq "$from0/real" ||
	! printf '%s\n' "$from0_out" | grep -Fq "$from0/gone"; then
	echo "FAIL: --dry-run --exclude-from0 with trailing slash on symlink should protect target and still announce unrelated entries"
	fail=1
fi
status=0
from0_out=$(TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --check "$from0/link/" "--exclude-from0=$cfg/from0.sym" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$from0_out" != "kept: $from0/link/" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: kept by an explicit --exclude-from0 entry' ]; then
	echo "FAIL: --check on symlink/ with matching --exclude-from0 trailing-slash entry should report kept"
	fail=1
fi
status=0
printf '%s\0' "$from0/link/" "$from0/real/old.txt" "$from0/gone" |
	TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --check0 "--exclude-from0=$cfg/from0.sym" \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'kept\0%s\0kept\0%s\0removed\0%s\0' "$from0/link/" "$from0/real/old.txt" "$from0/gone" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 with --exclude-from0 trailing-slash symlink entry should keep target and leave unrelated entries removable"
	fail=1
fi
status=0
from0_out=$(printf '%s\0' "$from0/link/" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --print-rules --exclude-from0=-) || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/real\"" ||
	printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/link\""; then
	echo "FAIL: --print-rules --exclude-from0=- with trailing slash on symlink should resolve to symlink target"
	fail=1
fi
mkdir "$cfg/from0.dir"
for from0_case in relative relative-control outside outside-control outside-symlink-slash unterminated newline missing directory; do
	from0_file=$cfg/from0.bad
	case "$from0_case" in
		relative)
			printf 'keep\0' > "$from0_file"
			expected_err='tmpcleaner: --exclude-from0 record must be an absolute path: keep'
			;;
		relative-control)
			printf 'ke\tep\0' > "$from0_file"
			expected_err='tmpcleaner: --exclude-from0 record must be an absolute path: ke?ep'
			;;
		outside)
			printf '%s\0' "$from0/plain" /var/x > "$from0_file"
			expected_err='tmpcleaner: --exclude-from0 must be under /tmp: /var/x'
			;;
		outside-control)
			printf '/var/\033[2J\0' > "$from0_file"
			expected_err='tmpcleaner: --exclude-from0 must be under /tmp: /var/?[2J'
			;;
		outside-symlink-slash)
			printf '%s\0' "$from0/plain" "$from0/out/" > "$from0_file"
			expected_err="tmpcleaner: --exclude-from0 must be under /tmp: $from0/out/"
			;;
		unterminated)
			printf '%s\0%s' "$from0/plain" "$from0/a b" > "$from0_file"
			expected_err="tmpcleaner: --exclude-from0 file ends with an unterminated record: $from0_file"
			;;
		newline)
			printf '%s\0%s\0' "$from0/plain" "$from0/a
b" > "$from0_file"
			expected_err="tmpcleaner: --exclude-from0 cannot hold a path that contains a newline or carriage return: $from0/a?b"
			;;
		missing)
			from0_file=$cfg/from0.missing
			expected_err="tmpcleaner: --exclude-from0 requires a readable regular file: $from0_file"
			;;
		directory)
			from0_file=$cfg/from0.dir
			expected_err="tmpcleaner: --exclude-from0 requires a readable regular file: $from0_file"
			;;
	esac
	for mode in --print-rules --dry-run clean --check --check0; do
		expected_status=1
		case "$mode" in
			clean) set -- ;;
			--check) set -- --check "$from0/gone"; expected_status=2 ;;
			--check0) set -- --check0; expected_status=2 ;;
			*) set -- "$mode" ;;
		esac
		status=0
		from0_err=$(cd "$from0" && printf '%s\0' "$from0/gone" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" "$@" \
			"--exclude-from0=$from0_file" 2>&1 >/dev/null) || status=$?
		if [ "$status" -ne "$expected_status" ] || [ "$from0_err" != "$expected_err" ] ||
			[ ! -e "$from0/gone" ] || [ ! -e "$from0/keep" ]; then
			echo "FAIL: $mode --exclude-from0 ($from0_case) should be rejected with exit $expected_status before cleaning (got $status: $from0_err)"
			fail=1
		fi
	done
done
rm -rf "$from0/real" "$from0/link" "$from0/out" "$cfg/from0.sym"
status=0
from0_out=$(printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --dry-run --exclude-from0=- 2>&1) || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fq "$from0/gone" ||
	printf '%s\n' "$from0_out" | grep -Fq "$from0/plain"; then
	echo "FAIL: --dry-run --exclude-from0=- should read NUL exclusions from stdin and keep listed paths out of the preview"
	fail=1
fi
for stdin_mode in --print-rules --print-removable0 --suggest-exclusions --check clean; do
	status=0
	case "$stdin_mode" in
		--print-rules)
			from0_out=$(printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --print-rules --exclude-from0=-) || status=$?
			if [ "$status" -ne 0 ] || ! printf '%s\n' "$from0_out" | grep -Fxq "x \"$from0/plain\""; then
				echo "FAIL: --print-rules --exclude-from0=- should print an x rule for the path on stdin"
				fail=1
			fi
			;;
		--print-removable0)
			printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --print-removable0 --exclude-from0=- \
				> "$cfg/from0-removable.out" 2> "$cfg/from0-removable.err" || status=$?
			if [ "$status" -ne 0 ] || [ ! -e "$from0/plain" ] || [ ! -e "$from0/gone" ] ||
				! FROM0=$from0 LC_ALL=C gawk '
					BEGIN { RS = "\0"; d = ENVIRON["FROM0"] }
					$0 == d "/plain" { excluded++ }
					$0 == d "/gone" { gone++ }
					END { exit !(gone == 1 && !excluded) }
				' "$cfg/from0-removable.out"; then
				echo "FAIL: --print-removable0 --exclude-from0=- should omit the stdin-excluded record"
				fail=1
			fi
			rm -f "$cfg/from0-removable.out" "$cfg/from0-removable.err"
			;;
		--suggest-exclusions)
			from0_out=$(printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --suggest-exclusions --exclude-from0=- 2>/dev/null) || status=$?
			from0_expected=$(printf '# 1 entries would be removed under %s\nx "%s"\n' \
				"$from0/a b" "$from0/a b" "$from0/gone" "$from0/gone" "$from0/keep" "$from0/keep" "$from0/p%q" "$from0/p%%q")
			if [ "$status" -ne 0 ] || [ "$from0_out" != "$from0_expected" ]; then
				echo "FAIL: --suggest-exclusions --exclude-from0=- should exclude the path on stdin from its count"
				fail=1
			fi
			;;
		--check)
			from0_out=$(printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --check "$from0/plain" --exclude-from0=- 2>"$cfg/check.err") || status=$?
			if [ "$status" -ne 1 ] || [ "$from0_out" != "kept: $from0/plain" ] ||
				[ "$(cat "$cfg/check.err")" != 'tmpcleaner: kept by an explicit --exclude-from0 entry' ]; then
				echo "FAIL: --check --exclude-from0=- should report a path read from stdin as explicitly excluded"
				fail=1
			fi
			;;
		clean)
			printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --exclude-from0=- > /dev/null 2>&1 || status=$?
			if [ "$status" -ne 0 ] || [ -e "$from0/gone" ] || [ ! -e "$from0/plain" ]; then
				echo "FAIL: a real run with --exclude-from0=- should keep the path on stdin and clean the rest"
				fail=1
			fi
			touch "$from0/a b" "$from0/p%q" "$from0/gone" "$from0/keep"
			old "$from0/a b" "$from0/p%q" "$from0/gone" "$from0/keep"
			;;
	esac
done
status=0
from0_err=$(printf '%s\0%s' "$from0/plain" "$from0/a b" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --dry-run --exclude-from0=- 2>&1 >/dev/null) || status=$?
if [ "$status" -ne 1 ] || [ "$from0_err" != 'tmpcleaner: --exclude-from0 file ends with an unterminated record: -' ] ||
	[ ! -e "$from0/gone" ]; then
	echo "FAIL: --exclude-from0=- with an unterminated stdin record should fail like an unterminated file"
	fail=1
fi
status=0
from0_err=$(printf '%s\0' "$from0/gone" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --check0 --exclude-from0=- 2>&1 >/dev/null) || status=$?
if [ "$status" -ne 2 ] || [ "$from0_err" != 'tmpcleaner: unsupported argument: --exclude-from0=-' ]; then
	echo "FAIL: --check0 --exclude-from0=- should be rejected with exit 2"
	fail=1
fi
for dup_mode in --print-rules --dry-run clean --check; do
	case "$dup_mode" in
		clean) set -- ;;
		--check) set -- --check "$from0/gone" ;;
		*) set -- "$dup_mode" ;;
	esac
	status=0
	from0_err=$(printf '%s\0' "$from0/plain" | TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" "$@" --exclude-from0=- --exclude-from0=- 2>&1 >/dev/null) || status=$?
	if [ "$status" -ne 2 ] || [ -z "$from0_err" ] || [ ! -e "$from0/gone" ]; then
		echo "FAIL: $dup_mode with repeated --exclude-from0=- should exit 2 before cleaning"
		fail=1
	fi
done
status=0
TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" "--exclude-from0=$cfg/from0.list" > /dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ -e "$from0/gone" ] || [ ! -e "$from0/a b" ] || [ ! -e "$from0/p%q" ] || [ ! -e "$from0/plain" ]; then
	echo "FAIL: a real run with --exclude-from0 should keep every listed path and clean the rest"
	fail=1
fi
# --exclude-from0 must verify record terminators itself without invoking tail or od.
printf '%s\0%s' "$from0/plain" "$from0/a b" > "$cfg/from0.bad"
for from0_case in direct tail-failure od-failure; do
	from0_bin=$cfg/from0.dir/$from0_case
	mkdir "$from0_bin"
	from0_path=$PATH
	if [ "$from0_case" != direct ]; then
		case "$from0_case" in
			tail-failure) shim_output='\0'; shim_status=1 ;;
			od-failure) shim_output=' 00\n'; shim_status=1 ;;
		esac
		from0_shim=$from0_bin/${from0_case%%-*}
		cat > "$from0_shim" <<SHIM
#!/bin/sh
: > "\$FROM0_SHIM_MARKER"
printf '$shim_output'
exit $shim_status
SHIM
		chmod +x "$from0_shim"
		from0_path=$from0_bin:$PATH
	fi
	old "$from0/a b"
	status=0
	PATH="$from0_path" FROM0_SHIM_MARKER=$from0_bin/tool.called CLEAN_SHIM_MARKER=$from0_bin/clean.called \
		TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" "--exclude-from0=$cfg/from0.bad" \
		> "$cfg/from0.out" 2> "$cfg/from0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/from0.out" ] ||
		[ "$(cat "$cfg/from0.err")" != "tmpcleaner: --exclude-from0 file ends with an unterminated record: $cfg/from0.bad" ] ||
		[ -e "$from0_bin/tool.called" ] || [ -e "$from0_bin/clean.called" ] || [ ! -e "$from0/a b" ]; then
		echo "FAIL: --exclude-from0 ($from0_case) must reject an unterminated final path directly before cleanup"
		fail=1
	fi
done
# Rejecting a relative control-byte record must also avoid tail, od, and tr.
mkdir "$cfg/from0.dir/tr-failure"
cat > "$cfg/from0.dir/tr-failure/tr" <<'SHIM'
#!/bin/sh
: > "$FROM0_SHIM_MARKER"
exit 1
SHIM
chmod +x "$cfg/from0.dir/tr-failure/tr"
printf 'ke\tep\0' > "$cfg/from0.bad"
status=0
PATH="$cfg/from0.dir/tail-failure:$cfg/from0.dir/od-failure:$cfg/from0.dir/tr-failure:$PATH" \
	FROM0_SHIM_MARKER=$cfg/from0.dir/rel.called CLEAN_SHIM_MARKER=$cfg/from0.dir/rel-clean.called \
	TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" "--exclude-from0=$cfg/from0.bad" \
	> "$cfg/from0.out" 2> "$cfg/from0.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/from0.out" ] ||
	[ "$(cat "$cfg/from0.err")" != 'tmpcleaner: --exclude-from0 record must be an absolute path: ke?ep' ] ||
	[ -e "$cfg/from0.dir/rel.called" ] || [ -e "$cfg/from0.dir/rel-clean.called" ] || [ ! -e "$from0/a b" ]; then
	echo 'FAIL: --exclude-from0 must reject a relative control-byte record directly without invoking tail, od, or tr'
	fail=1
fi
status=0
CLEAN_SHIM_MARKER=$cfg/from0.dir/dir-clean.called \
	TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" --exclude-from0=- < "$cfg/from0.dir" \
	> "$cfg/from0.out" 2> "$cfg/from0.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/from0.out" ] ||
	[ "$(cat "$cfg/from0.err")" != 'tmpcleaner: --exclude-from0 requires a readable regular file: -' ] ||
	[ -e "$cfg/from0.dir/dir-clean.called" ] || [ ! -e "$from0/a b" ]; then
	echo 'FAIL: --exclude-from0=- must reject directory stdin before cleanup'
	fail=1
fi
: > "$cfg/from0.dir/empty"
old "$from0/plain"
status=0
PATH="$cfg/from0.dir/tail-failure:$cfg/from0.dir/od-failure:$PATH" FROM0_SHIM_MARKER=$cfg/from0.dir/empty.called \
	TMPCLEANER_CONF=$cfg/from0.conf sh "$here/tmpcleaner" "--exclude-from0=$cfg/from0.dir/empty" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ -e "$cfg/from0.dir/empty.called" ] || [ -e "$from0/plain" ]; then
	echo 'FAIL: an empty --exclude-from0 list should skip the delimiter check and allow cleanup'
	fail=1
fi
rm -rf "$from0" "$cfg/from0.conf" "$cfg/from0.list" "$cfg/from0.bad" "$cfg/from0.out" "$cfg/from0.err" "$cfg/from0.dir"
# Count realpath and tr calls so bulk inputs can prove they fork per batch, not per record.
# COUNT_SHIM_FAIL=batch fails only a -z realpath call with several paths; COUNT_SHIM_FAIL=all fails every realpath.
count_bin=$cfg/count-bin
mkdir -p "$count_bin"
for count_tool in realpath tr; do
	cat > "$count_bin/$count_tool" <<SHIM
#!/bin/sh
[ -z "\${COUNT_SHIM_LOG:-}" ] || printf '%s\n' $count_tool >> "\$COUNT_SHIM_LOG"
if [ $count_tool = realpath ]; then
	case "\${COUNT_SHIM_FAIL:-}:\${1:-}:\$#" in
		batch:-mz:[4-9]|batch:-mz:[1-9][0-9]*|all:*) exit 1 ;;
	esac
fi
exec "$(command -v "$count_tool")" "\$@"
SHIM
	chmod +x "$count_bin/$count_tool"
done
# A large batch must read the preview once, with directory counts and duplicates intact.
batch=$dir/check0-batch
mkdir -p "$batch/gone/deep" "$batch/partial" "$batch/gone-sibling"
i=0
while [ "$i" -lt 300 ]; do
	touch "$batch/gone/file-$i"
	i=$((i + 1))
done
touch "$batch/gone/deep/old" "$batch/partial/old" "$batch/partial/fresh" "$batch/gone-sibling/fresh"
old "$batch/gone/"* "$batch/gone/deep/old" "$batch/gone" "$batch/partial/old" "$batch/partial"
status=0
printf '%s\0' "$batch/gone" |
	PATH="$count_bin:$PATH" COUNT_SHIM_LOG=$cfg/check0-small.count \
	AWK_SHIM_MARKER=$cfg/check0-small.awk TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0' "$batch/gone" > "$cfg/check0.expected"
if [ "$status" -ne 0 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 should judge a directory with hundreds of old files as removable"
	fail=1
fi
: > "$cfg/check0.paths"
: > "$cfg/check0.expected"
i=0
while [ "$i" -lt 5000 ]; do
	case "$((i % 500))" in
		0) target=$batch/gone ;;
		1) target=$batch/gone/deep ;;
		2) target=$dir/selflink/check0-batch/gone/deep/old ;;
		*) target=$batch/gone/file-$((i % 300)) ;;
	esac
	printf '%s\0' "$target" >> "$cfg/check0.paths"
	printf 'removed\0%s\0' "$target" >> "$cfg/check0.expected"
	i=$((i + 1))
done
status=0
PATH="$count_bin:$PATH" COUNT_SHIM_LOG=$cfg/check0-large.count \
	AWK_SHIM_MARKER=$cfg/check0-large.awk TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	< "$cfg/check0.paths" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
touch "$cfg/check0-small.count" "$cfg/check0-large.count"
if [ "$status" -ne 0 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ] ||
	[ ! -e "$batch/gone/file-299" ] || [ ! -s "$cfg/check0-small.awk" ] ||
	[ "$(wc -l < "$cfg/check0-small.awk")" -ne "$(wc -l < "$cfg/check0-large.awk")" ]; then
	echo "FAIL: --check0 should preserve 5000 ordered records with a constant number of awk invocations"
	fail=1
fi
if [ "$(grep -cx tr "$cfg/check0-small.count")" -ne "$(grep -cx tr "$cfg/check0-large.count")" ]; then
	echo "FAIL: --check0 should mask its records without one tr call per record"
	fail=1
fi
rm -f "$cfg/check0-small.count" "$cfg/check0-large.count"
# --exclude-from0 must canonicalize a bulk list with a constant number of realpath and tr calls.
from0_bulk=$(mktemp -d "$dir/from0-bulk.XXXXXX")
mkdir -p "$from0_bulk/real" "$from0_bulk/real2" "$from0_bulk/sub"
ln -s "$from0_bulk/real" "$from0_bulk/link"
ln -s "$from0_bulk/real2" "$from0_bulk/link2"
printf 'd %s - - - amM:12h\n' "$from0_bulk" > "$cfg/from0-bulk.conf"
printf '%s\0' "$from0_bulk/link/file-0" > "$cfg/from0-bulk.small"
: > "$cfg/from0-bulk.large"
i=0
while [ "$i" -lt 5000 ]; do
	case "$((i % 3))" in
		0) printf '%s\0' "$from0_bulk/link/file-$i" ;;
		1) printf '%s\0' "$from0_bulk/sub/file-$i" ;;
		*) printf '%s\0' "$from0_bulk/link2/" ;;
	esac >> "$cfg/from0-bulk.large"
	i=$((i + 1))
done
for from0_size in small large; do
	status=0
	PATH="$count_bin:$PATH" COUNT_SHIM_LOG=$cfg/from0-bulk.$from0_size.count \
		TMPCLEANER_CONF=$cfg/from0-bulk.conf sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/from0-bulk.$from0_size" \
		> "$cfg/from0-bulk.$from0_size.out" 2> "$cfg/from0-bulk.err" || status=$?
	touch "$cfg/from0-bulk.$from0_size.count"
	if [ "$status" -ne 0 ] || [ -s "$cfg/from0-bulk.err" ]; then
		echo "FAIL: --print-rules should accept a $from0_size --exclude-from0 list (got $status)"
		fail=1
	fi
done
if ! grep -Fxq "x \"$from0_bulk/real/file-4998\"" "$cfg/from0-bulk.large.out" ||
	! grep -Fxq "x \"$from0_bulk/sub/file-4999\"" "$cfg/from0-bulk.large.out" ||
	! grep -Fxq "x \"$from0_bulk/real2\"" "$cfg/from0-bulk.large.out" ||
	[ "$(grep -c "^x \"$from0_bulk/" "$cfg/from0-bulk.large.out")" -ne 3335 ]; then
	echo "FAIL: --print-rules should print one x rule for every distinct --exclude-from0 path in a 5000-record list"
	fail=1
fi
for count_tool in realpath tr; do
	if [ "$(grep -cx "$count_tool" "$cfg/from0-bulk.small.count")" -ne "$(grep -cx "$count_tool" "$cfg/from0-bulk.large.count")" ]; then
		echo "FAIL: --exclude-from0 should not call $count_tool once per record"
		fail=1
	fi
done
rm -rf "$from0_bulk"
rm -f "$cfg/from0-bulk.conf" "$cfg/from0-bulk.small" "$cfg/from0-bulk.large" "$cfg/from0-bulk.err" \
	"$cfg/from0-bulk.small.out" "$cfg/from0-bulk.large.out" "$cfg/from0-bulk.small.count" "$cfg/from0-bulk.large.count"
# The batched canonicalization must match the per-record fallback byte for byte, and a
# failing realpath must still name the first record it could not canonicalize.
# The rules print only the topmost of nested paths, so the fixture paths do not nest.
from0_fix=$(mktemp -d "$dir/from0-fix.XXXXXX")
mkdir -p "$from0_fix/real" "$from0_fix/real2" "$from0_fix/real3" "$from0_fix/nl
dir" "$from0_fix/nl
dir2"
ln -s "$from0_fix/real" "$from0_fix/link"
ln -s "$from0_fix/real2" "$from0_fix/link2"
ln -s "$from0_fix/nl
dir" "$from0_fix/nllink"
ln -s "$from0_fix/nl
dir2" "$from0_fix/nllink2"
printf 'd %s - - - amM:12h\n' "$from0_fix" > "$cfg/from0-fix.conf"
printf '%s\0' "$from0_fix/link/x" "$from0_fix/link2/" "$from0_fix/link" "$from0_fix/nllink/" "$from0_fix/nllink2/f" \
	"$from0_fix/real3/./a/.." "$from0_fix/link/../z" "$from0_fix/a	b" "$from0_fix/link/x" > "$cfg/from0-fix.main"
printf '%s\0' //tmp /tmp/ > "$cfg/from0-fix.root"
for from0_list in main root; do
	for from0_fail in none batch; do
		status=0
		PATH="$count_bin:$PATH" COUNT_SHIM_LOG=$cfg/from0-fix.$from0_fail.count COUNT_SHIM_FAIL=$from0_fail \
			TMPCLEANER_CONF=$cfg/from0-fix.conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$from0_fix/link/y" \
			"--exclude-from0=$cfg/from0-fix.$from0_list" > "$cfg/from0-fix.$from0_fail.out" 2> "$cfg/from0-fix.err" || status=$?
		touch "$cfg/from0-fix.$from0_fail.count"
		# In-use rules for the scratch and output files differ between runs; compare the fixture rules.
		FIX_PREFIX="x \"$from0_fix/" LC_ALL=C gawk '$0 == "x \"/tmp\"" || index($0, ENVIRON["FIX_PREFIX"]) == 1' \
			"$cfg/from0-fix.$from0_fail.out" > "$cfg/from0-fix.$from0_fail.rules" || status=$?
		if [ "$status" -ne 0 ] || [ -s "$cfg/from0-fix.err" ]; then
			echo "FAIL: --print-rules should accept the $from0_list --exclude-from0 fixture with realpath failing $from0_fail (got $status)"
			fail=1
		fi
	done
	case "$from0_list" in
		main)
			from0_rules="$from0_fix/real/x $from0_fix/real/y $from0_fix/real2 $from0_fix/link $from0_fix/real3"
			from0_rules="$from0_rules $from0_fix/z $from0_fix/nl\\x0adir $from0_fix/nl\\x0adir2/f $from0_fix/a\\x09b"
			;;
		*) from0_rules=/tmp ;;
	esac
	for from0_rule in $from0_rules; do
		grep -Fxq "x \"$from0_rule\"" "$cfg/from0-fix.none.rules" || {
			echo "FAIL: batched --exclude-from0 canonicalization should print an x rule for $from0_rule"
			fail=1
		}
	done
	if ! cmp -s "$cfg/from0-fix.none.rules" "$cfg/from0-fix.batch.rules" ||
		[ "$(grep -cx realpath "$cfg/from0-fix.batch.count")" -le "$(grep -cx realpath "$cfg/from0-fix.none.count")" ]; then
		echo "FAIL: batched --exclude-from0 canonicalization of the $from0_list fixture should match the per-record fallback"
		fail=1
	fi
	rm -f "$cfg/from0-fix.none.count" "$cfg/from0-fix.batch.count"
done
status=0
from0_err=$(PATH="$count_bin:$PATH" COUNT_SHIM_FAIL=all TMPCLEANER_CONF=$cfg/from0-fix.conf \
	sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/from0-fix.main" 2>&1 >/dev/null) || status=$?
if [ "$status" -ne 1 ] || [ "$from0_err" != "tmpcleaner: cannot canonicalize --exclude-from0: $from0_fix/link/x" ]; then
	echo "FAIL: a failing realpath should still name the first --exclude-from0 record (got $status: $from0_err)"
	fail=1
fi
printf '%s\0' "$from0_fix/link/x" /etc "$from0_fix/a	b" > "$cfg/from0-fix.outside"
status=0
from0_err=$(TMPCLEANER_CONF=$cfg/from0-fix.conf \
	sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/from0-fix.outside" 2>&1 >/dev/null) || status=$?
if [ "$status" -ne 1 ] || [ "$from0_err" != 'tmpcleaner: --exclude-from0 must be under /tmp: /etc' ]; then
	echo "FAIL: batched --exclude-from0 should name the first record outside /tmp (got $status: $from0_err)"
	fail=1
fi
rm -rf "$from0_fix"
rm -f "$cfg/from0-fix.conf" "$cfg/from0-fix.main" "$cfg/from0-fix.root" "$cfg/from0-fix.outside" "$cfg/from0-fix.err" \
	"$cfg/from0-fix.none.out" "$cfg/from0-fix.batch.out" "$cfg/from0-fix.none.rules" "$cfg/from0-fix.batch.rules"
rm -rf "$count_bin"
status=0
printf '%s\0' "$batch/partial" "$batch/gone" "$batch/gone-sibling" "$batch/partial/old" "$batch/partial" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'kept\0%s\0removed\0%s\0kept\0%s\0removed\0%s\0kept\0%s\0' \
	"$batch/partial" "$batch/gone" "$batch/gone-sibling" "$batch/partial/old" "$batch/partial" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 should keep partially removable directories and distinguish sibling prefixes"
	fail=1
fi
rm -rf "$batch"
rm -f "$cfg/check0.paths" "$cfg/check0-small.awk" "$cfg/check0-large.awk"
check0_perf=$(mktemp -d "$dir/check0-perf.XXXXXX")
mkdir -p "$check0_perf/d1" "$check0_perf/d2" "$check0_perf/nldir" "$check0_perf/crdir"
touch "$check0_perf/d1/f1" "$check0_perf/d1/f2" "$check0_perf/d1/f3" "$check0_perf/d2/f1"
old "$check0_perf/d1/f1" "$check0_perf/d1/f2" "$check0_perf/d1/f3" "$check0_perf/d1" \
	"$check0_perf/d2/f1" "$check0_perf/d2"
touch "$check0_perf/nldir/$(printf 'bad\nname')" "$check0_perf/crdir/$(printf 'bad\rname')"
status=0
printf '%s\0' "$check0_perf/d1" "$check0_perf/d1/f1" "$check0_perf/d1/f2" "$check0_perf/d1/f3" \
	"$check0_perf/d2" "$check0_perf/d2/f1" |
	shim env FIND_SHIM_CHECK_LOG="$cfg/find.log" REALPATH_SHIM_LOG="$cfg/rp.log" \
		CLEAN_SHIM_POST_UNLINK="$check0_perf/d2/f1" TMPCLEANER_CONF=$conf \
		sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0removed\0%s\0removed\0%s\0removed\0%s\0removed\0%s\0removed\0%s\0' \
	"$check0_perf/d1" "$check0_perf/d1/f1" "$check0_perf/d1/f2" "$check0_perf/d1/f3" \
	"$check0_perf/d2" "$check0_perf/d2/f1" > "$cfg/check0.expected"
if [ "$status" -ne 0 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ] ||
	[ "$(wc -l < "$cfg/find.log")" -ne 2 ] || [ "$(wc -l < "$cfg/rp.log")" -ne 4 ]; then
	echo "FAIL: --check0 must resolve paths once, walk each directory once, and tolerate post-preview unlinks"
	fail=1
fi
status=0
check_out=$(shim env FIND_SHIM_CHECK_LOG="$cfg/find1.log" TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --check "$check0_perf/d1" 2> "$cfg/check0.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $check0_perf/d1" ] ||
	[ -s "$cfg/check0.err" ] || [ "$(wc -l < "$cfg/find1.log")" -ne 1 ]; then
	echo "FAIL: --check must judge a directory with one find walk"
	fail=1
fi
for bad_entry_dir in "$check0_perf/nldir" "$check0_perf/crdir"; do
	status=0
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$bad_entry_dir" \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		! grep -Fq 'cannot judge a directory holding names with newlines or carriage returns' "$cfg/check0.err"; then
		echo "FAIL: --check must reject directories holding control newline/CR filenames ($bad_entry_dir)"
		fail=1
	fi
	status=0
	printf '%s\0' "$bad_entry_dir" | TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		! grep -Fxq "tmpcleaner: --check0 cannot judge a directory holding names with newlines or carriage returns: $bad_entry_dir" "$cfg/check0.err"; then
		echo "FAIL: --check0 must reject directories holding control newline/CR filenames ($bad_entry_dir)"
		fail=1
	fi
done
rm -rf "$check0_perf" "$cfg/find.log" "$cfg/find1.log" "$cfg/rp.log"
for bad_check0 in "$dir/missing" relative "$newline"; do
	status=0
	printf '%s\0' "$dir/old.txt" "$bad_check0" |
		TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	case "$bad_check0" in
		"$dir/missing") expected_err="path does not exist: $bad_check0" ;;
		relative) expected_err="requires an absolute path under /tmp: $bad_check0" ;;
		*) expected_err="cannot match a path that contains a newline or carriage return: $dir/new?line" ;;
	esac
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		! grep -Fxq "tmpcleaner: --check0 $expected_err" "$cfg/check0.err"; then
		echo "FAIL: --check0 should exit 2 with empty stdout and name invalid path ($bad_check0)"
		fail=1
	fi
done
mkdir -p "$dir/locked/sub"
touch "$dir/locked/f" "$dir/locked/sub/f"
chmod 000 "$dir/locked"
if [ "$(id -u)" -ne 0 ]; then
	status=0
	check_err=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/locked/sub/f" 2>&1) || status=$?
	if [ "$status" -ne 2 ] || ! printf '%s\n' "$check_err" | grep -Fq -- "--check cannot read $dir/locked/sub/f"; then
		echo "FAIL: --check under a non-searchable directory should report it as unreadable"
		fail=1
	fi
	status=0
	check_err=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/locked/f" 2>&1) || status=$?
	if [ "$status" -ne 2 ] || ! printf '%s\n' "$check_err" | grep -Fq -- "--check cannot read $dir/locked/f"; then
		echo "FAIL: --check directly under a non-searchable directory should report it as unreadable"
		fail=1
	fi
	status=0
	printf '%s\0' "$dir/locked/sub/f" | TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		[ "$(cat "$cfg/check0.err")" != "tmpcleaner: --check0 cannot read $dir/locked/sub/f" ]; then
		echo "FAIL: --check0 under a non-searchable directory should name its own mode in the unreadable diagnostic"
		fail=1
	fi
	# A searchable but unreadable ancestor lets the path resolve; the entry walk then refuses it.
	chmod 311 "$dir/locked"
	status=0
	printf '%s\0' "$dir/locked/sub/f" | TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		! grep -Fxq "tmpcleaner: --check0 cannot read $dir/locked/sub/f" "$cfg/check0.err" ||
		grep -Fq 'tmpcleaner: --check ' "$cfg/check0.err"; then
		echo "FAIL: --check0 below an unreadable ancestor should name its own mode in the unreadable diagnostic"
		fail=1
	fi
fi
chmod 700 "$dir/locked"
rm -rf "$dir/locked"
touch "$dir/plain.txt"
status=0
check_err=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/plain.txt/x" 2>&1) || status=$?
if [ "$status" -ne 2 ] || ! printf '%s\n' "$check_err" | grep -Fq -- "--check path does not exist: $dir/plain.txt/x"; then
	echo "FAIL: --check through a regular file should report the path as missing"
	fail=1
fi
status=0
check_err=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/plain.txt/a/b" 2>&1) || status=$?
if [ "$status" -ne 2 ] || ! printf '%s\n' "$check_err" | grep -Fq -- "--check path does not exist: $dir/plain.txt/a/b"; then
	echo "FAIL: --check through a nested path under a regular file should report the path as missing"
	fail=1
fi
rm -f "$dir/plain.txt"
status=0
printf '' | TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
	[ "$(cat "$cfg/check0.err")" != 'tmpcleaner: --check0 requires at least one path on stdin' ]; then
	echo "FAIL: --check0 should exit 2 with empty stdout on empty stdin"
	fail=1
fi
status=0
AWK_SHIM_MARKER=$cfg/check0-dir.awk TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 < /tmp \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] || [ -e "$cfg/check0-dir.awk" ] ||
	[ "$(cat "$cfg/check0.err")" != 'tmpcleaner: --check0 cannot read stdin' ]; then
	echo "FAIL: --check0 should exit 2 with empty stdout on directory stdin without invoking gawk"
	fail=1
fi
rm -f "$cfg/check0-dir.awk"
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 0>/dev/null \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
	[ "$(cat "$cfg/check0.err")" != 'tmpcleaner: --check0 cannot read stdin' ]; then
	echo "FAIL: --check0 should exit 2 with empty stdout on unreadable stdin"
	fail=1
fi
status=0
printf '%s/unterminated' "$dir" | TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
	[ "$(cat "$cfg/check0.err")" != 'tmpcleaner: --check0 stdin ends with an unterminated record' ]; then
	echo "FAIL: --check0 should exit 2 with empty stdout on unterminated non-empty stdin"
	fail=1
fi
# --check0 must verify record terminators itself without trusting a tail/od pipeline.
mkdir "$cfg/check0-unterm"
for check0_case in direct tail-failure od-failure; do
	check0_bin=$cfg/check0-unterm/$check0_case
	mkdir "$check0_bin"
	check0_path=$PATH
	if [ "$check0_case" != direct ]; then
		case "$check0_case" in
			tail-failure) shim_output='\0'; shim_status=1 ;;
			od-failure) shim_output=' 00\n'; shim_status=1 ;;
		esac
		check0_shim=$check0_bin/${check0_case%%-*}
		cat > "$check0_shim" <<SHIM
#!/bin/sh
: > "\$CHECK0_SHIM_MARKER"
printf '$shim_output'
exit $shim_status
SHIM
		chmod +x "$check0_shim"
		check0_path=$check0_bin:$PATH
	fi
	status=0
	printf '%s\0%s' "$dir/old.txt" "$dir/new.txt" |
		PATH="$check0_path" CHECK0_SHIM_MARKER="$check0_bin/tool.called" CLEAN_SHIM_MARKER="$check0_bin/clean.called" \
		TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		[ "$(cat "$cfg/check0.err")" != 'tmpcleaner: --check0 stdin ends with an unterminated record' ] ||
		[ -e "$check0_bin/tool.called" ] || [ -e "$check0_bin/clean.called" ]; then
		echo "FAIL: --check0 ($check0_case) must reject an unterminated final path with empty stdout before preview"
		fail=1
	fi
done
rm -rf "$cfg/check0-unterm"
check0_bytes=$(mktemp -d "$dir/check0-bytes.XXXXXX")
check0_bs="$check0_bytes/back\\slash\\"
check0_space="$check0_bytes/ lead space "
check0_tab="$check0_bytes/t${tab}b"
check0_ctrl=$(printf '%s/c\001\177\377x' "$check0_bytes")
check0_fresh="$check0_bytes/fresh"
touch "$check0_bs" "$check0_space" "$check0_tab" "$check0_ctrl" "$check0_fresh"
old "$check0_bs" "$check0_space" "$check0_tab" "$check0_ctrl"
status=0
printf '%s\0' "$check0_bs" "$check0_fresh" "$check0_space" "$check0_tab" "$check0_ctrl" "$check0_bs" "$check0_fresh" |
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0kept\0%s\0removed\0%s\0removed\0%s\0removed\0%s\0removed\0%s\0kept\0%s\0' \
	"$check0_bs" "$check0_fresh" "$check0_space" "$check0_tab" "$check0_ctrl" "$check0_bs" "$check0_fresh" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo 'FAIL: --check0 should preserve input order, duplicate paths, and exact path bytes'
	fail=1
fi
rm -rf "$check0_bytes"
status=0
printf '%s/missing-\rpath\0' "$dir" | TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
	[ "$(cat "$cfg/check0.err")" != "tmpcleaner: --check0 cannot match a path that contains a newline or carriage return: $dir/missing-?path" ]; then
	echo "FAIL: --check0 should reject nonexistent paths containing carriage return with CR diagnostic"
	fail=1
fi
ctrl_missing=$(printf '%s/missing-\033]0;pwned\007\177x' "$dir")
for ctrl_mode in check0 check; do
	ctrl_missing_expected="tmpcleaner: --$ctrl_mode path does not exist: $dir/missing-?]0;pwned??x"
	status=0
	if [ "$ctrl_mode" = check0 ]; then
		printf '%s\0' "$ctrl_missing" |
			TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check0 \
			> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	else
		TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$ctrl_missing" \
			> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	fi
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		[ "$(cat "$cfg/check0.err")" != "$ctrl_missing_expected" ] ||
		[ -n "$(tr -d '\n' < "$cfg/check0.err" | LC_ALL=C tr -dc '\001-\037\177')" ]; then
		echo "FAIL: --$ctrl_mode should mask control bytes in error messages"
		fail=1
	fi
done
# Diagnostics that echo an argument, a file name or a variable value mask control bytes too.
mask_esc=$(printf '\033')
mask_from0=$cfg/from0-${mask_esc}[2J
printf '/tmp/x' > "$mask_from0"
for mask_case in arg from0-missing from0-unterminated conf age; do
	mask_conf=$conf mask_age=8h
	case "$mask_case" in
		arg)
			set -- "--bogus-${mask_esc}[2J"
			mask_expected='unsupported argument: --bogus-?[2J' ;;
		from0-missing)
			set -- "--exclude-from0=$cfg/missing-${mask_esc}[2J"
			mask_expected="--exclude-from0 requires a readable regular file: $cfg/missing-?[2J" ;;
		from0-unterminated)
			set -- "--exclude-from0=$mask_from0"
			mask_expected="--exclude-from0 file ends with an unterminated record: $cfg/from0-?[2J" ;;
		conf)
			set --
			mask_conf=$cfg/missing-${mask_esc}[2J.conf
			mask_expected="cannot read $cfg/missing-?[2J.conf" ;;
		age)
			set --
			mask_age=1h${mask_esc}[2J
			mask_expected='invalid TMPCLEANER_AGE: 1h?[2J' ;;
	esac
	status=0
	TMPCLEANER_AGE=$mask_age TMPCLEANER_CONF=$mask_conf sh "$here/tmpcleaner" --check "$dir" "$@" \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] ||
		[ "$(cat "$cfg/check0.err")" != "tmpcleaner: $mask_expected" ]; then
		echo "FAIL: --check should mask control bytes in the $mask_case diagnostic"
		fail=1
	fi
done
rm -f "$mask_from0"
# A failed escape step must stop the run instead of dropping every protection.
printf 'x\n' > "$dir/escapefail.txt"
old "$dir/escapefail.txt"
for escapefail_mode in rules real; do
	case "$escapefail_mode" in
		rules) set -- --print-rules ;;
		real) set -- ;;
	esac
	status=0
	AWK_SHIM_ESCAPE_FAIL=1 TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" "--exclude-prefix=$dir/escapefail.txt" \
		> "$cfg/escapefail.out" 2> "$cfg/escapefail.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/escapefail.out" ] || [ ! -e "$dir/escapefail.txt" ] ||
		! grep -Fq 'nothing was removed' "$cfg/escapefail.err"; then
		echo "FAIL: a failed exclusion escape must stop $escapefail_mode before cleaning"
		fail=1
	fi
done
status=0
AWK_SHIM_ESCAPE_FAIL=suggest TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --suggest-exclusions \
	> "$cfg/escapefail.out" 2> "$cfg/escapefail.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/escapefail.out" ] || [ ! -e "$dir/escapefail.txt" ] ||
	! grep -Fq 'cannot generate exclusion suggestions' "$cfg/escapefail.err"; then
	echo 'FAIL: a failed exclusion escape must stop --suggest-exclusions cleanly'
	fail=1
fi
status=0
MKTEMP_SHIM_FAIL=full-suggest-out TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --suggest-exclusions \
	> "$cfg/escapefail.out" 2> "$cfg/escapefail.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/escapefail.out" ] || [ ! -e "$dir/escapefail.txt" ] ||
	! grep -Fxq 'tmpcleaner: cannot generate exclusion suggestions' "$cfg/escapefail.err"; then
	echo 'FAIL: a failed staged output write must stop --suggest-exclusions with empty stdout'
	fail=1
fi
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --suggest-exclusions \
	> /dev/full 2> "$cfg/escapefail.err" || status=$?
if [ "$status" -ne 1 ] || [ ! -e "$dir/escapefail.txt" ] ||
	! grep -Fxq 'tmpcleaner: cannot generate exclusion suggestions' "$cfg/escapefail.err"; then
	echo 'FAIL: a failed stdout write must stop --suggest-exclusions cleanly'
	fail=1
fi
# A preview that cannot be saved to scratch must stop with the scratch diagnostic.
status=0
MKTEMP_SHIM_FAIL=full-preview TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --suggest-exclusions \
	> "$cfg/escapefail.out" 2> "$cfg/escapefail.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/escapefail.out" ] || [ ! -e "$dir/escapefail.txt" ] ||
	[ "$(grep -Fxc 'tmpcleaner: cannot write the --suggest-exclusions scratch file' "$cfg/escapefail.err")" != 1 ]; then
	echo 'FAIL: a failed preview scratch write must stop --suggest-exclusions with the scratch diagnostic'
	fail=1
fi
rm -f "$dir/escapefail.txt" "$cfg/escapefail.out" "$cfg/escapefail.err"
# Protection-layer NUL loaders and rule readers must fail closed on directories and unterminated records.
prot_root=$(mktemp -d "$dir/prot-loader.XXXXXX")
printf 'd "%s" - - - amM:12h\n' "$prot_root" > "$cfg/prot.conf"
printf 'keep me\n' > "$prot_root/old.txt"
old "$prot_root/old.txt"
printf '%s' "$prot_root/fake-mnt" > "$cfg/prot-mounts-trunc"
printf '%s' "$prot_root/excl" > "$cfg/prot-excludes-trunc"
printf '%s\0%s' "$prot_root/excl" "$prot_root/other" > "$cfg/prot-sorted-trunc"
printf '%s\0%s' "$prot_root/lnk" '/tmp' > "$cfg/prot-symlinks-trunc"
printf '%s' "$prot_root" > "$cfg/prot-include-trunc"
for prot_case in \
	mount-pattern-dir mount-pattern-trunc \
	x-excludes-dir x-excludes-trunc x-sorted-dir x-sorted-trunc \
	filter-protected-dir filter-protected-trunc \
	filter-mounts-dir filter-mounts-trunc \
	filter-symlinks-dir filter-symlinks-trunc \
	filter-include-dir filter-include-trunc \
	filter-rules-raw-dir filter-excl-dir \
	keep-probe-rules-raw-dir keep-probe-excl-dir; do
	for prot_mode in real rules check dry; do
		case "$prot_case:$prot_mode" in
			filter-include-*:rules|filter-include-*:check) continue ;;
			filter-include-*:*) ;;
			*:dry) continue ;;
		esac
		case "$prot_case" in
			mount-pattern-dir) set -- "AWK_SHIM_MOUNT_PATTERN=$cfg" ;;
			mount-pattern-trunc) set -- "AWK_SHIM_MOUNT_PATTERN=$cfg/prot-mounts-trunc" ;;
			x-excludes-dir) set -- "AWK_SHIM_X_EXCLUDES=$cfg" ;;
			x-excludes-trunc) set -- "AWK_SHIM_X_EXCLUDES=$cfg/prot-excludes-trunc" ;;
			x-sorted-dir) set -- "AWK_SHIM_X_SORTED=$cfg" ;;
			x-sorted-trunc) set -- "AWK_SHIM_X_SORTED=$cfg/prot-sorted-trunc" ;;
			filter-protected-dir) set -- "AWK_SHIM_PROTECTED=$cfg" ;;
			filter-protected-trunc) set -- "AWK_SHIM_PROTECTED=$cfg/prot-sorted-trunc" ;;
			filter-mounts-dir) set -- "AWK_SHIM_FILTER_MOUNTS=$cfg" ;;
			filter-mounts-trunc) set -- "AWK_SHIM_FILTER_MOUNTS=$cfg/prot-mounts-trunc" ;;
			filter-symlinks-dir) set -- "AWK_SHIM_SYMLINKS=$cfg" ;;
			filter-symlinks-trunc) set -- "AWK_SHIM_SYMLINKS=$cfg/prot-symlinks-trunc" ;;
			filter-include-dir) set -- "AWK_SHIM_INCLUDE_PREFIXES=$cfg" ;;
			filter-include-trunc) set -- "AWK_SHIM_INCLUDE_PREFIXES=$cfg/prot-include-trunc" ;;
			filter-rules-raw-dir) set -- "AWK_SHIM_RULES_RAW=$cfg" ;;
			filter-excl-dir) set -- "AWK_SHIM_EXCL=$cfg" ;;
			keep-probe-rules-raw-dir) set -- "AWK_SHIM_KEEP_PROBE_RULES_RAW=$cfg" ;;
			keep-probe-excl-dir) set -- "AWK_SHIM_KEEP_PROBE_EXCL=$cfg" ;;
		esac
		rm -rf "$cfg/prot.clean" "$cfg/prot.out" "$cfg/prot.err" "$cfg/failure.prom" "$cfg/failure.lck"
		status=0
		case "$prot_mode:$prot_case" in
			real:filter-include-*)
				printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
				env "$@" CLEAN_SHIM_MARKER=$cfg/prot.clean TMPCLEANER_METRICS=$cfg/failure.prom TMPCLEANER_CONF=$cfg/prot.conf \
					sh "$here/tmpcleaner" "--prefix=$prot_root" > "$cfg/prot.out" 2> "$cfg/prot.err" || status=$? ;;
			dry:filter-include-*)
				env "$@" CLEAN_SHIM_MARKER=$cfg/prot.clean TMPCLEANER_CONF=$cfg/prot.conf \
					sh "$here/tmpcleaner" --dry-run "--prefix=$prot_root" > "$cfg/prot.out" 2> "$cfg/prot.err" || status=$? ;;
			real:*)
				printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
				env "$@" CLEAN_SHIM_MARKER=$cfg/prot.clean TMPCLEANER_METRICS=$cfg/failure.prom TMPCLEANER_CONF=$cfg/prot.conf \
					sh "$here/tmpcleaner" > "$cfg/prot.out" 2> "$cfg/prot.err" || status=$? ;;
			rules:*)
				env "$@" CLEAN_SHIM_MARKER=$cfg/prot.clean TMPCLEANER_CONF=$cfg/prot.conf \
					sh "$here/tmpcleaner" --print-rules > "$cfg/prot.out" 2> "$cfg/prot.err" || status=$? ;;
			check:*)
				env "$@" CLEAN_SHIM_MARKER=$cfg/prot.clean TMPCLEANER_CONF=$cfg/prot.conf \
					sh "$here/tmpcleaner" --check "$prot_root/old.txt" > "$cfg/prot.out" 2> "$cfg/prot.err" || status=$? ;;
		esac
		prot_expected=1
		[ "$prot_mode" != check ] || prot_expected=2
		if [ "$status" -ne "$prot_expected" ] || [ -s "$cfg/prot.out" ] || [ -e "$cfg/prot.clean" ] || [ ! -f "$prot_root/old.txt" ] ||
			! grep -Fq 'nothing was removed' "$cfg/prot.err" ||
			{ [ "$prot_mode" = real ] && ! { failure_metrics_ok && grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/failure.prom"; }; }; then
			echo "FAIL: protection loader must fail closed without emitting rules or cleaning ($prot_case, $prot_mode)"
			fail=1
		fi
		if [ ! -f "$prot_root/old.txt" ]; then
			printf 'keep me\n' > "$prot_root/old.txt"
			old "$prot_root/old.txt"
		fi
	done
done
rm -rf "$prot_root" "$cfg/prot.conf" "$cfg/prot.clean" "$cfg/prot.out" "$cfg/prot.err" \
	"$cfg/prot-mounts-trunc" "$cfg/prot-excludes-trunc" "$cfg/prot-sorted-trunc" \
	"$cfg/prot-symlinks-trunc" "$cfg/prot-include-trunc" "$cfg/failure.prom" "$cfg/failure.lck"
# Exclusion formatting must emit escaped x rules directly in awk without invoking sed or tr.
escape_root=$(mktemp -d "$dir/escape-direct.XXXXXX")
escape_tools=$cfg/escape-tools
mkdir "$escape_tools"
for escape_tool in sed tr; do
	cat > "$escape_tools/$escape_tool" <<'SHIM'
#!/bin/sh
: > "$ESCAPE_SHIM_MARKER"
exit 1
SHIM
	chmod +x "$escape_tools/$escape_tool"
done
escape_byte=$(printf '\377')
escape_ctrl=$(printf '\001\t\n\r\177\377')
escape_sug_ctrl=$(printf '\001\t\177\377')
escape_held="$escape_root/g[a]*?\"\\p%c$escape_ctrl"
escape_close="$escape_root/close]only"
escape_decoy="$escape_root/ga"
escape_sug="$escape_root/s[a]*?\"\\p%c$escape_sug_ctrl"
escape_part=$(printf '%0200d' 0 | sed 's/00/%]/g')
escape_overlong_tree=$escape_root/deep
escape_level=0
while [ "$escape_level" -lt 14 ]; do
	escape_overlong_tree=$escape_overlong_tree/$escape_part
	escape_level=$((escape_level + 1))
done
escape_overlong_parent=$escape_overlong_tree/line${nl}break
escape_overlong_child="$escape_overlong_parent/held*"
mkdir -p "$escape_overlong_child"
touch "$escape_held" "$escape_close" "$escape_decoy" "$escape_sug" \
	"$escape_overlong_child/keep" "$escape_overlong_tree/old"
old "$escape_held" "$escape_close" "$escape_decoy" "$escape_sug" \
	"$escape_overlong_child/keep" "$escape_overlong_tree/old" "$escape_overlong_child" "$escape_overlong_parent"
printf 'd "%s" - - - amM:12h\n' "$escape_root" > "$cfg/escape-direct.conf"
escape_held_rule='x "'"$escape_root"'/g\\[a\\]\\*\\?\"\\\\p%%c\x01\x09\x0a\x0d\x7f'"$escape_byte"'"'
escape_close_rule="x \"$escape_close\""
escape_sug_rule='x "'"$escape_root"'/s\\[a\\]\\*\\?\"\\\\p%%c\x01\x09\x7f'"$escape_byte"'"'
escape_overlong_rule='x "'"$(printf '%s' "$escape_overlong_tree" | sed 's/%/%%/g')"'/line\x0abreak"'
escape_overlong_warn="tmpcleaner: exclusion exceeds the tmpfiles path limit, using ancestor $escape_overlong_tree/line?break"
status=0
PATH="$escape_tools:$PATH" ESCAPE_SHIM_MARKER=$escape_tools/called CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$escape_root \
	TMPCLEANER_CONF=$cfg/escape-direct.conf sh "$here/tmpcleaner" --print-rules \
	3< "$escape_held" 4< "$escape_close" 5< "$escape_overlong_child/keep" \
	> "$cfg/escape-direct.out" 2> "$cfg/escape-direct.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$escape_tools/called" ] ||
	! LC_ALL=C grep -Fxq -- "$escape_held_rule" "$cfg/escape-direct.out" ||
	! LC_ALL=C grep -Fxq -- "$escape_close_rule" "$cfg/escape-direct.out" ||
	! LC_ALL=C grep -Fxq -- "$escape_overlong_rule" "$cfg/escape-direct.out" ||
	! LC_ALL=C grep -Fxq -- "$escape_overlong_warn" "$cfg/escape-direct.err"; then
	echo 'FAIL: --print-rules must format glob, quote, backslash, percent, control-byte, and overlong exclusions directly without sed or tr'
	fail=1
fi
status=0
PATH="$escape_tools:$PATH" ESCAPE_SHIM_MARKER=$escape_tools/called CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$escape_root \
	TMPCLEANER_CONF=$cfg/escape-direct.conf sh "$here/tmpcleaner" --suggest-exclusions \
	3< "$escape_held" 4< "$escape_close" 5< "$escape_overlong_child/keep" \
	> "$cfg/escape-direct.out" 2> "$cfg/escape-direct.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$escape_tools/called" ] ||
	! LC_ALL=C grep -Fxq -- "$escape_sug_rule" "$cfg/escape-direct.out" ||
	LC_ALL=C grep -Fq -- "$escape_held_rule" "$cfg/escape-direct.out"; then
	echo 'FAIL: --suggest-exclusions must format escaped x rules directly without sed or tr'
	fail=1
fi
status=0
PATH="$escape_tools:$PATH" ESCAPE_SHIM_MARKER=$escape_tools/called CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$escape_root \
	TMPCLEANER_CONF=$cfg/escape-direct.conf sh "$here/tmpcleaner" \
	3< "$escape_held" 4< "$escape_close" 5< "$escape_overlong_child/keep" \
	> "$cfg/escape-direct.out" 2> "$cfg/escape-direct.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$escape_tools/called" ] ||
	[ ! -f "$escape_held" ] || [ ! -f "$escape_close" ] || [ ! -f "$escape_overlong_child/keep" ] ||
	[ -e "$escape_decoy" ] || [ -e "$escape_sug" ] || [ -e "$escape_overlong_tree/old" ]; then
	echo 'FAIL: cleanup must protect escaped and overlong exclusions directly without sed or tr'
	fail=1
fi
rm -rf "$escape_root" "$escape_tools" "$cfg/escape-direct.conf" "$cfg/escape-direct.out" "$cfg/escape-direct.err"
# tmpcleaner, staged make install, tests/check-package.sh, and
# tests/test-mutations.sh rely on GNU awk behavior and must invoke gawk
# explicitly even when awk on PATH is not GNU awk, including inside the
# generated atime_walk helper.
gawk_root=$(mktemp -d "$dir/gawk-explicit.XXXXXX")
gawk_tools=$cfg/gawk-tools
mkdir "$gawk_tools"
cat > "$gawk_tools/awk" <<'SHIM'
#!/bin/sh
marker=${GAWK_ONLY_MARKER:-}
[ -n "$marker" ] || marker=${0%/awk}/called
: > "$marker"
echo 'non-GNU awk should not be invoked' >&2
exit 1
SHIM
chmod +x "$gawk_tools/awk"
printf '%s 1 0:1 / /tmp rw,nodiratime - tmpfs tmpfs rw\n' "$atime_mnt_id" > "$cfg/gawk-explicit.nodiratime"
printf 'd "%s" - - - amAM:12h\n' "$gawk_root" > "$cfg/gawk-explicit.conf"
touch "$gawk_root/old.txt" "$gawk_root/fresh.txt" "$gawk_root/held.txt" "$gawk_root/from0.txt"
old "$gawk_root/old.txt" "$gawk_root/held.txt" "$gawk_root/from0.txt"
printf '%s\0' "$gawk_root/from0.txt" > "$cfg/gawk-explicit.from0"
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called AWK_SHIM_MARKER=$cfg/gawk-explicit.gawk \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" --print-rules "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ ! -s "$cfg/gawk-explicit.gawk" ] ||
	[ -s "$cfg/gawk-explicit.err" ] ||
	! grep -Fxq "d \"$gawk_root\" - - - amAM:12h" "$cfg/gawk-explicit.out" ||
	! grep -Fxq "x \"$gawk_root/held.txt\"" "$cfg/gawk-explicit.out" ||
	! grep -Fxq "x \"$gawk_root/from0.txt\"" "$cfg/gawk-explicit.out"; then
	echo 'FAIL: --print-rules must invoke gawk explicitly (including in atime_walk) when awk on PATH fails'
	fail=1
fi
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" --check "$gawk_root/old.txt" "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ -s "$cfg/gawk-explicit.err" ] ||
	[ "$(cat "$cfg/gawk-explicit.out")" != "would be removed: $gawk_root/old.txt" ]; then
	echo 'FAIL: --check must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
status=0
printf '%s\0%s\0' "$gawk_root/old.txt" "$gawk_root/held.txt" |
	PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" --check0 "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
printf 'removed\0%s\0kept\0%s\0' "$gawk_root/old.txt" "$gawk_root/held.txt" > "$cfg/gawk-explicit.expected"
if [ "$status" -ne 1 ] || [ -e "$gawk_tools/called" ] || [ -s "$cfg/gawk-explicit.err" ] ||
	! cmp -s "$cfg/gawk-explicit.expected" "$cfg/gawk-explicit.out"; then
	echo 'FAIL: --check0 must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" --suggest-exclusions "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ -s "$cfg/gawk-explicit.err" ] ||
	! grep -Fxq "x \"$gawk_root/old.txt\"" "$cfg/gawk-explicit.out"; then
	echo 'FAIL: --suggest-exclusions must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" --print-removable0 "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
printf '%s\0' "$gawk_root/old.txt" > "$cfg/gawk-explicit.expected"
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ ! -f "$gawk_root/old.txt" ] ||
	! cmp -s "$cfg/gawk-explicit.expected" "$cfg/gawk-explicit.out"; then
	echo 'FAIL: --print-removable0 must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" --dry-run "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ ! -f "$gawk_root/old.txt" ] ||
	! grep -Fq 'tmpcleaner: would remove 1 files and 0 directories' "$cfg/gawk-explicit.err"; then
	echo 'FAIL: --dry-run must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called \
	MOUNTINFO_SHIM_FILE=$cfg/gawk-explicit.nodiratime TMPFILES_SHIM_VERSION='systemd 261' \
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$gawk_root \
	TMPCLEANER_MARKER_AGE=24h TMPCLEANER_MAX_SCAN_AGE=60 TMPCLEANER_LIST=1 \
	TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/gawk-explicit.prom \
	TMPCLEANER_CONF=$cfg/gawk-explicit.conf \
	sh "$here/tmpcleaner" "--exclude-from0=$cfg/gawk-explicit.from0" \
	3< "$gawk_root/held.txt" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] ||
	[ -e "$gawk_root/old.txt" ] || [ ! -f "$gawk_root/fresh.txt" ] ||
	[ ! -f "$gawk_root/held.txt" ] || [ ! -f "$gawk_root/from0.txt" ] ||
	! grep -Fxq 'tmpcleaner_removed_files 1' "$cfg/gawk-explicit.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/gawk-explicit.prom"; then
	echo 'FAIL: cleanup must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
gawk_stage=$cfg/gawk-stage
rm -f "$gawk_tools/called"
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called AWK_SHIM_MARKER=$cfg/gawk-explicit.make \
	make -s -C "$here" install DESTDIR="$gawk_stage" PREFIX=/usr \
	CONFDIR='/opt/gawk 50%conf' UNITDIR=/units \
	> "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ ! -s "$cfg/gawk-explicit.make" ] ||
	[ -s "$cfg/gawk-explicit.err" ] ||
	[ ! -x "$gawk_stage/usr/bin/tmpcleaner" ] ||
	[ ! -f "$gawk_stage/units/tmpcleaner.service" ] ||
	! grep -Fxq 'ExecStart="/usr/bin/tmpcleaner"' "$gawk_stage/units/tmpcleaner.service" ||
	! grep -Fxq 'Environment="TMPCLEANER_CONF=/opt/gawk 50%%conf/tmpcleaner.conf"' "$gawk_stage/units/tmpcleaner.service" ||
	[ ! -f "$gawk_stage/units/tmpcleaner.timer" ] ||
	[ ! -f "$gawk_stage/opt/gawk 50%conf/tmpcleaner.conf" ]; then
	echo 'FAIL: staged make install must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
rm -f "$gawk_tools/called"
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called AWK_SHIM_MARKER=$cfg/gawk-explicit.pkg \
	sh "$here/tests/check-package.sh" > "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ ! -s "$cfg/gawk-explicit.pkg" ] ||
	[ -s "$cfg/gawk-explicit.err" ] || [ "$(cat "$cfg/gawk-explicit.out")" != PASS ]; then
	echo 'FAIL: tests/check-package.sh must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
gawk_mut=$cfg/gawk-mut
mkdir -p "$gawk_mut/tests"
cp -- "$here/tests/test-mutations.sh" "$gawk_mut/tests/test-mutations.sh"
cat > "$gawk_mut/tmpcleaner" <<'MUTSRC'
x_rule_paths rule '\n' "$2" > "$3" || return 1
MUTSRC
cat > "$gawk_mut/tests/test.sh" <<'MUTTEST'
#!/bin/sh
set -eu
if [ "${TMPCLEANER_MUTATING:-0}" = 1 ]; then
	if grep -Fxq 'x_rule_paths rule '\''\n'\'' "$2" > "$3" || :' tmpcleaner; then
		echo 'FAIL: a failed exclusion escape must stop'
		exit 1
	fi
	exit 0
fi
grep -Fxq 'x_rule_paths rule '\''\n'\'' "$2" > "$3" || return 1' tmpcleaner
MUTTEST
cat > "$gawk_tools/git" <<'SHIM'
#!/bin/sh
[ "$*" = 'ls-files -z' ] || exit 2
printf 'tmpcleaner\0tests/test.sh\0'
SHIM
chmod +x "$gawk_tools/git"
rm -f "$gawk_tools/called"
status=0
PATH="$gawk_tools:$PATH" GAWK_ONLY_MARKER=$gawk_tools/called AWK_SHIM_MARKER=$cfg/gawk-explicit.mut \
	sh "$gawk_mut/tests/test-mutations.sh" escape-fail-closed \
	> "$cfg/gawk-explicit.out" 2> "$cfg/gawk-explicit.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$gawk_tools/called" ] || [ ! -s "$cfg/gawk-explicit.mut" ] ||
	[ -s "$cfg/gawk-explicit.err" ] ||
	! grep -Fxq 'KILLED escape-fail-closed: FAIL: a failed exclusion escape must stop' "$cfg/gawk-explicit.out" ||
	! grep -Fxq 'summary: 1/1 killed, 0 survived, 0 errors' "$cfg/gawk-explicit.out"; then
	echo 'FAIL: tests/test-mutations.sh must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
rm -rf "$gawk_root" "$gawk_tools" "$gawk_stage" "$gawk_mut" "$cfg/gawk-explicit.nodiratime" "$cfg/gawk-explicit.conf" \
	"$cfg/gawk-explicit.from0" "$cfg/gawk-explicit.out" "$cfg/gawk-explicit.err" \
	"$cfg/gawk-explicit.expected" "$cfg/gawk-explicit.gawk" "$cfg/gawk-explicit.prom" \
	"$cfg/gawk-explicit.make" "$cfg/gawk-explicit.pkg" "$cfg/gawk-explicit.mut"
# An XSI echo (dash, busybox ash) expands backslash escapes, which would undo
# that masking: bash with xpg_echo behaves the same way.
if command -v bash > /dev/null 2>&1; then
	xpg_bash=$(command -v bash)
	xpg_val='\033[2J\n\cTAIL'
	xpg_missing="$dir/missing-\\033[2Jx\\cTAIL"
	printf '%s\n' "tmpcleaner: --check path does not exist: $xpg_missing" > "$cfg/check0.expected"
	status=0
	TMPCLEANER_CONF=$conf bash -O xpg_echo "$here/tmpcleaner" --check "$xpg_missing" \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: --check diagnostics must print backslashes in the path literally under an XSI echo'
		fail=1
	fi
	xpg_arg="--bogus-$xpg_val"
	printf '%s\n' "tmpcleaner: unsupported argument: $xpg_arg" > "$cfg/check0.expected"
	for xpg_mode in clean --print-rules --print-removable0 --suggest-exclusions --check --check0; do
		case "$xpg_mode" in
			clean) set -- "$xpg_arg" ;;
			--check) set -- --check "$dir/old.txt" "$xpg_arg" ;;
			*) set -- "$xpg_mode" "$xpg_arg" ;;
		esac
		status=0
		TMPCLEANER_CONF=$conf bash -O xpg_echo "$here/tmpcleaner" "$@" \
			> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
		if [ "$status" -ne 2 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
			echo "FAIL: unsupported CLI argument diagnostic must print backslashes literally under an XSI echo ($xpg_mode)"
			fail=1
		fi
	done
	xpg_from0="$cfg/missing-from0-$xpg_val"
	printf '%s\n' "tmpcleaner: --exclude-from0 requires a readable regular file: $xpg_from0" > "$cfg/check0.expected"
	status=0
	TMPCLEANER_CONF=$conf bash -O xpg_echo "$here/tmpcleaner" --print-rules "--exclude-from0=$xpg_from0" \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: --exclude-from0 diagnostics must print backslashes literally under an XSI echo'
		fail=1
	fi
	xpg_conf="$cfg/missing-conf-$xpg_val.conf"
	printf '%s\n' "tmpcleaner: cannot read $xpg_conf" > "$cfg/check0.expected"
	status=0
	TMPCLEANER_CONF=$xpg_conf bash -O xpg_echo "$here/tmpcleaner" --print-rules \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: TMPCLEANER_CONF diagnostics must print backslashes literally under an XSI echo'
		fail=1
	fi
	: > "$cfg/check0.err"
	xpg_journal=$(stat -L -c '%d:%i' "$cfg/check0.err")
	printf '%s\n' "<3>tmpcleaner: cannot read $xpg_conf" > "$cfg/check0.expected"
	status=0
	JOURNAL_STREAM=$xpg_journal TMPCLEANER_CONF=$xpg_conf bash -O xpg_echo "$here/tmpcleaner" --print-rules \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: journal-tagged TMPCLEANER_CONF diagnostics must preserve <3> and backslashes under an XSI echo'
		fail=1
	fi
	xpg_conf_d="$cfg/xpg-conf-d-$xpg_val.conf"
	: > "$xpg_conf_d"
	: > "$xpg_conf_d.d"
	printf '%s\n' "tmpcleaner: cannot read $xpg_conf_d.d" > "$cfg/check0.expected"
	status=0
	TMPCLEANER_CONF=$xpg_conf_d bash -O xpg_echo "$here/tmpcleaner" --print-rules \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: drop-in directory diagnostics must print backslashes literally under an XSI echo'
		fail=1
	fi
	rm -f "$xpg_conf_d" "$xpg_conf_d.d"
	xpg_dropin_conf="$cfg/xpg-dropin.conf"
	xpg_dropin="$xpg_dropin_conf.d/bad-$xpg_val.conf"
	: > "$xpg_dropin_conf"
	mkdir "$xpg_dropin_conf.d"
	ln -s missing "$xpg_dropin"
	printf '%s\n' "tmpcleaner: cannot read $xpg_dropin" > "$cfg/check0.expected"
	status=0
	TMPCLEANER_CONF=$xpg_dropin_conf bash -O xpg_echo "$here/tmpcleaner" --print-rules \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: drop-in file diagnostics must print backslashes literally under an XSI echo'
		fail=1
	fi
	rm -rf "$xpg_dropin_conf" "$xpg_dropin_conf.d"
	for xpg_var in TMPCLEANER_AGE TMPCLEANER_MARKER_AGE TMPCLEANER_FULL_PERCENT TMPCLEANER_FULL_AGE; do
		printf '%s\n' "tmpcleaner: invalid $xpg_var: $xpg_val" > "$cfg/check0.expected"
		status=0
		env "TMPCLEANER_CONF=$conf" "$xpg_var=$xpg_val" bash -O xpg_echo "$here/tmpcleaner" --print-rules \
			> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
		if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
			echo "FAIL: invalid $xpg_var diagnostics must print backslashes literally under an XSI echo"
			fail=1
		fi
	done
	xpg_metrics="$cfg/missing-metrics-$xpg_val/metrics.prom"
	printf '%s\n%s\n' \
		'tmpcleaner: invalid TMPCLEANER_SUMMARY (expected json or empty)' \
		"tmpcleaner: cannot write metrics to $xpg_metrics" > "$cfg/check0.expected"
	status=0
	TMPCLEANER_CONF=$conf TMPCLEANER_SUMMARY=bogus TMPCLEANER_METRICS=$xpg_metrics \
		bash -O xpg_echo "$here/tmpcleaner" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: TMPCLEANER_METRICS diagnostics must print backslashes literally under an XSI echo'
		fail=1
	fi
	: > "$cfg/check0.err"
	xpg_journal=$(stat -L -c '%d:%i' "$cfg/check0.err")
	printf '%s\n%s\n' \
		'<3>tmpcleaner: invalid TMPCLEANER_SUMMARY (expected json or empty)' \
		"<4>tmpcleaner: cannot write metrics to $xpg_metrics" > "$cfg/check0.expected"
	status=0
	JOURNAL_STREAM=$xpg_journal TMPCLEANER_CONF=$conf TMPCLEANER_SUMMARY=bogus TMPCLEANER_METRICS=$xpg_metrics \
		bash -O xpg_echo "$here/tmpcleaner" > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/check0.out" ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.err"; then
		echo 'FAIL: journal-tagged TMPCLEANER_METRICS diagnostics must preserve <4> and backslashes under an XSI echo'
		fail=1
	fi
	xpg_stage=$cfg/xpg-stage
	xpg_confdir="/etc/xpg-$xpg_val"
	xpg_conf_live="$xpg_stage$xpg_confdir/tmpcleaner.conf"
	status=0
	make -s -C "$here" SHELL="$xpg_bash" .SHELLFLAGS='-O xpg_echo -c' install \
		DESTDIR="$xpg_stage" PREFIX=/usr CONFDIR="$xpg_confdir" UNITDIR=/units \
		> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/check0.err" ] || [ ! -f "$xpg_conf_live" ]; then
		echo 'FAIL: initial staged make install must succeed with backslashes in CONFDIR under an XSI echo'
		fail=1
	else
		printf 'x /tmp/local-xpg\n' >> "$xpg_conf_live"
		printf '%s\n' "Notice: $xpg_conf_live has local changes; new defaults installed as $xpg_conf_live.new (please merge)" > "$cfg/check0.expected"
		status=0
		make -s -C "$here" SHELL="$xpg_bash" .SHELLFLAGS='-O xpg_echo -c' install \
			DESTDIR="$xpg_stage" PREFIX=/usr CONFDIR="$xpg_confdir" UNITDIR=/units \
			> "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
		head -n 1 "$cfg/check0.out" > "$cfg/check0.notice"
		if [ "$status" -ne 0 ] || [ -s "$cfg/check0.err" ] ||
			[ ! -f "$xpg_conf_live.new" ] ||
			! cmp -s "$cfg/check0.expected" "$cfg/check0.notice"; then
			echo 'FAIL: staged make install merge notice must print backslashes in CONFDIR literally under an XSI echo'
			fail=1
		fi
	fi
	rm -rf "$xpg_stage" "$cfg/check0.notice"
fi
rm -f "$cfg/check0.out" "$cfg/check0.err" "$cfg/check0.expected"
for arg in --prefix=/tmp --dry-run --remove --help --exclude-prefix --exclude-prefix= --exclude-prefix=relative extra; do
	status=0
	check_err=$(TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" --check "$dir/old.txt" \
		"--exclude-prefix=$dir/old.txt" "$arg" 2>&1) || status=$?
	if [ "$status" -ne 2 ] || [ "$check_err" != "tmpcleaner: unsupported argument: $arg" ] || [ ! -e "$dir/old.txt" ]; then
		echo "FAIL: --check should reject $arg before reading configuration or cleaning"
		fail=1
	fi
done
# Explicit exclusions also suppress independently configured cleanup roots.
for filter_name in keep 'keep[ab]' 'keep%root' "keep' quoted"; do
	for filter_scope in all prefix in-use; do
		filter_root=$(mktemp -d "$dir/root-filter.XXXXXX")
		filter_keep=$filter_root/$filter_name
		mkdir -p "$filter_keep/deep" "$filter_keep-sibling" "$filter_root/keepa"
		touch "$filter_keep/old" "$filter_keep/.hidden" "$filter_keep/deep/old" "$filter_keep/deep/.hidden" \
			"$filter_keep-sibling/old" "$filter_keep-sibling/.hidden" "$filter_root/keepa/old" "$filter_root/keepa/.hidden"
		old "$filter_keep/old" "$filter_keep/.hidden" "$filter_keep/deep/old" "$filter_keep/deep/.hidden" \
			"$filter_keep-sibling/old" "$filter_keep-sibling/.hidden" "$filter_root/keepa/old" "$filter_root/keepa/.hidden"
		rule_keep=$(printf '%s' "$filter_keep" | sed 's/%/%%/g')
		printf 'd %s - - - amM:12h\nd "%s" - - - amM:12h\nd "%s/deep" - - - amM:12h\n' \
			"$filter_root" "$rule_keep" "$rule_keep" > "$cfg/root-filter.conf"
		set --
		[ "$filter_scope" != prefix ] || set -- "--prefix=$filter_root"
		filter_pid=
		if [ "$filter_scope" = in-use ]; then
			(cd "$filter_keep" && exec sleep infinity) & filter_pid=$!
			pids="$pids $filter_pid"
			waited=0
			while [ "$(readlink "/proc/$filter_pid/cwd")" != "$filter_keep" ] && [ "$waited" -lt 100 ]; do
				waited=$((waited + 1)); sleep 0.1
			done
		else
			set -- "$@" "--exclude-prefix=$filter_keep"
		fi
		status=0
		TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" "$@" >/dev/null 2>&1 || status=$?
		if [ "$status" -ne 0 ] || [ ! -e "$filter_keep/old" ] || [ ! -e "$filter_keep/.hidden" ] ||
			[ ! -e "$filter_keep/deep/old" ] || [ ! -e "$filter_keep/deep/.hidden" ] ||
			[ -e "$filter_keep-sibling/old" ] || [ -e "$filter_keep-sibling/.hidden" ] ||
			[ -e "$filter_root/keepa/old" ] || [ -e "$filter_root/keepa/.hidden" ]; then
			echo "FAIL: explicit exclusion must protect exact/deeper roots and keep siblings eligible ($filter_name, $filter_scope)"
			fail=1
		fi
		status=0
		set -- "--exclude-prefix=$filter_keep"
		expected_err='tmpcleaner: kept by an explicit --exclude-prefix'
		if [ "$filter_scope" = in-use ]; then
			set --
			expected_err="tmpcleaner: inside an in-use directory: $filter_keep; used by PID $filter_pid (sleep)"
		fi
		check_out=$(TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --check "$filter_keep/old" \
			"$@" 2>"$cfg/check.err") || status=$?
		if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $filter_keep/old" ] ||
			[ "$(cat "$cfg/check.err")" != "$expected_err" ]; then
			echo "FAIL: --check must honor explicit exclusions of configured roots"
			fail=1
		fi
		[ -z "$filter_pid" ] || { kill "$filter_pid"; wait "$filter_pid" 2>/dev/null || :; forget_pid "$filter_pid"; }
		rm -rf "$filter_root"
	done
done
# CRLF records, spaces/tabs and quoted roots retain ordinary cleanup behavior.
filter_root=$(mktemp -d "$dir/root-filter.XXXXXX")
mkdir "$filter_root/keep"
touch "$filter_root/keep/old" "$filter_root/sibling"
old "$filter_root/keep/old" "$filter_root/sibling"
printf '# comment\r\nd\t"%s" - - - amM:12h\r\nx %s/keep\r\n\r\n' \
	"$filter_root" "$filter_root" > "$cfg/root-filter.conf"
status=0
TMPCLEANER_AGE=12h TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$filter_root/keep/old" ] || [ -e "$filter_root/sibling" ]; then
	echo 'FAIL: CRLF records must preserve exclusions and clean ordinary quoted roots'
	fail=1
fi
for control_record in cleanup-cr cleanup-ff cleanup-vt before-comment within-comment before-x within-x; do
	printf 'd %s - - - amM:12h\n' "$filter_root" > "$cfg/root-filter.conf"
	case "$control_record" in
		cleanup-cr) control_line=$(printf 'd %s/keep\rinside - - - amM:12h' "$filter_root") ;;
		cleanup-ff) control_line=$(printf 'd %s/keep\finside - - - amM:12h' "$filter_root") ;;
		cleanup-vt) control_line=$(printf 'd %s/keep\vinside - - - amM:12h' "$filter_root") ;;
		before-comment) control_line=$(printf '\r# comment') ;;
		within-comment) control_line=$(printf '# bad\fcomment') ;;
		before-x) control_line=$(printf '\vx %s/keep' "$filter_root") ;;
		within-x) control_line=$(printf 'x %s/keep\rinside' "$filter_root") ;;
	esac
	printf '%s\n' "$control_line" >> "$cfg/root-filter.conf"
	# The refusal quotes the record with each control byte shown as ?.
	control_shown=$(printf '%s' "$control_line" | LC_ALL=C tr '\013\014\015' '???')
	for control_mode in real dry rules raw check; do
		case "$control_mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
			check) set -- --check "$filter_root/keep/old" ;;
		esac
		[ "$control_mode" = raw ] || set -- "$@" "--exclude-prefix=$filter_root/keep"
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/control.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/control.out" 2> "$cfg/control.err" || status=$?
		expected=1; [ "$control_mode" != check ] || expected=2
		if [ "$status" -ne "$expected" ] || [ -s "$cfg/control.out" ] || [ -e "$cfg/control.clean" ] ||
			! grep -Fxq "tmpcleaner: cannot safely interpret rule with in-use protection: raw CR, FF or VT in rule: $control_shown" "$cfg/control.err" ||
			[ -n "$(tr -d '\n' < "$cfg/control.err" | LC_ALL=C tr -dc '\001-\037\177')" ] ||
			[ ! -e "$filter_root/keep/old" ]; then
			echo "FAIL: ambiguous control bytes must stop $control_mode before cleanup, masked in the refusal ($control_record)"
			fail=1
		fi
	done
done
for control_override in age pressure age-quoted; do
	case "$control_override" in
		age-quoted) printf 'd %s/"keep\fin side" - - - amM:12h\n' "$filter_root" ;;
		*) printf 'd %s/keep\finside - - - amM:12h\n' "$filter_root" ;;
	esac > "$cfg/root-filter.conf"
	case "$control_override" in
		age*) set -- TMPCLEANER_AGE=6h ;;
		pressure) set -- TMPCLEANER_FULL_PERCENT=50 TMPCLEANER_FULL_AGE=6h ;;
	esac
	status=0
	env "$@" CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/control.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
		sh "$here/tmpcleaner" --print-rules > "$cfg/control.out" 2> "$cfg/control.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/control.out" ] || [ -e "$cfg/control.clean" ] ||
		! grep -Fq 'raw CR, FF or VT in rule: d ' "$cfg/control.err" ||
		[ -n "$(tr -d '\n' < "$cfg/control.err" | LC_ALL=C tr -dc '\001-\037\177')" ] ||
		[ ! -e "$filter_root/keep/old" ]; then
		echo "FAIL: $control_override must reject raw controls before rewriting fields and mask them in diagnostics"
		fail=1
	fi
	# The age override skips a partly quoted path and quotes the rule with its control byte masked.
	if [ "$control_override" = age-quoted ] &&
		! grep -Fxq "tmpcleaner: age override skipped for: d $filter_root/\"keep?in side\" - - - amM:12h" "$cfg/control.err"; then
		echo 'FAIL: age override warning must mask control bytes in the quoted rule'
		fail=1
	fi
done
rm -rf "$filter_root"
# Every rule that can clean a protected root is suppressed, including X.
filter_root=$(mktemp -d "$dir/root-filter.XXXXXX")
printf 'd %s - - - amM:12h\nx %s/keep/guard\nX %s/keep/other - - - amM:12h\n' "$filter_root" "$filter_root" "$filter_root" > "$cfg/root-filter.conf"
for rule_type in D e v q Q C R f; do printf '%s %s/keep/%s - - - amM:12h\n' "$rule_type" "$filter_root" "$rule_type" >> "$cfg/root-filter.conf"; done
filter_rules=$(TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$filter_root/keep")
if printf '%s\n' "$filter_rules" | grep -Eq '^[DevqQCRf] ' ||
	printf '%s\n' "$filter_rules" | grep -Fxq "X $filter_root/keep/other - - - amM:12h" ||
	! printf '%s\n' "$filter_rules" | grep -Fxq "x $filter_root/keep/other" ||
	! printf '%s\n' "$filter_rules" | grep -Fxq "x $filter_root/keep/guard"; then
	echo "FAIL: explicit exclusions must suppress direct cleanup and preserve recursive x rules"
	fail=1
fi
brace_root="$filter_root/{keep,other}"
mkdir "$brace_root" "$filter_root/keep"
old "$brace_root/old" "$filter_root/keep/old"
printf 'd "%s" - - - mM:12h\n' "$brace_root" > "$cfg/root-filter.conf"
if ! TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" ||
	[ -e "$brace_root/old" ] || [ ! -f "$filter_root/keep/old" ]; then
	echo 'FAIL: a d rule must clean only the literal directory containing braces'
	fail=1
fi
# Outside fixtures are never passed to a real cleanup backend, even if validation regresses.
scope_outside=$(outside_tmpdir tmpcleaner-scope)
printf 'untouched\n' > "$scope_outside/sentinel"
ln -s "$scope_outside" "$filter_root/outside"
for bad_rule in "e $filter_root/encoded\\x20root" "e $filter_root/%T" "e $filter_root/glob*" \
	"e $scope_outside" "e /tmp/..$scope_outside" "e $filter_root/outside" \
	"e $brace_root" "r $brace_root" "R $brace_root"; do
	rule_type=${bad_rule%% *}
	bad_root=${bad_rule#* }
	printf '%s "%s" - - - amM:12h\n' "$rule_type" "$bad_root" > "$cfg/root-filter.conf"
	for filter_mode in real dry check rules unfiltered export prefix; do
		case "$filter_mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$dir/old.txt" ;;
			rules|unfiltered) set -- --print-rules ;;
			export) set -- --print-in-use0 ;;
			# --prefix rejects . and .. components, so select such a root through /tmp.
			prefix) case "$bad_root" in */..*) set -- --prefix=/tmp ;; *) set -- "--prefix=$bad_root" ;; esac ;;
		esac
		case "$filter_mode" in unfiltered|export) ;; *) set -- "$@" "--exclude-prefix=$filter_root/keep" ;; esac
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" "$@" \
			>"$cfg/filter.out" 2>"$cfg/filter.err" || status=$?
		expected_status=1
		[ "$filter_mode" != check ] || expected_status=2
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
			! grep -Fq 'cannot safely interpret rule' "$cfg/filter.err" ||
			[ "$(cat "$scope_outside/sentinel")" != untouched ]; then
			echo "FAIL: $filter_mode must refuse unsafe $rule_type paths before cleaning ($bad_root)"
			fail=1
		fi
	done
done
mkdir "$filter_root/inside"
ln -s "$filter_root/inside" "$filter_root/alias"
outside_dir="$scope_outside/aged dir"
mkdir "$outside_dir"
old "$outside_dir/old"
for rule_type in x X; do
	for bad_root in "$outside_dir" "$scope_outside/*" "$filter_root/outside/aged dir" "$filter_root/out*" "$filter_root/out*/aged dir"; do
		printf '%s "%s" - - - "mM:0"\n' "$rule_type" "$bad_root" > "$cfg/root-filter.conf"
		for mode in real rules; do
			set --
			[ "$mode" = real ] || set -- --print-rules
			status=0
			CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
				sh "$here/tmpcleaner" "$@" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
			if [ "$status" -ne 1 ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
				[ ! -f "$outside_dir/old" ] || ! grep -Fq 'cleanup root is outside /tmp' "$cfg/filter.err"; then
				echo "FAIL: $mode must refuse an outside $rule_type before cleaning ($bad_root)"
				fail=1
			fi
		done
	done
done
# Brace globs on X and aged x rules are refused rather than silently misparsed.
mkdir -p "$filter_root/a" "$filter_root/b" "$filter_root/{a,b}"
old "$filter_root/a/old" "$filter_root/b/old" "$filter_root/{a,b}/old"
for bad_brace in "X \"$filter_root/{a,b}\"" "X \"$filter_root/{a,b}\" - - - mM:0" "x \"$filter_root/{a,b}\" - - - mM:0"; do
	printf '%s\n' "$bad_brace" > "$cfg/root-filter.conf"
	for mode in real dry rules check; do
		case "$mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			rules) set -- --print-rules ;;
			check) set -- --check "$dir/old.txt" ;;
		esac
		rm -f "$cfg/filter.clean"
		status=0
		FIND_SHIM_ROOT=$dir CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean \
			TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
		expected_status=1
		[ "$mode" != check ] || expected_status=2
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
			[ ! -f "$filter_root/a/old" ] || [ ! -f "$filter_root/b/old" ] || [ ! -f "$filter_root/{a,b}/old" ] ||
			! grep -Fq 'ambiguous brace glob' "$cfg/filter.err" ||
			! grep -Fq 'nothing was removed' "$cfg/filter.err"; then
			echo "FAIL: $mode must refuse brace glob before cleaning ($bad_brace)"
			fail=1
		fi
	done
done
unaged_rule="x \"$outside_dir\" - - - \"-\""
printf 'd /tmp - - - amM:12h\nd %s/inside - - - amM:12h\nd %s/alias - - - amM:12h\nx %s\n%s\nX %s/* - - - mM:1h\n' \
	"$filter_root" "$filter_root" "$scope_outside" "$unaged_rule" "$filter_root/inside" > "$cfg/root-filter.conf"
# An unrelated unreadable directory does not require listing a safe glob's parent again.
mkdir "$filter_root/private"
chmod 000 "$filter_root/private"
if ! FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks TMPCLEANER_CONF=$cfg/root-filter.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/filter.out" ||
	! grep -Fxq "x $scope_outside" "$cfg/filter.out" || ! grep -Fxq "$unaged_rule" "$cfg/filter.out" ||
	! grep -Fxq "X $filter_root/inside/* - - - mM:1h" "$cfg/filter.out"; then
	echo 'FAIL: an outside recursive x and an in-scope X glob must remain accepted'
	fail=1
fi
if [ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s' "$dir" "$dir")" ]; then
	echo 'FAIL: validating a disjoint final X glob must reuse the protection walk'
	fail=1
fi
chmod 700 "$filter_root/private"
# Prefix and suffix bounds in possible_component() keep disjoint sibling symlinks
# on the validation fast-path while matching symlinks in links[base] force
# enumeration and abort before cleanup.
for disjoint_link in job-1-other other-1-cache job_1-cache job-1_cache job-; do
	ln -s "$scope_outside" "$filter_root/inside/$disjoint_link"
done
printf 'd "%s/keep" - - - mM:12h\nX "%s/inside/job-*-cache" - - - mM:1h\n' \
	"$filter_root" "$filter_root" > "$cfg/root-filter.conf"
: > "$cfg/filter.walks"
status=0
CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
	TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --print-rules \
	> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/filter.err" ] ||
	! grep -Fxq "X \"$filter_root/inside/job-*-cache\" - - - mM:1h" "$cfg/filter.out" ||
	[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s' "$dir" "$dir")" ]; then
	echo 'FAIL: disjoint sibling symlinks must preserve the X-glob validation fast-path in --print-rules'
	fail=1
fi
: > "$cfg/filter.walks"
status=0
CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
	CLEAN_SHIM_STATUS=0 TMPCLEANER_CONF=$cfg/root-filter.conf \
	sh "$here/tmpcleaner" "--prefix=$filter_root/keep" \
	> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/filter.out" ] ||
	[ ! -f "$filter_root/keep/old" ] || [ ! -f "$outside_dir/old" ] ||
	[ "$(cat "$scope_outside/sentinel")" != untouched ] ||
	[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n%s\n%s' "$dir" "$dir" "$filter_root/keep" "$filter_root/keep")" ]; then
	echo 'FAIL: disjoint sibling symlinks must preserve the X-glob validation fast-path in cleanup mode'
	fail=1
fi
ln -s "$scope_outside" "$filter_root/inside/job-1-cache"
for mode in real dry rules check; do
	case "$mode" in
		real) set -- "--prefix=$filter_root/keep" ;;
		dry) set -- --dry-run "--prefix=$filter_root/keep" ;;
		rules) set -- --print-rules ;;
		check) set -- --check "$dir/old.txt" ;;
	esac
	rm -f "$cfg/filter.clean"
	: > "$cfg/filter.walks"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
		sh "$here/tmpcleaner" "$@" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	expected_status=1
	[ "$mode" != check ] || expected_status=2
	if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
		[ ! -f "$filter_root/keep/old" ] || [ ! -f "$outside_dir/old" ] ||
		[ "$(cat "$scope_outside/sentinel")" != untouched ] ||
		[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n-H' "$dir" "$dir")" ] ||
		! grep -Fq 'cleanup root is outside /tmp' "$cfg/filter.err" ||
		! grep -Fq 'nothing was removed' "$cfg/filter.err"; then
		echo "FAIL: a matching prefix/suffix symlink in links[base] must force enumeration and abort $mode before cleanup"
		fail=1
	fi
done
# Exact-suffix-length symlinks (length(name) == length(suffix)) must also force enumeration.
rm -f "$filter_root/inside/job-1-cache" "$filter_root/inside/other-1-cache" "$filter_root/inside/job_1-cache"
ln -s "$scope_outside" "$filter_root/inside/cache"
printf 'd "%s/keep" - - - mM:12h\nX "%s/inside/*-cache" - - - mM:1h\n' \
	"$filter_root" "$filter_root" > "$cfg/root-filter.conf"
: > "$cfg/filter.walks"
status=0
CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
	TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --print-rules \
	> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/filter.err" ] ||
	! grep -Fxq "X \"$filter_root/inside/*-cache\" - - - mM:1h" "$cfg/filter.out" ||
	[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s' "$dir" "$dir")" ]; then
	echo 'FAIL: a symlink shorter than the X-glob suffix must stay on the validation fast-path'
	fail=1
fi
ln -s "$scope_outside" "$filter_root/inside/-cache"
for mode in real rules check; do
	case "$mode" in
		real) set -- "--prefix=$filter_root/keep" ;;
		rules) set -- --print-rules ;;
		check) set -- --check "$dir/old.txt" ;;
	esac
	rm -f "$cfg/filter.clean"
	: > "$cfg/filter.walks"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
		sh "$here/tmpcleaner" "$@" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	expected_status=1
	[ "$mode" != check ] || expected_status=2
	if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
		[ ! -f "$filter_root/keep/old" ] || [ ! -f "$outside_dir/old" ] ||
		[ "$(cat "$scope_outside/sentinel")" != untouched ] ||
		[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n-H' "$dir" "$dir")" ] ||
		! grep -Fq 'cleanup root is outside /tmp' "$cfg/filter.err" ||
		! grep -Fq 'nothing was removed' "$cfg/filter.err"; then
		echo "FAIL: an exact-suffix-length symlink must force enumeration and abort $mode before cleanup"
		fail=1
	fi
done
rm -f "$filter_root/inside/job-1-other" "$filter_root/inside/job-1_cache" \
	"$filter_root/inside/job-" "$filter_root/inside/cache" "$filter_root/inside/-cache"
# Unreadable directories matching or inside an X glob's parent, and unexpected or
# quoted find stderr lines in WALK_ERRORS, must force x_targets to re-enumerate.
dac_drop=
chmod 000 "$filter_root/private"
if can_execute ls "$filter_root/private"; then
	dac_drop=-dac_override,-dac_read_search
fi
dac_run() {
	if [ -n "$dac_drop" ]; then
		setpriv --bounding-set="$dac_drop" --inh-caps="$dac_drop" "$@"
	else
		"$@"
	fi
}
dac_enforced=0
if ! can_execute dac_run ls "$filter_root/private"; then
	dac_enforced=1
fi
chmod 700 "$filter_root/private"
if [ "$dac_enforced" = 1 ]; then
	printf 'd "%s/keep" - - - mM:12h\nX "%s/inside/*" - - - mM:1h\n' "$filter_root" "$filter_root" > "$cfg/root-filter.conf"
	mkdir "$filter_root/inside/locked"
	chmod 000 "$filter_root/inside/locked"
	: > "$cfg/filter.walks"
	if ! dac_run env CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
		TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --print-rules \
		> "$cfg/filter.out" 2> "$cfg/filter.err" ||
		! grep -Fxq "X \"$filter_root/inside/*\" - - - mM:1h" "$cfg/filter.out" ||
		[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n-H' "$dir" "$dir")" ]; then
		echo 'FAIL: an unreadable child matching an X glob must force x_targets to re-enumerate'
		fail=1
	fi
	chmod 700 "$filter_root/inside/locked"
	rmdir "$filter_root/inside/locked"
	chmod 000 "$filter_root/inside"
	for mode in real dry rules check; do
		case "$mode" in
			real) set -- "--prefix=$filter_root/keep" ;;
			dry) set -- --dry-run "--prefix=$filter_root/keep" ;;
			rules) set -- --print-rules ;;
			check) set -- --check "$dir/old.txt" ;;
		esac
		rm -f "$cfg/filter.clean"
		: > "$cfg/filter.walks"
		status=0
		dac_run env CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
			CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
		expected_status=1
		[ "$mode" != check ] || expected_status=2
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
			[ ! -f "$filter_root/keep/old" ] ||
			[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n-H' "$dir" "$dir")" ] ||
			! grep -Fq 'cannot enumerate X glob' "$cfg/filter.err" ||
			! grep -Fq 'nothing was removed' "$cfg/filter.err"; then
			echo "FAIL: unreadable X glob parent must force re-enumeration and stop $mode before cleaning"
			fail=1
		fi
	done
	chmod 700 "$filter_root/inside"
	# A search-only ancestor hides symlinks from the /tmp walk; under(base, denied) must still re-walk.
	mkdir -p "$filter_root/blocked/inside"
	ln -s "$scope_outside" "$filter_root/blocked/inside/escape"
	printf 'd "%s/keep" - - - mM:12h\nX "%s/blocked/inside/*" - - - mM:1h\n' "$filter_root" "$filter_root" > "$cfg/root-filter.conf"
	chmod 111 "$filter_root/blocked"
	for mode in real rules check; do
		case "$mode" in
			real) set -- "--prefix=$filter_root/keep" ;;
			rules) set -- --print-rules ;;
			check) set -- --check "$dir/old.txt" ;;
		esac
		rm -f "$cfg/filter.clean"
		: > "$cfg/filter.walks"
		status=0
		dac_run env CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
			CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
		expected_status=1
		[ "$mode" != check ] || expected_status=2
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
			[ ! -f "$filter_root/keep/old" ] || [ ! -f "$outside_dir/old" ] ||
			[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n-H' "$dir" "$dir")" ] ||
			! grep -Fq 'cleanup root is outside /tmp' "$cfg/filter.err" ||
			! grep -Fq 'nothing was removed' "$cfg/filter.err"; then
			echo "FAIL: unreadable ancestor of an X glob parent must force re-enumeration and refuse outside symlink in $mode"
			fail=1
		fi
	done
	chmod 700 "$filter_root/blocked"
	# A real GNU find quoted denial on an unrelated directory must disable links_scanned.
	printf 'X "%s/inside/*" - - - mM:1h\n' "$filter_root" > "$cfg/root-filter.conf"
	mkdir "$filter_root/priv'dir"
	chmod 000 "$filter_root/priv'dir"
	: > "$cfg/filter.walks"
	if ! dac_run env CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/filter.walks \
		TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --print-rules \
		> "$cfg/filter.out" 2> "$cfg/filter.err" ||
		! grep -Fxq "X \"$filter_root/inside/*\" - - - mM:1h" "$cfg/filter.out" ||
		[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n%s\n-H' "$dir" "$dir")" ]; then
		echo 'FAIL: a quoted find denial on an unrelated directory must force x_targets to re-enumerate'
		fail=1
	fi
	chmod 700 "$filter_root/priv'dir"
fi
# Unexpected, empty, or quoted WALK_ERRORS lines, as well as parent/child denials,
# must prevent x_targets from trusting an incomplete /tmp walk and catch an outside symlink.
ln -s "$scope_outside" "$filter_root/inside/escape"
printf 'd "%s/keep" - - - mM:12h\nX "%s/inside/*" - - - mM:1h\n' "$filter_root" "$filter_root" > "$cfg/root-filter.conf"
for walk_err_case in empty unexpected quoted-esc quoted-dquote denied-parent denied-child; do
	case "$walk_err_case" in
		empty) walk_err= ;;
		unexpected) walk_err="find: '$filter_root/private': Permission denied${nl}find: '$filter_root/private': Input/output error" ;;
		quoted-esc) walk_err="find: '$filter_root/priv\\'dir': Permission denied" ;;
		quoted-dquote) walk_err="find: \"$filter_root/priv'dir\": Permission denied" ;;
		denied-parent) walk_err="find: '$filter_root/inside': Permission denied" ;;
		denied-child) walk_err="find: '$filter_root/inside/escape': Permission denied" ;;
	esac
	for mode in real rules check; do
		case "$mode" in
			real) set -- "--prefix=$filter_root/keep" ;;
			rules) set -- --print-rules ;;
			check) set -- --check "$dir/old.txt" ;;
		esac
		rm -f "$cfg/filter.clean"
		: > "$cfg/filter.walks"
		status=0
		CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_FAIL=walk-partial FIND_SHIM_WALK_ERR=$walk_err \
			FIND_SHIM_CHECK_LOG=$cfg/filter.walks CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean \
			TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
		expected_status=1
		[ "$mode" != check ] || expected_status=2
		if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/filter.out" ] || [ -e "$cfg/filter.clean" ] ||
			[ ! -f "$filter_root/keep/old" ] || [ ! -f "$outside_dir/old" ] ||
			[ "$(cat "$cfg/filter.walks")" != "$(printf '%s\n-H' "$dir")" ] ||
			! grep -Fq 'cleanup root is outside /tmp' "$cfg/filter.err" ||
			! grep -Fq 'nothing was removed' "$cfg/filter.err"; then
			echo "FAIL: $walk_err_case WALK_ERRORS must force x_targets to re-enumerate and refuse outside symlink in $mode"
			fail=1
		fi
	done
done
rm -rf "$scope_outside" "$filter_root" "$cfg/root-filter.conf" "$cfg/filter.err" "$cfg/filter.out" "$cfg/filter.clean" "$cfg/filter.walks"
scope_outside=
# The x on job-* keeps the parent d from walking the jobs. An aged x or X
# can still clean their cache directories.
marker_top=$(mktemp -d /tmp/tmpcleaner-X.XXXXXX)
special_job=$marker_top/'job-*?[ab]{x,y} "50%\done'
literal_dir=$marker_top/job-free/literal
mkdir -p "$marker_top/job-kept/cache" "$marker_top/job-free/cache" "$special_job/cache" \
	"$marker_top/job-kept/literal" "$literal_dir"
touch "$marker_top/job-kept/.tmpcleaner-keep"
backend_major=$(systemd-tmpfiles --version | gawk 'NR == 1 { print $2 + 0 }')
# Use the documented one-hour owner and seven-day X on the fixture paths.
owner_age=$(gawk '$1 == "d" && $2 == "/tmp/jobs" { print $6 }' "$here/docs/configuration.md")
x_age=$(gawk '$1 == "X" && $2 == "/tmp/jobs/cache" { print $6 }' "$here/docs/configuration.md")
for rule in 'x mM:0' 'X -' "X $x_age"; do
	rule_type=${rule%% *}
	age=${rule#* }
	# Older tmpfiles inherits the duration alone. Its default ctime cannot be backdated.
	[ "$age" != - ] || [ "$backend_major" -ge 262 ] || continue
	old "$marker_top/job-kept/cache/old" "$marker_top/job-free/cache/old" "$special_job/cache/old" \
		"$marker_top/job-kept/literal/old" "$literal_dir/old"
	touch "$marker_top/job-free/cache/recent"
	{
		printf 'd "%s" - - - %s\nx "%s/job-*"\n' "$marker_top" "$owner_age" "$marker_top"
		# Give the explicit X a single owner. Other cases also cross an unaged d.
		[ "$rule" = "X $x_age" ] || printf 'd "%s/job-free" 0755 - - -\n' "$marker_top"
		printf '%s "%s/job-kept/literal" - - - %s\n' "$rule_type" "$marker_top" "$age"
		printf '%s "%s" - - - %s\n' "$rule_type" "$literal_dir" "$age"
		printf '%s "%s/job-*/cache" - - - %s\n' "$rule_type" "$marker_top" "$age"
	} > "$cfg/root-filter.conf"
	if ! FIND_SHIM_RACE=1 TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" ||
		[ ! -f "$marker_top/job-kept/cache/old" ] || [ ! -f "$marker_top/job-kept/literal/old" ] ||
		{ [ "$rule_type" = X ] && [ ! -f "$marker_top/job-free/cache/recent" ]; } ||
		[ -e "$marker_top/job-free/cache/old" ] || [ -e "$literal_dir/old" ] ||
		[ -e "$special_job/cache/old" ] || [ ! -d "$marker_top/job-free/cache" ]; then
		echo "FAIL: $rule_type must clean only the unmarked jobs (rule age $age, directory age $owner_age)"
		fail=1
	fi
done
# Select the same literal X without its owner. Only the older file exceeds seven days.
old "$literal_dir/old"
touch -d '8 days ago' "$literal_dir/older"
if ! TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" "--prefix=$literal_dir" ||
	[ ! -f "$literal_dir/old" ] || [ -e "$literal_dir/older" ]; then
	echo "FAIL: X alone must keep the 13-hour-old file and clean the 8-day-old file (age $x_age)"
	fail=1
fi
rm -f "$marker_top/job-free/cache/recent"
touch -d '8 days ago' "$marker_top/job-free/cache/old"
if ! TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" "--prefix=$marker_top/job-free/cache" ||
	[ ! -f "$marker_top/job-free/cache/old" ]; then
	echo 'FAIL: narrowing an X glob must not make --prefix select a previously unselected rule'
	fail=1
fi
# The literal prefix selects a final glob and a glob that needs narrowing.
# Both walks need their generated child exclusions and every configured x,
# selected or not: x "$job/old" lies outside the prefix yet still keeps old.
prefix_root=$(mktemp -d "$dir/prefix-glob.XXXXXX")
mkdir "$prefix_root/other"
for suffix in '' /cache; do
	job=$prefix_root/job-one$suffix
	mkdir -p "$job"
	old "$job/held" "$job/keep" "$job/configured" "$job/old" "$job/aged" "$job/stale" "$prefix_root/other/old"
	{
		printf 'X "%s/job-*%s" - - - mM:1h\n' "$prefix_root" "$suffix"
		printf 'x "%s/j\\x6fb-*%s/configured"\nx "%s/old"\n' "$prefix_root" "$suffix" "$job"
		printf 'x "%s/aged" - - - mM:10d\n' "$job"
		printf 'd "%s/other" - - - mM:1h\n' "$prefix_root"
	} > "$cfg/prefix-glob.conf"
	if ! FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/prefix-glob.conf sh "$here/tmpcleaner" \
		"--prefix=$prefix_root/job-*" "--exclude-prefix=$job/keep" 3< "$job/held" ||
		[ ! -f "$job/held" ] || [ ! -f "$job/keep" ] || [ ! -f "$job/configured" ] ||
		[ ! -f "$job/old" ] || [ ! -f "$job/aged" ] || [ -e "$job/stale" ] || [ ! -f "$prefix_root/other/old" ]; then
		echo "FAIL: --prefix selecting X job-*$suffix must keep its protected children and clean only the eligible sibling"
		fail=1
	fi
done
rm -rf "$prefix_root" "$cfg/prefix-glob.conf"
# Configured exclusions stay in force when --prefix selects a deeper cleanup rule:
# the x glob starts above the prefix, yet still keeps jobs/keep.
keep_root=$(mktemp -d "$dir/prefix-keep.XXXXXX")
jobs=$keep_root/jobs
{
	printf 'd "%s" - - - mM:1h\n' "$jobs"
	printf 'x "%s/*/keep"\nx "%s/*/aged" - - - mM:10d\n' "$keep_root" "$keep_root"
} > "$cfg/prefix-keep.conf"
for mode in real dry removable0; do
	case "$mode" in
		real) set -- ;;
		dry) set -- --dry-run ;;
		removable0) set -- --print-removable0 ;;
	esac
	rm -rf "$jobs"
	mkdir -p "$jobs/keep" "$jobs/aged" "$jobs/cache"
	old "$jobs/keep/f" "$jobs/aged/f" "$jobs/cache/f" "$jobs/old" "$jobs/keep" "$jobs/aged" "$jobs/cache"
	status=0
	FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/prefix-keep.conf sh "$here/tmpcleaner" \
		"$@" "--prefix=$jobs" > "$cfg/prefix-keep.out" 2> "$cfg/prefix-keep.err" || status=$?
	if [ "$mode" = dry ]; then
		sed -n 's/^Would remove \(file \)\{0,1\}"\(.*\)"$/\2/p' "$cfg/prefix-keep.err" |
			tr '\n' '\0' > "$cfg/prefix-keep.out"
	fi
	kept=1
	if [ "$status" -ne 0 ] || [ ! -f "$jobs/keep/f" ] || [ ! -f "$jobs/aged/f" ]; then
		kept=0
	elif [ "$mode" = real ]; then
		if [ -e "$jobs/old" ] || [ -e "$jobs/cache/f" ]; then kept=0; fi
	elif [ ! -f "$jobs/old" ] || [ ! -f "$jobs/cache/f" ] || ! JOBS=$jobs LC_ALL=C gawk '
		BEGIN { RS = "\0"; d = ENVIRON["JOBS"] }
		$0 == d "/old" { old_file++ }
		$0 == d "/cache/f" { cache_file++ }
		$0 ~ ("^" d "/(keep|aged)(/f)?$") { bad++ }
		END { exit !(old_file == 1 && cache_file == 1 && !bad) }
	' "$cfg/prefix-keep.out"; then
		kept=0
	fi
	if [ "$kept" != 1 ]; then
		echo "FAIL: --prefix selecting a deeper cleanup rule must keep configured x exclusions in $mode mode"
		fail=1
	fi
done
rm -rf "$keep_root" "$cfg/prefix-keep.conf" "$cfg/prefix-keep.out" "$cfg/prefix-keep.err"
# A literal parent retains the final globs. A wildcard for the same parent
# forces narrowing, with the same old files eligible in both cases.
glob_root=$(mktemp -d "$dir/glob-locale.XXXXXX")
glob_jobs=$glob_root/jobs
glob_utf8=$(printf '%s/job-\303\251' "$glob_jobs")
glob_tab=$glob_jobs/job-$tab
mkdir -p "$glob_utf8" "$glob_tab" "$glob_jobs/job-a" "$glob_jobs/HDF5" "$glob_jobs/hDF5"
glob_locale=C.UTF-8
# en_US also distinguishes the [A-g] range from C collation.
if LC_ALL=en_US.UTF-8 locale charmap 2>/dev/null | grep -qx UTF-8; then
	glob_locale=en_US.UTF-8
fi
run_glob_locale() {
	LC_ALL=$glob_locale CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/glob-locale.conf \
		sh "$here/tmpcleaner" "$@"
}
glob_suggestions=$(printf 'x "%s/old"\n' "$glob_jobs/HDF5" "$glob_jobs/job-\\x09" "$glob_jobs/job-a")
glob_preview=$(printf 'Would remove "%s/old"\n' "$glob_jobs/HDF5" "$glob_tab" "$glob_jobs/job-a")
for glob_parent in "$glob_jobs" "$glob_root/job[s]"; do
	printf 'd "%s"\nX "%s/job-?" - - - mM:1h\nX "%s/[A-g]DF5" - - - mM:1h\n' \
		"$glob_jobs" "$glob_parent" "$glob_parent" > "$cfg/glob-locale.conf"
	for glob_job in "$glob_jobs"/*; do old "$glob_job/old"; done
	if ! run_glob_locale --suggest-exclusions > "$cfg/glob-locale.out" ||
		[ "$(sed -n '/^x /p' "$cfg/glob-locale.out")" != "$glob_suggestions" ]; then
		echo "FAIL: X glob suggestions under $glob_parent must match filename bytes in $glob_locale"
		fail=1
	fi
	if ! run_glob_locale --dry-run > /dev/null 2> "$cfg/glob-locale.out" ||
		[ "$(grep '^Would remove ' "$cfg/glob-locale.out" | LC_ALL=C sort)" != "$glob_preview" ]; then
		echo "FAIL: X glob preview under $glob_parent must match filename bytes in $glob_locale"
		fail=1
	fi
	if ! SYSTEMD_LOG_LEVEL=debug run_glob_locale > /dev/null 2> "$cfg/glob-locale.out" ||
		[ -e "$glob_tab/old" ] || [ -e "$glob_jobs/job-a/old" ] || [ -e "$glob_jobs/HDF5/old" ] ||
		[ ! -f "$glob_utf8/old" ] || [ ! -f "$glob_jobs/hDF5/old" ]; then
		echo "FAIL: X glob cleanup under $glob_parent must match filename bytes in $glob_locale"
		fail=1
	fi
done
rm -rf "$glob_root" "$cfg/glob-locale.conf" "$cfg/glob-locale.out"
mkdir "$cfg/root-filter.conf.d"
printf 'd "%s" - - - mM:1h\nX "%s/job-kept/literal" - - - mM:1h\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
printf 'X "%s/job-*/cache" - - - mM:1h\n' "$marker_top" > "$cfg/root-filter.conf.d/50-cache.conf"
old "$marker_top/job-free/cache"
status=0
TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --check "$marker_top/job-free/cache" --with-sources \
	> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
if [ "$status" -ne 1 ] || ! grep -Fxq "kept: $marker_top/job-free/cache" "$cfg/filter.out" ||
	! grep -Fxq "tmpcleaner: kept by configuration rule: X \"$marker_top/job-*/cache\" - - - mM:1h" "$cfg/filter.err" ||
	! grep -Fxq "tmpcleaner: rule source: $cfg/root-filter.conf.d/50-cache.conf" "$cfg/filter.err"; then
	echo 'FAIL: --check must identify the original X glob and its source after protected matches are suppressed'
	fail=1
fi
printf 'X "%s/job-*/cache"\n' "$marker_top" > "$cfg/root-filter.conf.d/50-cache.conf"
# Quoted and escaped ages conservatively count as set.
for owner_age in mM:1h '"-"' '\x2d'; do
	printf 'd "%s/job-free" - - - %s\n' "$marker_top" "$owner_age" > "$cfg/root-filter.conf"
	rm -f "$cfg/filter.clean"
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
		sh "$here/tmpcleaner" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	if [ "$status" -ne 1 ] || [ -e "$cfg/filter.clean" ] || [ ! -f "$marker_top/job-free/cache/old" ] ||
		! grep -Fq 'cannot narrow X glob across a directory age rule' "$cfg/filter.err"; then
		echo "FAIL: narrowing an X glob must not cross a directory with age $owner_age"
		fail=1
	fi
done
# First directory rule wins per path: an unaged strict-ancestor d still permits
# narrowing even before a duplicate aged d, while an earlier aged d still blocks it.
for unaged_case in dash omitted; do
	if [ "$unaged_case" = dash ]; then
		printf 'd "%s/job-free" 0755 - - -\nd "%s/job-free" 0755 - - mM:1h\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
	else
		printf 'd "%s/job-free" 0755 - -\nd "%s/job-free" 0755 - - mM:1h\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
	fi
	status=0
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --print-rules \
		> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	if [ "$status" -ne 0 ] || grep -Fq 'cannot narrow X glob' "$cfg/filter.err" ||
		! grep -Fq "X \"$marker_top/job-free/cache\"" "$cfg/filter.out"; then
		echo "FAIL: first-wins unaged strict-ancestor duplicate d ($unaged_case) must allow narrowing X glob"
		fail=1
	fi
done
printf 'd "%s/job-free" 0755 - - mM:1h\nd "%s/job-free" 0755 - - -\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
rm -f "$cfg/filter.clean"
status=0
CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
	sh "$here/tmpcleaner" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
if [ "$status" -ne 1 ] || [ -e "$cfg/filter.clean" ] || [ ! -f "$marker_top/job-free/cache/old" ] ||
	! grep -Fq 'cannot narrow X glob across a directory age rule' "$cfg/filter.err"; then
	echo 'FAIL: first-wins aged strict-ancestor duplicate d must still refuse narrowing X glob'
	fail=1
fi
# Narrowing an unaged X glob across a same-depth unaged directory rule
# (including a protected owner path or first-unaged duplicate) must abort.
printf 'X "%s/job-*"\n' "$marker_top" > "$cfg/root-filter.conf.d/50-cache.conf"
for owner_type in d D v q Q; do
	printf '%s "%s/job-free" 0755 - - -\n' "$owner_type" "$marker_top" > "$cfg/root-filter.conf"
	rm -f "$cfg/filter.clean"
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
		sh "$here/tmpcleaner" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	if [ "$status" -ne 1 ] || [ -e "$cfg/filter.clean" ] || [ ! -f "$marker_top/job-free/cache/old" ] ||
		! grep -Fq 'cannot narrow X glob across a directory age rule' "$cfg/filter.err"; then
		echo "FAIL: narrowing an unaged X glob must not cross a same-depth unaged $owner_type rule"
		fail=1
	fi
done
for unaged_case in free-omitted kept-dash kept-omitted dup-dash dup-omitted kept-dup-dash; do
	case "$unaged_case" in
		free-omitted)
			printf 'd "%s/job-free" 0755 - -\n' "$marker_top" > "$cfg/root-filter.conf"
			set --
			;;
		kept-dash)
			printf 'd "%s/job-kept" 0755 - - -\n' "$marker_top" > "$cfg/root-filter.conf"
			set -- "--exclude-prefix=$marker_top/job-kept"
			;;
		kept-omitted)
			printf 'd "%s/job-kept" 0755 - -\n' "$marker_top" > "$cfg/root-filter.conf"
			set -- "--exclude-prefix=$marker_top/job-kept"
			;;
		dup-dash)
			printf 'd "%s/job-free" 0755 - - -\nd "%s/job-free" 0755 - - mM:1h\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
			set --
			;;
		dup-omitted)
			printf 'd "%s/job-free" 0755 - -\nd "%s/job-free" 0755 - - mM:1h\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
			set --
			;;
		kept-dup-dash)
			printf 'd "%s/job-kept" 0755 - - -\nd "%s/job-kept" 0755 - - mM:1h\n' "$marker_top" "$marker_top" > "$cfg/root-filter.conf"
			set -- "--exclude-prefix=$marker_top/job-kept"
			;;
	esac
	rm -f "$cfg/filter.clean"
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/filter.clean TMPCLEANER_CONF=$cfg/root-filter.conf \
		sh "$here/tmpcleaner" "$@" > "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	if [ "$status" -ne 1 ] || [ -e "$cfg/filter.clean" ] || [ ! -f "$marker_top/job-free/cache/old" ] ||
		! grep -Fq 'cannot narrow X glob across a directory age rule' "$cfg/filter.err"; then
		echo "FAIL: narrowing an unaged X glob must abort for same-depth unaged d ($unaged_case)"
		fail=1
	fi
done
if [ "$backend_major" -ge 262 ]; then
	# The literal ] and the decoded tab, quote and percent all belong to the owner.
	bracket_owner=$(printf '%s/work]1\t"50%%' "$marker_top")
	bracket_cache=$bracket_owner/job/cache
	mkdir -p "$bracket_cache"
	old "$bracket_cache/old"
	touch -d '8 days ago' "$bracket_cache/older"
	# Double the trailing percent in the tmpfiles fields.
	printf "d '%s' - - - mM:7d\nd '%s' - - - mM:1h\n" "$bracket_owner%" "$marker_top" > "$cfg/root-filter.conf"
	printf "X '%s/*/cache'\n" "$bracket_owner%" > "$cfg/root-filter.conf.d/50-cache.conf"
	if ! TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" ||
		[ ! -f "$bracket_cache/old" ] || [ -e "$bracket_cache/older" ]; then
		echo 'FAIL: a narrowed X under a literal ] must inherit the longer directory age'
		fail=1
	fi
	unaged_root=$marker_top/unaged-root
	unaged_alias=$marker_top/unaged-alias
	mkdir -p "$unaged_root/work/sub/deep" "$unaged_root/work/keep"
	ln -s "$unaged_root" "$unaged_alias"
	old "$unaged_root/work/keep/old" "$unaged_root/work/sub/deep/old"
	rm -f "$cfg/root-filter.conf.d/50-cache.conf"
	for unaged_case in dash omitted; do
		if [ "$unaged_case" = dash ]; then
			printf 'd "%s/work" 0755 - - mM:1h\nd "%s/work/sub" 0755 - - -\nX "%s/work/*"\n' \
				"$unaged_root" "$unaged_root" "$unaged_root" > "$cfg/root-filter.conf"
		else
			printf 'd "%s/work" 0755 - - mM:1h\nd "%s/work/sub" 0755 - -\nX "%s/work/*"\n' \
				"$unaged_root" "$unaged_root" "$unaged_root" > "$cfg/root-filter.conf"
		fi
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --dry-run \
			> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
		if [ "$status" -ne 0 ] || grep -Fq 'Would remove' "$cfg/filter.err"; then
			echo "FAIL: un-narrowed unaged X glob with same-depth unaged d ($unaged_case) must remove nothing"
			fail=1
		fi
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --dry-run "--exclude-prefix=$unaged_root/work/sub" \
			> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
		if [ "$status" -ne 1 ] || grep -Fq 'Would remove' "$cfg/filter.err" ||
			! grep -Fq 'cannot narrow X glob across a directory age rule' "$cfg/filter.err"; then
			echo "FAIL: --exclude-prefix narrowing an unaged X glob across same-depth unaged d ($unaged_case) must abort"
			fail=1
		fi
	done
	rm -f "$unaged_root/work/keep/old"
	printf 'd "%s/work" 0755 - - mM:1h\nd "%s/work/sub" 0755 - - -\nX "%s/work/sub"\nd "%s/work" 0755 - - mM:1h\n' \
		"$unaged_root" "$unaged_root" "$unaged_root" "$unaged_alias" > "$cfg/root-filter.conf"
	status=0
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/root-filter.conf sh "$here/tmpcleaner" --suggest-exclusions \
		> "$cfg/filter.out" 2> "$cfg/filter.err" || status=$?
	if [ "$status" -ne 0 ] || [ "$(sed -n '/^x /p' "$cfg/filter.out")" != "x \"$unaged_alias/work/sub\"" ]; then
		echo 'FAIL: literal X at an unaged d path must not be recorded as an active cleanup root'
		fail=1
	fi
fi
rm -rf "$marker_top" "$cfg/root-filter.conf" "$cfg/root-filter.conf.d" "$cfg/filter.out" "$cfg/filter.err" "$cfg/filter.clean"
marker_top=
# Drop-in files in $conf.d/*.conf apply in byte order after the main file, each
# followed by a newline, go through the same validation and age override,
# ignore non-.conf and non-regular entries, and abort on unreadable files.
dropin_root=$(mktemp -d "$dir/dropin.XXXXXX")
mkdir -p "$cfg/conf.d" "$cfg/conf.d/00-subdir.conf" "$dropin_root/extra"
touch "$dropin_root/kept" "$dropin_root/removed" "$dropin_root/extra/old"
old "$dropin_root/kept" "$dropin_root/removed" "$dropin_root/extra/old"
printf 'x %s/kept' "$dropin_root" > "$cfg/conf.d/50-keep.conf"
printf 'd %s - - - amM:12h' "$dropin_root" > "$cfg/conf.d/60-extra.conf"
printf 'x %s/removed\n' "$dropin_root" > "$cfg/conf.d/50-keep.conf.bak"
printf 'x %s/removed\n' "$dropin_root" > "$cfg/conf.d/README"
# Bare config and drop-in paths can look like awk assignments or cat options.
stdin_rule="x $dropin_root/from-stdin"
for relative_conf in policy=jobs.conf -jobs.conf; do
	printf 'x %s/main-kept\nX %s/main-tree - - - amM:12h' "$dropin_root" "$dropin_root" > "$cfg/$relative_conf"
	ln -s conf.d "$cfg/$relative_conf.d"
	for override in '' 8h; do
		set --
		[ -z "$override" ] || set -- TMPCLEANER_AGE="$override"
		expected=$(printf '%s\n' "x $dropin_root/main-kept" "X $dropin_root/main-tree - - - amM:12h" \
			"x $dropin_root/kept" "d $dropin_root - - - amM:${override:-12h}")
		if ! printf '%s\n' "$stdin_rule" | (
			cd "$cfg" && env -u LC_ALL LANG=C.UTF-8 "$@" TMPCLEANER_CONF="$relative_conf" \
				sh "$here/tmpcleaner" --print-rules > dropin.out &&
				IFS= read -r line && [ "$line" = "$stdin_rule" ]
		) || [ "$(grep -F "$dropin_root" "$cfg/dropin.out")" != "$expected" ]; then
			echo "FAIL: $relative_conf must preserve stdin and print main and drop-in rules in order (age ${override:-configured})"
			fail=1
		fi
	done
	rm -f "$cfg/$relative_conf" "$cfg/$relative_conf.d"
done
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "--prefix=$dropin_root" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dropin_root/kept" ] || [ -e "$dropin_root/removed" ] || [ -e "$dropin_root/extra/old" ]; then
	echo 'FAIL: drop-in x rule in 50-keep.conf must keep an old file while other old files are cleaned'
	fail=1
fi
scope_outside=$(outside_tmpdir tmpcleaner-dropin)
printf 'untouched\n' > "$scope_outside/sentinel"
printf 'd %s - - - amM:12h\n' "$scope_outside" > "$cfg/conf.d/70-outside.conf"
for dropin_mode in real dry check rules raw; do
	case "$dropin_mode" in
		real) set -- ;;
		dry) set -- --dry-run ;;
		check) set -- --check "$dropin_root/kept" ;;
		rules) set -- --print-rules ;;
		raw) set -- --print-in-use0 ;;
	esac
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/dropin.clean TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
		> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
	expected=1; [ "$dropin_mode" != check ] || expected=2
	if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] || [ -e "$cfg/dropin.clean" ] ||
		! grep -Fq 'cleanup root is outside /tmp' "$cfg/dropin.err" ||
		[ "$(cat "$scope_outside/sentinel")" != untouched ]; then
		echo "FAIL: drop-in d rule outside /tmp must be refused in $dropin_mode mode"
		fail=1
	fi
done
rm -rf "$scope_outside" "$cfg/conf.d/70-outside.conf"
scope_outside=
# Every rule except an exclusion needs a path under /tmp, even a type --clean ignores.
touch "$dropin_root/scope-old"
old "$dropin_root/scope-old"
printf 'L /etc/tmpcleaner-test - - - - /tmp\n' > "$cfg/conf.d/70-outside.conf"
for dropin_mode in rules real; do
	case "$dropin_mode" in
		rules) set -- --print-rules ;;
		real) set -- ;;
	esac
	status=0
	TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" > "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/dropin.out" ] || [ ! -e "$dropin_root/scope-old" ] ||
		! grep -Fq 'cleanup root is outside /tmp' "$cfg/dropin.err"; then
		echo "FAIL: drop-in L rule outside /tmp must be refused in $dropin_mode mode"
		fail=1
	fi
done
rm -f "$dropin_root/scope-old" "$cfg/conf.d/70-outside.conf"
mv "$cfg/conf.d" "$cfg/conf.d.fixture"
ln -s "$cfg/missing-target" "$cfg/conf.d"
for dropin_mode in real dry check rules raw; do
	case "$dropin_mode" in
		real) set -- ;;
		dry) set -- --dry-run ;;
		check) set -- --check "$dropin_root/kept" ;;
		rules) set -- --print-rules ;;
		raw) set -- --print-in-use0 ;;
	esac
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/dropin.clean TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
		> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
	expected=1; [ "$dropin_mode" != check ] || expected=2
	if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] || [ -e "$cfg/dropin.clean" ] ||
		[ ! -e "$dropin_root/kept" ] ||
		! grep -Fxq "tmpcleaner: cannot read $cfg/conf.d" "$cfg/dropin.err"; then
		echo "FAIL: dangling conf.d symlink must stop $dropin_mode before cleaning"
		fail=1
	fi
done
rm -f "$cfg/conf.d"
touch "$cfg/conf.d"
for dropin_mode in real dry check rules raw; do
	case "$dropin_mode" in
		real) set -- ;;
		dry) set -- --dry-run ;;
		check) set -- --check "$dropin_root/kept" ;;
		rules) set -- --print-rules ;;
		raw) set -- --print-in-use0 ;;
	esac
	status=0
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/dropin.clean TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
		> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
	expected=1; [ "$dropin_mode" != check ] || expected=2
	if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] || [ -e "$cfg/dropin.clean" ] ||
		[ ! -e "$dropin_root/kept" ] ||
		! grep -Fxq "tmpcleaner: cannot read $cfg/conf.d" "$cfg/dropin.err"; then
		echo "FAIL: regular-file conf.d must stop $dropin_mode before cleaning"
		fail=1
	fi
done
rm -f "$cfg/conf.d"
mv "$cfg/conf.d.fixture" "$cfg/conf.d"
if [ "$(id -u)" -ne 0 ]; then
	chmod 000 "$cfg/conf.d/50-keep.conf"
	for dropin_mode in real dry check rules raw; do
		case "$dropin_mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$dropin_root/kept" ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
		esac
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/dropin.clean TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
		expected=1; [ "$dropin_mode" != check ] || expected=2
		if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] || [ -e "$cfg/dropin.clean" ] ||
			! grep -Fxq "tmpcleaner: cannot read $cfg/conf.d/50-keep.conf" "$cfg/dropin.err"; then
			echo "FAIL: unreadable drop-in must stop $dropin_mode before cleaning"
			fail=1
		fi
	done
	chmod 600 "$cfg/conf.d/50-keep.conf"
	chmod 000 "$cfg/conf.d"
	for dropin_mode in real dry check rules raw; do
		case "$dropin_mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$dropin_root/kept" ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
		esac
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/dropin.clean TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
		expected=1; [ "$dropin_mode" != check ] || expected=2
		if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] || [ -e "$cfg/dropin.clean" ] ||
			[ ! -e "$dropin_root/kept" ] ||
			! grep -Fxq "tmpcleaner: cannot read $cfg/conf.d" "$cfg/dropin.err"; then
			echo "FAIL: unreadable conf.d must stop $dropin_mode before cleaning"
			fail=1
		fi
	done
	chmod 700 "$cfg/conf.d"
	ln -sf "$cfg/conf.d/missing-target" "$cfg/conf.d/50-keep.conf"
	for dropin_mode in real dry check rules raw; do
		case "$dropin_mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$dropin_root/kept" ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
		esac
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/dropin.clean TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
		expected=1; [ "$dropin_mode" != check ] || expected=2
		if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] || [ -e "$cfg/dropin.clean" ] ||
			[ ! -e "$dropin_root/kept" ] ||
			! grep -Fxq "tmpcleaner: cannot read $cfg/conf.d/50-keep.conf" "$cfg/dropin.err"; then
			echo "FAIL: dangling drop-in symlink must stop $dropin_mode before cleaning"
			fail=1
		fi
	done
fi
mkdir "$dropin_root/badkeep"
old "$dropin_root/badkeep"
printf 'd %s - - - amM:12h\n' "$dropin_root" > "$cfg/badkeep.conf"
mkdir -p "$cfg/badkeep.conf.d"
printf 'x "%s/badkeep\n' "$dropin_root" > "$cfg/badkeep.conf.d/50-bad.conf"
for dropin_mode in real dry check rules raw; do
	case "$dropin_mode" in
		real) set -- ;;
		dry) set -- --dry-run ;;
		check) set -- --check "$dropin_root/badkeep" ;;
		rules) set -- --print-rules ;;
		raw) set -- --print-in-use0 ;;
	esac
	status=0
	TMPCLEANER_CONF=$cfg/badkeep.conf sh "$here/tmpcleaner" "$@" \
		> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
	expected=1; [ "$dropin_mode" != check ] || expected=2
	if [ "$status" -ne "$expected" ] || [ -s "$cfg/dropin.out" ] ||
		[ ! -d "$dropin_root/badkeep" ] ||
		! grep -Fxq "tmpcleaner: cannot parse exclusion rule: x \"$dropin_root/badkeep" "$cfg/dropin.err" ||
		! grep -Fxq 'tmpcleaner: an exclusion rule failed to parse; nothing was removed' "$cfg/dropin.err"; then
		echo "FAIL: malformed exclusion rule in drop-in must stop $dropin_mode, keep directory, and name rule"
		fail=1
	fi
done
# A caller's log level must not hide the <stdin>:N: lines the refusal maps.
status=0
SYSTEMD_LOG_LEVEL=crit TMPCLEANER_CONF=$cfg/badkeep.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/dropin.out" 2> "$cfg/dropin.err" || status=$?
if [ "$status" -ne 1 ] ||
	! grep -Fxq "tmpcleaner: cannot parse exclusion rule: x \"$dropin_root/badkeep" "$cfg/dropin.err"; then
	echo 'FAIL: a malformed exclusion rule must still be named under SYSTEMD_LOG_LEVEL=crit'
	fail=1
fi
rm -rf "$dropin_root" "$cfg/conf.d" "$cfg/badkeep.conf" "$cfg/badkeep.conf.d" "$cfg/dropin.out" "$cfg/dropin.err" "$cfg/dropin.clean"
# TMPCLEANER_CONF_D overrides the drop-in directory independently of TMPCLEANER_CONF:
# unset or empty keeps $TMPCLEANER_CONF.d (including allowing it to be absent), while a
# non-empty value loads *.conf in C-locale byte order and fails closed if missing or unreadable.
confd_root=$(mktemp -d "$dir/confd.XXXXXX")
mkdir -p "$cfg/confd.conf.d" "$cfg/alt.d" "$cfg/alt.d/00-subdir.conf" "$cfg/alt-empty.d"
touch "$confd_root/default-kept" "$confd_root/custom-kept" "$confd_root/order-Z" "$confd_root/order-a" "$confd_root/removed"
old "$confd_root/default-kept" "$confd_root/custom-kept" "$confd_root/order-Z" "$confd_root/order-a" "$confd_root/removed"
printf 'd %s - - - amM:12h\n' "$confd_root" > "$cfg/confd.conf"
printf 'd %s - - - amM:12h\n' "$confd_root" > "$cfg/confd-nodir.conf"
printf 'x %s/default-kept\n' "$confd_root" > "$cfg/confd.conf.d/50-default.conf"
printf 'x %s/order-Z' "$confd_root" > "$cfg/alt.d/10-Z.conf"
printf 'x %s/order-a\n' "$confd_root" > "$cfg/alt.d/10-a.conf"
printf 'x %s/custom-kept\n' "$confd_root" > "$cfg/alt.d/50-custom.conf"
printf 'x %s/removed\n' "$confd_root" > "$cfg/alt.d/50-custom.conf.bak"
# Empty TMPCLEANER_CONF_D behaves like unset: missing $conf.d is allowed and existing $conf.d is read.
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd-nodir.conf" TMPCLEANER_CONF_D='' \
	sh "$here/tmpcleaner" --print-rules > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || [ "$(sed -n '1p' "$cfg/confd.out")" != "d $confd_root - - - amM:12h" ]; then
	echo 'FAIL: empty TMPCLEANER_CONF_D must allow a missing default .conf.d directory'
	fail=1
fi
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D='' \
	sh "$here/tmpcleaner" --print-rules --with-sources > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || ! grep -Fxq "# source: $cfg/confd.conf.d/50-default.conf" "$cfg/confd.out" ||
	! grep -Fxq "x $confd_root/default-kept" "$cfg/confd.out"; then
	echo 'FAIL: empty TMPCLEANER_CONF_D must read drop-ins from $TMPCLEANER_CONF.d'
	fail=1
fi
# Non-empty TMPCLEANER_CONF_D loads *.conf in C-locale byte order, labels # source:, and ignores $conf.d.
confd_expected=$(printf '%s\n' \
	"# source: $cfg/confd.conf" "d $confd_root - - - amM:12h" \
	"# source: $cfg/alt.d/10-Z.conf" "x $confd_root/order-Z" \
	"# source: $cfg/alt.d/10-a.conf" "x $confd_root/order-a" \
	"# source: $cfg/alt.d/50-custom.conf" "x $confd_root/custom-kept")
for confd_val in "$cfg/alt.d" "$cfg/alt.d/"; do
	status=0
	env -u LC_ALL LANG=C.UTF-8 CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$confd_val" \
		sh "$here/tmpcleaner" --print-rules --with-sources > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
	if [ "$status" -ne 0 ] || [ "$(grep -v '^$' "$cfg/confd.out" | sed -n '1,8p')" != "$confd_expected" ] ||
		grep -Fq 'default-kept' "$cfg/confd.out" || grep -Fq "$confd_root/removed" "$cfg/confd.out"; then
		echo "FAIL: TMPCLEANER_CONF_D=$confd_val must load *.conf in C-locale byte order with # source: labels and ignore default .conf.d"
		fail=1
	fi
done
# Symlink to a valid directory and empty readable directory are accepted.
ln -s "$cfg/alt.d" "$cfg/alt-link.d"
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt-link.d" \
	sh "$here/tmpcleaner" --print-rules --with-sources > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || ! grep -Fxq "# source: $cfg/alt-link.d/50-custom.conf" "$cfg/confd.out" ||
	! grep -Fxq "x $confd_root/custom-kept" "$cfg/confd.out"; then
	echo 'FAIL: symlink TMPCLEANER_CONF_D targeting a readable directory must load its drop-ins'
	fail=1
fi
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt-empty.d" \
	sh "$here/tmpcleaner" --print-rules --with-sources > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'default-kept' "$cfg/confd.out" ||
	grep -Fq '50-default.conf' "$cfg/confd.out"; then
	echo 'FAIL: empty readable TMPCLEANER_CONF_D must succeed and ignore default .conf.d'
	fail=1
fi
# A broken default $conf.d must not be touched when TMPCLEANER_CONF_D overrides it.
mv "$cfg/confd.conf.d" "$cfg/confd.conf.d.saved"
ln -s "$cfg/missing-target" "$cfg/confd.conf.d"
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt.d" \
	sh "$here/tmpcleaner" --print-rules > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || ! grep -Fxq "x $confd_root/custom-kept" "$cfg/confd.out"; then
	echo 'FAIL: valid TMPCLEANER_CONF_D must ignore a broken default .conf.d'
	fail=1
fi
rm -f "$cfg/confd.conf.d"
mv "$cfg/confd.conf.d.saved" "$cfg/confd.conf.d"
# --check --with-sources, --dry-run and real runs honor TMPCLEANER_CONF_D and never weaken what is kept.
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt.d" \
	sh "$here/tmpcleaner" --check "$confd_root/custom-kept" --with-sources > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 1 ] || [ "$(cat "$cfg/confd.out")" != "kept: $confd_root/custom-kept" ] ||
	! grep -Fxq "tmpcleaner: kept by configuration rule: x $confd_root/custom-kept" "$cfg/confd.err" ||
	! grep -Fxq "tmpcleaner: rule source: $cfg/alt.d/50-custom.conf" "$cfg/confd.err"; then
	echo 'FAIL: --check --with-sources must attribute a kept path to its TMPCLEANER_CONF_D drop-in'
	fail=1
fi
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt.d" \
	sh "$here/tmpcleaner" --check "$confd_root/default-kept" --with-sources > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || [ "$(cat "$cfg/confd.out")" != "would be removed: $confd_root/default-kept" ] ||
	! grep -Fxq "tmpcleaner: rule source: $cfg/confd.conf" "$cfg/confd.err"; then
	echo 'FAIL: --check with TMPCLEANER_CONF_D must not load exclusions from default .conf.d'
	fail=1
fi
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt.d" \
	sh "$here/tmpcleaner" --dry-run > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || ! grep -Fq "$confd_root/removed" "$cfg/confd.err" ||
	! grep -Fq "$confd_root/default-kept" "$cfg/confd.err" ||
	grep -Fq "$confd_root/custom-kept" "$cfg/confd.err" || [ ! -e "$confd_root/removed" ]; then
	echo 'FAIL: --dry-run with TMPCLEANER_CONF_D must preview custom exclusions without deleting'
	fail=1
fi
status=0
CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/alt.d" \
	sh "$here/tmpcleaner" > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$confd_root/custom-kept" ] || [ ! -e "$confd_root/order-Z" ] ||
	[ ! -e "$confd_root/order-a" ] || [ -e "$confd_root/removed" ] || [ -e "$confd_root/default-kept" ]; then
	echo 'FAIL: real run with TMPCLEANER_CONF_D must keep custom drop-in paths and clean unexcluded files'
	fail=1
fi
# Fail-closed refusal of missing, control-named missing, dangling, non-directory, and unreadable TMPCLEANER_CONF_D.
ln -s "$cfg/missing-target" "$cfg/dangling-conf.d"
touch "$cfg/file-conf.d"
confd_ctrl_missing=$(printf '%s/missing\tdir\r' "$cfg")
for confd_bad_kind in missing missing-ctrl dangling file; do
	case "$confd_bad_kind" in
		missing)
			confd_bad_path="$cfg/no-such-conf.d"
			confd_bad_shown="$cfg/no-such-conf.d"
			;;
		missing-ctrl)
			confd_bad_path="$confd_ctrl_missing"
			confd_bad_shown="$cfg/missing?dir?"
			;;
		dangling)
			confd_bad_path="$cfg/dangling-conf.d"
			confd_bad_shown="$cfg/dangling-conf.d"
			;;
		file)
			confd_bad_path="$cfg/file-conf.d"
			confd_bad_shown="$cfg/file-conf.d"
			;;
	esac
	for confd_mode in real dry check rules raw check-config; do
		case "$confd_mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$confd_root/custom-kept" ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
			check-config) set -- --check-config ;;
		esac
		rm -f "$cfg/confd.clean"
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/confd.clean" \
			TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$confd_bad_path" \
			sh "$here/tmpcleaner" "$@" > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
		expected=1; [ "$confd_mode" != check ] || expected=2
		if [ "$status" -ne "$expected" ] || [ -s "$cfg/confd.out" ] || [ -e "$cfg/confd.clean" ] ||
			[ ! -e "$confd_root/custom-kept" ] ||
			! grep -Fxq "tmpcleaner: cannot read $confd_bad_shown" "$cfg/confd.err"; then
			echo "FAIL: $confd_bad_kind TMPCLEANER_CONF_D must stop $confd_mode before cleaning"
			fail=1
		fi
	done
done
status=0
CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/confd.clean" TMPCLEANER_SUMMARY=json \
	TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/no-such-conf.d" \
	sh "$here/tmpcleaner" > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/confd.out" ] || [ -e "$cfg/confd.clean" ] ||
	! grep -Fq '"failure":"config"' "$cfg/confd.err"; then
	echo 'FAIL: missing TMPCLEANER_CONF_D must report config failure in JSON summary'
	fail=1
fi
if ! TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/no-such-conf.d" sh "$here/tmpcleaner" --help >/dev/null 2>&1; then
	echo 'FAIL: --help must still exit 0 with a missing TMPCLEANER_CONF_D'
	fail=1
fi
if [ "$(id -u)" -ne 0 ]; then
	mkdir -p "$cfg/unreadable-conf.d"
	for confd_perm in 000 400; do
		chmod "$confd_perm" "$cfg/unreadable-conf.d"
		for confd_mode in real dry check rules raw check-config; do
			case "$confd_mode" in
				real) set -- ;;
				dry) set -- --dry-run ;;
				check) set -- --check "$confd_root/custom-kept" ;;
				rules) set -- --print-rules ;;
				raw) set -- --print-in-use0 ;;
				check-config) set -- --check-config ;;
			esac
			rm -f "$cfg/confd.clean"
			status=0
			CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/confd.clean" \
				TMPCLEANER_CONF="$cfg/confd.conf" TMPCLEANER_CONF_D="$cfg/unreadable-conf.d" \
				sh "$here/tmpcleaner" "$@" > "$cfg/confd.out" 2> "$cfg/confd.err" || status=$?
			expected=1; [ "$confd_mode" != check ] || expected=2
			if [ "$status" -ne "$expected" ] || [ -s "$cfg/confd.out" ] || [ -e "$cfg/confd.clean" ] ||
				[ ! -e "$confd_root/custom-kept" ] ||
				! grep -Fxq "tmpcleaner: cannot read $cfg/unreadable-conf.d" "$cfg/confd.err"; then
				echo "FAIL: mode-$confd_perm TMPCLEANER_CONF_D must stop $confd_mode before cleaning"
				fail=1
			fi
		done
	done
	chmod 700 "$cfg/unreadable-conf.d"
fi
rm -rf "$confd_root" "$cfg/confd.conf" "$cfg/confd-nodir.conf" "$cfg/confd.conf.d" "$cfg/alt.d" "$cfg/alt-empty.d" "$cfg/alt-link.d" "$cfg/dangling-conf.d" "$cfg/file-conf.d" "$cfg/unreadable-conf.d" "$cfg/confd.out" "$cfg/confd.err" "$cfg/confd.clean"
# An aged X can clean its old child even in a probe containing only exclusions.
aged_root=$(mktemp -d "$dir/aged-X.XXXXXX")
aged_dir="$aged_root/aged directory"
mkdir "$aged_dir" "$aged_root/clean"
aged_rule="X \"$aged_dir\" - - - amM:12h"
printf 'd "%s" - - - amM:12h\n%s\n' "$aged_root" "$aged_rule" > "$cfg/aged-X.conf"
printf '%s\0' "$aged_dir/old" > "$cfg/aged-X.in"
for mode in --dry-run preview --check --check0 --print-rules rules-255 --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions; do
	old "$aged_dir/old"
	preview_option='' legacy_probe=''
	set -- "$mode"
	case "$mode" in
		preview) set --; preview_option=1 ;;
		--check) set -- --check "$aged_dir/old" ;;
		rules-255) set -- --print-rules; legacy_probe=$cfg/aged-X.probe ;;
	esac
	status=0
	TMPCLEANER_PREVIEW=$preview_option TMPFILES_SHIM_255_PROBE=$legacy_probe TMPCLEANER_CONF=$cfg/aged-X.conf \
		sh "$here/tmpcleaner" "$@" < "$cfg/aged-X.in" > "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
	if [ "$status" -ne 0 ] || [ ! -f "$aged_dir/old" ] ||
		{ [ "${1:-}" = --print-rules ] && ! grep -Fxq "$aged_rule" "$cfg/aged-X.out"; } ||
		{ [ "$mode" = --print-removable0 ] && ! cmp -s "$cfg/aged-X.in" "$cfg/aged-X.out"; }; then
		echo "FAIL: $mode must leave the aged X child in place during rule generation"
		fail=1
	fi
done
# A backend without --dry-run (systemd 255) or --tldr (254) refuses the modes that
# need them by name, before the in-use scan; systemd 256 still scans.
for mode in --dry-run dry-run-last preview --check --check0 --print-removable0 --suggest-exclusions \
	with-sources-254 check-with-sources-254 scan-256; do
	version=255 preview_option='' want_status=1 needed=256 shown=$mode
	set -- "$mode"
	case "$mode" in
		dry-run-last) set -- "--prefix=$aged_dir" --dry-run; shown=--dry-run ;;
		preview) set --; preview_option=1 shown=--dry-run ;;
		--check) set -- --check "$aged_dir/old"; want_status=2 ;;
		--check0) want_status=2 ;;
		with-sources-254) set -- --print-rules --with-sources; version=254 needed=255 shown=--with-sources ;;
		check-with-sources-254) set -- --check "$aged_dir/old" --with-sources; version=254 want_status=2 shown=--check ;;
		scan-256) set -- --dry-run; version=256 want_status=0 ;;
	esac
	rm -f "$cfg/aged-X.proc"
	status=0
	TMPCLEANER_PREVIEW=$preview_option TMPFILES_SHIM_VERSION="systemd $version" FIND_SHIM_PROC_LOG=$cfg/aged-X.proc \
		TMPCLEANER_CONF=$cfg/aged-X.conf sh "$here/tmpcleaner" "$@" < "$cfg/aged-X.in" \
		> "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
	if [ "$mode" = scan-256 ]; then
		if [ "$status" -ne 0 ] || [ ! -s "$cfg/aged-X.proc" ] || grep -Fq 'or newer' "$cfg/aged-X.err"; then
			echo 'FAIL: --dry-run on systemd 256 must still scan processes in use'
			fail=1
		fi
		continue
	fi
	diagnostic="tmpcleaner: $shown needs systemd-tmpfiles $needed or newer (found $version)"
	[ -z "$preview_option" ] || diagnostic=$(printf '%s\n%s' \
		'tmpcleaner: TMPCLEANER_PREVIEW=1: previewing only, nothing is removed' "$diagnostic")
	if [ "$status" -ne "$want_status" ] || [ -s "$cfg/aged-X.out" ] || [ -e "$cfg/aged-X.proc" ] ||
		[ "$(cat "$cfg/aged-X.err")" != "$diagnostic" ]; then
		echo "FAIL: $mode on systemd $version must name the version it needs before the in-use scan"
		fail=1
	fi
	if [ "$shown" = --dry-run ]; then
		rm -f "$cfg/aged-X.proc"
		status=0
		TMPCLEANER_SUMMARY=json TMPCLEANER_PREVIEW=$preview_option TMPFILES_SHIM_VERSION="systemd $version" \
			FIND_SHIM_PROC_LOG=$cfg/aged-X.proc TMPCLEANER_CONF=$cfg/aged-X.conf \
			sh "$here/tmpcleaner" "$@" < "$cfg/aged-X.in" > "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
		json_preview='{"tmpcleaner":"preview","exit_status":1,"failure":"error","would_remove_files":0,"would_remove_directories":0,"would_remove_bytes":0,"counts_available":false,"pressure_active":false,"partial_protection_walk":null}'
		if [ "$status" -ne "$want_status" ] || [ -s "$cfg/aged-X.out" ] || [ -e "$cfg/aged-X.proc" ] ||
			[ "$(cat "$cfg/aged-X.err")" != "$(printf '%s\n%s' "$diagnostic" "$json_preview")" ]; then
			echo "FAIL: $mode on systemd $version with TMPCLEANER_SUMMARY=json must report failure \"error\" and zero counts"
			fail=1
		fi
	fi
done
# Scan and rule-generation failures in JSON previews still report "protection".
for preview_case in STAT_SHIM_FAIL=tmp KEEP_SHIM_STATUS=73; do
	preview_partial=false
	[ "$preview_case" != STAT_SHIM_FAIL=tmp ] || preview_partial=null
	for preview_mode in --dry-run preview; do
		preview_option=''
		set -- "$preview_mode"
		if [ "$preview_mode" = preview ]; then
			set --
			preview_option=1
		fi
		status=0
		env "$preview_case" FIND_SHIM_ROOT="$dir" TMPCLEANER_SUMMARY=json TMPCLEANER_PREVIEW=$preview_option TMPFILES_SHIM_VERSION='systemd 256' \
			TMPCLEANER_CONF=$cfg/aged-X.conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
		json_preview="{\"tmpcleaner\":\"preview\",\"exit_status\":1,\"failure\":\"protection\",\"would_remove_files\":0,\"would_remove_directories\":0,\"would_remove_bytes\":0,\"counts_available\":false,\"pressure_active\":false,\"partial_protection_walk\":$preview_partial}"
		if [ "$status" -ne 1 ] || [ -s "$cfg/aged-X.out" ] ||
			[ "$(grep '^[{]' "$cfg/aged-X.err")" != "$json_preview" ]; then
			echo "FAIL: $preview_case in $preview_mode with TMPCLEANER_SUMMARY=json must report failure \"protection\" and zero counts"
			fail=1
		fi
	done
done
# An unparsable version keeps the preview: the backend itself decides.
status=0
TMPFILES_SHIM_VERSION='systemd unknown' TMPCLEANER_CONF=$cfg/aged-X.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'or newer' "$cfg/aged-X.err"; then
	echo 'FAIL: an unparsable systemd-tmpfiles version must not refuse a preview'
	fail=1
fi
# A real run on a backend without --dry-run may clean only the selected sibling.
printf 'd "%s" - - - amM:12h\n' "$aged_root/clean" >> "$cfg/aged-X.conf"
old "$aged_root/clean/old" "$aged_dir/old"
: > "$cfg/aged-X.probe"
status=0
TMPFILES_SHIM_255_PROBE=$cfg/aged-X.probe TMPCLEANER_CONF=$cfg/aged-X.conf sh "$here/tmpcleaner" "--prefix=$aged_root/clean" \
	> "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$aged_root/clean/old" ] || [ ! -f "$aged_dir/old" ] ||
	grep -Fxq "$aged_rule" "$cfg/aged-X.probe"; then
	echo 'FAIL: systemd 255 cleanup must honor its prefix and keep the aged X rule out of live validation'
	fail=1
fi
status=0
KEEP_SHIM_STATUS=73 CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/aged-X.clean TMPCLEANER_CONF=$cfg/aged-X.conf \
	sh "$here/tmpcleaner" > "$cfg/aged-X.out" 2> "$cfg/aged-X.err" || status=$?
if [ "$status" -ne 1 ] || [ -e "$cfg/aged-X.clean" ] || [ ! -f "$aged_dir/old" ]; then
	echo 'FAIL: a validation failure without a line number must stop cleanup'
	fail=1
fi
rm -rf "$aged_root" "$cfg/aged-X.conf" "$cfg/aged-X.in" "$cfg/aged-X.out" "$cfg/aged-X.err" "$cfg/aged-X.probe" "$cfg/aged-X.clean" "$cfg/aged-X.proc"
# A non-matching probe prefix used to skip user and age checks on keep lines.
field_root=$(mktemp -d "$dir/keep-field.XXXXXX")
mkdir "$field_root/keep"
old "$field_root/keep"
printf 'd %s - - - amM:12h\n' "$field_root" > "$cfg/field.conf"
mkdir -p "$cfg/field.conf.d"
for bad_line in "x $field_root/keep - nosuchuser - -" "x $field_root/keep - - - badage" \
	"X \"$field_root/keep\" - nosuchuser - amM:12h" "X \"$field_root/keep\" - - - badage" \
	"\"X\" $field_root/keep - - - badage" "\\x58 $field_root/keep - nosuchuser - amM:12h"; do
	printf '%s\n' "$bad_line" > "$cfg/field.conf.d/50-bad.conf"
	for field_mode in rules real filtered-255; do
		legacy_probe=
		case "$field_mode" in
			rules) set -- --print-rules ;;
			real) set -- ;;
			filtered-255) set -- "--exclude-prefix=$field_root/keep"; legacy_probe=$cfg/field.probe ;;
		esac
		status=0
		TMPFILES_SHIM_255_PROBE=$legacy_probe TMPCLEANER_CONF=$cfg/field.conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/field.out" 2> "$cfg/field.err" || status=$?
		if [ "$status" -ne 1 ] || [ -s "$cfg/field.out" ] ||
			[ ! -d "$field_root/keep" ] ||
			! grep -Fxq "tmpcleaner: cannot parse exclusion rule: $bad_line" "$cfg/field.err" ||
			! grep -Fxq 'tmpcleaner: an exclusion rule failed to parse; nothing was removed' "$cfg/field.err"; then
			echo "FAIL: invalid keep-rule field must stop $field_mode ($bad_line)"
			fail=1
		fi
	done
done
# The parse refusal quotes the failing keep rule with its control bytes masked.
printf 'x %s/keep - nosuch\033[2Juser - -\n' "$field_root" > "$cfg/field.conf.d/50-bad.conf"
status=0
TMPCLEANER_CONF=$cfg/field.conf sh "$here/tmpcleaner" --print-rules > "$cfg/field.out" 2> "$cfg/field.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/field.out" ] ||
	! grep -Fxq "tmpcleaner: cannot parse exclusion rule: x $field_root/keep - nosuch?[2Juser - -" "$cfg/field.err" ||
	[ -n "$(tr -d '\n' < "$cfg/field.err" | LC_ALL=C tr -dc '\001-\037\177')" ]; then
	echo 'FAIL: the exclusion parse refusal must mask control bytes in the quoted rule'
	fail=1
fi
# A raw NUL would let tmpfiles read a second record from one probe line.
printf 'x %s/keep\0# second record\n' "$field_root" > "$cfg/field.conf.d/50-bad.conf"
status=0
TMPFILES_SHIM_255_PROBE=$cfg/field.probe CLEAN_SHIM_MARKER=$cfg/field.clean TMPCLEANER_CONF=$cfg/field.conf \
	sh "$here/tmpcleaner" > "$cfg/field.out" 2> "$cfg/field.err" || status=$?
if [ "$status" -ne 1 ] || [ -e "$cfg/field.clean" ] || ! grep -Fq 'raw NUL in rule' "$cfg/field.err"; then
	echo 'FAIL: an exclusion with an ambiguous record boundary must stop cleanup'
	fail=1
fi
rm -rf "$field_root" "$cfg/field.conf" "$cfg/field.conf.d" "$cfg/field.out" "$cfg/field.err" "$cfg/field.probe" "$cfg/field.clean"
# --check-config validates every rule, drop-in, setting and filter without root, the
# in-use scan, the marker walk, /tmp usage or a preview, and records no metrics or JSON.
cc_root=$(mktemp -d "$dir/check-config.XXXXXX")
mkdir "$cc_root/job" "$cc_root/keep"
touch "$cc_root/old.txt" "$cc_root/job/old.txt"
old "$cc_root/old.txt" "$cc_root/job/old.txt" "$cc_root/job"
printf 'd %s - - - amM:12h\nx %s/keep\n' "$cc_root" "$cc_root" > "$cfg/cc.conf"
mkdir "$cfg/cc.conf.d"
# The duplicate d line draws only a notice from systemd-tmpfiles.
printf 'R %s/job - - - amM:12h\ne %s/keep - - - amM:12h\nd %s - - - amM:1h\n' "$cc_root" "$cc_root" "$cc_root" \
	> "$cfg/cc.conf.d/10-good.conf"
printf '%s\0' "$cc_root/job" > "$cfg/cc.in"
# Run --check-config with ARGS and the setting in cc_env; a /proc scan, marker walk,
# /tmp usage read, cleanup call or metrics write fails the run or leaves a file behind.
cc_run() {
	rm -f "$cfg/cc.proc" "$cfg/cc.clean" "$cfg/cc.prom"
	cc_status=0
	env TMPCLEANER_FULL_AGE=1h TMPCLEANER_METRICS="$cfg/cc.prom" \
		FIND_SHIM_PROC_LOG="$cfg/cc.proc" FIND_SHIM_FAIL=markers STAT_SHIM_FAIL=tmp DF_SHIM_STATUS=1 \
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/cc.clean" TMPCLEANER_CONF="$cfg/cc.conf" \
		"${cc_env:-TMPCLEANER_LIST=}" sh "$here/tmpcleaner" --check-config "$@" < "$cfg/cc.in" > "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
}
cc_untouched() {
	[ ! -s "$cfg/cc.out" ] && [ ! -e "$cfg/cc.proc" ] && [ ! -e "$cfg/cc.clean" ] && [ ! -e "$cfg/cc.prom" ] &&
		! grep -q '^[{]' "$cfg/cc.err" && [ -f "$cc_root/old.txt" ] && [ -f "$cc_root/job/old.txt" ]
}
for cc_case in plain prefix exclude-prefix exclude-from0 strict pressure summary; do
	cc_env=
	set --
	case "$cc_case" in
		prefix) set -- "--prefix=$cc_root/job" ;;
		exclude-prefix) set -- "--exclude-prefix=$cc_root/job" ;;
		exclude-from0) set -- --exclude-from0=- "--prefix=$cc_root" ;;
		strict) cc_env=TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 ;;
		pressure) cc_env=TMPCLEANER_FULL_PERCENT=1 ;;
		summary) cc_env=TMPCLEANER_SUMMARY=json ;;
	esac
	cc_run "$@"
	cc_env=
	if [ "$cc_status" -ne 0 ] || ! cc_untouched || grep -Fq 'tmpcleaner: cannot' "$cfg/cc.err"; then
		echo "FAIL: --check-config must accept a valid configuration with drop-ins silently and without scans ($cc_case)"
		sed 's/^/  /' "$cfg/cc.err"
		fail=1
	fi
done
for cc_bad in "d $cc_root/new - - - bogusage" "e $cc_root/other 0999 - - amM:12h" "R $cc_root/gone - - - badage" \
	"d $cc_root/new - nosuchuser - amM:12h" "zz $cc_root/new - - - amM:12h" "Q $cc_root/new - - - badage"; do
	printf '%s\n' "$cc_bad" > "$cfg/cc.conf.d/50-bad.conf"
	cc_run
	if [ "$cc_status" -ne 1 ] || ! cc_untouched ||
		! grep -Fq "tmpcleaner: cannot parse rule: $cc_bad (" "$cfg/cc.err" ||
		grep -Fq "tmpcleaner: cannot parse rule: d $cc_root " "$cfg/cc.err" ||
		! grep -Fxq 'tmpcleaner: configuration check failed' "$cfg/cc.err"; then
		echo "FAIL: --check-config must reject an invalid rule and name it ($cc_bad)"
		sed 's/^/  /' "$cfg/cc.err"
		fail=1
	fi
done
printf 'd /var/tmp/tmpcleaner-check-config - - - amM:12h\n' > "$cfg/cc.conf.d/50-bad.conf"
cc_run
if [ "$cc_status" -ne 1 ] || ! cc_untouched ||
	! grep -Fxq 'tmpcleaner: cannot safely interpret rule with in-use protection: cleanup root is outside /tmp: d /var/tmp/tmpcleaner-check-config - - - amM:12h' "$cfg/cc.err"; then
	echo 'FAIL: --check-config must reject a cleanup root outside /tmp and name it'
	fail=1
fi
rm -f "$cfg/cc.conf.d/50-bad.conf"
for cc_setting in 'TMPCLEANER_AGE=6 hours' TMPCLEANER_MARKER_DEPTH=9 TMPCLEANER_FULL_PERCENT=101 \
	TMPCLEANER_METRICS=relative.prom TMPCLEANER_SUMMARY=yaml TMPCLEANER_REQUIRE_COMPLETE_SCAN=yes; do
	cc_env=$cc_setting
	cc_run
	cc_env=
	if [ "$cc_status" -ne 1 ] || ! cc_untouched || ! grep -Fq "tmpcleaner: invalid ${cc_setting%%=*}" "$cfg/cc.err"; then
		echo "FAIL: --check-config must reject an invalid setting ($cc_setting)"
		fail=1
	fi
done
cc_run --exclude-prefix=/var/tmp
if [ "$cc_status" -ne 1 ] || ! cc_untouched ||
	! grep -Fxq 'tmpcleaner: --exclude-prefix must be under /tmp: /var/tmp' "$cfg/cc.err"; then
	echo 'FAIL: --check-config must reject an --exclude-prefix outside /tmp'
	fail=1
fi
for cc_arg in --dry-run --bogus --prefix=relative --print-rules --check0 positional --exclude-from0=-; do
	set -- "$cc_arg"
	[ "$cc_arg" != --exclude-from0=- ] || set -- --exclude-from0=- --exclude-from0=-
	cc_run "$@"
	if [ "$cc_status" -ne 2 ] || ! cc_untouched; then
		echo "FAIL: --check-config must reject unsupported arguments with exit 2 ($*)"
		fail=1
	fi
done
printf 'garbage\n' > "$cfg/cc.mountinfo"
cc_status=0
MOUNTINFO_SHIM_FILE=$cfg/cc.mountinfo TMPCLEANER_CONF=$cfg/cc.conf sh "$here/tmpcleaner" --check-config \
	> "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
if [ "$cc_status" -ne 1 ] || [ -s "$cfg/cc.out" ] ||
	! grep -Fq 'tmpcleaner: invalid mountinfo: ' "$cfg/cc.err" ||
	! grep -Fxq 'tmpcleaner: configuration check failed' "$cfg/cc.err"; then
	echo 'FAIL: --check-config must reject malformed mount information'
	fail=1
fi
# The check needs systemd-tmpfiles --create --dry-run (systemd 256).
cc_status=0
TMPFILES_SHIM_VERSION='systemd 255' TMPCLEANER_CONF=$cfg/cc.conf sh "$here/tmpcleaner" --check-config \
	> "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
if [ "$cc_status" -ne 1 ] || [ -s "$cfg/cc.out" ] ||
	[ "$(cat "$cfg/cc.err")" != 'tmpcleaner: --check-config needs systemd-tmpfiles 256 or newer (found 255)' ]; then
	echo 'FAIL: --check-config on systemd 255 must name the version it needs'
	fail=1
fi
# Backend status 73 without an error-priority or unprefixed <stdin>:N: diagnostic is an unreadable path; any other failure is not.
for cc_keep in 73 65; do
	cc_status=0
	KEEP_SHIM_STATUS=$cc_keep TMPCLEANER_CONF=$cfg/cc.conf sh "$here/tmpcleaner" --check-config \
		> "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
	cc_want=0; [ "$cc_keep" = 73 ] || cc_want=1
	if [ "$cc_status" -ne "$cc_want" ] || [ -s "$cfg/cc.out" ]; then
		echo "FAIL: --check-config must exit $cc_want on backend status $cc_keep without a rule diagnostic"
		fail=1
	fi
done
for cc_pri in 28 29; do
	cc_notice=$(printf '<%s><stdin>:2: Duplicate line for path "%s", ignoring.\n<27>Failed to open directory "%s/secret": Permission denied' "$cc_pri" "$cc_root" "$cc_root")
	cc_status=0
	KEEP_SHIM_STATUS=73 KEEP_SHIM_ERR=$cc_notice TMPCLEANER_CONF=$cfg/cc.conf sh "$here/tmpcleaner" --check-config \
		> "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
	if [ "$cc_status" -ne 0 ] || [ -s "$cfg/cc.out" ] || [ -s "$cfg/cc.err" ]; then
		echo "FAIL: --check-config must accept status 73 with only non-error <stdin>:N: notices and permission denials (<$cc_pri>)"
		fail=1
	fi
done
cc_mixed_err=$(printf '<29><stdin>:1: Duplicate line for path "%s", ignoring.\n<27><stdin>:2: Invalid rule' "$cc_root")
for cc_err_name in prefixed unprefixed mixed; do
	case "$cc_err_name" in
		prefixed) cc_err='<27><stdin>:2: Invalid rule'; cc_want_msg="tmpcleaner: cannot parse rule: x $cc_root/keep (Invalid rule)" ;;
		unprefixed) cc_err='<stdin>:2: Invalid rule'; cc_want_msg="tmpcleaner: cannot parse rule: x $cc_root/keep" ;;
		mixed) cc_err=$cc_mixed_err; cc_want_msg="tmpcleaner: cannot parse rule: x $cc_root/keep (Invalid rule)" ;;
	esac
	cc_status=0
	KEEP_SHIM_STATUS=73 KEEP_SHIM_ERR=$cc_err TMPCLEANER_CONF=$cfg/cc.conf sh "$here/tmpcleaner" --check-config \
		> "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
	if [ "$cc_status" -ne 1 ] || [ -s "$cfg/cc.out" ] ||
		! grep -Fxq "$cc_want_msg" "$cfg/cc.err" ||
		grep -Fq "tmpcleaner: cannot parse rule: d $cc_root " "$cfg/cc.err" ||
		! grep -Fxq 'tmpcleaner: a rule failed to parse' "$cfg/cc.err" ||
		! grep -Fxq 'tmpcleaner: configuration check failed' "$cfg/cc.err"; then
		echo "FAIL: --check-config must reject status 73 with an error <stdin>:N: diagnostic and name the rule ($cc_err_name)"
		fail=1
	fi
done
# TMPCLEANER_CONF_D lets --check-config validate a staged main config against a live drop-in
# directory (catching cross-file conflicts such as d vs X-glob narrowing) or a candidate drop-in
# directory against an existing main config without building a synthetic *.conf.d tree.
mkdir -p "$cc_root/job-free/cache" "$cfg/cc-live.d" "$cfg/cc-cand.d"
printf 'd %s - - - amM:12h\n' "$cc_root" > "$cfg/cc-staged.tmp"
printf 'x %s/keep\n' "$cc_root" > "$cfg/cc-live.d/10-good.conf"
rm -f "$cfg/cc.proc" "$cfg/cc.clean" "$cfg/cc.prom"
cc_status=0
env TMPCLEANER_FULL_AGE=1h TMPCLEANER_METRICS="$cfg/cc.prom" \
	FIND_SHIM_PROC_LOG="$cfg/cc.proc" FIND_SHIM_FAIL=markers STAT_SHIM_FAIL=tmp DF_SHIM_STATUS=1 \
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/cc.clean" \
	TMPCLEANER_CONF="$cfg/cc-staged.tmp" TMPCLEANER_CONF_D="$cfg/cc-live.d" \
	sh "$here/tmpcleaner" --check-config > "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
if [ "$cc_status" -ne 0 ] || ! cc_untouched || grep -Fq 'tmpcleaner: cannot' "$cfg/cc.err"; then
	echo 'FAIL: --check-config must accept a valid staged main file combined with live TMPCLEANER_CONF_D'
	sed 's/^/  /' "$cfg/cc.err"
	fail=1
fi
printf 'd "%s/job-free" - - - mM:1h\n' "$cc_root" > "$cfg/cc-staged.tmp"
printf 'X "%s/job-*/cache"\n' "$cc_root" > "$cfg/cc-live.d/50-cache.conf"
rm -f "$cfg/cc.proc" "$cfg/cc.clean" "$cfg/cc.prom"
cc_status=0
env FIND_SHIM_PROC_LOG="$cfg/cc.proc" FIND_SHIM_FAIL=markers STAT_SHIM_FAIL=tmp DF_SHIM_STATUS=1 \
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/cc.clean" \
	TMPCLEANER_CONF="$cfg/cc-staged.tmp" \
	sh "$here/tmpcleaner" --check-config > "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
if [ "$cc_status" -ne 0 ] || ! cc_untouched; then
	echo 'FAIL: staged main file alone without a sibling .conf.d should pass --check-config before combining drop-ins'
	fail=1
fi
rm -f "$cfg/cc.proc" "$cfg/cc.clean" "$cfg/cc.prom"
cc_status=0
env FIND_SHIM_PROC_LOG="$cfg/cc.proc" FIND_SHIM_FAIL=markers STAT_SHIM_FAIL=tmp DF_SHIM_STATUS=1 \
	CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER="$cfg/cc.clean" \
	TMPCLEANER_CONF="$cfg/cc-staged.tmp" TMPCLEANER_CONF_D="$cfg/cc-live.d" \
	sh "$here/tmpcleaner" --check-config > "$cfg/cc.out" 2> "$cfg/cc.err" || cc_status=$?
if [ "$cc_status" -ne 1 ] || ! cc_untouched ||
	! grep -Fq 'cannot narrow X glob across a directory age rule' "$cfg/cc.err" ||
	! grep -Fxq 'tmpcleaner: configuration check failed' "$cfg/cc.err"; then
	echo 'FAIL: --check-config with TMPCLEANER_CONF_D must catch cross-file d/X-glob conflicts between staged main and live drop-ins'
	sed 's/^/  /' "$cfg/cc.err"
	fail=1
fi
printf 'd %s/new - - - bogusage\n' "$cc_root" > "$cfg/cc-cand.d/50-bad.conf"
cc_env="TMPCLEANER_CONF_D=$cfg/cc-cand.d"
cc_run
cc_env=
if [ "$cc_status" -ne 1 ] || ! cc_untouched ||
	! grep -Fq "tmpcleaner: cannot parse rule: d $cc_root/new - - - bogusage (" "$cfg/cc.err" ||
	! grep -Fxq 'tmpcleaner: configuration check failed' "$cfg/cc.err"; then
	echo 'FAIL: --check-config with TMPCLEANER_CONF_D must reject an invalid rule in a candidate drop-in directory'
	sed 's/^/  /' "$cfg/cc.err"
	fail=1
fi
cc_env="TMPCLEANER_CONF_D=$cfg/cc-missing.d"
cc_run
cc_env=
if [ "$cc_status" -ne 1 ] || ! cc_untouched ||
	! grep -Fxq "tmpcleaner: cannot read $cfg/cc-missing.d" "$cfg/cc.err"; then
	echo 'FAIL: --check-config must reject a missing TMPCLEANER_CONF_D'
	fail=1
fi
rm -rf "$cc_root" "$cfg/cc.conf" "$cfg/cc.conf.d" "$cfg/cc-staged.tmp" "$cfg/cc-live.d" "$cfg/cc-cand.d" "$cfg/cc.in" "$cfg/cc.out" "$cfg/cc.err" "$cfg/cc.proc" "$cfg/cc.clean" "$cfg/cc.prom" "$cfg/cc.mountinfo"
# The keep-rule probe uses the real parser. A glob match it cannot open must not
# be reported as a parse failure.
unread_root=$(mktemp -d "$dir/unread-keep.XXXXXX")
mkdir "$unread_root/private-abc"
chmod 000 "$unread_root/private-abc"
printf 'X %s/private-* - - - amM:12h\n' "$unread_root" > "$cfg/unread.cat"
status=0
CAT_SHIM_OUT=$cfg/unread.cat TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules \
	> "$cfg/unread.out" 2> "$cfg/unread.err" || status=$?
chmod 700 "$unread_root/private-abc"
if [ "$status" -ne 0 ] ||
	grep -Fq 'an exclusion rule failed to parse' "$cfg/unread.err" ||
	! grep -Fxq "X $unread_root/private-* - - - amM:12h" "$cfg/unread.out"; then
	echo 'FAIL: unreadable glob keep target must not fail a preview as a parse error'
	fail=1
fi
rm -rf "$unread_root" "$cfg/unread.cat" "$cfg/unread.out" "$cfg/unread.err"
# Nested mount roots cannot bypass the /tmp-only inode index or -xdev walk.
cat > "$cfg/mount-roots.sh" <<'MOUNT_TEST'
set -eu
here=$1 dir=$2 cfg=$3
# The outer test shell stays live but its /proc references are denied in this
# user namespace. All holders for the mount checks are in this shell's tree.
export FIND_SHIM_TEST_PID=$$
root=$dir/mount-roots
bind_dir="$dir/bind.[ab]"
mkdir -p "$root/tmpfs" "$root/source" "$bind_dir" "$dir/bind.a"
touch "$root/source/file" "$root/bind-file"
mount --make-rprivate /
# Keep any existing submounts, including locked ones, when mounting /tmp itself.
mount --rbind /tmp /tmp
mount -t tmpfs tmpfs "$root/tmpfs"
printf 'held\n' > "$root/tmpfs/held"
touch -d '13 hours ago' "$root/tmpfs/held"
exec 3< "$root/tmpfs/held"
mount --bind "$root/source" "$bind_dir"
mount --bind "$root/source/file" "$root/bind-file"
escaped="$root/space $(printf '\t\nx')\040"
mkdir "$escaped"
mount -t tmpfs tmpfs "$escaped"
ln -s "$escaped" "$root/escaped-alias"
for path in "$root/tmpfs" "$root/tmpfs/missing/deeper" "$bind_dir" "$root/bind-file" "$root/escaped-alias"; do
	printf 'd %s - - - amM:12h\n' "$path" > "$cfg/mount.conf"
	for mode in real dry check rules raw; do
		case "$mode" in
			real) set -- "--prefix=$path" ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$root/tmpfs/held" ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
		esac
		status=0
		CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/mount.clean TMPCLEANER_CONF=$cfg/mount.conf \
			sh "$here/tmpcleaner" "$@" > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
		expected=1; [ "$mode" != check ] || expected=2
		[ "$status" -eq "$expected" ] && [ ! -s "$cfg/mount.out" ] && [ ! -e "$cfg/mount.clean" ] &&
			grep -Fq 'cleanup root crosses a nested /tmp mount' "$cfg/mount.err" || {
			cat "$cfg/mount.err"; echo "FAIL: nested mount root must fail before cleanup ($mode: $path)"; exit 1;
		}
	done
done
printf 'd /tmp - - - amM:12h\nx %s/tmpfs\n' "$root" > "$cfg/mount.conf"
TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out"
grep -Fxq "x $root/tmpfs" "$cfg/mount.out"
[ "$(cat "$root/tmpfs/held")" = held ]
exec 4< "$bind_dir/file"
TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/mount.out"
if ! grep -Fzxq "$root/source/file" "$cfg/mount.out" ||
	grep -Fzxq -e "$bind_dir/file" -e "$root/bind-file" "$cfg/mount.out"; then
	echo 'FAIL: only the backing path of a held bind-mounted file belongs in the inode inventory'; exit 1
fi
mkdir "$root/source/deep"
touch "$root/source/.tmpcleaner-keep" "$root/source/deep/.tmpcleaner-keep" "$dir/bind.a/.tmpcleaner-keep"
TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --print-markers0 > "$cfg/mount.out" 2> "$cfg/mount.err"
if ! grep -Fzxq "$dir/bind.a" "$cfg/mount.out" || grep -Fzxq "$bind_dir" "$cfg/mount.out" ||
	grep -Fq "$bind_dir/deep/.tmpcleaner-keep" "$cfg/mount.err"; then
	echo 'FAIL: both marker walks must prune the literal bind mount and scan its sibling'; exit 1
fi
rm -f "$root/source/.tmpcleaner-keep" "$root/source/deep/.tmpcleaner-keep" "$dir/bind.a/.tmpcleaner-keep"
mkdir -p "$root/parent/submount"
mount --bind "$root/source" "$root/parent/submount"
printf 'X "%s/parent/sub*/deep" - - - mM:1h\n' "$root" > "$cfg/mount.conf"
status=0
CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/mount.clean TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
if [ "$status" -ne 1 ] || [ -e "$cfg/mount.clean" ] || ! grep -Fq 'cleanup root crosses a nested /tmp mount' "$cfg/mount.err"; then
	echo 'FAIL: an X glob must refuse a directory below a bind mount before cleanup'; exit 1
fi
bad_nested="$root/parent/submount/$(printf 'bad\nname')"
touch -d '13 hours ago' "$bad_nested" "$root/parent/submount" "$root/parent"
printf 'd %s - - - amM:12h\n' "$root/parent" > "$cfg/mount.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --check "$root/parent" 2> "$cfg/mount.err") || status=$?
[ "$status" -eq 1 ] && [ "$check_out" = "kept: $root/parent" ] || {
	cat "$cfg/mount.err"; echo "FAIL: --check must stay on /tmp mount instead of descending into nested mountpoint"; exit 1
}
status=0
printf '%s\0' "$root/parent" | TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
printf 'kept\0%s\0' "$root/parent" > "$cfg/mount.expected"
[ "$status" -eq 1 ] && cmp -s "$cfg/mount.expected" "$cfg/mount.out" && [ ! -s "$cfg/mount.err" ] || {
	cat "$cfg/mount.err"; echo "FAIL: --check0 must stay on /tmp mount instead of descending into nested mountpoint"; exit 1
}
status=0
check_out=$(TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --check "$root/parent/submount" 2> "$cfg/mount.err") || status=$?
[ "$status" -eq 1 ] && [ "$check_out" = "kept: $root/parent/submount" ] &&
	[ "$(cat "$cfg/mount.err")" = 'tmpcleaner: kept because it is on a nested /tmp mount' ] || {
	cat "$cfg/mount.err"; echo "FAIL: --check must treat nested mountpoint itself as kept without walking it"; exit 1
}
status=0
printf '%s\0%s\0' "$root/parent" "$root/parent/submount" | TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
printf 'kept\0%s\0kept\0%s\0' "$root/parent" "$root/parent/submount" > "$cfg/mount.expected"
[ "$status" -eq 1 ] && cmp -s "$cfg/mount.expected" "$cfg/mount.out" && [ ! -s "$cfg/mount.err" ] || {
	cat "$cfg/mount.err"; echo "FAIL: --check0 must keep nested mountpoints without walking their foreign entries"; exit 1
}
touch "$root/source/disappears"
CLEAN_SHIM_POST_UNLINK=$root/source/disappears TMPCLEANER_LIST=nul TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" > "$cfg/mount.out" 2> "$cfg/mount.err"
if [ -e "$root/source/disappears" ] || [ -s "$cfg/mount.out" ]; then
	echo 'FAIL: removing a file behind a bind mount must not produce a removal record'; exit 1
fi
MOUNT_TEST
if unshare -rm true 2>/dev/null; then
	if ! unshare -rm sh "$cfg/mount-roots.sh" "$here" "$dir" "$cfg"; then fail=1; fi
else
	echo 'SKIP: nested mount roots (unshare -rm is not permitted or unavailable)'
fi
rm -rf "$dir/bind.[ab]" "$dir/bind.a"
# Exercise both marker depths and literal mount names without a mount namespace.
marker_mount="$dir/scan.[ab]"
marker_sibling=$dir/scan.a
escaped_mount="$dir/scan' \\040$tab$nl"
mkdir -p "$marker_mount/deep" "$marker_sibling" "$escaped_mount"
touch "$marker_mount/.tmpcleaner-keep" "$marker_mount/deep/.tmpcleaner-keep" \
	"$marker_sibling/.tmpcleaner-keep" "$escaped_mount/.tmpcleaner-keep"
ln "$dir/open a%b.txt" "$marker_mount/held"
ln "$dir/open a%b.txt" "$marker_sibling/held"
printf '%s\n' '1 1 0:1 / /tmp rw - tmpfs tmpfs rw' \
	"2 1 0:1 /source $marker_mount rw - tmpfs tmpfs rw" \
	"3 1 0:1 /file $dir/scan'\040\134040\011\012/.tmpcleaner-keep rw - tmpfs tmpfs rw" > "$cfg/mount.walks"
# The mounted directory has brackets in its name. An alias also exercises a literal root.
ln -s "$marker_mount" "$dir/mount-alias"
for rule_type in x X; do
	age=mM:1h
	if [ "$rule_type" = X ] && [ "$backend_major" -ge 262 ]; then age=-; fi
	for mount_rule in "$dir/mount-alias/deep" "$dir/scan.*/deep" "$dir/mount-alias/deep/*"; do
		printf 'd "%s" - - - mM:1h\n%s "%s" - - - %s\n' "$dir" "$rule_type" "$mount_rule" "$age" > "$cfg/mount.conf"
		status=0
		MOUNTINFO_SHIM_FILE=$cfg/mount.walks CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/mount.clean TMPCLEANER_CONF=$cfg/mount.conf \
			sh "$here/tmpcleaner" > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
		if [ "$status" -ne 1 ] || [ -s "$cfg/mount.out" ] || [ -e "$cfg/mount.clean" ] ||
			! grep -Fq 'cleanup root crosses a nested /tmp mount' "$cfg/mount.err"; then
			echo "FAIL: $rule_type must refuse a same-device bind mount ($mount_rule, age $age)"
			fail=1
		fi
	done
done
rm -f "$dir/mount-alias"
printf 'd /tmp - - - amM:12h\n' > "$cfg/mount.conf"
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.walks TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-in-use0 > "$cfg/mount.out" 2> "$cfg/mount.err" ||
	! grep -Fzxq "$marker_sibling/held" "$cfg/mount.out" || grep -Fzxq "$marker_mount/held" "$cfg/mount.out"; then
	echo 'FAIL: the inode walk must prune a same-device mount and retain its literal sibling'
	fail=1
fi
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.walks TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-markers0 > "$cfg/mount.out" 2> "$cfg/mount.err" ||
	! grep -Fzxq "$marker_sibling" "$cfg/mount.out" || grep -Fzxq "$marker_mount" "$cfg/mount.out" ||
	! ESCAPED=$escaped_mount LC_ALL=C gawk 'BEGIN { RS = "\0" } $0 == ENVIRON["ESCAPED"] { exit 1 }' "$cfg/mount.out" ||
	grep -Fq "$marker_mount/deep/.tmpcleaner-keep" "$cfg/mount.err"; then
	echo 'FAIL: marker walks must skip literal nested directories and file mountpoints'
	fail=1
fi
printf '4 1 0:1 /source %s rw - tmpfs tmpfs rw\n' "$dir" >> "$cfg/mount.walks"
status=0
MOUNTINFO_SHIM_FILE=$cfg/mount.walks TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/mount.out" ] || ! grep -Fq 'cleanup root crosses a nested /tmp mount' "$cfg/mount.err"; then
	echo 'FAIL: an imported X below the mounted test directory must be refused'
	fail=1
fi
if ! CAT_SHIM_OUT=/dev/null MOUNTINFO_SHIM_FILE=$cfg/mount.walks TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-markers0 > "$cfg/mount.out" 2> "$cfg/mount.err" ||
	grep -Fzxq "$marker_sibling" "$cfg/mount.out"; then
	echo 'FAIL: the active marker walk must prune a mount immediately below /tmp'
	fail=1
fi
rm -rf "$marker_mount" "$marker_sibling" "$escaped_mount" "$cfg/mount.walks"
# Every check_entries() find walk passes -xdev on checked directories.
xdev_root=$(mktemp -d "$dir/check-xdev.XXXXXX")
xdev_dir=$xdev_root/target
mkdir -p "$xdev_dir/sub"
touch "$xdev_dir/sub/old"
old "$xdev_dir/sub/old" "$xdev_dir/sub" "$xdev_dir"
printf 'd %s - - - amM:12h\n' "$xdev_root" > "$cfg/xdev.conf"
status=0
xdev_out=$(shim env FIND_SHIM_XDEV_CHECK="$xdev_dir" TMPCLEANER_CONF="$cfg/xdev.conf" \
	sh "$here/tmpcleaner" --check "$xdev_dir" 2>"$cfg/xdev.err") || status=$?
if [ "$status" -ne 0 ] || [ "$xdev_out" != "would be removed: $xdev_dir" ] || [ -s "$cfg/xdev.err" ]; then
	echo "FAIL: --check directory walks must pass -xdev to find"
	fail=1
fi
status=0
xdev0_out=$(printf '%s\0' "$xdev_dir" | shim env FIND_SHIM_XDEV_CHECK="$xdev_dir" TMPCLEANER_CONF="$cfg/xdev.conf" \
	sh "$here/tmpcleaner" --check0 2>"$cfg/xdev.err" | tr '\0' ' ') || status=$?
if [ "$status" -ne 0 ] || [ "$xdev0_out" != "removed $xdev_dir " ] || [ -s "$cfg/xdev.err" ]; then
	echo "FAIL: --check0 directory walks must pass -xdev to find"
	fail=1
fi
rm -rf "$xdev_root" "$cfg/xdev.conf" "$cfg/xdev.err"
# Simulate a mount on the same filesystem even when mount namespaces are unavailable.
nested_tree=$(mktemp -d "$dir/nested-check.XXXXXX")
nested_sim=$nested_tree/parent
mkdir -p "$nested_sim/submount/priv/deep" "$nested_sim/submount/dir" "$nested_sim/submount/locked"
touch "$nested_sim/plain" "$nested_sim/submount/$(printf 'bad\nname')" "$nested_sim/submount/dir/file" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv/deep/leaf"
old "$nested_sim/plain" "$nested_sim/submount/$(printf 'bad\nname')" "$nested_sim/submount/dir/file" "$nested_sim/submount/dir" "$nested_sim/submount/priv/deep/leaf" "$nested_sim/submount/priv/deep" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv" "$nested_sim/submount/locked" "$nested_sim/submount" "$nested_sim"
chmod 111 "$nested_sim/submount/priv"
chmod 000 "$nested_sim/submount/locked"
printf 'd %s - - - amM:12h\n' "$nested_tree" > "$cfg/nested-check.conf"
gawk -v p="$nested_sim/submount" 'NR == 1 { print; print "998 1 0:98 / " p " rw - tmpfs tmpfs rw"; print "997 998 0:97 / " p "/priv/deep rw - tmpfs tmpfs rw"; next } { print }' \
	/proc/self/mountinfo > "$cfg/mount.nested"
touch "$nested_tree/.tmpcleaner-keep"
printf '999 1 0:98 /file %s/.tmpcleaner-keep rw - tmpfs tmpfs rw\n' "$nested_tree" >> "$cfg/mount.nested"
status=0
check_out=$(MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check "$nested_sim/plain" 2> "$cfg/nested.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $nested_sim/plain" ] ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/nested.err"; then
	echo 'FAIL: a mounted marker file must neither protect its parent nor be reported as expired'
	fail=1
fi
for check_target in "$nested_sim/submount" "$nested_sim/submount/dir" "$nested_sim/submount/locked" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv/deep/leaf"; do
	status=0
	check_out=$(MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
		sh "$here/tmpcleaner" --check "$check_target" 2> "$cfg/nested.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $check_target" ] ||
		[ "$(cat "$cfg/nested.err")" != 'tmpcleaner: kept because it is on a nested /tmp mount' ]; then
		echo "FAIL: --check must treat nested mount target as kept without foreign walk ($check_target)"
		fail=1
	fi
done
status=0
check_out=$(MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check "$nested_sim" 2> "$cfg/nested.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $nested_sim" ]; then
	echo 'FAIL: checking the mount parent must keep it without reading foreign entries'
	fail=1
fi
status=0
printf '%s\0' "$nested_sim/plain" "$nested_sim/submount" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv/deep/leaf" "$nested_sim" |
	MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check0 > "$cfg/nested.out" 2> "$cfg/nested.err" || status=$?
printf 'removed\0%s\0kept\0%s\0kept\0%s\0kept\0%s\0kept\0%s\0' "$nested_sim/plain" "$nested_sim/submount" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv/deep/leaf" "$nested_sim" > "$cfg/nested.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/nested.expected" "$cfg/nested.out" || [ -s "$cfg/nested.err" ]; then
	echo "FAIL: --check0 must keep paths on a nested /tmp mount without descending into foreign entries"
	fail=1
fi
status=0
printf '%s\0' "$nested_sim/plain" "$nested_sim/submount" "$nested_sim/submount/locked" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv/deep/leaf" "$nested_sim" |
	MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check0 --with-reasons > "$cfg/nested.out" 2> "$cfg/nested.err" || status=$?
printf 'removed\0%s\0\0kept\0%s\0nested-mount\0kept\0%s\0nested-mount\0kept\0%s\0nested-mount\0kept\0%s\0nested-mount\0kept\0%s\0holds-mount\0' \
	"$nested_sim/plain" "$nested_sim/submount" "$nested_sim/submount/locked" "$nested_sim/submount/priv/child" "$nested_sim/submount/priv/deep/leaf" "$nested_sim" > "$cfg/nested.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/nested.expected" "$cfg/nested.out" || [ -s "$cfg/nested.err" ]; then
	echo "FAIL: --check0 --with-reasons must report nested-mount and holds-mount without descending into foreign entries"
	fail=1
fi
status=0
printf '%s\0' "$nested_sim/plain" "$nested_sim/submount" "$nested_sim" |
	MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check0 --with-reasons "--exclude-prefix=$nested_sim" > "$cfg/nested.out" 2> "$cfg/nested.err" || status=$?
printf 'kept\0%s\0exclude-prefix\0kept\0%s\0exclude-prefix\0kept\0%s\0exclude-prefix\0' \
	"$nested_sim/plain" "$nested_sim/submount" "$nested_sim" > "$cfg/nested.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/nested.expected" "$cfg/nested.out" || [ -s "$cfg/nested.err" ]; then
	echo "FAIL: --check0 --with-reasons must prefer exclude-prefix over nested-mount and holds-mount"
	fail=1
fi
status=0
printf '%s\0' "$nested_sim/submount/priv/child" |
	AWK_SHIM_MARKER=$cfg/nested-small.awk MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check0 > "$cfg/nested.out" 2> "$cfg/nested.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/nested.err" ] || [ ! -s "$cfg/nested-small.awk" ]; then
	echo "FAIL: --check0 must record awk invocations for a single path under a nested /tmp mount"
	fail=1
fi
: > "$cfg/nested.paths"
: > "$cfg/nested.expected"
i=0
while [ "$i" -lt 50 ]; do
	case "$((i % 3))" in
		0) target=$nested_sim/plain; verdict=removed ;;
		1) target=$nested_sim/submount; verdict=kept ;;
		*) target=$nested_sim/submount/priv/child; verdict=kept ;;
	esac
	printf '%s\0' "$target" >> "$cfg/nested.paths"
	printf '%s\0%s\0' "$verdict" "$target" >> "$cfg/nested.expected"
	i=$((i + 1))
done
status=0
AWK_SHIM_MARKER=$cfg/nested-many.awk MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --check0 < "$cfg/nested.paths" > "$cfg/nested.out" 2> "$cfg/nested.err" || status=$?
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/nested.expected" "$cfg/nested.out" || [ -s "$cfg/nested.err" ] ||
	[ "$(wc -l < "$cfg/nested-small.awk")" -ne "$(wc -l < "$cfg/nested-many.awk")" ]; then
	echo "FAIL: --check0 must keep constant awk invocations when nested /tmp mounts exist"
	fail=1
fi
chmod 700 "$nested_sim/submount/priv" "$nested_sim/submount/locked"
printf '%s\0' "$nested_sim/plain" > "$cfg/nested.expected"
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --print-removable0 > "$cfg/nested.out" 2> "$cfg/nested.err" ||
	! cmp -s "$cfg/nested.expected" "$cfg/nested.out"; then
	echo 'FAIL: the removable inventory must omit a mount, its descendants and its blocked parent'
	fail=1
fi
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --dry-run >/dev/null 2> "$cfg/nested.err" ||
	! grep -Fxq 'tmpcleaner: would remove 1 files and 0 directories (about 0 bytes)' "$cfg/nested.err"; then
	echo 'FAIL: the preview summary must count only the removable sibling of a mount'
	fail=1
fi
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
	sh "$here/tmpcleaner" --suggest-exclusions > "$cfg/nested.out" 2> "$cfg/nested.err" ||
	! grep -Fxq "# 1 entries would be removed under $nested_sim" "$cfg/nested.out"; then
	echo 'FAIL: suggestions must omit a mount and its descendants from the parent count'
	fail=1
fi
for summary in '' json; do
	touch "$nested_sim/submount/disappears" "$nested_sim/plain"
	old "$nested_sim/plain"
	if ! MOUNTINFO_SHIM_FILE=$cfg/mount.nested TMPCLEANER_CONF=$cfg/nested-check.conf \
		TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=$summary CLEAN_SHIM_POST_UNLINK=$nested_sim/submount/disappears \
		sh "$here/tmpcleaner" "--exclude-prefix=$nested_sim/submount" > "$cfg/nested.out" 2> "$cfg/nested.err" ||
		[ -e "$nested_sim/submount/disappears" ] || ! cmp -s "$cfg/nested.expected" "$cfg/nested.out"; then
		echo 'FAIL: a disappearance behind a mount must not enter either snapshot removal list'
		fail=1
	fi
done
ln -s . "$nested_tree/alias"
# Select the alias root while keeping the fixtures younger than its cleanup age.
printf 'd %s/alias/parent - - - amM:30d\n' "$nested_tree" > "$cfg/nested-check.conf"
touch "$nested_sim/submount/disappears"
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.nested FIND_SHIM_CHECK_LOG=$cfg/nested.walks TMPCLEANER_CONF=$cfg/nested-check.conf \
	TMPCLEANER_LIST=nul CLEAN_SHIM_POST_UNLINK=$nested_sim/submount/disappears sh "$here/tmpcleaner" "--prefix=$nested_tree/alias" \
	> "$cfg/nested.out" 2> "$cfg/nested.err" || ! grep -Fxq "$nested_sim" "$cfg/nested.walks" ||
	[ -e "$nested_sim/submount/disappears" ] || [ -s "$cfg/nested.out" ]; then
	echo 'FAIL: a snapshot reached through a symlinked parent must prune the same mount'
	fail=1
fi
rm -rf "$nested_tree" "$cfg/nested-check.conf" "$cfg/mount.nested" "$cfg/nested.err" "$cfg/nested.out" "$cfg/nested.expected" "$cfg/nested.paths" "$cfg/nested.walks" "$cfg/nested-small.awk" "$cfg/nested-many.awk"
gawk '$5 !~ /^\/tmp\//' /proc/self/mountinfo > "$cfg/mount.none"
status=0
printf '%s\0' "$dir/old.txt" "$dir/new.txt" |
	MOUNTINFO_SHIM_FILE=$cfg/mount.none TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'removed\0%s\0kept\0%s\0' "$dir/old.txt" "$dir/new.txt" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo 'FAIL: --check0 must judge batches when mountinfo lists no nested /tmp mounts'
	fail=1
fi
rm -f "$cfg/mount.none" "$cfg/check0.out" "$cfg/check0.err" "$cfg/check0.expected"
# The kernel leaves control bytes other than tab and newline unescaped in mountinfo.
raw_tree=$(mktemp -d "$dir/raw-mount.XXXXXX")
raw_mnt=$raw_tree/raw$(printf '\001')mount
mkdir "$raw_mnt"
touch "$raw_mnt/file"
old "$raw_mnt/file" "$raw_mnt" "$raw_tree"
printf 'd %s - - - amM:12h\n' "$raw_tree" > "$cfg/mount.raw.conf"
cat /proc/self/mountinfo > "$cfg/mount.rawout"
printf '996 1 0:96 / /media/raw\001label rw,nosuid - fuse.raw\001type raw\001source rw\n' >> "$cfg/mount.rawout"
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.rawout TMPCLEANER_CONF=$cfg/mount.raw.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" ||
	! grep -Fq "d $raw_tree - - - amM:12h" "$cfg/mount.out" || [ -s "$cfg/mount.err" ]; then
	echo 'FAIL: a raw control byte in a mount outside /tmp must not stop the run'
	fail=1
fi
cp -- "$cfg/mount.rawout" "$cfg/mount.rawnest"
printf '995 1 0:95 / %s rw - tmpfs raw\001tmpfs rw\n' "$raw_mnt" >> "$cfg/mount.rawnest"
status=0
check_out=$(MOUNTINFO_SHIM_FILE=$cfg/mount.rawnest TMPCLEANER_CONF=$cfg/mount.raw.conf \
	sh "$here/tmpcleaner" --check "$raw_mnt/file" 2> "$cfg/mount.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $raw_tree/raw?mount/file" ] ||
	[ "$(cat "$cfg/mount.err")" != 'tmpcleaner: kept because it is on a nested /tmp mount' ]; then
	echo 'FAIL: a nested /tmp mount whose name holds a raw control byte must still be pruned'
	fail=1
fi
rm -rf "$raw_tree" "$cfg/mount.raw.conf" "$cfg/mount.rawout" "$cfg/mount.rawnest" "$cfg/mount.out" "$cfg/mount.err"
# Mountinfo read errors, empty files and partial malformed records fail closed.
printf 'd %s - - - amM:12h\n' "$dir" > "$cfg/mount.conf"
: > "$cfg/mount.empty"
head -n 1 /proc/self/mountinfo > "$cfg/mount.truncated"
printf '1 2 0:1 / /tmp/truncated rw - tmpfs\n' >> "$cfg/mount.truncated"
printf '1 2 0:1 / /tmp rw - tmpfs tmpfs rw\n' > "$cfg/mount.invalid"
printf '%s\n' '2 1 0:1 / /tmp/bad\007mount rw - tmpfs tmpfs rw' >> "$cfg/mount.invalid"
for mount_info in "$cfg/mount.missing" "$cfg/mount.empty" "$cfg/mount.truncated" "$cfg/mount.invalid"; do
	for mode in real dry check rules raw; do
		case "$mode" in
			real) set -- ;;
			dry) set -- --dry-run ;;
			check) set -- --check "$dir/old.txt" ;;
			rules) set -- --print-rules ;;
			raw) set -- --print-in-use0 ;;
		esac
		status=0
		MOUNTINFO_SHIM_FILE=$mount_info STAT_SHIM_FAIL=tmp CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/mount.clean \
			TMPCLEANER_CONF=$cfg/mount.conf sh "$here/tmpcleaner" "$@" > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
		expected=1; [ "$mode" != check ] || expected=2
		expected_err=mountinfo; [ "$mount_info" != "$cfg/mount.invalid" ] || expected_err='invalid mountinfo path'
		if [ "$status" -ne "$expected" ] || [ -s "$cfg/mount.out" ] || [ -e "$cfg/mount.clean" ] ||
			! grep -Fq "$expected_err" "$cfg/mount.err"; then
			echo "FAIL: mountinfo failure must stop $mode before cleanup ($mount_info)"
			fail=1
		fi
	done
done
printf '1 2 0:1 / /tmp rw - tmpfs  rw\n' > "$cfg/mount.emptysrc"
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.emptysrc TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" ||
	! grep -Fq "d $dir - - - amM:12h" "$cfg/mount.out" || [ -s "$cfg/mount.err" ]; then
	echo 'FAIL: empty mount_source record in mountinfo must be accepted'
	fail=1
fi
for tail in 'tmpfs rw' 'tmpfs   rw'; do
	printf '1 2 0:1 / /tmp rw - %s\n' "$tail" > "$cfg/mount.badtail"
	status=0
	MOUNTINFO_SHIM_FILE=$cfg/mount.badtail TMPCLEANER_CONF=$cfg/mount.conf \
		sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/mount.out" ] || ! grep -Fq 'invalid mountinfo:' "$cfg/mount.err"; then
		echo "FAIL: malformed mountinfo tail ($tail) must fail closed"
		fail=1
	fi
done
# The kernel escapes tab, so a raw one would shift the field split instead.
printf '1 2 0:1 / /tmp/raw\ttab rw - tmpfs tmpfs rw\n' > "$cfg/mount.rawtab"
status=0
MOUNTINFO_SHIM_FILE=$cfg/mount.rawtab TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/mount.out" ] || ! grep -Fq 'invalid mountinfo:' "$cfg/mount.err"; then
	echo 'FAIL: a raw tab in mountinfo must fail closed'
	fail=1
fi
rm -f "$cfg/mount.rawtab"
# nsfs and other namespace files report a root like net:[N], not a path.
printf '%s\n' '1 2 0:1 / / rw - tmpfs tmpfs rw' \
	'812 25 0:4 net:[4026532401] /run/netns/test rw,nosuid,nodev,noexec - nsfs nsfs rw' \
	'813 25 0:4 pid_for_children:[4026531836] /run/ns/pidc rw,nosuid,nodev,noexec - nsfs nsfs rw' \
	> "$cfg/mount.nsfs"
if ! MOUNTINFO_SHIM_FILE=$cfg/mount.nsfs TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" ||
	! grep -Fq "d $dir - - - amM:12h" "$cfg/mount.out" || [ -s "$cfg/mount.err" ]; then
	echo 'FAIL: nsfs mountinfo root net:[N] must be accepted'
	fail=1
fi
printf '1 2 0:1 relative /tmp rw - tmpfs tmpfs rw\n' > "$cfg/mount.relative"
status=0
MOUNTINFO_SHIM_FILE=$cfg/mount.relative TMPCLEANER_CONF=$cfg/mount.conf \
	sh "$here/tmpcleaner" --print-rules > "$cfg/mount.out" 2> "$cfg/mount.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/mount.out" ] || ! grep -Fq 'invalid mountinfo:' "$cfg/mount.err"; then
	echo 'FAIL: relative mountinfo root must fail closed'
	fail=1
fi
rm -rf "$dir/mount-roots"
mkdir "$dir/heldparent"
ln "$dir/open a%b.txt" "$dir/heldparent/open a%b.txt"
old "$dir/heldparent"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/heldparent" 2>"$cfg/check.err") || status=$?
check_err=$(cat "$cfg/check.err")
rm -rf "$dir/heldparent" "$cfg/check.err"
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/heldparent" ] || [ "$check_err" != "tmpcleaner: holds an in-use path: $dir/heldparent/open a%b.txt; used by PID $held_pid (sleep)" ]; then
	echo "FAIL: --check should explain an old directory holding an in-use file"
	fail=1
fi
status=0
check_out=$(TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --check "$dir/workdir/f" 2>"$cfg/check.err") || status=$?
check_err=$(cat "$cfg/check.err")
rm -f "$cfg/check.err"
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/workdir/f" ] || [ "$check_err" != "tmpcleaner: inside an in-use directory: $dir/workdir; used by PID $workdir_pid (sleep)" ]; then
	echo "FAIL: --check should explain a file inside an in-use directory"
	fail=1
fi
if [ "$sockbatch_running" = 1 ]; then
	status=0
	check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/b205" 2>"$cfg/check.err") || status=$?
	check_err=$(cat "$cfg/check.err")
	rm -f "$cfg/check.err"
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/b205" ] || [ "$check_err" != "tmpcleaner: in use by a running process: PID $sockbatch_pid (python3)" ] || [ ! -e "$dir/b205" ]; then
		echo "FAIL: --check should explain a live socket without deleting it"
		fail=1
	fi
fi
if [ "$chrootsock_running" = 1 ]; then
	status=0
	check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/chrootsock" 2>"$cfg/check.err") || status=$?
	check_err=$(cat "$cfg/check.err")
	rm -f "$cfg/check.err"
	case "$check_err" in
		"tmpcleaner: in use by a running process: PID $chrootsock_pid (python3), PID $chrootsock_peer_pid (python3)"|\
		"tmpcleaner: in use by a running process: PID $chrootsock_peer_pid (python3), PID $chrootsock_pid (python3)")
			check_err_ok=1 ;;
		*) check_err_ok=0 ;;
	esac
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/chrootsock" ] || [ "$check_err_ok" != 1 ] || [ ! -e "$dir/chrootsock" ]; then
		echo "FAIL: --check should explain a chrooted socket without deleting it"
		fail=1
	fi
fi
# Control bytes in held children and in-use ancestors are replaced with "?" on stderr.
ctrl_name=$(printf 'c\001\t\002\033\177z')
mkdir "$dir/ctrlparent" "$dir/$ctrl_name"
touch "$dir/ctrlparent/$ctrl_name" "$dir/$ctrl_name/f"
old "$dir/ctrlparent/$ctrl_name" "$dir/ctrlparent" "$dir/$ctrl_name/f" "$dir/$ctrl_name"
# shellcheck disable=SC2217 # sleep only holds the control-byte file open for --check
sleep infinity < "$dir/ctrlparent/$ctrl_name" &
ctrl_fd_pid=$!
pids="$pids $ctrl_fd_pid"
(cd "$dir/$ctrl_name" && exec sleep infinity) &
ctrl_cwd_pid=$!
pids="$pids $ctrl_cwd_pid"
waited=0
until [ "$(readlink "/proc/$ctrl_fd_pid/fd/0" 2>/dev/null)" = "$dir/ctrlparent/$ctrl_name" ] && \
      [ "$(readlink "/proc/$ctrl_cwd_pid/cwd" 2>/dev/null)" = "$dir/$ctrl_name" ]; do
	if [ "$waited" -ge 100 ]; then
		echo "FAIL: timed out waiting for control-byte holders"
		exit 1
	fi
	waited=$((waited + 1))
	sleep 0.1
done
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/ctrlparent" 2>"$cfg/check.err") || status=$?
check_err=$(cat "$cfg/check.err")
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/ctrlparent" ] || [ "$check_err" != "tmpcleaner: holds an in-use path: $dir/ctrlparent/c?????z; used by PID $ctrl_fd_pid (sleep)" ]; then
	echo "FAIL: --check should sanitize control bytes in a held child path"
	fail=1
fi
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/$ctrl_name/f" 2>"$cfg/check.err") || status=$?
check_err=$(cat "$cfg/check.err")
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/c?????z/f" ] || [ "$check_err" != "tmpcleaner: inside an in-use directory: $dir/c?????z; used by PID $ctrl_cwd_pid (sleep)" ]; then
	echo "FAIL: --check should sanitize control bytes in an in-use ancestor directory"
	fail=1
fi
esc_name=$(printf 'e\033[2Jx')
touch "$dir/$esc_name"
old "$dir/$esc_name"
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/$esc_name" 2>/dev/null) || :
if [ "$check_out" != "would be removed: $dir/e?[2Jx" ]; then
	echo "FAIL: --check should mask control bytes in the verdict line"
	fail=1
fi
rm -f -- "$dir/${esc_name:?}"
cp /usr/bin/sleep "$cfg/$ctrl_name"
"$cfg/$ctrl_name" infinity < "$dir/ctrlparent/$ctrl_name" &
ctrl_comm_pid=$!
pids="$pids $ctrl_comm_pid"
waited=0
until [ "/proc/$ctrl_comm_pid/exe" -ef "$cfg/$ctrl_name" ] &&
      [ "/proc/$ctrl_comm_pid/fd/0" -ef "$dir/ctrlparent/$ctrl_name" ]; do
	if [ "$waited" -ge 100 ]; then
		echo "FAIL: timed out waiting for control-byte comm holder"
		exit 1
	fi
	waited=$((waited + 1))
	sleep 0.1
done
kill "$ctrl_fd_pid" 2>/dev/null || :
wait "$ctrl_fd_pid" 2>/dev/null || :
forget_pid "$ctrl_fd_pid"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/ctrlparent/$ctrl_name" 2>"$cfg/check.err") || status=$?
check_err=$(cat "$cfg/check.err")
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/ctrlparent/c?????z" ] ||
	[ "$check_err" != "tmpcleaner: in use by a running process: PID $ctrl_comm_pid (c?????z)" ]; then
	echo "FAIL: --check should sanitize control bytes in a holder comm"
	fail=1
fi
kill "$ctrl_comm_pid" "$ctrl_cwd_pid" 2>/dev/null || :
wait "$ctrl_comm_pid" "$ctrl_cwd_pid" 2>/dev/null || :
forget_pid "$ctrl_comm_pid"
forget_pid "$ctrl_cwd_pid"
rm -rf "$dir/ctrlparent" "$dir/${ctrl_name:?}" "$cfg/check.err"
# The caller's systemd log settings must not hide or reshape the preview lines.
plain_summary=$(TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --dry-run 2>&1 | grep '^tmpcleaner: would remove') || :
for log_env in SYSTEMD_LOG_LEVEL=warning SYSTEMD_LOG_LEVEL=err SYSTEMD_LOG_TARGET=journal \
	SYSTEMD_LOG_COLOR=1 SYSTEMD_LOG_LOCATION=1 SYSTEMD_LOG_TIME=1 SYSTEMD_LOG_TID=1; do
	status=0
	check_out=$(env "$log_env" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --check "$dir/old.txt") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/old.txt" ]; then
		echo "FAIL: --check should ignore $log_env"
		fail=1
	fi
	dry_summary=$(env "$log_env" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --dry-run 2>&1 | grep '^tmpcleaner: would remove') || :
	if [ "$dry_summary" != "$plain_summary" ]; then
		echo "FAIL: --dry-run summary should ignore $log_env"
		fail=1
	fi
done
# A young directory stays for its own age, regardless of its young child.
mkdir "$dir/check-young"
touch "$dir/check-young/fresh"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/check-young" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/check-young" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: not old enough, or kept by a configuration rule' ]; then
	echo "FAIL: --check should keep the generic reason for a young directory"
	fail=1
fi
rm -rf "$dir/check-young" "$cfg/check.err"
# The old file sorts before the fresh one but must not be named as the blocker.
touch "$dir/mixed/aged"
old "$dir/mixed/aged" "$dir/mixed"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/mixed" 2>"$cfg/check.err") || status=$?
check_err=$(cat "$cfg/check.err")
rm -f "$cfg/check.err"
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/mixed" ] ||
	[ "$check_err" != "tmpcleaner: kept because it still holds an entry that stays: $dir/mixed/fresh" ]; then
	echo "FAIL: --check should name the fresh file keeping an old directory"
	fail=1
fi
# Overlapping rules must not count the old child twice against the fresh one.
printf 'd "%s" - - - amM:12h\ne "%s" - - - amM:12h\n' "$dir" "$dir" > "$cfg/check-dup.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/check-dup.conf sh "$here/tmpcleaner" --check "$dir/mixed" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/mixed" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept because it still holds an entry that stays: $dir/mixed/fresh" ]; then
	echo "FAIL: --check should keep a partially removable directory with duplicate announcements"
	fail=1
fi
status=0
printf '%s\0' "$dir/mixed" |
	TMPCLEANER_CONF=$cfg/check-dup.conf sh "$here/tmpcleaner" --check0 > "$cfg/check0.out" 2> "$cfg/check0.err" || status=$?
printf 'kept\0%s\0' "$dir/mixed" > "$cfg/check0.expected"
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/check0.expected" "$cfg/check0.out" || [ -s "$cfg/check0.err" ]; then
	echo "FAIL: --check0 should keep a partially removable directory with duplicate announcements"
	fail=1
fi
rm -f "$cfg/check-dup.conf" "$cfg/check.err"
touch "$dir/mixed/aaa${tab}fresh"
old "$dir/mixed"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/mixed" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/mixed" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept because it still holds an entry that stays: $dir/mixed/aaa?fresh" ]; then
	echo "FAIL: --check should name the first sorted retained entry with control bytes masked"
	fail=1
fi
rm -f "$dir/mixed/aaa${tab}fresh"
# An announced subdirectory is not the cause; the young file inside it is.
mkdir "$dir/mixed/aab"
touch "$dir/mixed/aab/young"
old "$dir/mixed/aab" "$dir/mixed"
status=0
check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/mixed" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$(cat "$cfg/check.err")" != "tmpcleaner: kept because it still holds an entry that stays: $dir/mixed/aab/young" ]; then
	echo "FAIL: --check should name the young file below an announced subdirectory"
	fail=1
fi
rm -rf "$dir/mixed/aged" "$dir/mixed/aab" "$cfg/check.err"
status=0
TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 2 ]; then
	echo "FAIL: --check should refuse a directory holding names with newlines"
	fail=1
fi
# CR is rewritten as a line break by the backend, so it cannot yield a verdict.
mkdir "$dir/check${cr}root" "$dir/check-cr-child"
touch "$dir/check${cr}file" "$dir/check-cr-child/child${cr}name"
old "$dir/check${cr}file" "$dir/check${cr}root" "$dir/check-cr-child/child${cr}name" "$dir/check-cr-child"
for target in "$dir/check${cr}file" "$dir/check${cr}root" "$dir/check-cr-child"; do
	status=0
	TMPCLEANER_CONF=$conf CLEAN_SHIM_MARKER=$cfg/check-cr.calls sh "$here/tmpcleaner" --check "$target" \
		> "$cfg/check-cr.out" 2> "$cfg/check-cr.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/check-cr.out" ] ||
		! grep -Fq 'carriage return' "$cfg/check-cr.err" || [ ! -e "$target" ]; then
		echo 'FAIL: --check must reject CR paths and descendants without a verdict or deletion'
		fail=1
	fi
done
if [ ! -e "$dir/check-cr-child/child${cr}name" ] || grep -v -- --dry-run "$cfg/check-cr.calls"; then
	echo 'FAIL: CR checks must preserve descendants and invoke only backend previews'
	fail=1
fi
rm -rf "$dir/check${cr}file" "$dir/check${cr}root" "$dir/check-cr-child" "$cfg/check-cr.calls"
mkdir -p "$dir/unreadable" "$dir/unreadable_parent/sub" "$dir/xonly"
touch "$dir/xonly/old.txt"
old "$dir/unreadable" "$dir/unreadable_parent/sub" "$dir/unreadable_parent" "$dir/xonly/old.txt" "$dir/xonly"
chmod 000 "$dir/unreadable" "$dir/unreadable_parent/sub"
chmod 111 "$dir/xonly"
if [ "$(id -u)" -ne 0 ]; then
	for target in "$dir/unreadable" "$dir/unreadable_parent" "$dir/xonly/old.txt"; do
		status=0
		check_out=$(TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$target" 2>&1) || status=$?
		if [ "$status" -ne 2 ] || [ -z "$check_out" ]; then
			echo "FAIL: --check should refuse unreadable path: $target"
			fail=1
		fi
	done
fi
chmod 700 "$dir/unreadable" "$dir/unreadable_parent/sub" "$dir/xonly"
rm -rf "$dir/unreadable" "$dir/unreadable_parent" "$dir/xonly"
for path in '' old.txt / /tmp "$dir/missing" "$dir/../.." "$newline"; do
	status=0
	check_out=$(TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" --check "$path" 2>&1) || status=$?
	if [ "$status" -ne 2 ] || [ -z "$check_out" ]; then
		echo "FAIL: --check should reject invalid path: $path before checking config"
		fail=1
	fi
done
status=0
check_out=$(TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" --check 2>&1) || status=$?
if [ "$status" -ne 2 ] || [ -z "$check_out" ]; then
	echo "FAIL: --check should reject a missing path before checking config"
	fail=1
fi
status=0
TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 2 ]; then
	echo "FAIL: --check with missing config should exit 2"
	fail=1
fi
status=0
TMPCLEANER_LIST=bogus TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 2 ]; then
	echo "FAIL: --check with invalid TMPCLEANER_LIST should exit 2"
	fail=1
fi
if [ "$chrootsock_running" = 1 ] || [ "$sockbatch_running" = 1 ]; then
	if [ "$chrootsock_running" = 1 ]; then
		fb_pid=$chrootsock_pid
		fb_netns=$(readlink "/proc/$chrootsock_pid/ns/net")
		fb_sock="$dir/chrootsock"
	else
		fb_pid=$sockbatch_pid
		fb_netns="net:[0]"
		fb_sock="$dir/b205"
	fi
	fb_rules=$(shim env FIND_SHIM_FAIL=netns-fallback FIND_SHIM_PID="$fb_pid" FIND_SHIM_NETNS="$fb_netns" \
		TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --print-rules) || {
		echo "FAIL: netns fallback should succeed when a later member is readable"
		fail=1
	}
	printf '%s\n' "$fb_rules" | grep -Fxq "x \"$fb_sock\"" || {
		echo "FAIL: netns fallback should protect sockets read through the surviving member"
		fail=1
	}
fi
# The sole member leaves the namespace where it bound the listener. Run the
# cleaner and a new client in its new namespace, with the same view of /tmp.
if python_can_unshare -rn CLONE_NEWNET; then
	sock_root=$(mktemp -d "$dir/netns.XXXXXX")
	printf 'd %s - - - amM:12h\n' "$sock_root" > "$cfg/netns.conf"
	touch "$sock_root/old"
	old "$sock_root/old"
	if ! TMPCLEANER_CONF=$cfg/netns.conf FIND_SHIM_ROOT=$sock_root unshare -rn python3 - "$here/tmpcleaner" "$sock_root/listener" <<'PY'
import os, socket, subprocess, sys
cleaner, path = sys.argv[1:]
os.environ["FIND_SHIM_TEST_PID"] = str(os.getpid())
with socket.socket(socket.AF_UNIX) as listener:
    listener.bind(path)
    listener.listen()
    os.utime(path, (1, 1))
    os.unshare(os.CLONE_NEWNET)
    subprocess.run(["sh", cleaner], check=True)
    with socket.socket(socket.AF_UNIX) as client:
        client.connect(path)
PY
	then
		echo 'FAIL: a new client must reach the aged listener after its last namespace member leaves'
		fail=1
	fi
	if [ -e "$sock_root/old" ]; then
		echo 'FAIL: protecting a listener after a namespace change must still clean old files'
		fail=1
	fi
	rm -rf "$sock_root"
else
	echo 'SKIP: listener after network namespace change (needs unshare -rn and Python os.unshare with CLONE_NEWNET)'
fi
for scanfail in STAT_SHIM_FAIL=tmp STAT_SHIM_FAIL=cached STAT_SHIM_FAIL=verify STAT_SHIM_FAIL=verify-silent STAT_SHIM_FAIL=verify-short STAT_SHIM_FAIL=silent STAT_SHIM_FAIL=killed STAT_SHIM_FAIL=verify-killed FIND_SHIM_FAIL=walk FIND_SHIM_FAIL=killed FIND_SHIM_FAIL=walk-killed FIND_SHIM_FAIL=markers CAT_SHIM_FAIL=1; do
	status=0
	shim_rules=$(shim env "$scanfail" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --print-rules 2>"$cfg/rules.err") || status=$?
	if [ "$status" -ne 1 ] || [ -n "$shim_rules" ]; then
		echo "FAIL: --print-rules should exit 1 with empty stdout when the scan fails ($scanfail)"
		fail=1
	fi
	case "$scanfail" in
		CAT_SHIM_FAIL=1)
			if ! grep -q 'cannot generate cleanup rules' "$cfg/rules.err" || grep -q 'cannot scan processes in use' "$cfg/rules.err"; then
				echo 'FAIL: --cat-config failure should report rule generation, not an in-use scan'
				fail=1
			fi
			;;
		STAT_SHIM_FAIL=tmp)
			if ! grep -q 'cannot scan processes in use' "$cfg/rules.err"; then
				echo 'FAIL: stat failure should report an in-use scan'
				fail=1
			fi
			;;
	esac
	status=0
	shim env "$scanfail" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --print-in-use0 > "$cfg/raw.out" 2>/dev/null || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/raw.out" ]; then
		echo "FAIL: --print-in-use0 should exit 1 with empty stdout when the scan fails ($scanfail)"
		fail=1
	fi
	status=0
	shim env "$scanfail" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --dry-run >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 1 ]; then
		echo "FAIL: --dry-run should exit 1 when the scan fails ($scanfail)"
		fail=1
	fi
	fresh=$(mktemp -d "$dir/scan.XXXXXX")
	touch "$fresh/old"
	old "$fresh/old"
	sed "s#$dir#$fresh#" "$conf" > "$cfg/scan.conf"
	printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
	rm -f "$cfg/failed-clean"
	scan_threshold=90 scan_pressure=0
	if [ "$scanfail" = CAT_SHIM_FAIL=1 ]; then scan_threshold=50 scan_pressure=1; fi
	status=0
	shim env "$scanfail" TMPCLEANER_FULL_PERCENT=$scan_threshold TMPCLEANER_FULL_AGE=30m \
		TMPCLEANER_METRICS=$cfg/failure.prom CLEAN_SHIM_MARKER=$cfg/failed-clean TMPCLEANER_CONF="$cfg/scan.conf" sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
	# A failed marker walk leaves completeness unknown, unless the in-use walk already
	# proved it partial (on hosts whose /tmp holds unreadable directories).
	walk_metric='^tmpcleaner_partial_protection_walk NaN$'
	[ "$scanfail" != FIND_SHIM_FAIL=markers ] || walk_metric='^tmpcleaner_partial_protection_walk (NaN|1)$'
	if [ "$status" -ne 1 ] || [ ! -e "$fresh/old" ] || [ -e "$cfg/failed-clean" ] || ! failure_metrics_ok "$scan_pressure" ||
		! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/failure.prom" ||
		! grep -Eq "$walk_metric" "$cfg/failure.prom"; then
		echo "FAIL: real run should exit 1 and keep old files when the scan fails ($scanfail)"
		fail=1
	fi
	rm -rf "$fresh" "$cfg/scan.conf"
	status=0
	shim env "$scanfail" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 2 ] || [ ! -e "$dir/old.txt" ]; then
		echo "FAIL: --check should exit 2 and keep the file when the scan fails ($scanfail)"
		fail=1
	fi
done
fresh2=$(mktemp -d "$dir/scan.XXXXXX")
touch "$fresh2/old"
old "$fresh2/old"
sed "s#$dir#$fresh2#" "$conf" > "$cfg/scan2.conf"
if ! TMPCLEANER_CONF="$cfg/scan2.conf" sh "$here/tmpcleaner" >/dev/null 2>&1 || [ -e "$fresh2/old" ]; then
	echo "FAIL: positive control fixture should remove the old file when the scan succeeds"
	fail=1
fi
rm -rf "$fresh2" "$cfg/scan2.conf"
# Partial protection walks are tolerated unless complete scans are required.
fresh=$(mktemp -d "$dir/complete-scan.XXXXXX")
scan_kept=$dir/complete-scan-kept
printf 'd %s - - - amM:12h\n' "$fresh" "$scan_kept" > "$cfg/complete-scan.conf"
mkdir "$scan_kept"
touch "$scan_kept/.tmpcleaner-keep" "$fresh/held"
exec 9< "$fresh/held"
mkfifo "$cfg/worker-command"
start_scan_worker() {
	touch "$fresh/worker-held"
	old "$fresh/worker-held"
	exec 7<> "$cfg/worker-command"
	(
		IFS= read -r action <&7 || exit 1
		[ "$action" = closed ] || exit 0
		exec 8<&-
		IFS= read -r action <&7
	) 8< "$fresh/worker-held" &
	worker=$!
	pids="$pids $worker"
	worker_task=/proc/$worker/task/$worker
	tries=0
	until [ "$worker_task/fd/8" -ef "$fresh/worker-held" ]; do
		tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: scan worker did not open its file'; exit 1; }
		sleep 0.01
	done
}
finish_scan_worker() {
	printf 'done\n' >&7
	wait "$worker"
	forget_pid "$worker"
	exec 7>&-
}
for scanwalk in walk-partial markers-partial fd-denied tasks-denied fds-denied ''; do
	affected=
	case "$scanwalk" in
		*-denied)
			start_scan_worker
			affected=$worker_task
			[ "$scanwalk" != tasks-denied ] || affected=/proc/$worker ;;
	esac
	for complete_scan in 1 unset ''; do
		touch "$fresh/old" "$scan_kept/old"
		old "$fresh/old" "$scan_kept/old" "$fresh/held"
		set -- env FIND_SHIM_FAIL="$scanwalk" FIND_SHIM_ROOT="$dir" FIND_SHIM_PARTIAL_MARKER="$scan_kept" \
			TMPCLEANER_CONF="$cfg/complete-scan.conf" CLEAN_SHIM_MARKER="$cfg/complete-scan.called" \
			TMPCLEANER_METRICS="$cfg/complete-scan.prom"
		case "$scanwalk" in
			fd-denied) set -- "$@" STAT_SHIM_WORKER="$worker" STAT_SHIM_VISIBILITY=denied ;;
			tasks-denied) set -- "$@" FIND_SHIM_DENIED_DIR="/proc/$worker/task" ;;
			fds-denied) set -- "$@" FIND_SHIM_DENIED_DIR="$worker_task/fd" ;;
		esac
		[ "$complete_scan" = unset ] || set -- "$@" TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan"
		expected_status=0
		expected_partial=0
		[ -z "$scanwalk" ] || expected_partial=1
		if [ "$complete_scan" = 1 ] && [ -n "$scanwalk" ]; then expected_status=2; fi
		printf 'preview sentinel\n' > "$cfg/complete-scan.prom"
		status=0
		check_out=$(shim "$@" sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ]; then
			echo "FAIL: protection walk check status ($scanwalk, complete=$complete_scan)"
			fail=1
		fi
		if [ "$(cat "$cfg/complete-scan.prom")" != 'preview sentinel' ]; then
			echo 'FAIL: protection walk checks must preserve metrics'
			fail=1
		fi
		if [ "$expected_status" = 2 ]; then
			strict_err='cannot scan processes in use; nothing was removed'
			[ "$scanwalk" != markers-partial ] || strict_err='cannot apply path protections; nothing was removed'
			if [ -n "$check_out" ] || ! grep -Fq "$strict_err" "$cfg/complete-scan.err"; then
				echo 'FAIL: strict partial-walk checks must report a protection failure without a verdict'
				fail=1
			fi
			expected_status=1
		elif [ "$check_out" != "would be removed: $fresh/old" ]; then
			echo 'FAIL: accepted protection walks must retain the usual check verdict'
			fail=1
		fi
		rm -f "$cfg/complete-scan.called"
		status=0
		shim "$@" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
		if [ -n "$affected" ] && { [ ! -L "$worker_task/fd/8" ] ||
			! grep -Fq "incomplete visibility into live processes ($affected)" "$cfg/complete-scan.err"; }; then
			echo "FAIL: a denied live worker must report partial visibility ($scanwalk, complete=$complete_scan)"
			fail=1
		fi
		if ! grep -Fxq "tmpcleaner_partial_protection_walk $expected_partial" "$cfg/complete-scan.prom"; then
			echo "FAIL: partial protection walk metric ($scanwalk, complete=$complete_scan)"
			fail=1
		fi
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$scan_kept/old" ]; then
			echo "FAIL: protection walk cleanup status or partial marker protection ($scanwalk, complete=$complete_scan)"
			fail=1
		fi
		if [ "$expected_status" = 1 ]; then
			if [ ! -e "$fresh/old" ] || [ ! -e "$fresh/held" ] || [ -e "$cfg/complete-scan.called" ] ||
				{ [ -n "$affected" ] && [ ! -e "$fresh/worker-held" ]; } ||
				! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
				! grep -Fq "$strict_err" "$cfg/complete-scan.err"; then
				echo 'FAIL: strict partial-walk cleanup must remove nothing and never invoke cleanup'
				fail=1
			fi
		elif [ -e "$fresh/old" ] || { [ "$scanwalk" != walk-partial ] && [ ! -e "$fresh/held" ]; }; then
			echo 'FAIL: accepted protection walks must clean old files and preserve discovered in-use files'
			fail=1
		fi
		# The partial inode walk omits the held file; recreate it for the next case.
		exec 9<&-
		touch "$fresh/held"
		exec 9< "$fresh/held"
	done
	[ -z "$affected" ] || finish_scan_worker
done
# Drop the descriptor after enumeration. A denial recorded before the worker
# exits must also be discarded when the scan rechecks that worker.
for visibility in closed exited denied-exited; do
	start_scan_worker
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	rm -f "$cfg/complete-scan.prom"
	status=0
	shim env STAT_SHIM_WORKER="$worker" STAT_SHIM_VISIBILITY="$visibility" STAT_SHIM_COMMAND="$cfg/worker-command" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		TMPCLEANER_METRICS="$cfg/complete-scan.prom" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 0 ] || [ -L "$worker_task/fd/8" ] || [ -e "$fresh/worker-held" ] || [ -e "$fresh/old" ] ||
		[ ! -e "$fresh/held" ] || { [ "$visibility" = closed ] && [ ! -L "$worker_task/fd/7" ]; } ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo "FAIL: strict cleanup must tolerate a worker or descriptor disappearing during stat ($visibility)"
		fail=1
	fi
	finish_scan_worker
done
# Visibility rechecks distinguish single-threaded zombie leaders and zombie
# workers from multi-threaded zombie leaders whose workers may still be live.
fake_proc=$cfg/fake-proc
mkdir -p "$fake_proc/999999001" "$fake_proc/999999002" "$fake_proc/999999003/task/999999004"
printf 'Name:\tzombie1\nState:\tZ (zombie)\nTgid:\t999999001\nPid:\t999999001\nThreads:\t1\n' > "$fake_proc/999999001/status"
printf 'Name:\tzombie2\nState:\tZ (zombie)\nTgid:\t999999002\nPid:\t999999002\nThreads:\t2\n' > "$fake_proc/999999002/status"
printf 'Name:\tzworker\nState:\tZ (zombie)\nTgid:\t999999003\nPid:\t999999004\nThreads:\t2\n' > "$fake_proc/999999003/task/999999004/status"
for zombie_case in leader-single worker; do
	zombie_denied=/proc/999999001/task
	[ "$zombie_case" = leader-single ] || zombie_denied=/proc/999999003/task/999999004/fd
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	status=0
	check_out=$(shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_DENIED_DIR="$zombie_denied" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $fresh/old" ] || [ ! -e "$fresh/old" ] ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo "FAIL: strict check must tolerate an unreadable zombie task ($zombie_case)"
		fail=1
	fi
	rm -f "$cfg/complete-scan.prom"
	status=0
	shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_DENIED_DIR="$zombie_denied" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		TMPCLEANER_METRICS="$cfg/complete-scan.prom" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ] ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo "FAIL: strict cleanup must tolerate an unreadable zombie task ($zombie_case)"
		fail=1
	fi
done
for complete_scan in 1 unset ''; do
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	set -- env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_DENIED_DIR=/proc/999999002/task \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		CLEAN_SHIM_MARKER="$cfg/complete-scan.called" TMPCLEANER_METRICS="$cfg/complete-scan.prom"
	[ "$complete_scan" = unset ] || set -- "$@" TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan"
	expected_status=0
	if [ "$complete_scan" = 1 ]; then expected_status=2; fi
	status=0
	check_out=$(shim "$@" sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
	if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ] ||
		! grep -Fq 'incomplete visibility into live processes (/proc/999999002)' "$cfg/complete-scan.err"; then
		echo "FAIL: multi-threaded zombie leader check must report partial visibility (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 2 ]; then
		if [ -n "$check_out" ] || ! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict multi-threaded zombie leader check must refuse without a verdict'
			fail=1
		fi
		expected_status=1
	elif [ "$check_out" != "would be removed: $fresh/old" ]; then
		echo 'FAIL: tolerated multi-threaded zombie leader check must retain the usual verdict'
		fail=1
	fi
	rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
	status=0
	shim "$@" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne "$expected_status" ] ||
		! grep -Fq 'incomplete visibility into live processes (/proc/999999002)' "$cfg/complete-scan.err" ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/complete-scan.prom"; then
		echo "FAIL: multi-threaded zombie leader cleanup must mark the scan partial (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 1 ]; then
		if [ ! -e "$fresh/old" ] || [ ! -e "$fresh/held" ] || [ -e "$cfg/complete-scan.called" ] ||
			! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
			! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict multi-threaded zombie leader cleanup must remove nothing'
			fail=1
		fi
	elif [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ]; then
		echo 'FAIL: tolerated multi-threaded zombie leader cleanup must clean old files and keep held files'
		fail=1
	fi
done
# maps read errors on one thread are suppressed when a sibling thread supplies
# the process mappings, but mark the scan partial if every thread fails.
mkdir -p "$fake_proc/999999101/task/999999101/maps" "$fake_proc/999999101/task/999999102"
printf 'Name:\tmapthread\nState:\tS (sleeping)\nTgid:\t999999101\nPid:\t999999101\nThreads:\t2\n' > "$fake_proc/999999101/task/999999101/status"
printf 'Name:\tmapthread\nState:\tS (sleeping)\nTgid:\t999999101\nPid:\t999999102\nThreads:\t2\n' > "$fake_proc/999999101/task/999999102/status"
touch "$fresh/mapped-fallback"
old "$fresh/mapped-fallback"
fake_tmpdev=$(stat -c %d /tmp)
fake_devhex=$(printf '%02x:%02x' "$(((fake_tmpdev >> 8) & 0xfff))" "$(((fake_tmpdev & 0xff) | ((fake_tmpdev >> 12) & 0xfff00)))")
fake_map_ino=$(stat -c %i "$fresh/mapped-fallback")
# maps print the superblock device from mountinfo, which a btrfs subvolume's
# stat device need not equal; a matching inode on a third device stays unprotected.
touch "$fresh/mapped-sbdev" "$fresh/mapped-otherdev"
sb_mnt_id=$(LC_ALL=C gawk '$1 == "mnt_id:" { print $2; exit }' /proc/self/fdinfo/0 < /tmp)
LC_ALL=C gawk -v id="$sb_mnt_id" '$1 == id { $3 = "0:1048574"; hit = 1 } 1; END { exit !hit }' \
	/proc/self/mountinfo > "$cfg/sbdev-mountinfo" || { echo 'FAIL: cannot build the /tmp superblock mountinfo shim'; fail=1; }
{
	printf '7f0000000000-7f0000001000 r--p 00000000 %s %s %s\n' "$fake_devhex" "$fake_map_ino" "$fresh/mapped-fallback"
	printf '7f0000001000-7f0000002000 r--p 00000000 00:ffffe %s %s\n' "$(stat -c %i "$fresh/mapped-sbdev")" "$fresh/mapped-sbdev"
	printf '7f0000002000-7f0000003000 r--p 00000000 00:ffffd %s %s\n' "$(stat -c %i "$fresh/mapped-otherdev")" "$fresh/mapped-otherdev"
} > "$fake_proc/999999101/task/999999102/maps"
printf '%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0' \
	/proc/999999101/task/999999101/ns/mnt 'mnt:[4026539990]' \
	/proc/999999101/task/999999101/root / \
	/proc/999999101/task/999999102/ns/mnt 'mnt:[4026539990]' \
	/proc/999999101/task/999999102/root / > "$cfg/extra-links"
status=0
fb_rules=$(shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" \
	FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
	MOUNTINFO_SHIM_FILE="$cfg/sbdev-mountinfo" sh "$here/tmpcleaner" --print-rules 2> "$cfg/complete-scan.err") || status=$?
if [ "$status" -ne 0 ] || ! printf '%s\n' "$fb_rules" | grep -Fxq "x \"$fresh/mapped-fallback\"" ||
	grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
	echo 'FAIL: --print-rules must protect mappings read through a sibling thread without warning'
	fail=1
fi
if [ "$status" -ne 0 ] || ! printf '%s\n' "$fb_rules" | grep -Fxq "x \"$fresh/mapped-sbdev\"" ||
	printf '%s\n' "$fb_rules" | grep -Fq "$fresh/mapped-otherdev"; then
	echo 'FAIL: --print-rules must protect mappings on the /tmp superblock device and no other device'
	fail=1
fi
touch "$fresh/old"
old "$fresh/old" "$fresh/held" "$fresh/mapped-fallback" "$fresh/mapped-sbdev" "$fresh/mapped-otherdev"
rm -f "$cfg/complete-scan.prom"
status=0
shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" \
	FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
	MOUNTINFO_SHIM_FILE="$cfg/sbdev-mountinfo" \
	TMPCLEANER_METRICS="$cfg/complete-scan.prom" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || [ ! -e "$fresh/mapped-fallback" ] || [ ! -e "$fresh/held" ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
	grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
	echo 'FAIL: strict cleanup must succeed when a sibling thread supplies maps'
	fail=1
fi
if [ "$status" -ne 0 ] || [ ! -e "$fresh/mapped-sbdev" ] || [ -e "$fresh/mapped-otherdev" ]; then
	echo 'FAIL: cleanup must keep mappings on the /tmp superblock device and clean a matching inode on another device'
	fail=1
fi
rm -f "$fresh/mapped-sbdev" "$fresh/mapped-otherdev" "$cfg/sbdev-mountinfo"
rm -f "$fake_proc/999999101/task/999999102/maps"
mkdir "$fake_proc/999999101/task/999999102/maps"
for complete_scan in 1 unset ''; do
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	set -- env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		CLEAN_SHIM_MARKER="$cfg/complete-scan.called" TMPCLEANER_METRICS="$cfg/complete-scan.prom"
	[ "$complete_scan" = unset ] || set -- "$@" TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan"
	expected_status=0
	if [ "$complete_scan" = 1 ]; then expected_status=2; fi
	status=0
	check_out=$(shim "$@" sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
	if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ] ||
		! grep -Eq 'incomplete visibility into live processes \(/proc/999999101/task/99999910[12]\)' "$cfg/complete-scan.err"; then
		echo "FAIL: unreadable maps on all threads check must report partial visibility (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 2 ]; then
		if [ -n "$check_out" ] || ! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict unreadable maps check must refuse without a verdict'
			fail=1
		fi
		expected_status=1
	elif [ "$check_out" != "would be removed: $fresh/old" ]; then
		echo 'FAIL: tolerated unreadable maps check must retain the usual verdict'
		fail=1
	fi
	rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
	status=0
	shim "$@" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne "$expected_status" ] ||
		! grep -Eq 'incomplete visibility into live processes \(/proc/999999101/task/99999910[12]\)' "$cfg/complete-scan.err" ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/complete-scan.prom"; then
		echo "FAIL: unreadable maps on all threads cleanup must mark the scan partial (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 1 ]; then
		if [ ! -e "$fresh/old" ] || [ ! -e "$fresh/mapped-fallback" ] || [ ! -e "$fresh/held" ] ||
			[ -e "$cfg/complete-scan.called" ] ||
			! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
			! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict unreadable maps cleanup must remove nothing'
			fail=1
		fi
	elif [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ]; then
		echo 'FAIL: tolerated unreadable maps cleanup must clean old files and keep held files'
		fail=1
	fi
done
rm -f "$fresh/mapped-fallback"
# Threads share one environment: TMPDIR is read and stat'ed once per process,
# mount namespace, root and UID, through the leader first. A sibling supplies
# it when the leader's environment is unreadable, which is still reported.
mkdir -p "$fake_proc/999999301/task/999999301" "$fake_proc/999999301/task/999999302"
fake_uid=$(id -ru)
: > "$cfg/extra-links"
for fake_tid in 999999301 999999302; do
	printf 'Name:\tenvthread\nState:\tS (sleeping)\nTgid:\t999999301\nPid:\t%s\nUid:\t%s\t%s\t%s\t%s\nThreads:\t2\n' \
		"$fake_tid" "$fake_uid" "$fake_uid" "$fake_uid" "$fake_uid" > "$fake_proc/999999301/task/$fake_tid/status"
	printf 'HOME=/\0TMPDIR=%s\0' "$fresh/envthread" > "$fake_proc/999999301/task/$fake_tid/environ"
	printf '%s\0%s\0%s\0%s\0' /proc/999999301/task/$fake_tid/ns/mnt 'mnt:[4026539992]' \
		/proc/999999301/task/$fake_tid/root / >> "$cfg/extra-links"
done
for env_case in shared leader-unreadable; do
	env_task=999999301
	if [ "$env_case" = leader-unreadable ]; then
		rm -f "$fake_proc/999999301/task/999999301/environ"
		mkdir "$fake_proc/999999301/task/999999301/environ"
		env_task=999999302
	fi
	rm -f "$cfg/envthread.stat"
	status=0
	shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" STAT_SHIM_VERIFY_LOG="$cfg/envthread.stat" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		sh "$here/tmpcleaner" --print-in-use0 > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 0 ] || ! ENV_TEST_PATH=/proc/999999301/task/$env_task/root$fresh/envthread LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		index($0, "/proc/999999301/task/") == 1 { n++; if ($0 == ENVIRON["ENV_TEST_PATH"]) hit = 1 }
		END { exit !(n == 1 && hit) }
	' "$cfg/envthread.stat"; then
		echo "FAIL: TMPDIR of a two-thread process must be stat'ed once, through one readable thread ($env_case)"
		fail=1
	fi
	if [ "$env_case" = shared ]; then
		if grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
			echo 'FAIL: a shared thread environment must not report partial visibility'
			fail=1
		fi
	elif ! grep -Fq 'incomplete visibility into live processes (/proc/999999301/task/999999301)' "$cfg/complete-scan.err"; then
		echo 'FAIL: an unreadable leader environment must still report partial visibility'
		fail=1
	fi
done
rm -rf "$fake_proc/999999301" "$cfg/envthread.stat"
# net/unix read errors on the first namespace member are suppressed when a later
# member supplies the table, but mark the scan partial if every member fails.
mkdir -p "$fake_proc/999999201/task/999999201/net/unix" "$fake_proc/999999202/task/999999202/net"
printf 'Name:\tsock1\nState:\tS (sleeping)\nTgid:\t999999201\nPid:\t999999201\nThreads:\t1\n' > "$fake_proc/999999201/task/999999201/status"
printf 'Name:\tsock2\nState:\tS (sleeping)\nTgid:\t999999202\nPid:\t999999202\nThreads:\t1\n' > "$fake_proc/999999202/task/999999202/status"
printf 'Num       RefCount Protocol Flags    Type St Inode Path\n' > "$fake_proc/999999202/task/999999202/net/unix"
netns_sock=
if command -v python3 >/dev/null; then
	netns_sock=$fresh/netns-fallback.sock
	python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' "$netns_sock"
	touch -h -d '13 hours ago' "$netns_sock"
	printf '0000000000000000: 00000002 00000000 00010000 0001 01 4294967291 %s\n' "$netns_sock" >> "$fake_proc/999999202/task/999999202/net/unix"
fi
host_mntns=$(readlink /proc/self/ns/mnt)
printf '%s\0%s\0%s\0%s\0%s\0%s\0' \
	/proc/999999201/task/999999201/ns/net 'net:[4026539991]' \
	/proc/999999202/task/999999202/ns/mnt "$host_mntns" \
	/proc/999999202/task/999999202/ns/net 'net:[4026539991]' > "$cfg/extra-links"
status=0
fb_rules=$(shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" \
	FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
	sh "$here/tmpcleaner" --print-rules 2> "$cfg/complete-scan.err") || status=$?
if [ "$status" -ne 0 ] || { [ -n "$netns_sock" ] && ! printf '%s\n' "$fb_rules" | grep -Fxq "x \"$netns_sock\""; } ||
	grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
	echo 'FAIL: --print-rules must protect sockets read through a fallback netns member without warning'
	fail=1
fi
touch "$fresh/old"
old "$fresh/old" "$fresh/held"
rm -f "$cfg/complete-scan.prom"
status=0
shim env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" \
	FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
	TMPCLEANER_METRICS="$cfg/complete-scan.prom" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || { [ -n "$netns_sock" ] && [ ! -S "$netns_sock" ]; } || [ ! -e "$fresh/held" ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
	grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
	echo 'FAIL: strict cleanup must succeed when a fallback netns member supplies net/unix'
	fail=1
fi
rm -f "$fake_proc/999999202/task/999999202/net/unix"
mkdir "$fake_proc/999999202/task/999999202/net/unix"
for complete_scan in 1 unset ''; do
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	set -- env PROC_SHIM_ROOT="$fake_proc" FIND_SHIM_EXTRA_LINKS="$cfg/extra-links" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		CLEAN_SHIM_MARKER="$cfg/complete-scan.called" TMPCLEANER_METRICS="$cfg/complete-scan.prom"
	[ "$complete_scan" = unset ] || set -- "$@" TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan"
	expected_status=0
	if [ "$complete_scan" = 1 ]; then expected_status=2; fi
	status=0
	check_out=$(shim "$@" sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
	if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ] ||
		! grep -Eq 'incomplete visibility into live processes \(/proc/99999920[12]/task/99999920[12]\)' "$cfg/complete-scan.err"; then
		echo "FAIL: unreadable net/unix on all members check must report partial visibility (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 2 ]; then
		if [ -n "$check_out" ] || ! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict unreadable net/unix check must refuse without a verdict'
			fail=1
		fi
		expected_status=1
	elif [ "$check_out" != "would be removed: $fresh/old" ]; then
		echo 'FAIL: tolerated unreadable net/unix check must retain the usual verdict'
		fail=1
	fi
	rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
	status=0
	shim "$@" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne "$expected_status" ] ||
		! grep -Eq 'incomplete visibility into live processes \(/proc/99999920[12]/task/99999920[12]\)' "$cfg/complete-scan.err" ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/complete-scan.prom"; then
		echo "FAIL: unreadable net/unix on all members cleanup must mark the scan partial (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 1 ]; then
		if [ ! -e "$fresh/old" ] || { [ -n "$netns_sock" ] && [ ! -S "$netns_sock" ]; } || [ ! -e "$fresh/held" ] ||
			[ -e "$cfg/complete-scan.called" ] ||
			! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
			! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict unreadable net/unix cleanup must remove nothing'
			fail=1
		fi
	elif [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ]; then
		echo 'FAIL: tolerated unreadable net/unix cleanup must clean old files and keep held files'
		fail=1
	fi
done
rm -rf "$fake_proc" "$cfg/extra-links" "$fresh/netns-fallback.sock"
# Verification batches for TMPDIR and Unix sockets must distinguish vanished
# targets, denied live candidates, and sentinel-only batch truncation.
start_tmpdir_verify_worker() {
	exec 7<> "$cfg/worker-command"
	(
		cd /
		TMPDIR=$1 exec sh -c 'IFS= read -r _' <&7 9<&-
	) >/dev/null 2>&1 &
	verify_worker=$!
	pids="$pids $verify_worker"
	verify_task=/proc/$verify_worker/task/$verify_worker
	tries=0
	until TMPDIR_TEST_VALUE=$1 LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == "TMPDIR=" ENVIRON["TMPDIR_TEST_VALUE"] { found = 1 }
		END { exit !found }
	' "$verify_task/environ" 2>/dev/null; do
		tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: TMPDIR verification worker did not publish TMPDIR'; exit 1; }
		sleep 0.01
	done
}
finish_tmpdir_verify_worker() {
	printf 'done\n' >&7
	wait "$verify_worker" 2>/dev/null || :
	forget_pid "$verify_worker"
	exec 7>&-
}
mkdir "$fresh/worker-tmpdir"
start_tmpdir_verify_worker "$fresh/worker-tmpdir"
# An unexpected errno for one path (EIO from a user's FUSE mount) is partial visibility, not an abort.
for complete_scan in 1 unset '' eio; do
	verify_reason='Permission denied'
	if [ "$complete_scan" = eio ]; then complete_scan=''; verify_reason='Input/output error'; fi
	mkdir -p "$fresh/worker-tmpdir"
	touch "$fresh/old" "$fresh/worker-tmpdir/old"
	old "$fresh/old" "$fresh/worker-tmpdir/old" "$fresh/held"
	set -- env STAT_SHIM_VERIFY_WORKER="$verify_worker" STAT_SHIM_VERIFY_DENY="$fresh/worker-tmpdir" \
		STAT_SHIM_VERIFY_REASON="$verify_reason" \
		FIND_SHIM_ROOT="$dir" TMPCLEANER_PROTECT_TMPDIR=1 \
		TMPCLEANER_CONF="$cfg/complete-scan.conf" CLEAN_SHIM_MARKER="$cfg/complete-scan.called" \
		TMPCLEANER_METRICS="$cfg/complete-scan.prom"
	[ "$complete_scan" = unset ] || set -- "$@" TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan"
	expected_status=0
	if [ "$complete_scan" = 1 ]; then expected_status=2; fi
	status=0
	check_out=$(shim "$@" sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
	if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ] ||
		! grep -Fq "incomplete visibility into live processes ($verify_task)" "$cfg/complete-scan.err"; then
		echo "FAIL: denied live TMPDIR check must report partial visibility (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 2 ]; then
		if [ -n "$check_out" ] || ! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict denied live TMPDIR check must refuse without a verdict'
			fail=1
		fi
		expected_status=1
	elif [ "$check_out" != "would be removed: $fresh/old" ]; then
		echo 'FAIL: tolerated denied live TMPDIR check must retain the usual verdict'
		fail=1
	fi
	rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
	status=0
	shim "$@" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne "$expected_status" ] ||
		! grep -Fq "incomplete visibility into live processes ($verify_task)" "$cfg/complete-scan.err" ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/complete-scan.prom"; then
		echo "FAIL: denied live TMPDIR cleanup must mark the scan partial (complete=$complete_scan)"
		fail=1
	fi
	if [ "$expected_status" = 1 ]; then
		if [ ! -e "$fresh/old" ] || [ ! -e "$fresh/worker-tmpdir/old" ] || [ -e "$cfg/complete-scan.called" ] ||
			! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
			! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
			echo 'FAIL: strict denied live TMPDIR cleanup must remove nothing'
			fail=1
		fi
	elif [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ]; then
		echo 'FAIL: tolerated denied live TMPDIR cleanup must clean old files and keep held files'
		fail=1
	fi
done
# A sentinel-only verify() exit stops cleanup even in strict mode and leaves completeness unknown.
mkdir -p "$fresh/worker-tmpdir"
touch "$fresh/old" "$fresh/worker-tmpdir/old"
old "$fresh/old" "$fresh/worker-tmpdir/old" "$fresh/held"
rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
status=0
shim env STAT_SHIM_FAIL=verify-silent FIND_SHIM_ROOT="$dir" TMPCLEANER_PROTECT_TMPDIR=1 \
	TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
	CLEAN_SHIM_MARKER="$cfg/complete-scan.called" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
	sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
if [ "$status" -ne 1 ] || [ ! -e "$fresh/old" ] || [ ! -e "$fresh/worker-tmpdir/old" ] || [ -e "$cfg/complete-scan.called" ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk NaN' "$cfg/complete-scan.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
	! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
	echo 'FAIL: sentinel-only TMPDIR verification batch must stop strict cleanup'
	fail=1
fi
# Malformed, truncated, unexpected-path, or duplicate verify() diagnostics must fail closed even in default mode.
verify_target=$verify_task/root$fresh/worker-tmpdir
for verify_bad in bad-header short-line unclosed-dquote unclosed-squote bad-escape trailing-escape unclosed-ansi unquoted empty-path no-colon-space empty-reason truncated unexpected duplicate; do
	verify_fail=verify-malformed
	verify_line=
	case "$verify_bad" in
		bad-header) verify_line='stat: unexpected verify error' ;;
		short-line) verify_line='stat: cannot statx x' ;;
		unclosed-dquote) verify_line="stat: cannot statx \"$verify_target: No such file or directory" ;;
		unclosed-squote) verify_line="stat: cannot statx '$verify_target: No such file or directory" ;;
		bad-escape) verify_line="stat: cannot statx \$'$verify_target\\z': No such file or directory" ;;
		trailing-escape) verify_line="stat: cannot statx \$'$verify_target\\" ;;
		unclosed-ansi) verify_line="stat: cannot statx \$'$verify_target: No such file or directory" ;;
		unquoted) verify_line="stat: cannot statx $verify_target: No such file or directory" ;;
		empty-path) verify_line="stat: cannot statx '': No such file or directory" ;;
		no-colon-space) verify_line="stat: cannot statx '$verify_target':No such file or directory" ;;
		empty-reason) verify_line="stat: cannot statx '$verify_target': " ;;
		truncated)
			verify_fail=verify-truncated
			verify_line="stat: cannot statx '$verify_target': No such file or directory" ;;
		unexpected) verify_fail=verify-unexpected ;;
		duplicate) verify_fail=verify-duplicate ;;
	esac
	touch "$fresh/old" "$fresh/worker-tmpdir/old"
	old "$fresh/old" "$fresh/worker-tmpdir/old" "$fresh/held"
	rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
	status=0
	shim env STAT_SHIM_FAIL="$verify_fail" STAT_SHIM_VERIFY_LINE="$verify_line" \
		STAT_SHIM_VERIFY_TARGET="$verify_target" FIND_SHIM_ROOT="$dir" \
		TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_CONF="$cfg/complete-scan.conf" \
		CLEAN_SHIM_MARKER="$cfg/complete-scan.called" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
		sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 1 ] || [ ! -e "$fresh/old" ] || [ ! -e "$fresh/worker-tmpdir/old" ] || [ -e "$cfg/complete-scan.called" ] ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk NaN' "$cfg/complete-scan.prom" ||
		! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
		! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
		echo "FAIL: malformed or unexpected verify() diagnostic must fail closed ($verify_bad)"
		fail=1
	fi
done
finish_tmpdir_verify_worker
# A denied TMPDIR candidate whose worker exits before recheck remains routine.
mkdir -p "$fresh/worker-tmpdir"
touch "$fresh/old" "$fresh/worker-tmpdir/old"
old "$fresh/old" "$fresh/worker-tmpdir/old" "$fresh/held"
start_tmpdir_verify_worker "$fresh/worker-tmpdir"
rm -f "$cfg/complete-scan.prom"
status=0
shim env STAT_SHIM_VERIFY_WORKER="$verify_worker" STAT_SHIM_VERIFY_DENY="$fresh/worker-tmpdir" \
	STAT_SHIM_VERIFY_COMMAND="$cfg/worker-command" FIND_SHIM_ROOT="$dir" \
	TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
	TMPCLEANER_CONF="$cfg/complete-scan.conf" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
	sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || [ -e "$fresh/worker-tmpdir/old" ] || [ ! -e "$fresh/held" ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
	grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
	echo 'FAIL: strict cleanup must tolerate a denied TMPDIR worker exiting during verify()'
	fail=1
fi
finish_tmpdir_verify_worker
# Confirmed missing TMPDIR targets (ENOENT, ENOTDIR, ELOOP, ENAMETOOLONG) and
# all GNU stat quoting styles remain routine in strict mode.
ln -s loop "$fresh/loop"
verify_long_component=$(printf '%0260d' 0)
verify_ctrl_tmpdir=$(printf '%s/missing-\a\b\f\n\r\t\v-\001\177-ctrl' "$fresh")
verify_bytes_tmpdir=$(printf '%s/missing-\303\251\377-bytes' "$fresh")
for vanished_case in enoent enotdir double-quoted escaped-squote ansi-c-ctrl ansi-c-bytes eloop enametoolong; do
	case "$vanished_case" in
		enoent) vanished_tmpdir=$fresh/missing-tmpdir ;;
		enotdir) vanished_tmpdir=$fresh/held/child ;;
		double-quoted) vanished_tmpdir="$fresh/missing'squote: dir" ;;
		escaped-squote) vanished_tmpdir="$fresh/missing'mixed\"quote: dir" ;;
		ansi-c-ctrl) vanished_tmpdir=$verify_ctrl_tmpdir ;;
		ansi-c-bytes) vanished_tmpdir=$verify_bytes_tmpdir ;;
		eloop) vanished_tmpdir=$fresh/loop ;;
		enametoolong) vanished_tmpdir=$fresh/$verify_long_component ;;
	esac
	start_tmpdir_verify_worker "$vanished_tmpdir"
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	rm -f "$cfg/complete-scan.prom"
	status=0
	shim env FIND_SHIM_ROOT="$dir" TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
		TMPCLEANER_CONF="$cfg/complete-scan.conf" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
		sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ] ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo "FAIL: strict cleanup must tolerate a missing TMPDIR candidate ($vanished_case)"
		fail=1
	fi
	finish_tmpdir_verify_worker
done
rm -f "$fresh/loop"
# Also cover literal characters and \\/\"/\' escapes inside $'...' plus prefixed non-statx diagnostics.
verify_ansi_tmpdir=$fresh'/ansi-\"'"'"'x'
start_tmpdir_verify_worker "$verify_ansi_tmpdir"
touch "$fresh/old"
old "$fresh/old" "$fresh/held"
rm -f "$cfg/complete-scan.prom"
verify_ansi_line="/usr/bin/stat: cannot stat \$'$verify_task/root$fresh"'/ansi-\\\"\'
verify_ansi_line="${verify_ansi_line}'x': No such file or directory"
status=0
shim env STAT_SHIM_VERIFY_WORKER="$verify_worker" STAT_SHIM_VERIFY_DENY="$verify_ansi_tmpdir" \
	STAT_SHIM_VERIFY_LINE="$verify_ansi_line" FIND_SHIM_ROOT="$dir" \
	TMPCLEANER_PROTECT_TMPDIR=1 TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
	TMPCLEANER_CONF="$cfg/complete-scan.conf" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
	sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
	grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
	echo 'FAIL: strict cleanup must parse ANSI-C literals, quote/backslash escapes, and prefixed stat diagnostics'
	fail=1
fi
finish_tmpdir_verify_worker
rm -rf "$fresh/worker-tmpdir"
if command -v python3 >/dev/null; then
	(
		cd /
		exec python3 -c '
import signal, socket, sys
sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[1])
sock.listen()
signal.pause()
' "$fresh/worker.sock"
	) </dev/null >/dev/null 2>&1 9<&- &
	sock_worker=$!
	pids="$pids $sock_worker"
	sock_task=/proc/$sock_worker/task/$sock_worker
	tries=0
	until [ -S "$fresh/worker.sock" ]; do
		tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: socket verification worker did not bind'; exit 1; }
		sleep 0.01
	done
	touch -h -d '13 hours ago' "$fresh/worker.sock"
	# Denying only the holder root view while the unconfined host view succeeds stays complete.
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	rm -f "$cfg/complete-scan.prom"
	status=0
	verify_rules=$(shim env STAT_SHIM_VERIFY_WORKER="$sock_worker" STAT_SHIM_VERIFY_DENY="$fresh/worker.sock" \
		STAT_SHIM_VERIFY_ROOT_ONLY=1 FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
		TMPCLEANER_CONF="$cfg/complete-scan.conf" sh "$here/tmpcleaner" --print-rules 2> "$cfg/complete-scan.err") || status=$?
	if [ "$status" -ne 0 ] || ! printf '%s\n' "$verify_rules" | grep -Fxq "x \"$fresh/worker.sock\"" ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo 'FAIL: --print-rules must protect a live socket inspected through another applicable view'
		fail=1
	fi
	status=0
	shim env STAT_SHIM_VERIFY_WORKER="$sock_worker" STAT_SHIM_VERIFY_DENY="$fresh/worker.sock" \
		STAT_SHIM_VERIFY_ROOT_ONLY=1 FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
		TMPCLEANER_CONF="$cfg/complete-scan.conf" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
		sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 0 ] || [ -e "$fresh/old" ] || [ ! -S "$fresh/worker.sock" ] || [ ! -e "$fresh/held" ] ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo 'FAIL: strict cleanup must succeed when another applicable view inspects the live socket'
		fail=1
	fi
	# Denying every applicable view of the live socket marks the scan partial and blocks strict cleanup.
	for complete_scan in 1 unset ''; do
		touch "$fresh/old"
		old "$fresh/old" "$fresh/held"
		set -- env STAT_SHIM_VERIFY_WORKER="$sock_worker" STAT_SHIM_VERIFY_DENY="$fresh/worker.sock" \
			FIND_SHIM_ROOT="$dir" TMPCLEANER_CONF="$cfg/complete-scan.conf" \
			CLEAN_SHIM_MARKER="$cfg/complete-scan.called" TMPCLEANER_METRICS="$cfg/complete-scan.prom"
		[ "$complete_scan" = unset ] || set -- "$@" TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan"
		expected_status=0
		if [ "$complete_scan" = 1 ]; then expected_status=2; fi
		status=0
		check_out=$(shim "$@" sh "$here/tmpcleaner" --check "$fresh/old" 2> "$cfg/complete-scan.err") || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ] ||
			! grep -Fq "incomplete visibility into live processes ($sock_task)" "$cfg/complete-scan.err"; then
			echo "FAIL: denied live socket check must report partial visibility (complete=$complete_scan)"
			fail=1
		fi
		if [ "$expected_status" = 2 ]; then
			if [ -n "$check_out" ] || ! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
				echo 'FAIL: strict denied live socket check must refuse without a verdict'
				fail=1
			fi
			expected_status=1
		elif [ "$check_out" != "would be removed: $fresh/old" ]; then
			echo 'FAIL: tolerated denied live socket check must retain the usual verdict'
			fail=1
		fi
		rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
		status=0
		shim "$@" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
		if [ "$status" -ne "$expected_status" ] ||
			! grep -Fq "incomplete visibility into live processes ($sock_task)" "$cfg/complete-scan.err" ||
			! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/complete-scan.prom"; then
			echo "FAIL: denied live socket cleanup must mark the scan partial (complete=$complete_scan)"
			fail=1
		fi
		if [ "$expected_status" = 1 ]; then
			if [ ! -e "$fresh/old" ] || [ ! -S "$fresh/worker.sock" ] || [ -e "$cfg/complete-scan.called" ] ||
				! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
				! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
				echo 'FAIL: strict denied live socket cleanup must remove nothing'
				fail=1
			fi
		elif [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ]; then
			echo 'FAIL: tolerated denied live socket cleanup must clean old files and keep held files'
			fail=1
		fi
	done
	# Unlink the bound socket pathname while the listener remains open (ENOENT);
	# strict cleanup must treat the vanished candidate as routine.
	rm -f "$fresh/worker.sock"
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	rm -f "$cfg/complete-scan.prom"
	status=0
	shim env FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
		TMPCLEANER_CONF="$cfg/complete-scan.conf" TMPCLEANER_METRICS="$cfg/complete-scan.prom" \
		sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 0 ] || [ -e "$fresh/worker.sock" ] || [ -e "$fresh/old" ] || [ ! -e "$fresh/held" ] ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/complete-scan.prom" ||
		grep -Fq 'incomplete visibility into live processes' "$cfg/complete-scan.err"; then
		echo 'FAIL: strict cleanup must tolerate an unlinked live socket pathname'
		fail=1
	fi
	# Sentinel-only socket verification batch stops strict cleanup.
	touch "$fresh/old"
	old "$fresh/old" "$fresh/held"
	rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
	status=0
	shim env STAT_SHIM_FAIL=verify-silent FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
		TMPCLEANER_CONF="$cfg/complete-scan.conf" CLEAN_SHIM_MARKER="$cfg/complete-scan.called" \
		TMPCLEANER_METRICS="$cfg/complete-scan.prom" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
	if [ "$status" -ne 1 ] || [ ! -e "$fresh/old" ] || [ -e "$cfg/complete-scan.called" ] ||
		! grep -Fxq 'tmpcleaner_partial_protection_walk NaN' "$cfg/complete-scan.prom" ||
		! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom" ||
		! grep -Fq 'cannot scan processes in use; nothing was removed' "$cfg/complete-scan.err"; then
		echo 'FAIL: sentinel-only socket verification batch must stop strict cleanup'
		fail=1
	fi
	kill "$sock_worker" 2>/dev/null || :
	wait "$sock_worker" 2>/dev/null || :
	forget_pid "$sock_worker"
	# A chrooted socket denied inside its jail while absent outside cannot be inspected.
	if unshare -rmn true 2>/dev/null; then
		jail_sock=/tmp/verify-jail-$$.sock
		mkdir -p "$fresh/verify-jail/tmp"
		unshare -rmn python3 -c '
import os, signal, socket, sys
os.chdir("/")
r, w = os.pipe()
if os.fork() == 0:
    os.close(w)
    os.read(r, 1)
    sys.exit()
os.close(r)
os.chroot(sys.argv[1])
os.chdir("/")
sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[2])
sock.listen()
signal.pause()
' "$fresh/verify-jail" "$jail_sock" </dev/null >/dev/null 2>&1 9<&- &
		jail_worker=$!
		pids="$pids $jail_worker"
		jail_task=/proc/$jail_worker/task/$jail_worker
		tries=0
		until [ -S "$fresh/verify-jail$jail_sock" ] &&
			[ "$(readlink "/proc/$jail_worker/root" 2>/dev/null)" = "$fresh/verify-jail" ]; do
			tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: chrooted socket verification worker did not bind'; exit 1; }
			sleep 0.01
		done
		touch -h -d '13 hours ago' "$fresh/verify-jail$jail_sock"
		touch "$fresh/old"
		old "$fresh/old" "$fresh/held"
		rm -f "$cfg/complete-scan.called" "$cfg/complete-scan.prom"
		status=0
		shim env STAT_SHIM_VERIFY_WORKER="$jail_worker" STAT_SHIM_VERIFY_DENY="$jail_sock" \
			STAT_SHIM_VERIFY_ROOT_ONLY=1 FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
			TMPCLEANER_CONF="$cfg/complete-scan.conf" CLEAN_SHIM_MARKER="$cfg/complete-scan.called" \
			TMPCLEANER_METRICS="$cfg/complete-scan.prom" sh "$here/tmpcleaner" > /dev/null 2> "$cfg/complete-scan.err" || status=$?
		if [ "$status" -ne 1 ] || [ ! -e "$fresh/old" ] || [ ! -S "$fresh/verify-jail$jail_sock" ] ||
			[ -e "$cfg/complete-scan.called" ] ||
			! grep -Fq "incomplete visibility into live processes ($jail_task)" "$cfg/complete-scan.err" ||
			! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/complete-scan.prom" ||
			! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 1' "$cfg/complete-scan.prom"; then
			echo 'FAIL: chrooted socket denied inside its jail must block strict cleanup'
			fail=1
		fi
		kill "$jail_worker" 2>/dev/null || :
		wait "$jail_worker" 2>/dev/null || :
		forget_pid "$jail_worker"
		rm -rf "$fresh/verify-jail"
	fi
fi
rm -f "$cfg/worker-command"
for complete_scan in 0 yes 01; do
	for scan_mode in clean check; do
		set --
		expected_status=1
		if [ "$scan_mode" = check ]; then set -- --check "$fresh/old"; expected_status=2; fi
		touch "$fresh/old"
		old "$fresh/old"
		rm -f "$cfg/complete-scan.called"
		status=0
		shim env TMPCLEANER_REQUIRE_COMPLETE_SCAN="$complete_scan" TMPCLEANER_CONF="$cfg/complete-scan.conf" \
			CLEAN_SHIM_MARKER="$cfg/complete-scan.called" sh "$here/tmpcleaner" "$@" \
			> /dev/null 2> "$cfg/complete-scan.err" || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$fresh/old" ] || [ -e "$cfg/complete-scan.called" ] ||
			! grep -Fq 'invalid TMPCLEANER_REQUIRE_COMPLETE_SCAN (expected 1 or empty)' "$cfg/complete-scan.err"; then
			echo "FAIL: invalid complete-scan setting must stop before cleanup ($complete_scan, $scan_mode)"
			fail=1
		fi
	done
done
exec 9<&-
rm -rf "$fresh" "$scan_kept" "$cfg/complete-scan.conf" "$cfg/complete-scan.called" "$cfg/complete-scan.err" "$cfg/complete-scan.prom"
# Bound the scan-to-cleanup gap, including the in-use scan itself.
scan_root=$(mktemp -d "$dir/scan-age.XXXXXX")
printf 'd %s - - - amM:12h\n' "$scan_root" > "$cfg/scan-age.conf"
touch "$scan_root/old"
old "$scan_root/old"
for scan_list in '' nul; do
	rm -f "$cfg/scan-age.called" "$cfg/scan-age.prom"
	scan_metrics=''
	[ "$scan_list" != nul ] || scan_metrics=$cfg/scan-age.prom
	status=0
	FIND_SHIM_SNAPSHOT_DELAY=2 TMPCLEANER_MAX_SCAN_AGE=1 TMPCLEANER_LIST=$scan_list \
		TMPCLEANER_METRICS=$scan_metrics \
		CLEAN_SHIM_MARKER=$cfg/scan-age.called TMPCLEANER_CONF=$cfg/scan-age.conf \
		sh "$here/tmpcleaner" > "$cfg/scan-age.out" 2> "$cfg/scan-age.err" || status=$?
	scan_err_age=$(LC_ALL=C gawk 'match($0, /^tmpcleaner: in-use snapshot is ([0-9]+[.][0-9][0-9])s old \(limit 1s\); nothing was removed$/, m) { print m[1]; exit }' "$cfg/scan-age.err")
	if [ "$status" -ne 1 ] || [ ! -e "$scan_root/old" ] || [ -e "$cfg/scan-age.called" ] ||
		[ -s "$cfg/scan-age.out" ] || [ -z "$scan_err_age" ] ||
		{ [ -n "$scan_metrics" ] && ! { grep -Fxq 'tmpcleaner_last_failure{category="stale-snapshot"} 1' "$scan_metrics" &&
			grep -Fxq "tmpcleaner_scan_duration_seconds $scan_err_age" "$scan_metrics"; }; }; then
		echo 'FAIL: stale in-use snapshot must refuse both cleanup output modes without calling the backend'
		fail=1
	fi
done
rm -f "$cfg/scan-age.called"
status=0
STAT_SHIM_INUSE_DELAY=2 TMPCLEANER_MAX_SCAN_AGE=1 \
	CLEAN_SHIM_MARKER=$cfg/scan-age.called TMPCLEANER_CONF=$cfg/scan-age.conf \
	sh "$here/tmpcleaner" > "$cfg/scan-age.out" 2> "$cfg/scan-age.err" || status=$?
if [ "$status" -ne 1 ] || [ ! -e "$scan_root/old" ] || [ -e "$cfg/scan-age.called" ] ||
	[ -s "$cfg/scan-age.out" ] ||
	! grep -Eq '^tmpcleaner: in-use snapshot is [0-9]+[.][0-9][0-9]s old \(limit 1s\); nothing was removed$' "$cfg/scan-age.err"; then
	echo 'FAIL: slow in-use scan alone must expire the snapshot without calling the backend'
	fail=1
fi
rm -f "$cfg/scan-age.called" "$cfg/scan-age.prom"
status=0
SCAN_AGE_SHIM_FAIL=1 TMPCLEANER_MAX_SCAN_AGE=999999 TMPCLEANER_METRICS=$cfg/scan-age.prom \
	CLEAN_SHIM_MARKER=$cfg/scan-age.called \
	TMPCLEANER_CONF=$cfg/scan-age.conf sh "$here/tmpcleaner" >/dev/null 2> "$cfg/scan-age.err" || status=$?
if [ "$status" -ne 1 ] || [ ! -e "$scan_root/old" ] || [ -e "$cfg/scan-age.called" ] ||
	! grep -Fxq 'tmpcleaner_last_failure{category="stale-snapshot"} 1' "$cfg/scan-age.prom" ||
	! grep -Fxq 'tmpcleaner_scan_duration_seconds NaN' "$cfg/scan-age.prom" ||
	! grep -Eq '^tmpcleaner_last_run_duration_seconds [0-9]+[.][0-9][0-9]$' "$cfg/scan-age.prom" ||
	! grep -Fxq 'tmpcleaner: in-use snapshot is ?s old (limit 999999s); nothing was removed' "$cfg/scan-age.err"; then
	echo 'FAIL: unavailable snapshot age must refuse cleanup'
	fail=1
fi
for scan_limit in 0 000000 -1 +1 1.5 1s 1000000 ' 1' "1${nl}" bogus; do
	for scan_mode in real --check; do
		set --
		expected_status=1
		[ "$scan_mode" != --check ] || { set -- --check "$scan_root/old"; expected_status=2; }
		status=0
		TMPCLEANER_MAX_SCAN_AGE=$scan_limit CLEAN_SHIM_MARKER=$cfg/scan-age.called \
			TMPCLEANER_CONF=$cfg/scan-age.conf sh "$here/tmpcleaner" "$@" >/dev/null 2> "$cfg/scan-age.err" || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$scan_root/old" ] || [ -e "$cfg/scan-age.called" ] ||
			[ "$(cat "$cfg/scan-age.err")" != "tmpcleaner: invalid TMPCLEANER_MAX_SCAN_AGE: $(printf '%s' "$scan_limit" | tr '\n' '?')" ]; then
			echo 'FAIL: invalid scan age must stop before cleaning with the usual error status'
			fail=1
		fi
	done
done
for scan_mode in --dry-run preview --print-rules --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions --check --check0; do
	set -- "$scan_mode"
	scan_preview=''
	[ "$scan_mode" != preview ] || { set --; scan_preview=1; }
	[ "$scan_mode" != --check ] || set -- --check "$scan_root/old"
	status=0
	printf '%s\0' "$scan_root/old" | FIND_SHIM_SNAPSHOT_DELAY=2 SCAN_AGE_SHIM_FAIL=1 \
		TMPCLEANER_MAX_SCAN_AGE=1 TMPCLEANER_PREVIEW=$scan_preview TMPCLEANER_CONF=$cfg/scan-age.conf \
		sh "$here/tmpcleaner" "$@" >/dev/null 2> "$cfg/scan-age.err" || status=$?
	if [ "$status" -ne 0 ] || [ ! -e "$scan_root/old" ] || grep -q 'in-use snapshot is' "$cfg/scan-age.err"; then
		echo "FAIL: scan age must not refuse previews ($scan_mode)"
		fail=1
	fi
done
for scan_setting in unset empty bounded; do
	touch "$scan_root/old"
	old "$scan_root/old"
	set --
	case "$scan_setting" in
		empty) set -- TMPCLEANER_MAX_SCAN_AGE='' ;;
		bounded) set -- TMPCLEANER_MAX_SCAN_AGE=999999 ;;
	esac
	status=0
	env "$@" FIND_SHIM_SNAPSHOT_DELAY=2 TMPCLEANER_CONF=$cfg/scan-age.conf \
		sh "$here/tmpcleaner" >/dev/null 2> "$cfg/scan-age.err" || status=$?
	if [ "$status" -ne 0 ] || [ -e "$scan_root/old" ]; then
		echo "FAIL: unset, empty or sufficiently large scan age must allow cleanup ($scan_setting)"
		fail=1
	fi
done
rm -rf "$scan_root" "$cfg/scan-age.prom"
# A symlinked /tmp is a setup failure, so its diagnostic quotes no rule.
link_root=$(mktemp -d "$dir/tmp-link.XXXXXX")
printf 'd %s - - - amM:12h\n' "$link_root" > "$cfg/tmp-link.conf"
touch "$link_root/old"
old "$link_root/old"
link_expected_err=$(printf '%s\n' 'tmpcleaner: /tmp must not be a symlink' \
	'tmpcleaner: cannot apply path protections; nothing was removed')
for link_mode in real --print-rules --check; do
	set --
	expected_status=1
	case "$link_mode" in
		--print-rules) set -- --print-rules ;;
		--check) set -- --check "$link_root/old"; expected_status=2 ;;
	esac
	rm -f "$cfg/tmp-link.called"
	status=0
	REALPATH_SHIM_TMP_LINK=1 CLEAN_SHIM_MARKER=$cfg/tmp-link.called TMPCLEANER_CONF=$cfg/tmp-link.conf \
		sh "$here/tmpcleaner" "$@" > "$cfg/tmp-link.out" 2> "$cfg/tmp-link.err" || status=$?
	if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/tmp-link.out" ] || [ ! -e "$link_root/old" ] ||
		[ -e "$cfg/tmp-link.called" ] || [ "$(cat "$cfg/tmp-link.err")" != "$link_expected_err" ]; then
		cat "$cfg/tmp-link.err"
		echo "FAIL: a symlinked /tmp must refuse $link_mode with only the setup diagnostic and no backend call"
		fail=1
	fi
done
set --
rm -rf "$link_root" "$cfg/tmp-link.conf" "$cfg/tmp-link.called" "$cfg/tmp-link.out" "$cfg/tmp-link.err"
# JSON completion records are exact single-line objects, with no prose summary.
summary_ok() {
	# Optional seventh and eighth arguments give pressure_active and
	# partial_protection_walk, both false by default.
	expected=$(printf '{"tmpcleaner":"run","exit_status":%d,"failure":%s,"removed_files":%d,"removed_directories":%d,"removed_bytes":%d,"counts_available":%s,"pressure_active":%s,"partial_protection_walk":%s}' \
		"$1" "$2" "$3" "$4" "$5" "$6" "${7:-false}" "${8:-false}")
	LC_ALL=C gawk -v expected="$expected" '
		/^[{]/ { records++; if ($0 != expected) bad = 1 }
		/^tmpcleaner: [0-9]+ files and [0-9]+ directories disappeared during the run/ { bad = 1 }
		END { exit (records != 1 || bad) }
	' "$cfg/summary.err"
}
summary_metrics_ok() {
	grep -Fxq "tmpcleaner_removed_files $1" "$cfg/summary.prom" &&
	grep -Fxq "tmpcleaner_removed_directories $2" "$cfg/summary.prom" &&
	grep -Fxq "tmpcleaner_removed_bytes $3" "$cfg/summary.prom" &&
	grep -Fxq "tmpcleaner_counts_available $4" "$cfg/summary.prom"
}
summary_root=$(mktemp -d "$dir/summary.XXXXXX")
printf 'd %s - - - amM:12h\n' "$summary_root" > "$cfg/summary.conf"
mkdir "$summary_root/gone"
printf 'summary byte fixture\n' > "$summary_root/gone/old"
summary_bytes=$(wc -c < "$summary_root/gone/old")
old "$summary_root/gone/old" "$summary_root/gone"
status=0
FIND_SHIM_ROOT="$dir" TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
	> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/summary.out" ] || [ -e "$summary_root/gone" ] || ! summary_ok 0 null 1 1 "$summary_bytes" true; then
	echo 'FAIL: JSON summary must report successful disappearance counts exactly once on stderr'
	fail=1
fi
status=0
FIND_SHIM_ROOT="$dir" TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
	> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/summary.out" ] || ! summary_ok 0 null 0 0 0 true || ! summary_metrics_ok 0 0 0 1; then
	echo 'FAIL: JSON and metrics must distinguish a successful empty run from unavailable counts'
	fail=1
fi
# The backend removes the control file and replaces its symlink with a regular file.
printf 'gone' > "$summary_root/control"
old "$summary_root/control"
ln -s control "$summary_root/replaced"
status=0
FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_UNLINK=$summary_root/replaced CLEAN_SHIM_POST_RECREATE=1 TMPCLEANER_LIST=nul \
	TMPCLEANER_CONF=$cfg/summary.conf TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
	sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$summary_root/control" ] || [ ! -f "$summary_root/replaced" ] || [ -L "$summary_root/replaced" ] ||
	! printf '%s\0' "$summary_root/control" | cmp -s - "$cfg/summary.out" ||
	! summary_ok 0 null 1 0 4 true || ! summary_metrics_ok 1 0 4 1; then
	echo 'FAIL: only the missing pathname must contribute to the NUL listing, removal counts and bytes'
	fail=1
fi
rm -f "$summary_root/replaced"
# An X glob can clean a child outside every directory rule, including when a second X walks it too.
x_root=$(mktemp -d "$dir/snapshot-X.XXXXXX")
x_job=$x_root/'job-1 [cache]\new'
mkdir -p "$x_job/cache"
printf 'X "%s/job-*" - - - mM:1h\n' "$x_root" > "$cfg/snapshot-X.conf"
for x_case in independent overlapping; do
	if [ "$x_case" = overlapping ]; then
		printf 'X "%s/job-*/cache" - - - mM:1h\n' "$x_root" >> "$cfg/snapshot-X.conf"
	fi
	printf 'aged child' > "$x_job/cache/old"
	old "$x_job/cache/old"
	if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-X.conf sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/summary.out" 2> "$cfg/summary.err" || [ ! -f "$x_job/cache/old" ] ||
		! printf '%s\0' "$x_job/cache/old" | cmp -s - "$cfg/summary.out"; then
		echo "FAIL: the $x_case X preview must export the old child once and leave it in place"
		fail=1
	fi
	if ! FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-X.conf TMPCLEANER_LIST=nul \
		TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom sh "$here/tmpcleaner" \
		> "$cfg/summary.out" 2> "$cfg/summary.err" || [ -e "$x_job/cache/old" ] ||
		! printf '%s\0' "$x_job/cache/old" | cmp -s - "$cfg/summary.out" ||
		! summary_ok 0 null 1 0 10 true || ! summary_metrics_ok 1 0 10 1; then
		echo "FAIL: the $x_case X cleanup must list the old child once and report its 10 bytes in JSON and metrics"
		fail=1
	fi
done
# A trailing newline in the matched directory belongs to the listed pathname.
x_job="$x_root/job-ending-in-$nl"
mkdir "$x_job"
old "$x_job/old"
if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-X.conf TMPCLEANER_LIST=nul sh "$here/tmpcleaner" \
	> "$cfg/summary.out" 2> "$cfg/summary.err" || [ -e "$x_job/old" ] ||
	! printf '%s\0' "$x_job/old" | cmp -s - "$cfg/summary.out"; then
	echo 'FAIL: the real NUL listing must preserve a trailing newline in an X cleanup root'
	fail=1
fi
rm -rf "$x_root" "$cfg/snapshot-X.conf"
# The backend removes two files. The shim unlinks a third under a sibling rule.
prefix_root=$(mktemp -d "$dir/prefix.XXXXXX")
mkdir -p "$prefix_root/a" "$prefix_root/ab" "$prefix_root/b %/nested"
printf 'd "%s" - - - amM:12h\n' "$prefix_root" "$prefix_root//a/" "$prefix_root/ab" "$prefix_root/b %%/nested" > "$cfg/prefix.conf"
# The missing component keeps this alias from reaching the sibling.
ln -s ../missing/../ab "$prefix_root/a/unreachable"
printf 'r %s/a/unreachable/unlinked\n' "$prefix_root" >> "$cfg/prefix.conf"
printf 'one' > "$prefix_root/a/old"
printf 'two' > "$prefix_root/b %/nested/old"
printf 'unrelated bytes' > "$prefix_root/ab/unlinked"
old "$prefix_root/a/old" "$prefix_root/b %/nested/old"
printf '%s\0' "$prefix_root/a/old" "$prefix_root/b %/nested/old" > "$cfg/prefix.expected"
: > "$cfg/prefix.walks"
if ! FIND_SHIM_CHECK_LOG=$cfg/prefix.walks TMPCLEANER_CONF=$cfg/prefix.conf \
	sh "$here/tmpcleaner" --dry-run "--prefix=$prefix_root/a/old" > /dev/null 2> "$cfg/summary.err" ||
	grep -Fq "$prefix_root" "$cfg/prefix.walks" ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/summary.err"; then
	echo 'FAIL: a preview prefix matching no rule must skip the accounting walks and report zero removals'
	fail=1
fi
: > "$cfg/prefix.walks"
status=0
FIND_SHIM_ROOT="$dir" FIND_SHIM_CHECK_LOG=$cfg/prefix.walks CLEAN_SHIM_POST_UNLINK=$prefix_root/ab/unlinked \
	TMPCLEANER_CONF=$cfg/prefix.conf TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
	sh "$here/tmpcleaner" "--prefix=$prefix_root/a" "--prefix=$prefix_root//b %/" \
	> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
LC_ALL=C sort -z "$cfg/summary.out" > "$cfg/prefix.sorted"
if [ "$status" -ne 0 ] || [ -e "$prefix_root/ab/unlinked" ] ||
	! grep -Fxq "$prefix_root/a" "$cfg/prefix.walks" || grep -Fxq -e "$prefix_root" -e "$prefix_root/ab" "$cfg/prefix.walks" ||
	! cmp -s "$cfg/prefix.expected" "$cfg/prefix.sorted" || ! summary_ok 0 null 2 0 6 true || ! summary_metrics_ok 2 0 6 1; then
	echo 'FAIL: repeated prefixes must walk and account for only the selected roots when a sibling file disappears'
	fail=1
fi
rm -rf "$prefix_root" "$cfg/prefix.conf" "$cfg/prefix.walks" "$cfg/prefix.expected" "$cfg/prefix.sorted"
mkdir "$cfg/accounting-bin"
cat > "$cfg/accounting-bin/cat" <<SHIM
#!/bin/sh
case "\$ACCOUNTING_SHIM_FAIL:\${1:-}" in sizes:*/root-sizes|list-write:*/list) exit 28 ;; esac
exec "$(command -v cat)" "\$@"
SHIM
# A sort or comparison can produce valid records before reporting a failure.
cat > "$cfg/accounting-bin/sort" <<SHIM
#!/bin/sh
"$(command -v sort)" "\$@" || exit \$?
case "\$ACCOUNTING_SHIM_FAIL:\$(readlink /proc/\$\$/fd/1)" in
	sort-before:*/before|sort-after:*/after) exit 28 ;;
esac
SHIM
cat > "$cfg/accounting-bin/comm" <<SHIM
#!/bin/sh
[ "\$ACCOUNTING_SHIM_FAIL" != comm-empty ] || exit 28
"$(command -v comm)" "\$@" || exit \$?
[ "\$ACCOUNTING_SHIM_FAIL" != comm ] || exit 28
SHIM
chmod +x "$cfg/accounting-bin/cat" "$cfg/accounting-bin/sort" "$cfg/accounting-bin/comm"
for accounting_case in sizes:nul sort-before:nul sort-after:nul comm-empty:nul comm:nul report:nul report:1 report:top list:nul list-write:nul; do
	accounting_step=${accounting_case%:*} list_setting=${accounting_case#*:}
	case "$accounting_step" in
		sizes|sort-before) accounting_reason='the pre-cleanup snapshot failed' ;;
		sort-after) accounting_reason='the post-cleanup snapshot failed' ;;
		comm-empty|comm) accounting_reason='the snapshot comparison failed' ;;
		report|list) accounting_reason='the removal report failed' ;;
		list-write) accounting_reason='cannot write the removal list' ;;
	esac
	summary_setting=json
	[ "$list_setting" != top ] || summary_setting=''
	for backend_status in 0 42; do
		expected_failure=null
		[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
		printf 'visible bytes' > "$summary_root/seen"
		old "$summary_root/seen"
		: > "$cfg/summary.prom"
		status=0
		PATH="$cfg/accounting-bin:$PATH" FIND_SHIM_ROOT="$dir" ACCOUNTING_SHIM_FAIL=$accounting_step CLEAN_SHIM_POST_STATUS=$backend_status \
			TMPCLEANER_SUMMARY="$summary_setting" TMPCLEANER_METRICS=$cfg/summary.prom \
			TMPCLEANER_LIST=$list_setting TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		if [ "$status" -ne "$backend_status" ] || [ -e "$summary_root/seen" ] ||
			! grep -Fxq "tmpcleaner_last_exit_status $backend_status" "$cfg/summary.prom" ||
			! summary_metrics_ok 0 0 0 0; then
			echo "FAIL: accounting failure must preserve cleanup and backend status with unavailable metrics ($accounting_case, $backend_status)"
			fail=1
		fi
		if [ -s "$cfg/summary.out" ] || grep -Eq '^tmpcleaner: (removed|  [0-9]+ |[0-9]+ files and )' "$cfg/summary.err" ||
			! grep -Fxq "tmpcleaner: removal counts unavailable: $accounting_reason" "$cfg/summary.err" ||
			{ [ "$summary_setting" = json ] && ! summary_ok "$backend_status" "$expected_failure" 0 0 0 false; }; then
			echo "FAIL: accounting failure must withhold listings and report unavailable counts ($accounting_case, $backend_status)"
			fail=1
		fi
	done
done
printf '13 f %s\0%s' "$summary_root/seen" "13 f $summary_root/other" > "$cfg/acct-sizes-trunc"
printf 'alice' > "$cfg/acct-owners-trunc-name"
printf 'alice\0' > "$cfg/acct-owners-trunc-owner"
printf 'alice\0%s' "$summary_root/seen" > "$cfg/acct-owners-trunc-path"
printf 'f %s' "$summary_root/seen" > "$cfg/acct-before-trunc"
printf 'f %s\0f %s' "$summary_root/seen" "$summary_root/other" > "$cfg/acct-before-tail-trunc"
printf '%s' "$summary_root/seen" > "$cfg/acct-disappeared-trunc"
printf '%s\0%s' "$summary_root" "d $summary_root - - - amM:12h" > "$cfg/acct-walk-roots-trunc"
for acct_loader_case in \
	sizes-dir:nul sizes-trunc:nul sizes-trunc:1 \
	owners-dir:top owners-dir-empty:top owners-trunc-name:top owners-trunc-owner:top owners-trunc-path:top owners-trunc-owner-empty:top \
	before-dir:nul before-trunc:nul before-tail-trunc:nul before-trunc:1 \
	before-dir-empty:nul before-trunc-empty:nul \
	disappeared-dir:nul disappeared-trunc:nul \
	walk-roots-dir:nul walk-roots-trunc:nul; do
	acct_loader=${acct_loader_case%:*} list_setting=${acct_loader_case#*:}
	case "$acct_loader" in
		walk-roots-*) accounting_reason='the pre-cleanup snapshot failed' ;;
		*) accounting_reason='the removal report failed' ;;
	esac
	for backend_status in 0 42; do
		expected_failure=null
		[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
		case "$acct_loader" in
			*-empty) rm -f "$summary_root/seen" ;;
			*)
				printf 'visible bytes' > "$summary_root/seen"
				old "$summary_root/seen"
				;;
		esac
		: > "$cfg/summary.prom"
		status=0
		acct_group_setting=
		case "$acct_loader" in
			sizes-dir) set -- "AWK_SHIM_SIZES=$cfg" ;;
			sizes-trunc) set -- "AWK_SHIM_SIZES=$cfg/acct-sizes-trunc" ;;
			owners-dir|owners-dir-empty) set -- "AWK_SHIM_OWNERS=$cfg"; acct_group_setting=owner ;;
			owners-trunc-name) set -- "AWK_SHIM_OWNERS=$cfg/acct-owners-trunc-name"; acct_group_setting=owner ;;
			owners-trunc-owner|owners-trunc-owner-empty) set -- "AWK_SHIM_OWNERS=$cfg/acct-owners-trunc-owner"; acct_group_setting=owner ;;
			owners-trunc-path) set -- "AWK_SHIM_OWNERS=$cfg/acct-owners-trunc-path"; acct_group_setting=owner ;;
			before-dir|before-dir-empty) set -- "AWK_SHIM_BEFORE=$cfg" ;;
			before-trunc|before-trunc-empty) set -- "AWK_SHIM_BEFORE=$cfg/acct-before-trunc" ;;
			before-tail-trunc) set -- "AWK_SHIM_BEFORE=$cfg/acct-before-tail-trunc" ;;
			disappeared-dir) set -- "AWK_SHIM_DISAPPEARED=$cfg" ;;
			disappeared-trunc) set -- "AWK_SHIM_DISAPPEARED=$cfg/acct-disappeared-trunc" ;;
			walk-roots-dir) set -- "AWK_SHIM_WALK_ROOTS=$cfg" ;;
			walk-roots-trunc) set -- "AWK_SHIM_WALK_ROOTS=$cfg/acct-walk-roots-trunc" ;;
		esac
		env "$@" FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_STATUS=$backend_status \
			TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
			TMPCLEANER_LIST=$list_setting TMPCLEANER_TOP_GROUP="$acct_group_setting" \
			TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		if [ "$status" -ne "$backend_status" ] || [ -e "$summary_root/seen" ] ||
			! grep -Fxq "tmpcleaner_last_exit_status $backend_status" "$cfg/summary.prom" ||
			! summary_metrics_ok 0 0 0 0; then
			echo "FAIL: accounting loader failure must preserve cleanup and backend status with unavailable metrics ($acct_loader_case, $backend_status)"
			fail=1
		fi
		if [ -s "$cfg/summary.out" ] || grep -Eq '^tmpcleaner: (removed|  [0-9]+ |[0-9]+ files and )' "$cfg/summary.err" ||
			! grep -Fxq "tmpcleaner: removal counts unavailable: $accounting_reason" "$cfg/summary.err" ||
			! summary_ok "$backend_status" "$expected_failure" 0 0 0 false; then
			echo "FAIL: accounting loader failure must withhold listings and report unavailable counts ($acct_loader_case, $backend_status)"
			fail=1
		fi
	done
done
rm -f "$cfg/acct-sizes-trunc" "$cfg/acct-owners-trunc-name" "$cfg/acct-owners-trunc-owner" \
	"$cfg/acct-owners-trunc-path" "$cfg/acct-before-trunc" "$cfg/acct-before-tail-trunc" \
	"$cfg/acct-disappeared-trunc" "$cfg/acct-walk-roots-trunc"
# The partial before-walk sees kept but misses its contents. The partial
# after-walk sees only the root, so even kept itself appears to disappear.
mkdir "$summary_root/kept"
printf 'kept bytes' > "$summary_root/kept/fresh"
for walk_case in after:0 after:42 before:0 both:0; do
	partial_walk=${walk_case%:*} backend_status=${walk_case#*:}
	expected_failure=null
	[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
	case "$partial_walk" in
		after)
			list_reason='the post-cleanup walk was incomplete'
			counts_note='counts may include entries the post-cleanup walk could not read'
			observed_dirs=1 ;;
		before)
			list_reason='the pre-cleanup walk was incomplete'
			counts_note='counts may omit entries the pre-cleanup walk could not read'
			observed_dirs=0 ;;
		both)
			list_reason='both cleanup walks were incomplete'
			counts_note='both cleanup walks were incomplete'
			observed_dirs=1 ;;
	esac
	for summary_setting in json ''; do
		for list_setting in '' nul 1 top; do
			observed_files=1
			if [ "$partial_walk" != after ]; then
				printf 'omitted bytes' > "$summary_root/kept/old"
				old "$summary_root/kept/old"
				observed_files=0
				# Give each list mode a visible removal it must withhold.
				if [ -n "$list_setting" ]; then
					printf 'visible bytes' > "$summary_root/seen"
					old "$summary_root/seen"
					observed_files=1
				fi
			fi
			: > "$cfg/summary.prom"
			status=0
			: > "$cfg/partial-walk.called"
			shim env FIND_SHIM_ROOT="$dir" FIND_SHIM_FAIL="snapshot-$partial_walk-partial" CLEAN_SHIM_MARKER=$cfg/partial-walk.called CLEAN_SHIM_POST_STATUS=$backend_status \
				TMPCLEANER_SUMMARY="$summary_setting" TMPCLEANER_METRICS=$cfg/summary.prom \
				TMPCLEANER_LIST="$list_setting" TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
				> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
			if [ "$status" -ne "$backend_status" ] || [ ! -e "$summary_root/kept/fresh" ] ||
				[ -e "$summary_root/kept/old" ] || [ -e "$summary_root/seen" ]; then
				echo "FAIL: incomplete snapshots must preserve cleanup and backend status ($walk_case)"
				fail=1
			fi
			if ! summary_metrics_ok 0 0 0 0; then
				echo "FAIL: incomplete snapshots must publish zero removal metrics with counts unavailable ($walk_case)"
				fail=1
			fi
			if [ -s "$cfg/summary.out" ] || grep -Eq '^tmpcleaner: (removed|  [0-9]+ )' "$cfg/summary.err"; then
				echo "FAIL: incomplete snapshots must withhold removal records ($walk_case, list=$list_setting)"
				fail=1
			fi
			list_warning=$(grep '^tmpcleaner: removal list withheld:' "$cfg/summary.err" || :)
			expected_warning=''
			case "$list_setting" in 1|top) expected_warning="tmpcleaner: removal list withheld: $list_reason" ;; esac
			if [ "$list_warning" != "$expected_warning" ]; then
				echo "FAIL: incomplete snapshots must warn once only for human-readable removal lists ($walk_case)"
				fail=1
			fi
			if [ "$summary_setting" = json ]; then
				if ! summary_ok "$backend_status" "$expected_failure" 0 0 0 false; then
					echo "FAIL: incomplete snapshots must leave JSON counts unavailable and zero ($walk_case)"
					fail=1
				fi
			elif ! grep -Fxq "tmpcleaner: $observed_files files and $observed_dirs directories disappeared during the run ($counts_note)" "$cfg/summary.err"; then
				echo "FAIL: incomplete snapshots must qualify the prose disappearance counts ($walk_case)"
				fail=1
			fi
		done
	done
done
rm -f "$cfg/partial-walk.called"
# Revoking search above the root's parent prevents realpath from resolving it.
snapshot_ancestor=$summary_root/search
snapshot_root=$snapshot_ancestor/parent/root
glob_jobs=$summary_root/glob-jobs
mkdir -p "$snapshot_root" "$snapshot_ancestor/parent/job-1" "$glob_jobs/job-1/cache" "$glob_jobs/job-2/cache"
printf 'kept' > "$snapshot_root/kept"
printf 'kept' > "$glob_jobs/job-2/cache/kept"
set --
chmod a-x "$snapshot_ancestor"
if [ -d "$snapshot_root" ]; then
	drop_dac=-dac_override,-dac_read_search
	set -- setpriv --bounding-set="$drop_dac" --inh-caps="$drop_dac"
fi
chmod u+x "$snapshot_ancestor"
if can_execute "$@" true; then
	for snapshot_type in d x X; do
		printf '%s %s - - - amM:12h\n' "$snapshot_type" "$snapshot_root" > "$cfg/snapshot-root.conf"
		for backend_status in 0 42; do
			expected_failure=null
			[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
			old "$snapshot_root/old"
			status=0
			FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_NO_SEARCH=$snapshot_ancestor CLEAN_SHIM_POST_STATUS=$backend_status \
				TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
				TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" \
				> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
			chmod u+x "$snapshot_ancestor"
			if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/summary.out" ] || [ ! -f "$snapshot_root/kept" ] ||
				[ -e "$snapshot_root/old" ] || ! summary_ok "$backend_status" "$expected_failure" 0 0 0 false ||
				! summary_metrics_ok 0 0 0 0; then
				echo "FAIL: losing search permission above a $snapshot_type snapshot root must withhold removals and preserve status $backend_status"
				fail=1
			fi
		done
		# Revoking search on the parent itself prevents find from looking up the root.
		old "$snapshot_root/old"
		status=0
		CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_NO_SEARCH=${snapshot_root%/*} CLEAN_SHIM_POST_STATUS=0 \
			TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" --print-removable0 \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod u+x "${snapshot_root%/*}"
		if [ "$status" -ne 1 ] || [ -s "$cfg/summary.out" ] || [ ! -f "$snapshot_root/old" ] ||
			! grep -Fq 'snapshot after the preview is incomplete' "$cfg/summary.err"; then
			echo "FAIL: losing search permission on the $snapshot_type root parent must withhold the removable preview"
			fail=1
		fi
		[ "$snapshot_type" != d ] || continue
		# Standalone aged x and X roots behind an inaccessible ancestor or parent
		# must still reach snapshot completeness checks instead of being discarded.
		for denied_dir in "$snapshot_ancestor" "${snapshot_root%/*}"; do
			old "$snapshot_root/old"
			chmod a-x "$denied_dir"
			status=0
			CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
				"$@" sh "$here/tmpcleaner" --print-removable0 > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
			chmod u+x "$denied_dir"
			if [ "$status" -ne 1 ] || [ -s "$cfg/summary.out" ] || [ ! -f "$snapshot_root/old" ] ||
				! grep -Fq 'snapshot before the preview is incomplete' "$cfg/summary.err"; then
				echo "FAIL: inaccessible standalone $snapshot_type root must fail --print-removable0 ($denied_dir)"
				fail=1
			fi
		done
		for backend_status in 0 42; do
			expected_failure=null
			[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
			old "$snapshot_root/old"
			chmod a-x "$snapshot_ancestor"
			status=0
			FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_STATUS=$backend_status \
				TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
				TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" \
				> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
			chmod u+x "$snapshot_ancestor"
			if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/summary.out" ] || [ ! -f "$snapshot_root/kept" ] ||
				[ ! -f "$snapshot_root/old" ] || ! summary_ok "$backend_status" "$expected_failure" 0 0 0 false false true ||
				! summary_metrics_ok 0 0 0 0; then
				echo "FAIL: inaccessible standalone $snapshot_type root must report unavailable counts and preserve status $backend_status"
				fail=1
			fi
		done
		chmod a-x "$snapshot_ancestor"
		status=0
		FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_STATUS=42 \
			TMPCLEANER_LIST=1 TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
			TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod u+x "$snapshot_ancestor"
		if [ "$status" -ne 42 ] || [ -s "$cfg/summary.out" ] ||
			! grep -Fxq 'tmpcleaner: removal list withheld: both cleanup walks were incomplete' "$cfg/summary.err" ||
			! summary_ok 42 '"backend"' 0 0 0 false false true || ! summary_metrics_ok 0 0 0 0; then
			echo "FAIL: inaccessible standalone $snapshot_type root must mark both walks incomplete on status 42"
			fail=1
		fi
		# A final symlink pointing into the inaccessible tree is confirmed as a symlink and ignored.
		ln -s "$snapshot_root" "$summary_root/x-link"
		printf '%s %s - - - amM:12h\n' "$snapshot_type" "$summary_root/x-link" > "$cfg/snapshot-root.conf"
		chmod a-x "$snapshot_ancestor"
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
			"$@" sh "$here/tmpcleaner" --print-removable0 > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod u+x "$snapshot_ancestor"
		rm -f "$summary_root/x-link"
		if [ "$status" -ne 0 ] || [ -s "$cfg/summary.out" ]; then
			echo "FAIL: final symlink standalone $snapshot_type target must remain harmless even when its target is inaccessible"
			fail=1
		fi
		# A glob literal suffix behind an unsearchable parent must remain in rules for
		# --print-rules/--dry-run and reach snapshot completeness checks in previews/runs.
		printf '%s %s/job-*/cache - - - amM:12h\n' "$snapshot_type" "$glob_jobs" > "$cfg/snapshot-root.conf"
		old "$glob_jobs/job-1/cache/old" "$glob_jobs/job-2/cache/old"
		chmod 000 "$glob_jobs/job-1"
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
			"$@" sh "$here/tmpcleaner" --print-rules > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod 700 "$glob_jobs/job-1"
		if [ "$status" -ne 0 ] ||
			! grep -Fxq "x $glob_jobs/job-*/cache" "$cfg/summary.out" ||
			! grep -Fxq "$snapshot_type \"$glob_jobs/job-1/cache\" - - - amM:12h" "$cfg/summary.out"; then
			echo "FAIL: inaccessible parent of $snapshot_type glob literal suffix must keep target in --print-rules"
			fail=1
		fi
		chmod 000 "$glob_jobs/job-1"
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
			"$@" sh "$here/tmpcleaner" --dry-run > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod 700 "$glob_jobs/job-1"
		if { [ "$status" -ne 0 ] && [ "$status" -ne 73 ]; } || [ -s "$cfg/summary.out" ] ||
			[ ! -f "$glob_jobs/job-1/cache/old" ] || [ ! -f "$glob_jobs/job-2/cache/old" ]; then
			echo "FAIL: inaccessible parent of $snapshot_type glob literal suffix must allow --dry-run"
			fail=1
		fi
		chmod 000 "$glob_jobs/job-1"
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
			"$@" sh "$here/tmpcleaner" --print-removable0 > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod 700 "$glob_jobs/job-1"
		if [ "$status" -ne 1 ] || [ -s "$cfg/summary.out" ] || [ ! -f "$glob_jobs/job-1/cache/old" ] ||
			[ ! -f "$glob_jobs/job-2/cache/old" ] ||
			! grep -Fq 'snapshot before the preview is incomplete' "$cfg/summary.err"; then
			echo "FAIL: inaccessible parent of $snapshot_type glob literal suffix must fail --print-removable0"
			fail=1
		fi
		for backend_status in 0 42; do
			expected_failure=null
			[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
			old "$glob_jobs/job-1/cache/old" "$glob_jobs/job-2/cache/old"
			chmod 000 "$glob_jobs/job-1"
			status=0
			FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_STATUS=$backend_status \
				TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
				TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" \
				> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
			chmod 700 "$glob_jobs/job-1"
			if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/summary.out" ] ||
				[ ! -f "$glob_jobs/job-1/cache/old" ] || [ -e "$glob_jobs/job-2/cache/old" ] ||
				! summary_ok "$backend_status" "$expected_failure" 0 0 0 false false true ||
				! summary_metrics_ok 0 0 0 0; then
				echo "FAIL: inaccessible parent of $snapshot_type glob literal suffix must report unavailable counts and preserve status $backend_status"
				fail=1
			fi
		done
		chmod 000 "$glob_jobs/job-1"
		status=0
		FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_STATUS=42 \
			TMPCLEANER_LIST=1 TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
			TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod 700 "$glob_jobs/job-1"
		if [ "$status" -ne 42 ] || [ -s "$cfg/summary.out" ] ||
			! grep -Fxq 'tmpcleaner: removal list withheld: both cleanup walks were incomplete' "$cfg/summary.err" ||
			! summary_ok 42 '"backend"' 0 0 0 false false true || ! summary_metrics_ok 0 0 0 0; then
			echo "FAIL: inaccessible parent of $snapshot_type glob literal suffix must mark both walks incomplete on status 42"
			fail=1
		fi
		mkdir -p "$glob_jobs/link-only"
		ln -s "$snapshot_root" "$glob_jobs/link-only/cache"
		printf '%s %s/link-*/cache - - - amM:12h\n' "$snapshot_type" "$glob_jobs" > "$cfg/snapshot-root.conf"
		chmod 000 "$snapshot_ancestor"
		status=0
		CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
			"$@" sh "$here/tmpcleaner" --print-removable0 > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		chmod 700 "$snapshot_ancestor"
		rm -rf "$glob_jobs/link-only"
		if [ "$status" -ne 0 ] || [ -s "$cfg/summary.out" ]; then
			echo "FAIL: final symlink $snapshot_type glob literal suffix must remain harmless even when its target is inaccessible"
			fail=1
		fi
		# An unsearchable ancestor of a glob directory must refuse before cleanup,
		# both directly and through a symlinked base.
		ln -s "$snapshot_ancestor/parent" "$glob_jobs/locked-alias"
		old "$snapshot_ancestor/parent/job-1/old"
		for glob_base in "$snapshot_ancestor/parent" "$glob_jobs/locked-alias"; do
			printf '%s %s/job-* - - - amM:12h\n' "$snapshot_type" "$glob_base" > "$cfg/snapshot-root.conf"
			for glob_mode in rules preview real; do
				rm -f "$cfg/glob-deny.clean"
				chmod 000 "$snapshot_ancestor"
				status=0
				case "$glob_mode" in
					rules)
						CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
							"$@" sh "$here/tmpcleaner" --print-rules > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$? ;;
					preview)
						CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf \
							"$@" sh "$here/tmpcleaner" --print-removable0 > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$? ;;
					real)
						CAT_SHIM_OUT=/dev/null CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/glob-deny.clean \
							TMPCLEANER_CONF=$cfg/snapshot-root.conf "$@" sh "$here/tmpcleaner" \
							> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$? ;;
				esac
				chmod 700 "$snapshot_ancestor"
				if [ "$status" -ne 1 ] || [ -s "$cfg/summary.out" ] || [ -e "$cfg/glob-deny.clean" ] ||
					[ ! -f "$snapshot_ancestor/parent/job-1/old" ] ||
					! grep -Fq "cannot enumerate $snapshot_type glob" "$cfg/summary.err"; then
					echo "FAIL: inaccessible ancestor of $snapshot_type glob directory must refuse in $glob_mode ($glob_base)"
					fail=1
				fi
			done
		done
		rm -f "$glob_jobs/locked-alias"
		# Losing search permission on an ancestor during enumeration must also refuse.
		printf '%s %s/parent/job-* - - - amM:12h\n' "$snapshot_type" "$snapshot_ancestor" > "$cfg/snapshot-root.conf"
		for glob_mode in preview real; do
			rm -f "$cfg/glob-deny.clean"
			status=0
			case "$glob_mode" in
				preview)
					CAT_SHIM_OUT=/dev/null FIND_SHIM_GLOB_BASE=$snapshot_ancestor/parent \
						FIND_SHIM_GLOB_NO_SEARCH=$snapshot_ancestor TMPCLEANER_CONF=$cfg/snapshot-root.conf \
						"$@" sh "$here/tmpcleaner" --print-removable0 > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$? ;;
				real)
					CAT_SHIM_OUT=/dev/null FIND_SHIM_GLOB_BASE=$snapshot_ancestor/parent \
						FIND_SHIM_GLOB_NO_SEARCH=$snapshot_ancestor CLEAN_SHIM_STATUS=99 \
						CLEAN_SHIM_MARKER=$cfg/glob-deny.clean TMPCLEANER_CONF=$cfg/snapshot-root.conf \
						"$@" sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$? ;;
			esac
			chmod 700 "$snapshot_ancestor"
			if [ "$status" -ne 1 ] || [ -s "$cfg/summary.out" ] || [ -e "$cfg/glob-deny.clean" ] ||
				[ ! -f "$snapshot_ancestor/parent/job-1/old" ] ||
				! grep -Fq "cannot enumerate $snapshot_type glob" "$cfg/summary.err"; then
				echo "FAIL: losing search permission during $snapshot_type glob enumeration must refuse in $glob_mode"
				fail=1
			fi
		done
	done
else
	echo 'SKIP: snapshot search permission loss (cannot drop DAC capabilities)'
fi
# Confirmed missing, non-directory, and final-symlink standalone x/X targets remain harmless.
for snapshot_type in x X; do
	printf 'file' > "$snapshot_root/non-dir"
	ln -s "$snapshot_root" "$snapshot_root/link"
	printf '%s %s - - - amM:12h\n' \
		"$snapshot_type" "$snapshot_root/missing/child" \
		"$snapshot_type" "$snapshot_root/kept/child" \
		"$snapshot_type" "$snapshot_root/non-dir" \
		"$snapshot_type" "$snapshot_root/link" > "$cfg/snapshot-root.conf"
	if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/summary.out" 2> "$cfg/summary.err" || [ -s "$cfg/summary.out" ]; then
		echo "FAIL: confirmed missing, non-directory, or final-symlink $snapshot_type targets must remain harmless in preview"
		fail=1
	fi
	for skipped_target in "$snapshot_root/non-dir" "$snapshot_root/link"; do
		if ! FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null CLEAN_SHIM_POST_UNLINK="$skipped_target" TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json \
			TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_CONF=$cfg/snapshot-root.conf \
			sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || [ -s "$cfg/summary.out" ] ||
			[ -e "$skipped_target" ] || [ -L "$skipped_target" ] ||
			! summary_ok 0 null 0 0 0 true || ! summary_metrics_ok 0 0 0 1; then
			echo "FAIL: confirmed missing, non-directory, or final-symlink $snapshot_type targets must remain harmless in cleanup"
			fail=1
		fi
	done
done
# Confirmed missing, non-directory, and final-symlink glob x/X targets remain harmless,
# while symlinked directory bases continue to expand normally.
glob_ok=$summary_root/glob-ok
mkdir -p "$glob_ok/job-empty" "$glob_ok/job-file" "$glob_ok/job-link" "$glob_ok/dir-base/job-ok"
printf 'file' > "$glob_ok/job-nondir"
printf 'file' > "$glob_ok/job-file/cache"
ln -s "$snapshot_root" "$glob_ok/job-link/cache"
ln -s "$glob_ok/job-nondir" "$glob_ok/file-link"
ln -s "$glob_ok/missing" "$glob_ok/dangling-link"
ln -s "$glob_ok/dir-base" "$glob_ok/dir-link"
old "$glob_ok/dir-base/job-ok/old"
for snapshot_type in x X; do
	printf '%s %s - - - amM:12h\n' \
		"$snapshot_type" "$glob_ok/missing/sub/job-*" \
		"$snapshot_type" "$glob_ok/job-nondir/job-*" \
		"$snapshot_type" "$glob_ok/job-nondir/sub/job-*" \
		"$snapshot_type" "$glob_ok/file-link/job-*" \
		"$snapshot_type" "$glob_ok/dangling-link/job-*" \
		"$snapshot_type" "$glob_ok/job-*/cache" > "$cfg/snapshot-root.conf"
	if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf sh "$here/tmpcleaner" --print-rules \
		> "$cfg/summary.out" 2> "$cfg/summary.err" ||
		grep -Fq "$glob_ok/job-empty/cache" "$cfg/summary.out" ||
		grep -Fq "$glob_ok/job-nondir/cache" "$cfg/summary.out"; then
		echo "FAIL: confirmed missing or non-directory $snapshot_type glob targets must stay harmless in --print-rules"
		fail=1
	fi
	if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/summary.out" 2> "$cfg/summary.err" || [ -s "$cfg/summary.out" ]; then
		echo "FAIL: confirmed missing, non-directory, or final-symlink $snapshot_type glob targets must remain harmless in preview"
		fail=1
	fi
	if ! FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json \
		TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_CONF=$cfg/snapshot-root.conf \
		sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || [ -s "$cfg/summary.out" ] ||
		! summary_ok 0 null 0 0 0 true || ! summary_metrics_ok 0 0 0 1; then
		echo "FAIL: confirmed missing, non-directory, or final-symlink $snapshot_type glob targets must remain harmless in cleanup"
		fail=1
	fi
	# A glob directory that genuinely vanishes during enumeration stays harmless.
	mkdir -p "$glob_ok/vanish"
	printf '%s %s/vanish/job-* - - - amM:12h\n' "$snapshot_type" "$glob_ok" > "$cfg/snapshot-root.conf"
	if ! CAT_SHIM_OUT=/dev/null FIND_SHIM_GLOB_BASE=$glob_ok/vanish FIND_SHIM_GLOB_REMOVE=$glob_ok/vanish \
		TMPCLEANER_CONF=$cfg/snapshot-root.conf sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/summary.out" 2> "$cfg/summary.err" || [ -s "$cfg/summary.out" ] || [ -e "$glob_ok/vanish" ]; then
		echo "FAIL: a $snapshot_type glob directory that vanishes during enumeration must remain harmless"
		fail=1
	fi
	# A symlinked directory base must still expand matching glob targets.
	printf '%s %s/dir-link/job-* - - - amM:12h\n' "$snapshot_type" "$glob_ok" > "$cfg/snapshot-root.conf"
	if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/snapshot-root.conf sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/summary.out" 2> "$cfg/summary.err" ||
		! printf '%s\0' "$glob_ok/dir-base/job-ok/old" | cmp -s - "$cfg/summary.out"; then
		echo "FAIL: symlinked directory base for $snapshot_type glob must still enumerate matches"
		fail=1
	fi
done
# A missing parent and a file root unlinked between walks both allow a complete count.
printf 'r %s\n' "$snapshot_root/missing/child" "$snapshot_root/kept" > "$cfg/snapshot-root.conf"
if ! FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_UNLINK=$snapshot_root/kept TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json \
	TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_CONF=$cfg/snapshot-root.conf \
	sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || [ -e "$snapshot_root/kept" ] ||
	! printf '%s\0' "$snapshot_root/kept" | cmp -s - "$cfg/summary.out" ||
	! summary_ok 0 null 1 0 4 true || ! summary_metrics_ok 1 0 4 1; then
	echo 'FAIL: a vanished snapshot root must still be listed and counted'
	fail=1
fi
rm -rf "$snapshot_ancestor" "$glob_jobs" "$glob_ok" "$cfg/snapshot-root.conf" "$cfg/glob-deny.clean"
# Deletion races during find walks must not count as incomplete walks or unreadable directories.
mkdir "$summary_root/racedir"
printf 'race bytes\n' > "$summary_root/racedir/old"
race_bytes=$(wc -c < "$summary_root/racedir/old")
old "$summary_root/racedir/old" "$summary_root/racedir"
status=0
check_out=$(shim env FIND_SHIM_RACE=1 FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
	TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" --check "$summary_root/racedir" \
	2> "$cfg/summary.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $summary_root/racedir" ] || [ -s "$cfg/summary.err" ]; then
	echo 'FAIL: --check of an existing directory must ignore find deletion races'
	fail=1
fi
status=0
check_out=$(shim env FIND_SHIM_RACE=1 FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
	TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" --check "$summary_root/kept" \
	2> "$cfg/summary.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $summary_root/kept" ]; then
	echo 'FAIL: --check of a kept directory must ignore find deletion races without exiting 2'
	fail=1
fi
status=0
shim env FIND_SHIM_RACE=1 FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
	TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_SUMMARY=json \
	TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
	> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/summary.out" ] || [ -e "$summary_root/racedir" ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/summary.prom" ||
	! summary_metrics_ok 1 1 "$race_bytes" 1 ||
	! summary_ok 0 null 1 1 "$race_bytes" true; then
	echo 'FAIL: find deletion races must not fail strict cleanup, mark the protection walk partial, or invalidate counts'
	fail=1
fi
rm -rf "$summary_root/kept" "$cfg/summary.prom"
for summary_failure in CLEAN_SHIM_STATUS=42 CLEAN_SHIM_POST_STATUS=42 TMPCLEANER_AGE=bogus age-overflow full-age-overflow \
	stale-snapshot strict-walk strict-markers scan-failure; do
	touch "$summary_root/old"
	old "$summary_root/old"
	rm -f "$cfg/summary.called"
	set -- "$summary_failure"
	expected_status=1 expected_failure='"protection"' expected_partial=false
	case "$summary_failure" in
		CLEAN_SHIM_*) expected_status=42 expected_failure='"backend"' ;;
		TMPCLEANER_AGE=bogus) expected_failure='"config"' expected_partial=null ;;
		age-overflow)
			set -- TMPCLEANER_AGE=99999999999999999999d
			expected_failure='"config"' expected_partial=null
			;;
		full-age-overflow)
			set -- TMPCLEANER_FULL_PERCENT=1 TMPCLEANER_FULL_AGE=99999999999999999999d
			expected_failure='"config"' expected_partial=null
			;;
		stale-snapshot)
			set -- FIND_SHIM_SNAPSHOT_DELAY=2 TMPCLEANER_MAX_SCAN_AGE=1
			expected_failure='"stale-snapshot"'
			;;
		strict-walk) set -- FIND_SHIM_FAIL=walk-partial TMPCLEANER_REQUIRE_COMPLETE_SCAN=1; expected_partial=true ;;
		strict-markers) set -- FIND_SHIM_FAIL=markers-unreadable FIND_SHIM_ROOT="$summary_root" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1; expected_partial=true ;;
		scan-failure) set -- STAT_SHIM_FAIL=tmp; expected_partial=null ;;
	esac
	status=0
	shim env FIND_SHIM_ROOT="$dir" "$@" CLEAN_SHIM_MARKER=$cfg/summary.called TMPCLEANER_SUMMARY=json \
		TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" \
		> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
	if [ "$status" -ne "$expected_status" ] || [ -s "$cfg/summary.out" ] ||
		! summary_ok "$expected_status" "$expected_failure" 0 0 0 false false "$expected_partial"; then
		echo "FAIL: JSON failure summary must report its category and retain exit status with unavailable counts ($summary_failure)"
		fail=1
	fi
	if [ "$expected_failure" != '"backend"' ] && { [ ! -e "$summary_root/old" ] || [ -e "$cfg/summary.called" ]; }; then
		echo "FAIL: JSON failure summary must keep old files and stop before cleanup ($summary_failure)"
		fail=1
	fi
done
# Both JSON "run" and "preview" records report partial_protection_walk (true, false, null),
# matching tmpcleaner_partial_protection_walk (1, 0, NaN) on real runs.
for partial_case in \
	'complete|false|0|0|null' \
	'proc-tolerated|true|1|0|null' \
	'walk-tolerated|true|1|0|null' \
	'markers-tolerated|true|1|0|null' \
	'proc-strict|true|1|1|"protection"' \
	'walk-strict|true|1|1|"protection"' \
	'markers-strict|true|1|1|"protection"' \
	'config-early|null|NaN|1|"config"' \
	'version-early|null|NaN|1|"error"'; do
	partial_name=${partial_case%%|*}
	partial_rest=${partial_case#*|}
	partial_json=${partial_rest%%|*}
	partial_rest=${partial_rest#*|}
	partial_gauge=${partial_rest%%|*}
	partial_rest=${partial_rest#*|}
	partial_status=${partial_rest%%|*}
	partial_failure=${partial_rest#*|}
	set -- FIND_SHIM_ROOT="$dir"
	case "$partial_name" in
		complete) ;;
		proc-tolerated) set -- "$@" FIND_SHIM_DENIED_DIR="/proc/$$/task/$$/fd" ;;
		walk-tolerated) set -- "$@" FIND_SHIM_FAIL=walk-partial ;;
		markers-tolerated) set -- "$@" FIND_SHIM_FAIL=markers-unreadable ;;
		proc-strict) set -- "$@" FIND_SHIM_DENIED_DIR="/proc/$$/task/$$/fd" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 ;;
		walk-strict) set -- "$@" FIND_SHIM_FAIL=walk-partial TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 ;;
		markers-strict) set -- "$@" FIND_SHIM_FAIL=markers-unreadable TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 ;;
		config-early) set -- "$@" TMPCLEANER_AGE=bogus ;;
		version-early) set -- "$@" TMPFILES_SHIM_VERSION='systemd 255' ;;
	esac
	if [ "$partial_name" != version-early ]; then
		printf '1234' > "$summary_root/old"
		old "$summary_root/old"
		rm -f "$cfg/summary.prom" "$cfg/summary.called"
		status=0
		shim env "$@" CLEAN_SHIM_MARKER=$cfg/summary.called TMPCLEANER_SUMMARY=json \
			TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_CONF=$cfg/summary.conf \
			sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		run_files=0 run_bytes=0 run_counts=false
		if [ "$partial_status" -eq 0 ]; then
			run_files=1 run_bytes=4 run_counts=true
		fi
		if [ "$status" -ne "$partial_status" ] || [ -s "$cfg/summary.out" ] ||
			{ [ "$partial_status" -eq 0 ] && [ -e "$summary_root/old" ]; } ||
			{ [ "$partial_status" -ne 0 ] && { [ ! -e "$summary_root/old" ] || [ -e "$cfg/summary.called" ]; }; } ||
			! grep -Fxq "tmpcleaner_partial_protection_walk $partial_gauge" "$cfg/summary.prom" ||
			! summary_ok "$partial_status" "$partial_failure" "$run_files" 0 "$run_bytes" "$run_counts" false "$partial_json"; then
			echo "FAIL: JSON run record must report partial_protection_walk $partial_json like the metrics gauge ($partial_name)"
			fail=1
		fi
	fi
	for partial_preview_mode in --dry-run preview; do
		printf '1234' > "$summary_root/old"
		old "$summary_root/old"
		rm -f "$cfg/summary.prom"
		partial_preview_env=
		partial_preview_arg=--dry-run
		if [ "$partial_preview_mode" = preview ]; then
			partial_preview_env=1
			partial_preview_arg=
		fi
		status=0
		shim env "$@" TMPCLEANER_PREVIEW="$partial_preview_env" TMPCLEANER_SUMMARY=json \
			TMPCLEANER_METRICS=$cfg/summary.prom TMPCLEANER_CONF=$cfg/summary.conf \
			sh "$here/tmpcleaner" ${partial_preview_arg:+"$partial_preview_arg"} \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		if [ "$partial_status" -eq 0 ]; then
			want_preview=$(expected_preview_record "$cfg/summary.err" 0 null "$partial_json")
		else
			want_preview="{\"tmpcleaner\":\"preview\",\"exit_status\":$partial_status,\"failure\":$partial_failure,\"would_remove_files\":0,\"would_remove_directories\":0,\"would_remove_bytes\":0,\"counts_available\":false,\"pressure_active\":false,\"partial_protection_walk\":$partial_json}"
		fi
		if [ "$status" -ne "$partial_status" ] || [ -s "$cfg/summary.out" ] || [ ! -e "$summary_root/old" ] ||
			[ -e "$cfg/summary.prom" ] || [ -z "$want_preview" ] ||
			[ "$(grep -c '^[{]' "$cfg/summary.err")" -ne 1 ] ||
			[ "$(grep '^[{]' "$cfg/summary.err")" != "$want_preview" ]; then
			echo "FAIL: JSON preview record must report partial_protection_walk $partial_json ($partial_name, $partial_preview_mode)"
			fail=1
		fi
	done
done
rm -f "$cfg/summary.prom" "$cfg/summary.called"
touch "$summary_root/old"
old "$summary_root/old"
for mode in --dry-run --check --check0 --print-rules --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions; do
	set -- "$mode"
	[ "$mode" != --check ] || set -- "$mode" "$summary_root/old"
	expected_status=0
	# The success shim emits no removal records, so checks report kept.
	case "$mode" in --check|--check0) expected_status=1 ;; esac
	for summary_failure in CLEAN_SHIM_STATUS=0 TMPCLEANER_AGE=bogus; do
		status=0
		printf '%s\0' "$summary_root/old" | shim env "$summary_failure" TMPCLEANER_SUMMARY=json \
			TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" "$@" \
			> "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
		if [ "$summary_failure" = CLEAN_SHIM_STATUS=0 ] && [ "$status" -ne "$expected_status" ]; then
			echo "FAIL: JSON summary preview must exit $expected_status ($mode, status $status)"
			fail=1
		fi
		# Only --dry-run prints a record, and it is a "preview" record, never a "run" one.
		if grep -q '^{"tmpcleaner":"run"' "$cfg/summary.err" || [ ! -e "$summary_root/old" ] ||
			if [ "$mode" = --dry-run ]; then
				[ "$(grep -c '^{"tmpcleaner":"preview"' "$cfg/summary.err")" != 1 ]
			else
				grep -q '^{"tmpcleaner":' "$cfg/summary.err"
			fi; then
			echo "FAIL: previews must not emit a JSON completion record or clean ($mode $summary_failure, status $status)"
			fail=1
		fi
	done
done
for mode in real --check; do
	set --
	[ "$mode" != --check ] || set -- --check "$summary_root/old"
	rm -f "$cfg/summary.called"
	status=0
	TMPCLEANER_SUMMARY=bogus CLEAN_SHIM_MARKER=$cfg/summary.called TMPCLEANER_CONF=$cfg/summary.conf \
		sh "$here/tmpcleaner" "$@" > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
	expected_status=1
	[ "$mode" != --check ] || expected_status=2
	if [ "$status" -ne "$expected_status" ] || [ -e "$cfg/summary.called" ] || [ ! -e "$summary_root/old" ] ||
		! grep -q 'invalid TMPCLEANER_SUMMARY' "$cfg/summary.err"; then
		echo 'FAIL: invalid JSON summary setting must stop before cleaning with the usual error status'
		fail=1
	fi
done
rm -f "$summary_root/old"
for summary_setting in unset empty; do
	status=0
	if [ "$summary_setting" = unset ]; then
		TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
	else
		TMPCLEANER_SUMMARY='' TMPCLEANER_CONF=$cfg/summary.conf sh "$here/tmpcleaner" > "$cfg/summary.out" 2> "$cfg/summary.err" || status=$?
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/summary.out" ] ||
		[ "$(cat "$cfg/summary.err")" != 'tmpcleaner: 0 files and 0 directories disappeared during the run' ]; then
		echo 'FAIL: unset or empty JSON summary setting must preserve default output and exit status'
		fail=1
	fi
done
rm -rf "$summary_root"
for bad_metrics in relative.prom ./metrics.prom "$cfg/metrics.txt" /.prom "/tmp/bad${nl}.prom"; do
	status=0
	TMPCLEANER_METRICS="$bad_metrics" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --print-rules >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 1 ]; then
		echo "FAIL: invalid TMPCLEANER_METRICS '$bad_metrics' should exit 1"
		fail=1
	fi
	status=0
	TMPCLEANER_METRICS="$bad_metrics" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 2 ]; then
		echo "FAIL: --check with invalid TMPCLEANER_METRICS '$bad_metrics' should exit 2"
		fail=1
	fi
done
# Initialized real-run failures replace stale success even before a scan starts.
printf 'd %%T - - - 12h\n' > "$cfg/metrics-bad-root.conf"
for earlyfail in "TMPCLEANER_CONF=$cfg/missing.conf" TMPCLEANER_AGE=bogus TMPCLEANER_LIST=bogus \
	TMPCLEANER_FULL_PERCENT=101 TMPCLEANER_FULL_AGE=bogus "TMPCLEANER_CONF=$cfg/metrics-bad-root.conf"; do
	printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
	rm -f "$cfg/failed-clean"
	status=0
	shim env TMPCLEANER_CONF="$conf" TMPCLEANER_FULL_PERCENT=90 TMPCLEANER_FULL_AGE=30m "$earlyfail" \
		TMPCLEANER_METRICS=$cfg/failure.prom CLEAN_SHIM_MARKER=$cfg/failed-clean sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
	if [ "$status" -ne 1 ] || [ -e "$cfg/failed-clean" ] || ! failure_metrics_ok; then
		echo "FAIL: initialized real-run failure must refresh metrics without cleaning ($earlyfail)"
		fail=1
	fi
done
for invalid_setting in TMPCLEANER_SUMMARY TMPCLEANER_PROTECT_TMPDIR TMPCLEANER_REQUIRE_COMPLETE_SCAN TMPCLEANER_MAX_SCAN_AGE; do
	expected_error="tmpcleaner: invalid $invalid_setting"
	case "$invalid_setting" in
		TMPCLEANER_MAX_SCAN_AGE) expected_error="$expected_error: bogus" ;;
		TMPCLEANER_SUMMARY) expected_error="$expected_error (expected json or empty)" ;;
		*) expected_error="$expected_error (expected 1 or empty)" ;;
	esac
	printf 'tmpcleaner_last_exit_status 0\n' > "$cfg/failure.prom"
	rm -f "$cfg/failed-clean"
	status=0
	shim env "$invalid_setting=bogus" TMPCLEANER_CONF="$conf" TMPCLEANER_METRICS=$cfg/failure.prom \
		CLEAN_SHIM_MARKER=$cfg/failed-clean sh "$here/tmpcleaner" >/dev/null 2> "$cfg/invalid-setting.err" || status=$?
	if [ "$status" -ne 1 ] || [ -e "$cfg/failed-clean" ] || ! failure_metrics_ok ||
		! grep -Fxq 'tmpcleaner_last_failure{category="config"} 1' "$cfg/failure.prom" ||
		[ "$(cat "$cfg/invalid-setting.err")" != "$expected_error" ]; then
		echo "FAIL: invalid $invalid_setting must refresh metrics with the usual status and message"
		fail=1
	fi
done
printf 'existing metrics bytes\n' > "$cfg/metrics.expected"
for mode in --print-rules --print-in-use0 --dry-run --check preview; do
	set -- "$mode"
	preview_env=
	[ "$mode" != --check ] || set -- --check "$dir/old.txt"
	[ "$mode" != preview ] || { set --; preview_env=1; }
	for previewfail in '' CAT_SHIM_FAIL=1 TMPCLEANER_SUMMARY=bogus TMPCLEANER_PROTECT_TMPDIR=bogus \
		TMPCLEANER_REQUIRE_COMPLETE_SCAN=bogus TMPCLEANER_MAX_SCAN_AGE=bogus; do
		cp "$cfg/metrics.expected" "$cfg/metrics.prom"
		rm -f "$cfg/duration.called"
		status=0
		# An empty value is accepted as an unset shim failure flag.
		shim env "${previewfail:-CAT_SHIM_FAIL=}" TMPCLEANER_PREVIEW=$preview_env TMPCLEANER_FULL_PERCENT=50 TMPCLEANER_FULL_AGE=30m \
			DURATION_SHIM_MARKER=$cfg/duration.called SCAN_AGE_SHIM_MARKER=$cfg/duration.called TMPCLEANER_METRICS=$cfg/metrics.prom TMPCLEANER_CONF="$conf" \
			sh "$here/tmpcleaner" "$@" >/dev/null 2>&1 || status=$?
		if ! cmp -s "$cfg/metrics.expected" "$cfg/metrics.prom" || [ -e "$cfg/duration.called" ]; then
			echo "FAIL: preview must preserve existing metrics ($mode $previewfail, status $status)"
			fail=1
		fi
	done
done
status=0
TMPCLEANER_PREVIEW=bogus TMPCLEANER_METRICS=$cfg/metrics.prom TMPCLEANER_CONF=$conf \
	sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/metrics.expected" "$cfg/metrics.prom"; then
	echo 'FAIL: an invalid preview setting must leave existing metrics untouched'
	fail=1
fi
status=0
TMPCLEANER_METRICS=$cfg/metrics.prom TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" --unknown >/dev/null 2>&1 || status=$?
if [ "$status" -ne 2 ] || ! cmp -s "$cfg/metrics.expected" "$cfg/metrics.prom"; then
	echo 'FAIL: rejected CLI usage must not write metrics'
	fail=1
fi
cp "$cfg/metrics.expected" "$cfg/invalid${nl}.prom"
status=0
TMPCLEANER_METRICS="$cfg/invalid${nl}.prom" TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 1 ] || ! cmp -s "$cfg/metrics.expected" "$cfg/invalid${nl}.prom"; then
	echo 'FAIL: an invalid metrics path must leave existing metrics untouched'
	fail=1
fi
# Uptime duration covers the delayed backend even with frozen/reversed date
# values, and preserves both successful and failed cleanup statuses.
mkdir "$dir/duration"
printf 'd %s/duration - - - amM:12h\n' "$dir" > "$cfg/duration.conf"
rm -f "$cfg/duration.prom"
status=0
shim env CLEAN_SHIM_STATUS=42 TMPCLEANER_CONF=$cfg/duration.conf TMPCLEANER_METRICS=$cfg/duration.prom \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/duration.err" || status=$?
if [ "$status" -ne 42 ] ||
	! grep -Fxq 'tmpcleaner_last_success_timestamp_seconds 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 42' "$cfg/duration.prom" ||
	! grep -Fxq '# HELP tmpcleaner_last_failure Failure category of the last run (1 for the active category, 0 otherwise).' "$cfg/duration.prom" ||
	! grep -Fxq '# TYPE tmpcleaner_last_failure gauge' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="config"} 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="protection"} 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="stale-snapshot"} 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="backend"} 1' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="signal"} 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="error"} 0' "$cfg/duration.prom"; then
	echo 'FAIL: a first-ever failing run must write 0 for tmpcleaner_last_success_timestamp_seconds'
	fail=1
fi
# A backend failure after two complete walks still publishes the observed
# removal gauges, while the availability gauge stays 0 for the failed run.
mkdir "$dir/backend-gauges"
printf 'backend gauge fixture\n' > "$dir/backend-gauges/old"
backend_gauge_bytes=$(wc -c < "$dir/backend-gauges/old")
old "$dir/backend-gauges/old"
printf 'd %s/backend-gauges - - - amM:12h\n' "$dir" > "$cfg/backend-gauges.conf"
rm -f "$cfg/backend-gauges.prom"
status=0
shim env CLEAN_SHIM_POST_STATUS=42 TMPCLEANER_CONF=$cfg/backend-gauges.conf TMPCLEANER_METRICS=$cfg/backend-gauges.prom \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/backend-gauges.err" || status=$?
if [ "$status" -ne 42 ] || [ -e "$dir/backend-gauges/old" ] ||
	! grep -Fxq 'tmpcleaner_removed_files 1' "$cfg/backend-gauges.prom" ||
	! grep -Fxq 'tmpcleaner_removed_directories 0' "$cfg/backend-gauges.prom" ||
	! grep -Fxq "tmpcleaner_removed_bytes $backend_gauge_bytes" "$cfg/backend-gauges.prom" ||
	! grep -Fxq 'tmpcleaner_counts_available 0' "$cfg/backend-gauges.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 42' "$cfg/backend-gauges.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="backend"} 1' "$cfg/backend-gauges.prom"; then
	echo 'FAIL: a backend failure after complete walks must publish the observed removal gauges with unavailable counts'
	fail=1
fi
rm -rf "$dir/backend-gauges" "$cfg/backend-gauges.conf" "$cfg/backend-gauges.prom" "$cfg/backend-gauges.err"
for duration_case in 2000000000:0 2000000000:0 1000000000:42; do
	status=0
	shim env DATE_SHIM_VALUE=${duration_case%:*} CLEAN_SHIM_DELAY=0.2 CLEAN_SHIM_STATUS=${duration_case#*:} \
		TMPCLEANER_CONF=$cfg/duration.conf TMPCLEANER_METRICS=$cfg/duration.prom \
		sh "$here/tmpcleaner" >/dev/null 2> "$cfg/duration.err" || status=$?
	if [ "${duration_case#*:}" = 0 ]; then
		success_ts=$(LC_ALL=C gawk '$1 == "tmpcleaner_last_success_timestamp_seconds" { print $2 }' "$cfg/duration.prom")
		expected_success=${duration_case%:*}
	else
		expected_success=$success_ts
	fi
	if [ "$status" -ne "${duration_case#*:}" ] ||
		! grep -Fxq "tmpcleaner_last_run_timestamp_seconds ${duration_case%:*}" "$cfg/duration.prom" ||
		! grep -Fxq "tmpcleaner_last_success_timestamp_seconds $expected_success" "$cfg/duration.prom" ||
		! grep -Fxq "tmpcleaner_last_exit_status ${duration_case#*:}" "$cfg/duration.prom" ||
		! LC_ALL=C gawk '
			$1 == "tmpcleaner_last_run_duration_seconds" { run_found++; if ($2 !~ /^[0-9]+[.][0-9][0-9]$/ || $2 + 0 < 0.20) exit 1; run = $2 + 0 }
			$1 == "tmpcleaner_scan_duration_seconds" { scan_found++; if ($2 !~ /^[0-9]+[.][0-9][0-9]$/) exit 1; scan = $2 + 0 }
			END { if (run_found != 1 || scan_found != 1 || run - scan < 0.19) exit 1 }
		' "$cfg/duration.prom"; then
		echo 'FAIL: run duration must cover backend delay independently of wall-clock changes'
		fail=1
	fi
done
status=0
shim env DURATION_SHIM_FAIL=1 CLEAN_SHIM_STATUS=42 TMPCLEANER_CONF=$cfg/duration.conf TMPCLEANER_METRICS=$cfg/duration.prom \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/duration.err" || status=$?
if [ "$status" -ne 42 ] || ! grep -Fxq 'tmpcleaner_last_run_duration_seconds NaN' "$cfg/duration.prom" ||
	! grep -Eq '^tmpcleaner_scan_duration_seconds [0-9]+[.][0-9][0-9]$' "$cfg/duration.prom" ||
	! grep -Fxq "tmpcleaner_last_success_timestamp_seconds $success_ts" "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 42' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_removed_files 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_removed_directories 0' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_removed_bytes 0' "$cfg/duration.prom" ||
	grep -Fq 'cannot write metrics' "$cfg/duration.err"; then
	echo 'FAIL: duration calculation failure must retain other gauges and status without a warning'
	fail=1
fi
rm -f "$cfg/scan-duration.prom"
status=0
shim env FIND_SHIM_SNAPSHOT_DELAY=0.2 CLEAN_SHIM_DELAY=0.2 CLEAN_SHIM_STATUS=0 \
	TMPCLEANER_CONF=$cfg/duration.conf TMPCLEANER_METRICS=$cfg/scan-duration.prom \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/duration.err" || status=$?
if [ "$status" -ne 0 ] ||
	! LC_ALL=C gawk '
		$1 == "tmpcleaner_last_run_duration_seconds" { run_found++; if ($2 !~ /^[0-9]+[.][0-9][0-9]$/) exit 1; run = $2 + 0 }
		$1 == "tmpcleaner_scan_duration_seconds" { scan_found++; if ($2 !~ /^[0-9]+[.][0-9][0-9]$/ || $2 + 0 < 0.20) exit 1; scan = $2 + 0 }
		END { if (run_found != 1 || scan_found != 1 || run - scan < 0.19) exit 1 }
	' "$cfg/scan-duration.prom"; then
	echo 'FAIL: scan duration must measure scan and snapshot time independently of backend delay'
	fail=1
fi
touch "$dir/duration/old"
old "$dir/duration/old"
rm -f "$cfg/scan-duration.prom"
status=0
shim env SCAN_AGE_SHIM_FAIL=1 TMPCLEANER_CONF=$cfg/duration.conf TMPCLEANER_METRICS=$cfg/scan-duration.prom \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/duration.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$dir/duration/old" ] ||
	! grep -Fxq 'tmpcleaner_scan_duration_seconds NaN' "$cfg/scan-duration.prom" ||
	! grep -Eq '^tmpcleaner_last_run_duration_seconds [0-9]+[.][0-9][0-9]$' "$cfg/scan-duration.prom" ||
	grep -Fq 'cannot write metrics' "$cfg/duration.err" ||
	grep -Fq 'in-use snapshot is' "$cfg/duration.err"; then
	echo 'FAIL: scan duration failure without TMPCLEANER_MAX_SCAN_AGE must publish NaN and keep cleaning'
	fail=1
fi
rm -rf "$cfg/scan-duration.prom" "$cfg/scan-duration.lck"
# Hold the first writer at rename until the second waits for its lock or
# finishes its own rename. Without the lock the first writer publishes last.
metrics_race=$(mktemp -d "$cfg/metrics-race.XXXXXX")
cat > "$metrics_race/wait-for-metrics" <<'SHIM'
#!/bin/sh
exec timeout 15 sh -c 'until [ -f "$1" ]; do sleep 0.01; done' sh "$1"
SHIM
cat > "$metrics_race/flock" <<SHIM
#!/bin/sh
if [ "\$METRICS_WRITER" = second ]; then
	"$(command -v flock)" -n "\$@" && exit 0
	: > "\${TMPCLEANER_METRICS%/*}/release"
fi
exec "$(command -v flock)" "\$@"
SHIM
cat > "$metrics_race/mv" <<SHIM
#!/bin/sh
set -eu
src= dest=
for arg do src=\$dest; dest=\$arg; done
[ "\$dest" = "\$TMPCLEANER_METRICS" ] || exec "$(command -v mv)" "\$@"
gate=\${dest%/*}
cp -- "\$src" "\$gate/\$METRICS_WRITER.staged"
cp -- "\$dest" "\$gate/\$METRICS_WRITER.seen"
if [ "\$METRICS_WRITER" = first ]; then
	: > "\$gate/ready"
	wait-for-metrics "\$gate/release"
fi
"$(command -v mv)" "\$@"
[ "\$METRICS_WRITER" != second ] || : > "\$gate/release"
SHIM
chmod +x "$metrics_race/wait-for-metrics" "$metrics_race/flock" "$metrics_race/mv"
metrics_writer() {
	PATH="$metrics_race:$PATH" METRICS_WRITER=$1 CLEAN_SHIM_STATUS=$2 DATE_SHIM_VALUE=$3 \
		FIND_SHIM_ROOT=$dir/duration TMPCLEANER_CONF=$cfg/duration.conf TMPCLEANER_METRICS=$gate/run.prom \
		sh "$here/tmpcleaner" >/dev/null 2>&1
}
for order in 42:0 0:42; do
	gate=$metrics_race/${order%:*}
	mkdir "$gate"
	cp "$cfg/duration.prom" "$gate/run.prom"
	metrics_writer first "${order%:*}" 2000000001 &
	writer_pid=$!
	pids="$pids $writer_pid"
	"$metrics_race/wait-for-metrics" "$gate/ready" || { echo 'FAIL: timed out waiting for the first metrics writer'; exit 1; }
	first_status=0 second_status=0
	metrics_writer second "${order#*:}" 2000000002 || second_status=$?
	wait "$writer_pid" || first_status=$?
	forget_pid "$writer_pid"
	expected_success=2000000001
	[ "${order#*:}" != 0 ] || expected_success=2000000002
	if [ "$first_status:$second_status" != "$order" ] ||
		! grep -Fxq "tmpcleaner_last_success_timestamp_seconds $expected_success" "$gate/run.prom" ||
		! grep -Fxq "tmpcleaner_last_exit_status $second_status" "$gate/run.prom" ||
		! cmp -s "$cfg/duration.prom" "$gate/first.seen" ||
		! cmp -s "$gate/first.staged" "$gate/second.seen" ||
		! cmp -s "$gate/second.staged" "$gate/run.prom"; then
		echo "FAIL: concurrent metrics writers must preserve the success timestamp, complete files and cleanup statuses ($order)"
		fail=1
	fi
done
rm -rf "$metrics_race"
rm -f "$cfg/duration.called"
shim env DURATION_SHIM_MARKER=$cfg/duration.called SCAN_AGE_SHIM_MARKER=$cfg/duration.called CLEAN_SHIM_STATUS=0 TMPCLEANER_CONF=$cfg/duration.conf \
	sh "$here/tmpcleaner" >/dev/null 2>&1
if [ -e "$cfg/duration.called" ]; then
	echo 'FAIL: metrics-disabled run must not invoke the duration calculation'
	fail=1
fi
rm -f "$cfg/duration.prom" "$cfg/term.marker"
term_tmp=$(mktemp -d "$cfg/term-tmp.XXXXXX")
# Not through shim(): $! must be the tmpcleaner shell itself, not a wrapper subshell.
env PATH="$shimdir:$PATH" TMPDIR="$term_tmp" CLEAN_SHIM_MARKER="$cfg/term.marker" CLEAN_SHIM_DELAY=2 \
	TMPCLEANER_CONF="$cfg/duration.conf" TMPCLEANER_METRICS="$cfg/duration.prom" \
	sh "$here/tmpcleaner" >/dev/null 2>&1 &
term_pid=$!
pids="$pids $term_pid"
tries=0
until [ -s "$cfg/term.marker" ]; do
	tries=$((tries + 1))
	[ "$tries" -lt 200 ] || { echo 'FAIL: timed out waiting for clean shim'; exit 1; }
	sleep 0.01
done
kill -TERM "$term_pid"
status=0
wait "$term_pid" || status=$?
forget_pid "$term_pid"
if [ "$status" -ne 143 ] ||
	! grep -Fxq 'tmpcleaner_last_exit_status 143' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_failure{category="signal"} 1' "$cfg/duration.prom" ||
	! grep -Fxq 'tmpcleaner_last_success_timestamp_seconds 0' "$cfg/duration.prom" ||
	[ -n "$(find "$term_tmp" -mindepth 1 -print -quit)" ]; then
	echo 'FAIL: a TERM-killed run must exit 143, publish status 143 with success timestamp 0, and remove its scratch directory'
	fail=1
fi
rm -f "$cfg/duration.prom" "$cfg/term.marker"
# Repeat the gated TERM run with JSON completion reporting enabled.
env PATH="$shimdir:$PATH" FIND_SHIM_ROOT="$dir" TMPDIR="$term_tmp" CLEAN_SHIM_MARKER="$cfg/term.marker" CLEAN_SHIM_DELAY=2 \
	TMPCLEANER_CONF="$cfg/duration.conf" TMPCLEANER_METRICS="$cfg/duration.prom" TMPCLEANER_SUMMARY=json \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/summary.err" &
term_pid=$!
pids="$pids $term_pid"
tries=0
until [ -s "$cfg/term.marker" ]; do
	tries=$((tries + 1))
	[ "$tries" -lt 200 ] || { echo 'FAIL: timed out waiting for clean shim'; exit 1; }
	sleep 0.01
done
kill -TERM "$term_pid"
status=0
wait "$term_pid" || status=$?
forget_pid "$term_pid"
if [ "$status" -ne 143 ] || ! summary_ok 143 '"signal"' 0 0 0 false ||
	[ -n "$(find "$term_tmp" -mindepth 1 -print -quit)" ]; then
	echo 'FAIL: a TERM-killed JSON run must exit 143, emit exactly one signal completion record on stderr, and remove its scratch directory'
	fail=1
fi
# The duration shim sends TERM only after finish() has emitted its JSON record.
rm -f "$cfg/duration.prom"
status=0
env FIND_SHIM_ROOT="$dir" TMPDIR="$term_tmp" CLEAN_SHIM_STATUS=42 TMPCLEANER_CONF="$cfg/duration.conf" \
	TMPCLEANER_METRICS="$cfg/duration.prom" TMPCLEANER_SUMMARY=json \
	sh -c 'DURATION_SHIM_SIGNAL_PID=$$; export DURATION_SHIM_SIGNAL_PID; exec sh "$1"' \
	sh "$here/tmpcleaner" >/dev/null 2> "$cfg/summary.err" || status=$?
if [ "$status" -ne 42 ] || ! summary_ok 42 '"backend"' 0 0 0 false ||
	! grep -Fxq 'tmpcleaner_last_exit_status 42' "$cfg/duration.prom" ||
	[ -n "$(find "$term_tmp" -mindepth 1 -print -quit)" ]; then
	echo 'FAIL: TERM during finalization must preserve the backend status and JSON record, publish metrics, and remove scratch'
	fail=1
fi
rm -rf "$dir/duration" "$term_tmp" "$cfg/duration.prom" "$cfg/term.marker" "$cfg/summary.err"
size_root=$(mktemp -d "$dir/sizes.XXXXXX")
mkdir "$size_root/olddir" "$size_root/keepdir"
printf '1234567' > "$size_root/a"
printf '890123456789' > "$size_root/olddir/9999 f"
printf 'kept-bytes' > "$size_root/keepdir/fresh"
old "$size_root/a" "$size_root/olddir/9999 f" "$size_root/olddir"
sed "s#$dir#$size_root#" "$conf" > "$cfg/size.conf"
status=0
TMPCLEANER_CONF=$cfg/size.conf TMPCLEANER_METRICS=$cfg/size.prom sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ -e "$size_root/a" ] || [ -e "$size_root/olddir" ] || [ ! -e "$size_root/keepdir/fresh" ] ||
	! grep -Fxq 'tmpcleaner_removed_files 2' "$cfg/size.prom" ||
	! grep -Fxq 'tmpcleaner_removed_directories 1' "$cfg/size.prom" ||
	! grep -Fxq 'tmpcleaner_removed_bytes 19' "$cfg/size.prom"; then
	echo 'FAIL: metrics must report the exact apparent byte sum of removed non-directory entries'
	fail=1
fi
rm -rf "$size_root" "$cfg/size.conf" "$cfg/size.prom"
size_root=$(mktemp -d "$dir/sizes.XXXXXX")
mkdir "$size_root/olddir"
printf '123' > "$size_root/olddir/f"
old "$size_root/olddir/f" "$size_root/olddir"
sed "s#$dir#$size_root#" "$conf" > "$cfg/size.conf"
rm -f "$cfg/find.fprintf"
status=0
shim env FIND_SHIM_FPRINTF_MARKER=$cfg/find.fprintf TMPCLEANER_CONF=$cfg/size.conf \
	sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ -e "$size_root/olddir/f" ] || [ -e "$cfg/find.fprintf" ]; then
	echo 'FAIL: metrics-disabled run must not pass -fprintf to find'
	fail=1
fi
rm -rf "$size_root" "$cfg/size.conf" "$cfg/find.fprintf"
if [ -e "$noawkdir/called" ]; then
	echo 'FAIL: tests/test.sh must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
[ "$fail" = 0 ] || exit 1

run_log=$(env -u LC_ALL LANG=C.UTF-8 TMPCLEANER_LIST=1 TMPCLEANER_METRICS="$cfg/metrics.prom" TMPCLEANER_CONF="$conf" sh "$here/tmpcleaner" 2>&1 >/dev/null)

fail=0
expected_files=$((6 + bind_running + sock_running))
run_ts=$(LC_ALL=C gawk '$1 == "tmpcleaner_last_run_timestamp_seconds" { print $2 }' "$cfg/metrics.prom" 2>/dev/null || :)
if ! { [ -f "$cfg/metrics.prom" ] &&
	grep -Fxq '# HELP tmpcleaner_removed_files Number of files removed in the last run.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_removed_files gauge' "$cfg/metrics.prom" &&
	grep -Fxq "tmpcleaner_removed_files $expected_files" "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_removed_directories Number of directories removed in the last run.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_removed_directories gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_removed_directories 2' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_removed_bytes Apparent size in bytes of non-directory entries observed removed in the last run.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_removed_bytes gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_removed_bytes 0' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_counts_available Whether the last run exited 0 with complete removal counts.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_counts_available gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_counts_available 1' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_protected_paths Number of in-use /tmp paths the last run protected from cleanup.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_protected_paths gauge' "$cfg/metrics.prom" &&
	grep -Eq '^tmpcleaner_protected_paths [1-9][0-9]*$' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_expired_markers Number of .tmpcleaner-keep markers expired under TMPCLEANER_MARKER_AGE in the last run.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_expired_markers gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_last_run_timestamp_seconds Unix timestamp of the last run completion.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_last_run_timestamp_seconds gauge' "$cfg/metrics.prom" &&
	grep -Eq '^tmpcleaner_last_run_timestamp_seconds [1-9][0-9]*$' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_last_success_timestamp_seconds Unix timestamp of the last run that exited 0.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_last_success_timestamp_seconds gauge' "$cfg/metrics.prom" &&
	grep -Fxq "tmpcleaner_last_success_timestamp_seconds $run_ts" "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_last_exit_status Exit status of the last run.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_last_exit_status gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_last_failure Failure category of the last run (1 for the active category, 0 otherwise).' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_last_failure gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_failure{category="config"} 0' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_failure{category="protection"} 0' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_failure{category="stale-snapshot"} 0' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_failure{category="backend"} 0' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_failure{category="signal"} 0' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_last_failure{category="error"} 0' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_pressure_mode_active Whether the pressure age override was selected in the last run.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_pressure_mode_active gauge' "$cfg/metrics.prom" &&
	grep -Fxq 'tmpcleaner_pressure_mode_active 0' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_last_run_duration_seconds Elapsed seconds from metrics initialization to publication.' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_last_run_duration_seconds gauge' "$cfg/metrics.prom" &&
	grep -Eq '^tmpcleaner_last_run_duration_seconds [0-9]+[.][0-9][0-9]$' "$cfg/metrics.prom" &&
	grep -Fxq '# HELP tmpcleaner_scan_duration_seconds Elapsed seconds from the start of the in-use scan to cleanup start (NaN when unknown).' "$cfg/metrics.prom" &&
	grep -Fxq '# TYPE tmpcleaner_scan_duration_seconds gauge' "$cfg/metrics.prom" &&
	grep -Eq '^tmpcleaner_scan_duration_seconds [0-9]+[.][0-9][0-9]$' "$cfg/metrics.prom"; }; then
	echo "FAIL: real run should write all gauges matching the summary counts and pressure decision"
	fail=1
fi
rm -f "$cfg/metrics.prom"
if ! { [ "$(printf '%s\n' "$run_log" | grep -c '^tmpcleaner: [0-9]')" = 1 ] &&
	printf '%s\n' "$run_log" | grep -Fxq "tmpcleaner: $expected_files files and 2 directories disappeared during the run"; }; then
	echo "FAIL: real run should log one summary with the expected removal counts"
	fail=1
fi
if ! { [ "$(printf '%s\n' "$run_log" | grep -Fxc "tmpcleaner: removed: $dir/old.txt")" = 1 ] &&
	[ "$(printf '%s\n' "$run_log" | grep -Fxc "tmpcleaner: removed: $dir/old\x0a<0>forged")" = 1 ] &&
	[ "$(printf '%s\n' "$run_log" | grep -c '^tmpcleaner: removed: ')" = "$expected_files" ] &&
	[ "$(printf '%s\n' "$run_log" | grep -c '^tmpcleaner: removed directory: ')" = 2 ]; }; then
	echo "FAIL: listing should log every removed path once with newlines escaped"
	fail=1
fi
if printf '%s\n' "$run_log" | grep -Fxq "tmpcleaner: removed: $dir/open a%b.txt" ||
	printf '%s\n' "$run_log" | grep -Fxq "tmpcleaner: removed directory: $dir/workdir"; then
	echo "FAIL: listing should not log held files or kept directories as removed"
	fail=1
fi
if printf '%s\n' "$run_log" | grep -Fq "removed: $dir/ghost"; then
	echo "FAIL: a crafted name must not list a path that never existed"
	fail=1
fi
if printf '%s\n' "$run_log" | grep -q '^<'; then
	echo "FAIL: a filename must not forge a journal line"
	fail=1
fi
if printf '%s\n' "$run_log" | grep -q 'Removing'; then
	echo "FAIL: removal debug lines should not leak into the log"
	fail=1
fi
ctrl_top=$(mktemp -d "$(printf '/tmp/tmpcleaner-top-\001\t\177-XXXXXX')")
ctrl_masked=$(printf '%s' "$ctrl_top" | LC_ALL=C tr '\001-\037\177' '[?*]')
mkdir -p "$dir/top/sub"
touch "$dir/top/1" "$dir/top/2" "$dir/top/sub/3" "$ctrl_top/1" "$ctrl_top/2"
old "$dir/top/1" "$dir/top/2" "$dir/top/sub/3" "$dir/top/sub" "$dir/top" "$ctrl_top/1" "$ctrl_top/2" "$ctrl_top"
printf 'd "%s/top" - - - amM:12h\nd "%s" - - - amM:12h\n' "$dir" "$ctrl_top" > "$cfg/top.conf"
status=0
TMPCLEANER_LIST=top TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" > "$cfg/top.out" 2> "$cfg/top.err" || status=$?
top_expected=$(printf 'tmpcleaner: 5 files and 1 directories disappeared during the run\ntmpcleaner:   4 under %s\ntmpcleaner:   2 under %s' "$dir" "$ctrl_masked")
if [ "$status" -ne 0 ] || [ -s "$cfg/top.out" ] || [ "$(cat "$cfg/top.err")" != "$top_expected" ]; then
	echo "FAIL: TMPCLEANER_LIST=top should log the summary followed by top-level entries in descending count order with control bytes masked"
	fail=1
fi
mkdir -p "$dir/top/sub"
printf '0123456789' > "$dir/top/1"
printf '0123456789' > "$dir/top/2"
printf '0123456789' > "$dir/top/sub/3"
head -c 1000 /dev/zero > "$ctrl_top/big"
old "$dir/top/1" "$dir/top/2" "$dir/top/sub/3" "$dir/top/sub" "$dir/top" "$ctrl_top/big" "$ctrl_top"
for bad_top in bogus 0 1 "bytes${nl}"; do
	rm -f "$cfg/top.called"
	status=0
	shim env CLEAN_SHIM_MARKER=$cfg/top.called TMPCLEANER_LIST=top TMPCLEANER_TOP="$bad_top" \
		TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" \
		> "$cfg/top.out" 2> "$cfg/summary.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/top.out" ] || [ -e "$cfg/top.called" ] ||
		[ ! -e "$ctrl_top/big" ] || [ ! -e "$dir/top/sub/3" ] ||
		! grep -Fxq 'tmpcleaner: invalid TMPCLEANER_TOP (expected entries, bytes or empty)' "$cfg/summary.err" ||
		! summary_ok 1 '"config"' 0 0 0 false false null; then
		echo "FAIL: invalid TMPCLEANER_TOP must fail with config error before cleanup ($bad_top)"
		fail=1
	fi
	status=0
	TMPCLEANER_TOP="$bad_top" TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" --check "$ctrl_top/big" \
		> "$cfg/top.out" 2> "$cfg/top.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/top.out" ] ||
		[ "$(cat "$cfg/top.err")" != 'tmpcleaner: invalid TMPCLEANER_TOP (expected entries, bytes or empty)' ]; then
		echo "FAIL: --check with invalid TMPCLEANER_TOP must exit 2 ($bad_top)"
		fail=1
	fi
done
rm -f "$cfg/summary.err"
# TMPCLEANER_LIST=top groups by TMPCLEANER_TOP_DEPTH components too; invalid depths stop before cleaning.
mkdir -p "$dir/jobs/a" "$dir/jobs/b"
printf 'd "%s/jobs" - - - amM:12h\n' "$dir" > "$cfg/top-depth.conf"
for bad_depth in 0 6 x 10 "3${nl}"; do
	printf 'x' > "$dir/jobs/a/1"
	old "$dir/jobs/a/1"
	rm -f "$cfg/top-depth.called"
	status=0
	shim env CLEAN_SHIM_MARKER=$cfg/top-depth.called TMPCLEANER_LIST=top TMPCLEANER_TOP_DEPTH="$bad_depth" \
		TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" > "$cfg/top-depth.out" 2> "$cfg/top-depth.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/top-depth.out" ] || [ -e "$cfg/top-depth.called" ] || [ ! -f "$dir/jobs/a/1" ] ||
		! grep -q '^tmpcleaner: invalid TMPCLEANER_TOP_DEPTH: ' "$cfg/top-depth.err"; then
		echo "FAIL: invalid TMPCLEANER_TOP_DEPTH must fail with a config error before cleanup ($bad_depth)"
		fail=1
	fi
	status=0
	TMPCLEANER_TOP_DEPTH="$bad_depth" TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" --check "$dir/jobs/a/1" \
		> "$cfg/top-depth.out" 2> "$cfg/top-depth.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/top-depth.out" ] ||
		! grep -q '^tmpcleaner: invalid TMPCLEANER_TOP_DEPTH: ' "$cfg/top-depth.err"; then
		echo "FAIL: --check with invalid TMPCLEANER_TOP_DEPTH must exit 2 ($bad_depth)"
		fail=1
	fi
done
for top_mode in entries bytes; do
	printf 'x' > "$dir/jobs/a/1"
	printf 'x' > "$dir/jobs/a/2"
	printf 'x' > "$dir/jobs/a/3"
	printf '0123456789' > "$dir/jobs/b/1"
	old "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/a/3" "$dir/jobs/b/1"
	status=0
	TMPCLEANER_LIST=top TMPCLEANER_TOP_DEPTH=3 TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-depth.conf \
		sh "$here/tmpcleaner" > "$cfg/top-depth.out" 2> "$cfg/top-depth.err" || status=$?
	if [ "$top_mode" = bytes ]; then
		top_depth_expected=$(printf 'tmpcleaner: 4 files and 0 directories disappeared during the run\ntmpcleaner:   1 (10 bytes) under %s\ntmpcleaner:   3 (3 bytes) under %s' "$dir/jobs/b" "$dir/jobs/a")
	else
		top_depth_expected=$(printf 'tmpcleaner: 4 files and 0 directories disappeared during the run\ntmpcleaner:   3 under %s\ntmpcleaner:   1 under %s' "$dir/jobs/a" "$dir/jobs/b")
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/top-depth.out" ] || [ "$(cat "$cfg/top-depth.err")" != "$top_depth_expected" ] ||
		[ -e "$dir/jobs/a/1" ] || [ -e "$dir/jobs/b/1" ] || [ ! -d "$dir/jobs/a" ] || [ ! -d "$dir/jobs/b" ]; then
		echo "FAIL: TMPCLEANER_LIST=top should group removals by TMPCLEANER_TOP_DEPTH components (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
mkdir -p "$dir/jobs/a/sub"
for top_mode in entries bytes; do
	for group_mode in '' path; do
		printf 'x' > "$dir/jobs/a/1"
		printf 'x' > "$dir/jobs/a/2"
		printf '01' > "$dir/jobs/a/sub/1"
		printf '01' > "$dir/jobs/a/sub/2"
		printf '0123456789' > "$dir/jobs/b/1"
		printf '01234567890123456789' > "$dir/jobs/shallow"
		old "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/a/sub/1" "$dir/jobs/a/sub/2" "$dir/jobs/b/1" "$dir/jobs/shallow"
		status=0
		TMPCLEANER_LIST=top TMPCLEANER_TOP_DEPTH=4 TMPCLEANER_TOP_GROUP=$group_mode TMPCLEANER_TOP=$top_mode \
			TMPCLEANER_CONF=$cfg/top-depth.conf sh "$here/tmpcleaner" > "$cfg/top-depth.out" 2> "$cfg/top-depth.err" || status=$?
		if [ "$top_mode" = bytes ]; then
			top_depth_expected=$(printf 'tmpcleaner: 6 files and 0 directories disappeared during the run\ntmpcleaner:   1 (20 bytes) under %s\ntmpcleaner:   1 (10 bytes) under %s\ntmpcleaner:   2 (4 bytes) under %s\ntmpcleaner:   1 (1 bytes) under %s\ntmpcleaner:   1 (1 bytes) under %s' \
				"$dir/jobs/shallow" "$dir/jobs/b/1" "$dir/jobs/a/sub" "$dir/jobs/a/1" "$dir/jobs/a/2")
		else
			top_depth_expected=$(printf 'tmpcleaner: 6 files and 0 directories disappeared during the run\ntmpcleaner:   2 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s\ntmpcleaner:   1 under %s' \
				"$dir/jobs/a/sub" "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/b/1" "$dir/jobs/shallow")
		fi
		if [ "$status" -ne 0 ] || [ -s "$cfg/top-depth.out" ] || [ "$(cat "$cfg/top-depth.err")" != "$top_depth_expected" ] ||
			[ -e "$dir/jobs/shallow" ] || [ -e "$dir/jobs/a/sub/1" ] || [ -e "$dir/jobs/b/1" ]; then
			echo "FAIL: TMPCLEANER_LIST=top should make files shallower than TMPCLEANER_TOP_DEPTH their own group (TMPCLEANER_TOP=$top_mode, TMPCLEANER_TOP_GROUP=$group_mode)"
			fail=1
		fi
	done
done
rm -rf "$dir/jobs" "$cfg/top-depth.conf" "$cfg/top-depth.called" "$cfg/top-depth.out" "$cfg/top-depth.err"
# TMPCLEANER_LIST=top groups by owner under TMPCLEANER_TOP_GROUP=owner; invalid values stop before cleaning.
owner_name=$(id -un)
mkdir -p "$dir/jobs/a" "$dir/jobs/b"
printf 'd "%s/jobs" - - - amM:12h\n' "$dir" > "$cfg/top-group.conf"
for bad_group in bogus OWNER user "owner${nl}"; do
	printf 'x' > "$dir/jobs/a/1"
	old "$dir/jobs/a/1"
	rm -f "$cfg/top-group.called"
	status=0
	shim env CLEAN_SHIM_MARKER=$cfg/top-group.called TMPCLEANER_LIST=top TMPCLEANER_TOP_GROUP="$bad_group" \
		TMPCLEANER_CONF=$cfg/top-group.conf sh "$here/tmpcleaner" > "$cfg/top-group.out" 2> "$cfg/top-group.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/top-group.out" ] || [ -e "$cfg/top-group.called" ] || [ ! -f "$dir/jobs/a/1" ] ||
		! grep -Fxq 'tmpcleaner: invalid TMPCLEANER_TOP_GROUP (expected path, owner or empty)' "$cfg/top-group.err"; then
		echo "FAIL: invalid TMPCLEANER_TOP_GROUP must fail with a config error before cleanup ($bad_group)"
		fail=1
	fi
	status=0
	TMPCLEANER_TOP_GROUP="$bad_group" TMPCLEANER_CONF=$cfg/top-group.conf sh "$here/tmpcleaner" --check "$dir/jobs/a/1" \
		> "$cfg/top-group.out" 2> "$cfg/top-group.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/top-group.out" ] ||
		[ "$(cat "$cfg/top-group.err")" != 'tmpcleaner: invalid TMPCLEANER_TOP_GROUP (expected path, owner or empty)' ]; then
		echo "FAIL: --check with invalid TMPCLEANER_TOP_GROUP must exit 2 ($bad_group)"
		fail=1
	fi
done
for top_mode in entries bytes; do
	for summary_mode in '' json; do
		for group_mode in '' owner; do
			printf 'x' > "$dir/jobs/a/1"
			printf 'x' > "$dir/jobs/a/2"
			printf '0123456789' > "$dir/jobs/b/1"
			old "$dir/jobs/a/1" "$dir/jobs/a/2" "$dir/jobs/b/1"
			status=0
			shim env TMPCLEANER_LIST=top TMPCLEANER_TOP_GROUP=$group_mode TMPCLEANER_SUMMARY=$summary_mode \
				TMPCLEANER_TOP=$top_mode TMPCLEANER_CONF=$cfg/top-group.conf \
				sh "$here/tmpcleaner" > "$cfg/top-group.out" 2> "$cfg/top-group.err${group_mode:+.owner}" || status=$?
			if [ "$status" -ne 0 ] || [ -s "$cfg/top-group.out" ] || [ -e "$dir/jobs/a/1" ] || [ -e "$dir/jobs/b/1" ]; then
				echo "FAIL: TMPCLEANER_LIST=top runs for the TMPCLEANER_TOP_GROUP check should succeed (TMPCLEANER_TOP=$top_mode, TMPCLEANER_TOP_GROUP=$group_mode)"
				fail=1
			fi
		done
		if [ "$top_mode" = bytes ]; then
			group_expected=$(printf 'tmpcleaner:   3 (12 bytes) owned by %s' "$owner_name")
		else
			group_expected=$(printf 'tmpcleaner:   3 owned by %s' "$owner_name")
		fi
		if [ "$summary_mode" = json ]; then
			summary_pattern='^[{]'
		else
			summary_pattern='^tmpcleaner: [0-9]* files and [0-9]* directories disappeared'
		fi
		if [ "$(grep -c "$summary_pattern" "$cfg/top-group.err.owner")" -ne 1 ] ||
			[ "$(grep "$summary_pattern" "$cfg/top-group.err.owner")" != "$(grep "$summary_pattern" "$cfg/top-group.err")" ] ||
			! grep -q '^tmpcleaner:   3 .*under ' "$cfg/top-group.err" ||
			[ "$(grep '^tmpcleaner:   ' "$cfg/top-group.err.owner")" != "$group_expected" ]; then
			echo "FAIL: TMPCLEANER_LIST=top should group removals by owner with unchanged counts under TMPCLEANER_TOP_GROUP=owner (TMPCLEANER_TOP=$top_mode, TMPCLEANER_SUMMARY=$summary_mode)"
			fail=1
		fi
	done
done
rm -rf "$dir/jobs" "$cfg/top-group.conf" "$cfg/top-group.called" "$cfg/top-group.out" "$cfg/top-group.err" "$cfg/top-group.err.owner"
# Synthetic multi-owner TMPCLEANER_LIST=top snapshot: owner tie ordering, control-byte masking,
# ignored TMPCLEANER_TOP_DEPTH, and prose fail-closed behavior on load_owners errors.
mkdir -p "$dir/owners/alice/sub" "$dir/owners/uid" "$dir/owners/ctrl" "$dir/owners/zoe" "$dir/owners/anon"
printf 'd "%s/owners" - - - amM:12h\n' "$dir" > "$cfg/owners.conf"
ctrl_owner=$(printf 'ctrl\001\t\n\r\037\177')
printf '%s\0%s\0' \
	alice "$dir/owners/alice-shallow" \
	alice "$dir/owners/alice/sub/2" \
	12345 "$dir/owners/uid/1" \
	"$ctrl_owner" "$dir/owners/ctrl/1" \
	zoe "$dir/owners/zoe/1" > "$cfg/owners.map"
for top_mode in entries bytes; do
	if [ "$top_mode" = bytes ]; then
		owners_lines=$(printf 'tmpcleaner:   1 (10 bytes) owned by 12345\ntmpcleaner:   1 (10 bytes) owned by ctrl??????\ntmpcleaner:   1 (10 bytes) owned by zoe\ntmpcleaner:   1 (10 bytes) with an unknown owner\ntmpcleaner:   2 (6 bytes) owned by alice')
	else
		owners_lines=$(printf 'tmpcleaner:   2 owned by alice\ntmpcleaner:   1 owned by 12345\ntmpcleaner:   1 owned by ctrl??????\ntmpcleaner:   1 owned by zoe\ntmpcleaner:   1 with an unknown owner')
	fi
	for summary_mode in '' json; do
		if [ "$summary_mode" = json ]; then
			owners_expected=$(printf '%s\n%s' "$owners_lines" '{"tmpcleaner":"run","exit_status":0,"failure":null,"removed_files":6,"removed_directories":0,"removed_bytes":46,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}')
		else
			owners_expected=$(printf 'tmpcleaner: 6 files and 0 directories disappeared during the run\n%s' "$owners_lines")
		fi
		for depth_setting in '' 4; do
			printf 'abc' > "$dir/owners/alice-shallow"
			printf 'def' > "$dir/owners/alice/sub/2"
			printf '0123456789' > "$dir/owners/uid/1"
			printf '0123456789' > "$dir/owners/ctrl/1"
			printf '0123456789' > "$dir/owners/zoe/1"
			printf '0123456789' > "$dir/owners/anon/1"
			old "$dir/owners/alice-shallow" "$dir/owners/alice/sub/2" "$dir/owners/uid/1" "$dir/owners/ctrl/1" "$dir/owners/zoe/1" "$dir/owners/anon/1"
			status=0
			AWK_SHIM_OWNERS=$cfg/owners.map FIND_SHIM_ROOT="$dir" TMPCLEANER_LIST=top TMPCLEANER_TOP_GROUP=owner \
				TMPCLEANER_TOP_DEPTH=$depth_setting TMPCLEANER_SUMMARY=$summary_mode TMPCLEANER_TOP=$top_mode \
				TMPCLEANER_CONF=$cfg/owners.conf sh "$here/tmpcleaner" > "$cfg/owners.out" 2> "$cfg/owners.err" || status=$?
			if [ "$status" -ne 0 ] || [ -s "$cfg/owners.out" ] || [ "$(cat "$cfg/owners.err")" != "$owners_expected" ] ||
				[ -e "$dir/owners/alice-shallow" ] || [ -e "$dir/owners/alice/sub/2" ] ||
				[ -e "$dir/owners/uid/1" ] || [ -e "$dir/owners/ctrl/1" ] ||
				[ -e "$dir/owners/zoe/1" ] || [ -e "$dir/owners/anon/1" ]; then
				echo "FAIL: TMPCLEANER_LIST=top with TMPCLEANER_TOP_GROUP=owner must order tied owners in byte order before unknown owner, mask control bytes and ignore TMPCLEANER_TOP_DEPTH (TMPCLEANER_TOP=$top_mode, summary=$summary_mode, depth='$depth_setting')"
				fail=1
			fi
		done
	done
done
printf 'alice' > "$cfg/owners-trunc-name"
printf 'alice\0' > "$cfg/owners-trunc-owner"
printf 'alice\0%s' "$dir/owners/alice-shallow" > "$cfg/owners-trunc-path"
for owners_fail_kind in dir trunc-name trunc-owner trunc-path; do
	case "$owners_fail_kind" in
		dir) owners_fail_src=$cfg ;;
		trunc-name) owners_fail_src=$cfg/owners-trunc-name ;;
		trunc-owner) owners_fail_src=$cfg/owners-trunc-owner ;;
		trunc-path) owners_fail_src=$cfg/owners-trunc-path ;;
	esac
	printf 'abc' > "$dir/owners/alice-shallow"
	old "$dir/owners/alice-shallow"
	status=0
	AWK_SHIM_OWNERS=$owners_fail_src TMPCLEANER_LIST=top TMPCLEANER_TOP_GROUP=owner \
		TMPCLEANER_CONF=$cfg/owners.conf sh "$here/tmpcleaner" > "$cfg/owners.out" 2> "$cfg/owners.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/owners.out" ] || [ -e "$dir/owners/alice-shallow" ] ||
		[ "$(cat "$cfg/owners.err")" != 'tmpcleaner: removal counts unavailable: the removal report failed' ]; then
		echo "FAIL: TMPCLEANER_LIST=top with TMPCLEANER_TOP_GROUP=owner must fail closed in prose mode on load_owners error ($owners_fail_kind)"
		fail=1
	fi
done
rm -rf "$dir/owners" "$cfg/owners.conf" "$cfg/owners.map" "$cfg/owners-trunc-name" \
	"$cfg/owners-trunc-owner" "$cfg/owners-trunc-path" "$cfg/owners.out" "$cfg/owners.err"
top_dry_entries=$(printf 'tmpcleaner: would remove 4 files and 1 directories (about 1030 bytes)\ntmpcleaner:   4 under %s\ntmpcleaner:   1 under %s' "$dir" "$ctrl_masked")
top_dry_bytes=$(printf 'tmpcleaner: would remove 4 files and 1 directories (about 1030 bytes)\ntmpcleaner:   1 (1000 bytes) under %s\ntmpcleaner:   4 (30 bytes) under %s' "$ctrl_masked" "$dir")
ctrl_top_escaped=$(printf '%s' "$ctrl_top" | LC_ALL=C gawk '
	BEGIN { for (i = 1; i < 32; i++) esc[sprintf("%c", i)] = sprintf("\\x%02x", i); esc[sprintf("%c", 127)] = "\\x7f" }
	{
		for (i = 1; i <= length($0); i++) {
			c = substr($0, i, 1)
			printf "%s", (c in esc) ? esc[c] : c
		}
	}')
top_suggest_entries=$(printf '# %d entries would be removed under %s\nx "%s"\n' \
	2 "$dir/top/sub" "$dir/top/sub" \
	1 "$dir/top/1" "$dir/top/1" 1 "$dir/top/2" "$dir/top/2" \
	1 "$ctrl_masked/big" "$ctrl_top_escaped/big")
top_suggest_bytes=$(printf '# %d entries (%d bytes) would be removed under %s\nx "%s"\n' \
	1 1000 "$ctrl_masked/big" "$ctrl_top_escaped/big" \
	2 10 "$dir/top/sub" "$dir/top/sub" \
	1 10 "$dir/top/1" "$dir/top/1" 1 10 "$dir/top/2" "$dir/top/2")
for top_mode in unset '' entries bytes; do
	status=0
	if [ "$top_mode" = unset ]; then
		TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" --dry-run > "$cfg/top.out" 2> "$cfg/top.err" || status=$?
	else
		TMPCLEANER_TOP="$top_mode" TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" --dry-run > "$cfg/top.out" 2> "$cfg/top.err" || status=$?
	fi
	expected_dry=$top_dry_entries
	[ "$top_mode" != bytes ] || expected_dry=$top_dry_bytes
	if [ "$status" -ne 0 ] || [ -s "$cfg/top.out" ] ||
		[ "$(grep -E '^tmpcleaner: (would remove|  )' "$cfg/top.err")" != "$expected_dry" ]; then
		echo "FAIL: --dry-run breakdown did not match expected ranking for TMPCLEANER_TOP=$top_mode"
		fail=1
	fi
	status=0
	if [ "$top_mode" = unset ]; then
		suggest_top_out=$(TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/top.err") || status=$?
	else
		suggest_top_out=$(TMPCLEANER_TOP="$top_mode" TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/top.err") || status=$?
	fi
	expected_suggest=$top_suggest_entries
	[ "$top_mode" != bytes ] || expected_suggest=$top_suggest_bytes
	if [ "$status" -ne 0 ] || [ -s "$cfg/top.err" ] || [ "$suggest_top_out" != "$expected_suggest" ]; then
		echo "FAIL: --suggest-exclusions did not match expected ranking for TMPCLEANER_TOP=$top_mode"
		fail=1
	fi
done
status=0
TMPCLEANER_LIST=top TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" > "$cfg/top.out" 2> "$cfg/top.err" || status=$?
top_real_bytes=$(printf 'tmpcleaner: 4 files and 1 directories disappeared during the run\ntmpcleaner:   1 (1000 bytes) under %s\ntmpcleaner:   4 (30 bytes) under %s' "$ctrl_masked" "$dir")
if [ "$status" -ne 0 ] || [ -s "$cfg/top.out" ] || [ -e "$ctrl_top/big" ] || [ -e "$dir/top/sub" ] ||
	[ "$(cat "$cfg/top.err")" != "$top_real_bytes" ]; then
	echo "FAIL: TMPCLEANER_LIST=top with TMPCLEANER_TOP=bytes should rank the large file first and show byte totals"
	fail=1
fi
for top_mode in '' entries; do
	mkdir -p "$dir/top/sub"
	printf '0123456789' > "$dir/top/1"
	printf '0123456789' > "$dir/top/2"
	printf '0123456789' > "$dir/top/sub/3"
	head -c 1000 /dev/zero > "$ctrl_top/big"
	old "$dir/top/1" "$dir/top/2" "$dir/top/sub/3" "$dir/top/sub" "$dir/top" "$ctrl_top/big" "$ctrl_top"
	status=0
	TMPCLEANER_LIST=top TMPCLEANER_TOP="$top_mode" TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" > "$cfg/top.out" 2> "$cfg/top.err" || status=$?
	top_real_entries=$(printf 'tmpcleaner: 4 files and 1 directories disappeared during the run\ntmpcleaner:   4 under %s\ntmpcleaner:   1 under %s' "$dir" "$ctrl_masked")
	if [ "$status" -ne 0 ] || [ -s "$cfg/top.out" ] || [ "$(cat "$cfg/top.err")" != "$top_real_entries" ]; then
		echo "FAIL: TMPCLEANER_LIST=top with TMPCLEANER_TOP='$top_mode' should preserve entry-count ranking"
		fail=1
	fi
done
# With JSON summaries the prose line is dropped, the breakdown stays and the
# single completion record follows it; every group fits in ten lines, so the
# breakdown sums to the record's counts.
top_json_record='{"tmpcleaner":"run","exit_status":0,"failure":null,"removed_files":4,"removed_directories":1,"removed_bytes":1030,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}'
for top_mode in unset bytes; do
	mkdir -p "$dir/top/sub"
	printf '0123456789' > "$dir/top/1"
	printf '0123456789' > "$dir/top/2"
	printf '0123456789' > "$dir/top/sub/3"
	head -c 1000 /dev/zero > "$ctrl_top/big"
	old "$dir/top/1" "$dir/top/2" "$dir/top/sub/3" "$dir/top/sub" "$dir/top" "$ctrl_top/big" "$ctrl_top"
	status=0
	if [ "$top_mode" = unset ]; then
		FIND_SHIM_ROOT="$dir" TMPCLEANER_LIST=top TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" \
			> "$cfg/top.out" 2> "$cfg/top.err" || status=$?
		top_json_expected=$(printf 'tmpcleaner:   4 under %s\ntmpcleaner:   1 under %s\n%s' "$dir" "$ctrl_masked" "$top_json_record")
	else
		FIND_SHIM_ROOT="$dir" TMPCLEANER_LIST=top TMPCLEANER_TOP=bytes TMPCLEANER_SUMMARY=json TMPCLEANER_CONF=$cfg/top.conf sh "$here/tmpcleaner" \
			> "$cfg/top.out" 2> "$cfg/top.err" || status=$?
		top_json_expected=$(printf 'tmpcleaner:   1 (1000 bytes) under %s\ntmpcleaner:   4 (30 bytes) under %s\n%s' "$ctrl_masked" "$dir" "$top_json_record")
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/top.out" ] || [ -e "$ctrl_top/big" ] || [ -e "$dir/top/sub" ] ||
		grep -q 'disappeared during the run' "$cfg/top.err" ||
		[ "$(cat "$cfg/top.err")" != "$top_json_expected" ]; then
		echo "FAIL: TMPCLEANER_LIST=top with TMPCLEANER_SUMMARY=json (TMPCLEANER_TOP=$top_mode) should print the breakdown before the single JSON record and no prose summary"
		fail=1
	fi
	if ! LC_ALL=C gawk -v by_bytes="$([ "$top_mode" = bytes ] && echo 1)" '
		/^[{]/ {
			records++
			if (top_lines == 0) bad = 1
			if (!match($0, /"removed_files":([0-9]+),"removed_directories":([0-9]+),"removed_bytes":([0-9]+),/, m)) bad = 1
			files = m[1] + 0; directories = m[2] + 0; bytes = m[3] + 0
			next
		}
		/^tmpcleaner:   [0-9]+ / {
			if (records) bad = 1
			top_lines++
			split($0, f, " ")
			entries += f[2]
			if (by_bytes) {
				if (!match($0, /^tmpcleaner:   [0-9]+ [(]([0-9]+) bytes[)] under /, b)) bad = 1
				sum_bytes += b[1]
			}
		}
		END {
			if (records != 1 || bad || entries != files + directories) exit 1
			if (by_bytes && sum_bytes != bytes) exit 1
		}
	' "$cfg/top.err"; then
		echo "FAIL: TMPCLEANER_LIST=top breakdown under TMPCLEANER_SUMMARY=json should precede the record and sum to its counts (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
rm -rf "$dir/top" "$ctrl_top" "$cfg/top.conf" "$cfg/top.out" "$cfg/top.err"
ctrl_top=
# Eleven top-level groups: 01 ties 02 and 03 on bytes with a lower count, 02 and
# 03 tie on both, and 04 to 11 tie on both. The breakdown shows ten groups, so 11
# is dropped. The config lists the groups out of name order so neither removal
# order nor its reverse matches the name tie-break.
for n in 01 02 03 04 05 06 07 08 09 10 11; do
	tie_tops="$tie_tops $(mktemp -d "/tmp/tmpcleaner-tie-$n-XXXXXX")"
done
tie_path() { printf '%s\n' $tie_tops | grep -F "/tmpcleaner-tie-$1-"; }
tie_fill() {
	printf '%015d' 0 > "$(tie_path 01)/a"
	printf '%015d' 0 > "$(tie_path 01)/b"
	for n in 02 03; do
		printf '%010d' 0 > "$(tie_path $n)/a"
		printf '%010d' 0 > "$(tie_path $n)/b"
		printf '%010d' 0 > "$(tie_path $n)/c"
	done
	for n in 04 05 06 07 08 09 10 11; do
		printf x > "$(tie_path $n)/a"
	done
	for t in $tie_tops; do
		old "$t"/* "$t"
	done
}
: > "$cfg/tie.conf"
for n in 07 11 02 05 09 01 04 10 03 08 06; do
	printf 'd "%s" - - - amM:12h\n' "$(tie_path $n)" >> "$cfg/tie.conf"
done
tie_entries=
tie_bytes=
for n in 02 03; do
	tie_entries="$tie_entries${nl}tmpcleaner:   3 under $(tie_path $n)"
	tie_bytes="$tie_bytes${nl}tmpcleaner:   3 (30 bytes) under $(tie_path $n)"
done
tie_entries="$tie_entries${nl}tmpcleaner:   2 under $(tie_path 01)"
tie_bytes="$tie_bytes${nl}tmpcleaner:   2 (30 bytes) under $(tie_path 01)"
for n in 04 05 06 07 08 09 10; do
	tie_entries="$tie_entries${nl}tmpcleaner:   1 under $(tie_path $n)"
	tie_bytes="$tie_bytes${nl}tmpcleaner:   1 (1 bytes) under $(tie_path $n)"
done
tie_fill
for top_mode in unset bytes; do
	status=0
	if [ "$top_mode" = unset ]; then
		TMPCLEANER_CONF=$cfg/tie.conf sh "$here/tmpcleaner" --dry-run > "$cfg/tie.out" 2> "$cfg/tie.err" || status=$?
		expected_tie="tmpcleaner: would remove 16 files and 0 directories (about 98 bytes)$tie_entries"
	else
		TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/tie.conf sh "$here/tmpcleaner" --dry-run > "$cfg/tie.out" 2> "$cfg/tie.err" || status=$?
		expected_tie="tmpcleaner: would remove 16 files and 0 directories (about 98 bytes)$tie_bytes"
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/tie.out" ] ||
		[ "$(grep -E '^tmpcleaner: (would remove|  )' "$cfg/tie.err")" != "$expected_tie" ]; then
		echo "FAIL: --dry-run breakdown should break ties by count then name and show at most 10 groups (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
for top_mode in unset bytes; do
	tie_fill
	status=0
	if [ "$top_mode" = unset ]; then
		TMPCLEANER_LIST=top TMPCLEANER_CONF=$cfg/tie.conf sh "$here/tmpcleaner" > "$cfg/tie.out" 2> "$cfg/tie.err" || status=$?
		expected_tie="tmpcleaner: 16 files and 0 directories disappeared during the run$tie_entries"
	else
		TMPCLEANER_LIST=top TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/tie.conf sh "$here/tmpcleaner" > "$cfg/tie.out" 2> "$cfg/tie.err" || status=$?
		expected_tie="tmpcleaner: 16 files and 0 directories disappeared during the run$tie_bytes"
	fi
	if [ "$status" -ne 0 ] || [ -s "$cfg/tie.out" ] || [ -e "$(tie_path 11)/a" ] ||
		[ "$(cat "$cfg/tie.err")" != "$expected_tie" ]; then
		echo "FAIL: TMPCLEANER_LIST=top should break ties by count then name and show at most 10 groups (TMPCLEANER_TOP=$top_mode)"
		fail=1
	fi
done
rm -rf $tie_tops "$cfg/tie.conf" "$cfg/tie.out" "$cfg/tie.err"
tie_tops=
printf 'd relative-path - - - 1h\n' > "$cfg/bad.conf"
if TMPCLEANER_CONF=$cfg/bad.conf sh "$here/tmpcleaner" 2>/dev/null; then
	echo "FAIL: a systemd-tmpfiles error should make tmpcleaner fail"
	fail=1
fi
touch "$dir/old.txt"
status=0
TMPCLEANER_CONF=$cfg/bad.conf sh "$here/tmpcleaner" --check "$dir/old.txt" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 2 ]; then
	echo "FAIL: a systemd-tmpfiles error in --check should exit 2"
	fail=1
fi
rm -f "$cfg/bad.conf" "$dir/old.txt"
if TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" > /dev/null 2> "$cfg/bad.err" ||
	[ "$(cat "$cfg/bad.err")" != "tmpcleaner: cannot read $dir/missing.conf" ]; then
	echo "FAIL: missing config should fail"
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg TMPCLEANER_AGE=1h sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" || status=$?
if [ "$status" -ne 1 ] || [ "$(cat "$cfg/bad.err")" != "tmpcleaner: cannot read $cfg" ]; then
	echo "FAIL: directory TMPCLEANER_CONF with TMPCLEANER_AGE should exit 1"
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg sh "$here/tmpcleaner" --print-rules > /dev/null 2> "$cfg/bad.err" || status=$?
if [ "$status" -ne 1 ] || [ "$(cat "$cfg/bad.err")" != "tmpcleaner: cannot read $cfg" ]; then
	echo "FAIL: directory TMPCLEANER_CONF should exit 1"
	fail=1
fi
help_out=$(TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" --help) || {
	echo "FAIL: --help should exit 0 without config"
	fail=1
}
if ! TMPCLEANER_CONF=$dir/missing.conf sh "$here/tmpcleaner" -h >/dev/null; then
	echo "FAIL: -h should exit 0 without config"
	fail=1
fi
printf '%s\n' "$help_out" | grep -Fq -- '--print-rules' || {
	echo "FAIL: help should mention --print-rules"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--print-in-use0' || {
	echo "FAIL: help should mention --print-in-use0"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--suggest-exclusions' || {
	echo "FAIL: help should mention --suggest-exclusions"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--check PATH' || {
	echo "FAIL: help should mention --check PATH"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--check-config' || {
	echo "FAIL: help should mention --check-config"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_CONF_D' || {
	echo "FAIL: help should mention TMPCLEANER_CONF_D"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_AGE' || {
	echo "FAIL: help should mention TMPCLEANER_AGE"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_MAX_SCAN_AGE' || {
	echo 'FAIL: help should mention TMPCLEANER_MAX_SCAN_AGE'
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'Positive integer of at most six digits with m, min,' || {
	echo 'FAIL: help should name the six-digit positive bound of TMPCLEANER_MARKER_AGE'
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_LIST' || {
	echo "FAIL: help should mention TMPCLEANER_LIST"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_TOP_GROUP' || {
	echo "FAIL: help should mention TMPCLEANER_TOP_GROUP"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_TOP_DEPTH' || {
	echo "FAIL: help should mention TMPCLEANER_TOP_DEPTH"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq 'TMPCLEANER_METRICS' || {
	echo "FAIL: help should mention TMPCLEANER_METRICS"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--dry-run' || {
	echo "FAIL: help should mention --dry-run"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--prefix=PATH' || {
	echo "FAIL: help should mention --prefix=PATH"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--exclude-prefix=PATH' || {
	echo "FAIL: help should mention --exclude-prefix=PATH"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '--exclude-from0=FILE' || {
	echo "FAIL: help should mention --exclude-from0=FILE"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '- is not accepted with --check0' || {
	echo "FAIL: help should note that --exclude-from0=- is not accepted with --check0"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- 'rejected' || {
	echo "FAIL: help should mention rejected"
	fail=1
}
printf '%s\n' "$help_out" | grep -Fq -- '.tmpcleaner-keep' || {
	echo "FAIL: help should mention .tmpcleaner-keep"
	fail=1
}
gone() { [ ! -e "$dir/$1" ] || { echo "FAIL: $1 should be deleted"; fail=1; }; }
kept() { [ -e "$dir/$1" ] || { echo "FAIL: $1 should be kept"; fail=1; }; }
gone old.txt; gone olddir; gone weirdX; gone emptydir
kept mixed/fresh
gone "old${nl}<0>forged"
kept freshdir
kept "*"; kept "we[i]rd?"; kept "back\\slash*"; kept "new${nl}line"
kept 'back\slash'; gone backslash
kept "c${cr}d"; kept "t${tab}b"; kept "q\"uote"
kept new.txt; kept krb5cc_1000; kept distro-auth; kept "quoted dir/f"; kept "quoted dir"; kept .X11-unix/X0; kept .X0-lock; kept systemd-private-abc/tmp/f
kept "open a%b.txt"; kept workdir/f; kept "${utf8#"$dir"/}"
[ -z "$exe_pid" ] || kept sleep
[ -z "$map_pid" ] || kept mapped
if [ "$sock_running" = 1 ]; then
	kept sock; kept "${nlsock#"$dir"/}"; kept sockdir/s; kept dotsock; gone victim/f
fi
if [ "$chrootsock_running" = 1 ]; then
	kept chrootsock
fi
if [ "$sockbatch_running" = 1 ]; then
	kept "s'1"; kept b1; kept b200; kept b205
fi
if [ "$detached_running" = 1 ]; then
	kept detached/f
fi
if [ "$jail_running" = 1 ]; then
	kept jail/data/state; kept alias/jail/data/state
fi
if [ "$rootfs_running" = 1 ]; then
	kept rootfs/data/state
fi
if [ "$bind_running" = 1 ]; then
	kept work; kept work/f; kept work/cwd/f
	[ -z "$exe_pid" ] || kept work/sleep
	[ -z "$map_pid" ] || kept work/mapped
	gone work/unused
	# Aliases at /tmp paths and nested binds must protect only the backing file.
	for mode in direct nested; do
		mkdir -p "$dir/held" "$dir/big"
		touch "$dir/held/f" "$dir/big/f"
		old "$dir/held/f" "$dir/big/f" "$dir/held" "$dir/big"
		# shellcheck disable=SC2016 # arguments are expanded by the inner sh
		unshare -rm sh -ec '
			if [ "$3" = direct ]; then
				mount --bind "$1/held" "$1/big"
				exec sleep infinity < "$1/big/f"
			else
				mount --bind "$1" "$2"
				mount --bind "$1/held" "$2/big"
				exec sleep infinity < "$2/big/f"
			fi
		' sh "$dir" "$bindpoint" "$mode" &
		alias_pid=$!
		pids="$pids $alias_pid"
		if [ "$mode" = direct ]; then
			alias_path=$dir/big/f
		else
			alias_path=$bindpoint/big/f
		fi
		waited=0
		until [ "$(readlink "/proc/$alias_pid/fd/0" 2>/dev/null)" = "$alias_path" ]; do
			if [ "$waited" -ge 100 ]; then
				echo "FAIL: timed out waiting for $mode bind-mounted process"
				exit 1
			fi
			waited=$((waited + 1))
			sleep 0.1
		done
		TMPCLEANER_CONF=$conf sh "$here/tmpcleaner" 2> "$cfg/alias.err"
		gone big/f; kept held/f
		kill "$alias_pid"
		wait "$alias_pid" 2>/dev/null || :
		forget_pid "$alias_pid"
	done
fi

# A regular .tmpcleaner-keep file one or two levels below /tmp keeps its
# directory until the marker is deleted, while a symlinked marker does not.
marker_top=$(mktemp -d /tmp/tmpcleaner-keep.XXXXXX)
ctrl_job="$dir/job$(printf '\001')"
mkdir -p "$dir/job" "$dir/symlink-job" "$ctrl_job"
touch "$dir/job/.tmpcleaner-keep" "$dir/job/old" \
	"$marker_top/.tmpcleaner-keep" "$marker_top/old" \
	"$ctrl_job/.tmpcleaner-keep" "$ctrl_job/old" \
	"$dir/symlink-job/old"
ln -s "$dir/job/.tmpcleaner-keep" "$dir/symlink-job/.tmpcleaner-keep"
old "$dir/job/.tmpcleaner-keep" "$dir/job/old" "$dir/job" \
	"$marker_top/.tmpcleaner-keep" "$marker_top/old" "$marker_top" \
	"$ctrl_job/.tmpcleaner-keep" "$ctrl_job/old" "$ctrl_job" \
	"$dir/symlink-job/old" "$dir/symlink-job"
printf 'd %s - - - amM:12h\nd %s/job - - - amM:12h\nd %s - - - amM:12h\n' \
	"$dir" "$dir" "$marker_top" > "$cfg/marker.conf"
status=0
marker_preview=$(TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --dry-run 2>&1) || status=$?
if [ "$status" -ne 0 ] ||
	printf '%s\n' "$marker_preview" | grep -Fq 'ignored .tmpcleaner-keep at unsupported depth:' ||
	printf '%s\n' "$marker_preview" | grep -Fq "$dir/job/old" ||
	printf '%s\n' "$marker_preview" | grep -Fq "$marker_top/old" ||
	! printf '%s\n' "$marker_preview" | grep -Fq "$dir/symlink-job/old"; then
	echo 'FAIL: --dry-run must keep .tmpcleaner-keep directories and announce a symlinked-marker directory'
	fail=1
fi
TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --print-in-use0 > "$cfg/marker.inuse"
if JOB=$dir/job TOP=$marker_top LC_ALL=C gawk '
	BEGIN { RS = "\0" }
	$0 == ENVIRON["JOB"] || index($0, ENVIRON["JOB"] "/") == 1 ||
	$0 == ENVIRON["TOP"] || index($0, ENVIRON["TOP"] "/") == 1 { found = 1 }
	END { exit !found }
' "$cfg/marker.inuse"; then
	echo 'FAIL: --print-in-use0 must stay process-only and omit .tmpcleaner-keep directories'
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-export.prom \
	sh "$here/tmpcleaner" --print-markers0 > "$cfg/marker.markers0" 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.err" ] || [ -e "$cfg/marker-export.prom" ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$ctrl_job/old" ] || [ ! -e "$dir/symlink-job/old" ] ||
	! JOB=$dir/job TOP=$marker_top CTRL=$ctrl_job SYM=$dir/symlink-job LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		prev != "" && $0 <= prev { bad = 1 }
		{ prev = $0 }
		$0 == ENVIRON["JOB"] { job++ }
		$0 == ENVIRON["TOP"] { top++ }
		$0 == ENVIRON["CTRL"] { ctrl++ }
		$0 == ENVIRON["SYM"] || index($0, ENVIRON["SYM"] "/") == 1 { bad = 1 }
		END { exit !(job == 1 && top == 1 && ctrl == 1 && !bad) }
	' "$cfg/marker.markers0"; then
	echo 'FAIL: --print-markers0 must export active marker directories once as sorted NUL records, omit symlinked markers, and remove nothing'
	fail=1
fi
for extra in --dry-run --prefix=/tmp --exclude-prefix=/tmp --print-markers0 '' positional; do
	status=0
	TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" --print-markers0 "$extra" > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/marker.out" ] ||
		[ "$(cat "$cfg/marker.err")" != 'tmpcleaner: --print-markers0 accepts no other arguments' ]; then
		echo 'FAIL: --print-markers0 must reject extra arguments with exit 2'
		fail=1
	fi
done
mkdir "$cfg/marker-sort-bin"
cat > "$cfg/marker-sort-bin/sort" <<SHIM
#!/bin/sh
for arg do
	case "\$arg" in
		*/export)
			[ "\${EXPORT_SORT_FAIL:-}" != 1 ] || exit 2
			;;
		*/markers)
			[ "\${EXPORT_SORT_FAIL:-}" != 1 ] || break
			if [ "\${MARKER_SORT_PARTIAL:-}" = 1 ]; then
				LC_ALL=C "$(command -v gawk)" 'BEGIN { RS = "\0" } NR == 1 { printf "%s%c", \$0, 0; exit }' "\$arg" || exit \$?
			else
				"$(command -v sort)" "\$@" || exit \$?
			fi
			exit 2
			;;
	esac
done
exec "$(command -v sort)" "\$@"
SHIM
chmod +x "$cfg/marker-sort-bin/sort"
status=0
PATH="$cfg/marker-sort-bin:$PATH" TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-export.prom \
	sh "$here/tmpcleaner" --print-markers0 > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/marker.out" ] || [ -e "$cfg/marker-export.prom" ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] ||
	[ "$(cat "$cfg/marker.err")" != 'tmpcleaner: cannot export marker directories' ]; then
	echo 'FAIL: --print-markers0 must stage sorting, keep stdout empty, and exit 1 on sort failure'
	fail=1
fi
printf 'd %s/job - - - amM:12h\nd %s - - - amM:12h\n' "$dir" "$marker_top" > "$cfg/marker-sort.conf"
status=0
MARKER_SORT_PARTIAL=1 PATH="$cfg/marker-sort-bin:$PATH" TMPCLEANER_CONF=$cfg/marker-sort.conf \
	TMPCLEANER_METRICS=$cfg/marker-sort-fail.prom \
	sh "$here/tmpcleaner" > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.out" ] ||
	! grep -Fxq 'tmpcleaner_marked_directories NaN' "$cfg/marker-sort-fail.prom" ||
	! grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/marker-sort-fail.prom" ||
	! grep -Eq '^tmpcleaner_protected_paths [1-9][0-9]*$' "$cfg/marker-sort-fail.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/marker-sort-fail.prom" ||
	[ "$(grep -v ' disappeared during the run$' "$cfg/marker.err")" != 'tmpcleaner: cannot count marked directories; publishing NaN for tmpcleaner_marked_directories' ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$dir/symlink-job/old" ]; then
	echo 'FAIL: real run must publish tmpcleaner_marked_directories NaN, warn once and exit 0 when sorting markers fails after partial output'
	fail=1
fi
status=0
EXPORT_SORT_FAIL=1 PATH="$cfg/marker-sort-bin:$PATH" TMPCLEANER_CONF=$cfg/marker-sort.conf \
	TMPCLEANER_METRICS=$cfg/export-sort-fail.prom \
	sh "$here/tmpcleaner" > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
export_sort_marked=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/export-sort-fail.prom" 2>/dev/null || :)
case "$export_sort_marked" in ''|*[!0-9]*) export_sort_marked=-1 ;; esac
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.out" ] || [ "$export_sort_marked" -lt 3 ] ||
	! grep -Fxq 'tmpcleaner_protected_paths NaN' "$cfg/export-sort-fail.prom" ||
	! grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/export-sort-fail.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/export-sort-fail.prom" ||
	[ "$(grep -v ' disappeared during the run$' "$cfg/marker.err")" != 'tmpcleaner: cannot count protected in-use paths; publishing NaN for tmpcleaner_protected_paths' ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$dir/symlink-job/old" ]; then
	echo 'FAIL: real run must publish tmpcleaner_protected_paths NaN, warn once and exit 0 when sorting the in-use export fails'
	fail=1
fi
rm -rf "$cfg/marker-sort-bin"
status=0
TMPCLEANER_CONF=$cfg/marker-sort.conf TMPCLEANER_METRICS=$cfg/marker-sort-ok.prom \
	sh "$here/tmpcleaner" > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
marked_sort_ok=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/marker-sort-ok.prom" 2>/dev/null || :)
case "$marked_sort_ok" in ''|*[!0-9]*) marked_sort_ok=-1 ;; esac
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.out" ] || [ "$marked_sort_ok" -lt 3 ] ||
	! grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/marker-sort-ok.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/marker-sort-ok.prom" ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$dir/symlink-job/old" ]; then
	echo 'FAIL: real run must preserve tmpcleaner_marked_directories and exit 0 when sorting markers succeeds'
	fail=1
fi
printf '%s' "$dir/open a%b.txt" > "$cfg/metrics-export-trunc"
printf '%s' "$dir/job" > "$cfg/metrics-markers-trunc"
for metrics_fail_case in export-dir export-trunc markers-dir markers-trunc; do
	rm -rf "$cfg/metrics-loader.prom" "$cfg/metrics-loader.lck" "$cfg/metrics-loader.status"
	status=0
	case "$metrics_fail_case" in
		export-dir) set -- "AWK_SHIM_METRICS_PROTECTED=$cfg" ;;
		export-trunc) set -- "AWK_SHIM_METRICS_PROTECTED=$cfg/metrics-export-trunc" ;;
		markers-dir) set -- "AWK_SHIM_METRICS_MARKED=$cfg" ;;
		markers-trunc) set -- "AWK_SHIM_METRICS_MARKED=$cfg/metrics-markers-trunc" ;;
	esac
	env "$@" AWK_SHIM_METRICS_STATUS="$cfg/metrics-loader.status" \
		TMPCLEANER_CONF=$cfg/marker-sort.conf TMPCLEANER_METRICS=$cfg/metrics-loader.prom \
		sh "$here/tmpcleaner" > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
	metrics_protected=$(LC_ALL=C gawk '$1 == "tmpcleaner_protected_paths" { print $2; exit }' "$cfg/metrics-loader.prom" 2>/dev/null || :)
	metrics_marked=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/metrics-loader.prom" 2>/dev/null || :)
	metrics_ok=0
	case "$metrics_fail_case" in
		export-*)
			case "$metrics_marked" in ''|*[!0-9]*) metrics_marked=-1 ;; esac
			metrics_warning='tmpcleaner: cannot count protected in-use paths; publishing NaN for tmpcleaner_protected_paths'
			if [ "$metrics_protected" = NaN ] && [ "$metrics_marked" -ge 3 ]; then metrics_ok=1; fi
			;;
		markers-*)
			case "$metrics_protected" in ''|*[!0-9]*) metrics_protected=-1 ;; esac
			metrics_warning='tmpcleaner: cannot count marked directories; publishing NaN for tmpcleaner_marked_directories'
			if [ "$metrics_marked" = NaN ] && [ "$metrics_protected" -ge 1 ]; then metrics_ok=1; fi
			;;
	esac
	if [ "$status" -ne 0 ] || [ -s "$cfg/marker.out" ] || [ "$metrics_ok" != 1 ] ||
		[ "$(grep -v ' disappeared during the run$' "$cfg/marker.err")" != "$metrics_warning" ] ||
		[ "$(cat "$cfg/metrics-loader.status" 2>/dev/null || :)" != 1 ] ||
		! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/metrics-loader.prom" ||
		[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$dir/symlink-job/old" ]; then
		echo "FAIL: real run must reject unreadable or truncated metrics count input, publish NaN for the affected gauge and warn once ($metrics_fail_case)"
		fail=1
	fi
done
rm -rf "$cfg/metrics-export-trunc" "$cfg/metrics-markers-trunc" "$cfg/metrics-loader.prom" "$cfg/metrics-loader.lck" "$cfg/metrics-loader.status"
rm -rf "$cfg/marker-sort.conf" "$cfg/marker-sort-fail.prom" "$cfg/marker-sort-fail.lck" "$cfg/marker-sort-ok.prom" "$cfg/marker-sort-ok.lck" \
	"$cfg/export-sort-fail.prom" "$cfg/export-sort-fail.lck"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --check "$dir/job/old" \
	"--exclude-prefix=$dir/job" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/job/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $dir/job" ]; then
	echo 'FAIL: --check must print the .tmpcleaner-keep marker reason before --exclude-prefix'
	fail=1
fi
status=0
check_out=$(TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --check "$ctrl_job/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/job?/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $dir/job?" ]; then
	echo 'FAIL: --check must mask control bytes in the .tmpcleaner-keep marker directory'
	fail=1
fi
status=0
check_out=$(TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --check "$dir/symlink-job/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/symlink-job/old" ] || [ -s "$cfg/check.err" ]; then
	echo 'FAIL: --check must report a symlinked .tmpcleaner-keep directory as removable'
	fail=1
fi
# Opt-in marker expiry uses mtime; touching a marker renews protection.
old "$dir/job/.tmpcleaner-keep"
touch "$marker_top/.tmpcleaner-keep"
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$dir/job/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/job/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: note: the .tmpcleaner-keep marker in $dir/job expired under TMPCLEANER_MARKER_AGE" ]; then
	echo 'FAIL: --check must let an expired .tmpcleaner-keep marker lapse and note the expired marker on stderr'
	fail=1
fi
# A checked symlink to a marked directory is not a marker directory: no expiry note.
ln -s "$dir/job" "$dir/job-link"
touch -h -d '13 hours ago' "$dir/job-link"
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$dir/job-link" 2>"$cfg/check.err") || status=$?
if grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/check.err"; then
	echo 'FAIL: --check must not note an expired marker through a checked symlink'
	fail=1
fi
rm -f "$dir/job-link"
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$ctrl_job/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/job?/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: note: the .tmpcleaner-keep marker in $dir/job? expired under TMPCLEANER_MARKER_AGE" ]; then
	echo 'FAIL: --check must mask control bytes in the expired .tmpcleaner-keep marker note'
	fail=1
fi
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$dir/symlink-job/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/symlink-job/old" ] || [ -s "$cfg/check.err" ]; then
	echo 'FAIL: --check must not print an expired marker note for a symlinked .tmpcleaner-keep'
	fail=1
fi
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$marker_top/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $marker_top/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $marker_top" ]; then
	echo 'FAIL: --check must keep the marker reason for a renewed .tmpcleaner-keep marker'
	fail=1
fi
status=0
marker_preview=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --dry-run 2>&1) || status=$?
if [ "$status" -ne 0 ] ||
	! printf '%s\n' "$marker_preview" | grep -Fq "$dir/job/old" ||
	printf '%s\n' "$marker_preview" | grep -Fq "$marker_top/old"; then
	echo 'FAIL: --dry-run must expire stale markers and keep fresh markers'
	fail=1
fi
status=0
printf '%s\0%s\0' "$dir/job/old" "$marker_top/old" |
	TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" --check0 \
	> "$cfg/marker.check0" 2>"$cfg/check.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/check.err" ] || ! printf 'removed\0%s\0kept\0%s\0' "$dir/job/old" "$marker_top/old" |
	cmp -s - "$cfg/marker.check0"; then
	echo 'FAIL: --check0 must expire stale markers, keep fresh markers, and print no expired marker note'
	fail=1
fi
status=0
TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --print-markers0 > "$cfg/marker.markers0" 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.err" ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$dir/symlink-job/old" ] ||
	! JOB=$dir/job TOP=$marker_top CTRL=$ctrl_job SYM=$dir/symlink-job LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		$0 == ENVIRON["TOP"] { top++ }
		$0 == ENVIRON["JOB"] || $0 == ENVIRON["CTRL"] || $0 == ENVIRON["SYM"] { bad = 1 }
		END { exit !(top == 1 && !bad) }
	' "$cfg/marker.markers0"; then
	echo 'FAIL: --print-markers0 must omit expired markers under TMPCLEANER_MARKER_AGE and keep renewed markers'
	fail=1
fi
status=0
TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-expired.prom \
	TMPCLEANER_SUMMARY=json sh "$here/tmpcleaner" --print-expired-markers0 \
	> "$cfg/marker.expired0" 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.err" ] || [ -e "$cfg/marker-expired.prom" ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$ctrl_job/old" ] || [ ! -e "$dir/symlink-job/old" ] ||
	! JOB="$dir/job/.tmpcleaner-keep" TOP="$marker_top/.tmpcleaner-keep" CTRL="$ctrl_job/.tmpcleaner-keep" SYM="$dir/symlink-job/.tmpcleaner-keep" LC_ALL=C gawk '
		BEGIN { RS = "\0" }
		RT != "\0" { bad = 1 }
		prev != "" && $0 <= prev { bad = 1 }
		{ prev = $0 }
		$0 == ENVIRON["JOB"] { job++ }
		$0 == ENVIRON["CTRL"] { ctrl++ }
		$0 == ENVIRON["TOP"] || $0 == ENVIRON["SYM"] { bad = 1 }
		END { exit !(job == 1 && ctrl == 1 && !bad) }
	' "$cfg/marker.expired0"; then
	echo 'FAIL: --print-expired-markers0 must export expired regular marker paths once as sorted NUL records, preserve control bytes, omit active and symlinked markers, and remove nothing'
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-expired.prom TMPCLEANER_SUMMARY=json \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker.expired0" 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker.expired0" ] || [ -s "$cfg/marker.err" ] || [ -e "$cfg/marker-expired.prom" ] ||
	[ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ ! -e "$ctrl_job/old" ] || [ ! -e "$dir/symlink-job/old" ]; then
	echo 'FAIL: --print-expired-markers0 must output nothing and exit 0 when TMPCLEANER_MARKER_AGE is unset'
	fail=1
fi
for extra in --dry-run --prefix=/tmp --exclude-prefix=/tmp --print-expired-markers0 '' positional; do
	status=0
	TMPCLEANER_CONF=$cfg/missing.conf sh "$here/tmpcleaner" --print-expired-markers0 "$extra" > "$cfg/marker.out" 2>"$cfg/marker.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/marker.out" ] ||
		[ "$(cat "$cfg/marker.err")" != 'tmpcleaner: --print-expired-markers0 accepts no other arguments' ]; then
		echo 'FAIL: --print-expired-markers0 must reject extra arguments with exit 2'
		fail=1
	fi
done
rm -f "$cfg/marker.expired0"
touch -m "$marker_top/.tmpcleaner-keep"
touch -a -d '13 hours ago' "$marker_top/.tmpcleaner-keep"
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$marker_top/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $marker_top/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $marker_top" ]; then
	echo 'FAIL: --check must use marker mtime even when atime is 13 hours old'
	fail=1
fi
touch -m -d '30 minutes ago' "$marker_top/.tmpcleaner-keep"
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$marker_top/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $marker_top/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $marker_top" ]; then
	echo 'FAIL: --check must keep a 30-minute-old marker under a 1h expiry'
	fail=1
fi
touch -m -d '90 minutes ago' "$marker_top/.tmpcleaner-keep"
status=0
check_out=$(TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
	--check "$marker_top/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $marker_top/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: note: the .tmpcleaner-keep marker in $marker_top expired under TMPCLEANER_MARKER_AGE" ]; then
	echo 'FAIL: --check must expire a 90-minute-old marker under a 1h expiry and note it'
	fail=1
fi
# Each unit converts to minutes: a marker just inside the limit keeps, just outside expires.
for marker_unit_case in \
	'90m|60 minutes|60-minute|120 minutes|120-minute' \
	'90min|60 minutes|60-minute|120 minutes|120-minute' \
	'1d|23 hours|23-hour|25 hours|25-hour' \
	'1w|6 days|6-day|8 days|8-day'; do
	IFS='|' read -r marker_age marker_kept_ago marker_kept_label marker_expired_ago marker_expired_label <<EOF
$marker_unit_case
EOF
	touch -m -d "$marker_kept_ago ago" "$marker_top/.tmpcleaner-keep"
	status=0
	check_out=$(TMPCLEANER_MARKER_AGE=$marker_age TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
		--check "$marker_top/old" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $marker_top/old" ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $marker_top" ]; then
		echo "FAIL: --check must keep a $marker_kept_label-old marker under a $marker_age expiry"
		fail=1
	fi
	touch -m -d "$marker_expired_ago ago" "$marker_top/.tmpcleaner-keep"
	status=0
	check_out=$(TMPCLEANER_MARKER_AGE=$marker_age TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
		--check "$marker_top/old" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $marker_top/old" ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: note: the .tmpcleaner-keep marker in $marker_top expired under TMPCLEANER_MARKER_AGE" ]; then
		echo "FAIL: --check must expire a $marker_expired_label-old marker under a $marker_age expiry and note it"
		fail=1
	fi
done
touch "$marker_top/.tmpcleaner-keep"
for marker_age in bogus '' 30s 1 1.5h 9999999w 0h 000m; do
	status=0
	TMPCLEANER_MARKER_AGE=$marker_age TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" \
		--check "$dir/job/old" > /dev/null 2>"$cfg/check.err" || status=$?
	if [ "$status" -ne 2 ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: invalid TMPCLEANER_MARKER_AGE: $marker_age" ]; then
		echo 'FAIL: --check must reject an empty or invalid TMPCLEANER_MARKER_AGE'
		fail=1
	fi
done
rm -f "$cfg/marker.check0"
# A cleanup preview names markers that TMPCLEANER_MARKER_AGE has expired, up to five.
expiry_root=$(mktemp -d "$dir/marker-expiry.XXXXXX")
mkdir "$expiry_root/stale" "$expiry_root/fresh"
touch "$expiry_root/stale/.tmpcleaner-keep" "$expiry_root/fresh/.tmpcleaner-keep"
touch -m -d '2 hours ago' "$expiry_root/stale/.tmpcleaner-keep"
printf 'd %s - - - mM:12h\n' "$expiry_root" > "$cfg/marker-expiry.conf"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --dry-run > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/fresh/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: --dry-run must name a .tmpcleaner-keep marker that TMPCLEANER_MARKER_AGE expired, and only that one'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --dry-run > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err"; then
	echo 'FAIL: --dry-run must not warn about expired markers when TMPCLEANER_MARKER_AGE is unset'
	fail=1
fi
rm -rf "$expiry_root/stale"
for expiry_job in 1 2 3 4 5 6; do
	mkdir "$expiry_root/stale$expiry_job"
	touch -m -d '2 hours ago' "$expiry_root/stale$expiry_job/.tmpcleaner-keep"
done
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --dry-run > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] ||
	[ "$(grep -c '^tmpcleaner: \.tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: ' "$cfg/marker-expiry.err")" -ne 5 ] ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale1/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	! grep -Fxq 'tmpcleaner: ... and 1 more' "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/fresh/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: --dry-run must cap expired marker warnings at five paths and count the rest'
	fail=1
fi
printf '%s\0' \
	"$expiry_root/stale1/.tmpcleaner-keep" \
	"$expiry_root/stale2/.tmpcleaner-keep" \
	"$expiry_root/stale3/.tmpcleaner-keep" \
	"$expiry_root/stale4/.tmpcleaner-keep" \
	"$expiry_root/stale5/.tmpcleaner-keep" \
	"$expiry_root/stale6/.tmpcleaner-keep" > "$cfg/marker-expiry.expected"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	TMPCLEANER_METRICS=$cfg/marker-expiry-export.prom TMPCLEANER_SUMMARY=json \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$cfg/marker-expiry-export.prom" ] ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err" ||
	grep -Fq '{"tmpcleaner":' "$cfg/marker-expiry.err" ||
	! cmp -s "$cfg/marker-expiry.expected" "$cfg/marker-expiry.out"; then
	echo 'FAIL: --print-expired-markers0 must export all expired markers beyond the 5-path cap in byte order without warnings, metrics, or JSON'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err"; then
	echo 'FAIL: --print-expired-markers0 must exit 0 with empty stdout and no expiry warning when TMPCLEANER_MARKER_AGE is unset'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" FIND_SHIM_FAIL=markers-unreadable TMPCLEANER_MARKER_AGE=1h \
	TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/marker-expiry.out" ] ||
	! grep -Fq 'cannot apply path protections; nothing was removed' "$cfg/marker-expiry.err"; then
	echo 'FAIL: --print-expired-markers0 must fail with empty stdout on an incomplete marker walk under TMPCLEANER_REQUIRE_COMPLETE_SCAN=1'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" FIND_SHIM_FAIL=markers-unreadable TMPCLEANER_MARKER_AGE=1h \
	TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err" ||
	! cmp -s "$cfg/marker-expiry.expected" "$cfg/marker-expiry.out"; then
	echo 'FAIL: --print-expired-markers0 must tolerate an incomplete marker walk when TMPCLEANER_REQUIRE_COMPLETE_SCAN is unset'
	fail=1
fi
rm -f "$cfg/marker-expiry.expected"
# Real runs with TMPCLEANER_METRICS publish tmpcleaner_expired_markers as 0 when
# TMPCLEANER_MARKER_AGE is unset or before rule generation succeeds, as the exact
# unique expired count (even above the 5-path stderr cap) once rules are built,
# and as NaN with one warning on sort or count failure.
touch "$expiry_root/stale1/old" "$expiry_root/fresh/old"
old "$expiry_root/stale1/old" "$expiry_root/fresh/old"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	TMPCLEANER_METRICS=$cfg/marker-expiry-unset.prom \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
	! grep -Fxq 'tmpcleaner_marked_directories 7' "$cfg/marker-expiry-unset.prom" ||
	! grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/marker-expiry-unset.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/marker-expiry-unset.prom" ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err" ||
	[ ! -e "$expiry_root/stale1/old" ] || [ ! -e "$expiry_root/fresh/old" ]; then
	echo 'FAIL: real run with TMPCLEANER_MARKER_AGE unset must publish tmpcleaner_expired_markers 0 and keep all marked directories'
	fail=1
fi
printf 'd %s - - - mM:12h\nd /var/tmp/outside - - - mM:12h\n' "$expiry_root" > "$cfg/marker-expiry-fail.conf"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h \
	TMPCLEANER_CONF=$cfg/marker-expiry-fail.conf TMPCLEANER_METRICS=$cfg/marker-expiry-fail.prom \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/marker-expiry.out" ] ||
	! grep -Fxq 'tmpcleaner_protected_paths 0' "$cfg/marker-expiry-fail.prom" ||
	! grep -Fxq 'tmpcleaner_marked_directories 0' "$cfg/marker-expiry-fail.prom" ||
	! grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/marker-expiry-fail.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 1' "$cfg/marker-expiry-fail.prom" ||
	[ ! -e "$expiry_root/stale1/old" ] || [ ! -e "$expiry_root/fresh/old" ]; then
	echo 'FAIL: real run failing before rule generation completes must publish tmpcleaner_expired_markers 0 and remove nothing'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	TMPCLEANER_METRICS=$cfg/marker-expiry.prom \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
	! grep -Fxq '# HELP tmpcleaner_expired_markers Number of .tmpcleaner-keep markers expired under TMPCLEANER_MARKER_AGE in the last run.' "$cfg/marker-expiry.prom" ||
	! grep -Fxq '# TYPE tmpcleaner_expired_markers gauge' "$cfg/marker-expiry.prom" ||
	! grep -Fxq 'tmpcleaner_expired_markers 6' "$cfg/marker-expiry.prom" ||
	! grep -Fxq 'tmpcleaner_marked_directories 1' "$cfg/marker-expiry.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/marker-expiry.prom" ||
	[ "$(grep -c '^tmpcleaner: \.tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: ' "$cfg/marker-expiry.err")" -ne 5 ] ||
	! grep -Fxq 'tmpcleaner: ... and 1 more' "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/fresh/" "$cfg/marker-expiry.err" ||
	[ -e "$expiry_root/stale1/old" ] || [ ! -e "$expiry_root/fresh/old" ]; then
	echo 'FAIL: real run must publish exact tmpcleaner_expired_markers beyond the 5-path stderr cap without altering cleanup'
	fail=1
fi
mkdir "$cfg/expired-sort-bin"
cat > "$cfg/expired-sort-bin/sort" <<SHIM
#!/bin/sh
for arg do
	case "\$arg" in
		*/expired-markers)
			LC_ALL=C "$(command -v gawk)" 'BEGIN { RS = "\0" } NR == 1 { printf "%s%c", \$0, 0; exit }' "\$arg" || exit \$?
			exit 2
			;;
	esac
done
exec "$(command -v sort)" "\$@"
SHIM
chmod +x "$cfg/expired-sort-bin/sort"
touch "$expiry_root/stale1/old"
old "$expiry_root/stale1/old"
status=0
PATH="$cfg/expired-sort-bin:$PATH" FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h \
	TMPCLEANER_CONF=$cfg/marker-expiry.conf TMPCLEANER_METRICS=$cfg/expired-sort-fail.prom \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
	! grep -Fxq 'tmpcleaner_expired_markers NaN' "$cfg/expired-sort-fail.prom" ||
	! grep -Fxq 'tmpcleaner_marked_directories 1' "$cfg/expired-sort-fail.prom" ||
	! grep -Eq '^tmpcleaner_protected_paths [0-9]+$' "$cfg/expired-sort-fail.prom" ||
	! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/expired-sort-fail.prom" ||
	[ "$(grep -Fxc 'tmpcleaner: cannot count expired markers; publishing NaN for tmpcleaner_expired_markers' "$cfg/marker-expiry.err")" != 1 ] ||
	[ -e "$expiry_root/stale1/old" ] || [ ! -e "$expiry_root/fresh/old" ]; then
	echo 'FAIL: real run must publish tmpcleaner_expired_markers NaN, warn once and exit 0 when sorting expired markers fails after partial output'
	fail=1
fi
status=0
PATH="$cfg/expired-sort-bin:$PATH" FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h \
	TMPCLEANER_CONF=$cfg/marker-expiry.conf TMPCLEANER_METRICS=$cfg/expired-sort-export.prom \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/marker-expiry.out" ] || [ -e "$cfg/expired-sort-export.prom" ] ||
	[ ! -e "$expiry_root/fresh/old" ] ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err" ||
	[ "$(grep -Fxc 'tmpcleaner: cannot export expired markers' "$cfg/marker-expiry.err")" -ne 1 ]; then
	echo 'FAIL: --print-expired-markers0 must stage sorting, keep stdout empty, and exit 1 on sort failure'
	fail=1
fi
rm -rf "$cfg/expired-sort-bin"
printf '%s' "$expiry_root/stale1/.tmpcleaner-keep" > "$cfg/metrics-expired-trunc"
for expired_fail_case in expired-dir expired-trunc; do
	rm -rf "$cfg/expired-loader.prom" "$cfg/expired-loader.lck" "$cfg/expired-loader.status"
	touch "$expiry_root/stale1/old"
	old "$expiry_root/stale1/old"
	status=0
	case "$expired_fail_case" in
		expired-dir) set -- "AWK_SHIM_METRICS_EXPIRED=$cfg" ;;
		expired-trunc) set -- "AWK_SHIM_METRICS_EXPIRED=$cfg/metrics-expired-trunc" ;;
	esac
	shim env "$@" AWK_SHIM_METRICS_STATUS="$cfg/expired-loader.status" \
		FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h \
		TMPCLEANER_CONF=$cfg/marker-expiry.conf TMPCLEANER_METRICS=$cfg/expired-loader.prom \
		sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
		! grep -Fxq 'tmpcleaner_expired_markers NaN' "$cfg/expired-loader.prom" ||
		! grep -Fxq 'tmpcleaner_marked_directories 1' "$cfg/expired-loader.prom" ||
		! grep -Eq '^tmpcleaner_protected_paths [0-9]+$' "$cfg/expired-loader.prom" ||
		! grep -Fxq 'tmpcleaner_last_exit_status 0' "$cfg/expired-loader.prom" ||
		[ "$(grep -Fxc 'tmpcleaner: cannot count expired markers; publishing NaN for tmpcleaner_expired_markers' "$cfg/marker-expiry.err")" -ne 1 ] ||
		[ "$(cat "$cfg/expired-loader.status" 2>/dev/null || :)" != 1 ] ||
		[ -e "$expiry_root/stale1/old" ] || [ ! -e "$expiry_root/fresh/old" ]; then
		echo "FAIL: real run must reject unreadable or truncated expired-marker count input, publish NaN and warn once ($expired_fail_case)"
		fail=1
	fi
done
rm -rf "$cfg/metrics-expired-trunc" "$cfg/expired-loader.prom" "$cfg/expired-loader.lck" "$cfg/expired-loader.status" \
	"$cfg/marker-expiry-unset.prom" "$cfg/marker-expiry-unset.lck" \
	"$cfg/marker-expiry-fail.conf" "$cfg/marker-expiry-fail.prom" "$cfg/marker-expiry-fail.lck" \
	"$cfg/marker-expiry.prom" "$cfg/marker-expiry.lck" \
	"$cfg/expired-sort-fail.prom" "$cfg/expired-sort-fail.lck"
rm -f "$expiry_root/fresh/old"
rm -rf "$expiry_root"/stale*
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	TMPCLEANER_METRICS=$cfg/marker-expiry-zero.prom \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
	! grep -Fxq 'tmpcleaner_expired_markers 0' "$cfg/marker-expiry-zero.prom" ||
	! grep -Fxq 'tmpcleaner_marked_directories 1' "$cfg/marker-expiry-zero.prom" ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err"; then
	echo 'FAIL: real run with TMPCLEANER_MARKER_AGE set and no expired markers must publish tmpcleaner_expired_markers 0'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/marker-expiry.out" ] ||
	grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err"; then
	echo 'FAIL: --print-expired-markers0 must exit 0 with empty stdout when TMPCLEANER_MARKER_AGE is set and no markers are expired'
	fail=1
fi
rm -rf "$cfg/marker-expiry-zero.prom" "$cfg/marker-expiry-zero.lck"
mkdir "$expiry_root/stale"
touch -m -d '2 hours ago' "$expiry_root/stale/.tmpcleaner-keep"
# A real cleanup run names an expired marker too, not only the preview.
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/fresh/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: a real cleanup run must name a .tmpcleaner-keep marker that TMPCLEANER_MARKER_AGE expired, and only that one'
	fail=1
fi
# One walk splits active and expired markers: a marker whose age crosses the
# limit mid-run is either protected or named expired, never both.
mkdir "$expiry_root/crossing"
touch "$expiry_root/crossing/.tmpcleaner-keep"
rm -f "$cfg/marker-walks.log"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" FIND_SHIM_MARKER_AGE_AFTER="$expiry_root/crossing/.tmpcleaner-keep" FIND_SHIM_MARKER_LOG=$cfg/marker-walks.log \
	TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --dry-run > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ "$(wc -l < "$cfg/marker-walks.log")" -ne 1 ] ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/crossing/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: one marker walk must split active and expired markers, so a marker crossing the age limit mid-run is not also named expired'
	fail=1
fi
touch "$expiry_root/crossing/.tmpcleaner-keep"
rm -f "$cfg/marker-walks.log"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" FIND_SHIM_MARKER_AGE_AFTER="$expiry_root/crossing/.tmpcleaner-keep" FIND_SHIM_MARKER_LOG=$cfg/marker-walks.log \
	TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf TMPCLEANER_METRICS=$cfg/marker-crossing.prom \
	sh "$here/tmpcleaner" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || [ "$(wc -l < "$cfg/marker-walks.log")" -ne 1 ] ||
	! grep -Fxq 'tmpcleaner_expired_markers 1' "$cfg/marker-crossing.prom" ||
	! grep -Fxq 'tmpcleaner_marked_directories 2' "$cfg/marker-crossing.prom" ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/crossing/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: real run with TMPCLEANER_METRICS must count expired and active markers from the single marker walk'
	fail=1
fi
rm -rf "$expiry_root/crossing" "$cfg/marker-walks.log" "$cfg/marker-crossing.prom" "$cfg/marker-crossing.lck"
# A marker file that is itself a mount point is pruned, never named as expired.
mkdir "$expiry_root/mounted"
touch -m -d '2 hours ago' "$expiry_root/mounted/.tmpcleaner-keep"
cat /proc/self/mountinfo > "$cfg/mount.expiry"
printf '999 1 0:98 /file %s/mounted/.tmpcleaner-keep rw - tmpfs tmpfs rw\n' "$expiry_root" >> "$cfg/mount.expiry"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" MOUNTINFO_SHIM_FILE=$cfg/mount.expiry TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --dry-run > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/mounted/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: --dry-run must not name a mounted .tmpcleaner-keep marker as expired'
	fail=1
fi
mkdir "$expiry_root/mounted-dir"
touch -m -d '2 hours ago' "$expiry_root/mounted-dir/.tmpcleaner-keep"
cp "$cfg/mount.expiry" "$cfg/mount.expiry.export"
printf '998 1 0:97 /dir %s/mounted-dir rw - tmpfs tmpfs rw\n' "$expiry_root" >> "$cfg/mount.expiry.export"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" MOUNTINFO_SHIM_FILE=$cfg/mount.expiry.export TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err" ||
	! printf '%s\0' "$expiry_root/stale/.tmpcleaner-keep" | cmp -s - "$cfg/marker-expiry.out"; then
	echo 'FAIL: --print-expired-markers0 must prune mounted directories and mounted .tmpcleaner-keep files'
	fail=1
fi
rm -rf "$expiry_root/mounted" "$expiry_root/mounted-dir" "$cfg/mount.expiry" "$cfg/mount.expiry.export"
# A marker one level deeper than TMPCLEANER_MARKER_DEPTH protects nothing, so it never expires.
mkdir -p "$expiry_root/outer/inner"
touch -m -d '2 hours ago' "$expiry_root/outer/inner/.tmpcleaner-keep"
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --dry-run > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq "tmpcleaner: .tmpcleaner-keep expired under TMPCLEANER_MARKER_AGE: $expiry_root/stale/.tmpcleaner-keep" "$cfg/marker-expiry.err" ||
	grep -Fq "expired under TMPCLEANER_MARKER_AGE: $expiry_root/outer/" "$cfg/marker-expiry.err"; then
	echo 'FAIL: --dry-run must not name an expired marker deeper than TMPCLEANER_MARKER_DEPTH'
	fail=1
fi
status=0
shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
	sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
if [ "$status" -ne 0 ] || grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err" ||
	! printf '%s\0' "$expiry_root/stale/.tmpcleaner-keep" | cmp -s - "$cfg/marker-expiry.out"; then
	echo 'FAIL: --print-expired-markers0 must not export an expired marker deeper than TMPCLEANER_MARKER_DEPTH'
	fail=1
fi
rm -rf "$expiry_root/outer"
# Rule and exclusion printers stay silent about expired markers.
for expiry_mode in --print-rules --suggest-exclusions --print-expired-markers0; do
	status=0
	shim env FIND_SHIM_ROOT="$expiry_root" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker-expiry.conf \
		sh "$here/tmpcleaner" "$expiry_mode" > "$cfg/marker-expiry.out" 2> "$cfg/marker-expiry.err" || status=$?
	if [ "$status" -ne 0 ] || grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker-expiry.err"; then
		echo "FAIL: $expiry_mode must not warn about expired markers"
		fail=1
	fi
done
rm -rf "$expiry_root" "$cfg/marker-expiry.conf" "$cfg/marker-expiry.out" "$cfg/marker-expiry.err"
# --check names the first x/X rule that keeps a path or one of its ancestors,
# only when the preview without that rule removes the path: a fresh file, a
# boot-only x! and a [:class:] glob never get a named rule.
mkdir -p "$dir/rulekeep/keep" "$dir/rulekeep/job-1" "$dir/rulekeep/mixed"
printf 'kept\n' > "$dir/rulekeep/keep/f"
printf 'kept\n' > "$dir/rulekeep/job-1/f"
printf 'new\n' > "$dir/rulekeep/new"
printf 'new\n' > "$dir/rulekeep/keep/new"
printf 'new\n' > "$dir/rulekeep/mixed/fresh"
printf 'kept\n' > "$dir/rulekeep/5"
printf 'kept\n' > "$dir/rulekeep/lock7-x"
printf 'kept\n' > "$dir/rulekeep/2024-01-02"
printf 'boot\n' > "$dir/rulekeep/boot"
old "$dir/rulekeep/keep/f" "$dir/rulekeep/job-1/f" "$dir/rulekeep/5" "$dir/rulekeep/boot" "$dir/rulekeep/lock7-x" "$dir/rulekeep/2024-01-02"
old "$dir/rulekeep/mixed"
printf 'd %s/rulekeep - - - amM:12h\nx %s/rulekeep/keep\nx %s/rulekeep/job-*\nx %s/rulekeep/[[:digit:]]\nx! %s/rulekeep/boot\n' \
	"$dir" "$dir" "$dir" "$dir" "$dir" > "$cfg/rulekeep.conf"
printf 'x %s/rulekeep/mixed\n' "$dir" >> "$cfg/rulekeep.conf"
# A digit range, as in the shipped x /tmp/.X[0-9]*-lock rule, still gets a named rule.
printf 'x %s/rulekeep/lock[0-9]*-x\n' "$dir" >> "$cfg/rulekeep.conf"
# A descending digit pair outside any bracket set is plain text.
printf 'x %s/rulekeep/2024-01-02\n' "$dir" >> "$cfg/rulekeep.conf"
for name in keep/f job-1/f new keep/new 5 mixed lock7-x 2024-01-02; do
	case "$name" in
		keep/f) expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/keep" ;;
		lock7-x) expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/lock[0-9]*-x" ;;
		2024-01-02) expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/2024-01-02" ;;
		job-1/f) expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/job-*" ;;
		*) expected_err='tmpcleaner: not old enough, or kept by a configuration rule' ;;
	esac
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/$name" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/$name" ] ||
		[ "$(cat "$cfg/check.err")" != "$expected_err" ]; then
		echo "FAIL: --check must name the configuration rule that keeps rulekeep/$name"
		fail=1
	fi
done
# Both negated set spellings, [!...] and [^...], still get a named rule, and a
# name inside the negated set stays removable.
printf 'x %s/rulekeep/n[!0-9]\nx %s/rulekeep/m[^0-9]\n' "$dir" "$dir" >> "$cfg/rulekeep.conf"
for name in nx my n5 m7; do
	printf 'old\n' > "$dir/rulekeep/$name"
	old "$dir/rulekeep/$name"
done
for name in nx my n5 m7; do
	case "$name" in
		nx) expected_status=1 expected_out="kept: $dir/rulekeep/$name"
			expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/n[!0-9]" ;;
		my) expected_status=1 expected_out="kept: $dir/rulekeep/$name"
			expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/m[^0-9]" ;;
		*) expected_status=0 expected_out="would be removed: $dir/rulekeep/$name" expected_err= ;;
	esac
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/$name" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne "$expected_status" ] || [ "$check_out" != "$expected_out" ] ||
		[ "$(cat "$cfg/check.err")" != "$expected_err" ]; then
		echo "FAIL: --check must attribute negated bracket set rules for rulekeep/$name"
		fail=1
	fi
done
rm -f "$dir/rulekeep/nx" "$dir/rulekeep/my" "$dir/rulekeep/n5" "$dir/rulekeep/m7"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/boot" 2>"$cfg/check.err") || status=$?
if [ "$status" -gt 1 ] || grep -q 'kept by configuration rule' "$cfg/check.err"; then
	echo 'FAIL: --check must not name a boot-only x! rule'
	fail=1
fi
# Overlapping drop-in or duplicate package x/X rules must still name the first
# rule that actually keeps an otherwise-removable path, and skip an earlier x
# rule that a deeper cleanup root overrides.
mkdir -p "$cfg/rulekeep.conf.d" "$dir/rulekeep/overridden/sub" "$dir/rulekeep/from-dropin" "$dir/rulekeep/from-package"
printf 'kept\n' > "$dir/rulekeep/from-dropin/f"
printf 'kept\n' > "$dir/rulekeep/from-package/f"
old "$dir/rulekeep/from-dropin/f" "$dir/rulekeep/from-package/f"
# The first preview replaces the contributing drop-in. Its duplicate survives.
overlap=$cfg/rulekeep.conf.d/50-overlap.conf
duplicate=$cfg/rulekeep.conf.d/60-duplicate.conf
printf 'd %s/rulekeep/filtered - - - amM:12h\n# source: %s\nx %s/rulekeep/*\n' "$dir" "$duplicate" "$dir" > "$overlap"
printf 'x %s/rulekeep/*\n' "$dir" > "$duplicate"
status=0
check_out=$(FIND_SHIM_PROC_LOG=$cfg/rulekeep.scans CLEAN_SHIM_POST_UNLINK=$overlap CLEAN_SHIM_POST_RECREATE=1 \
	TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/from-dropin/f" \
	--with-sources "--exclude-prefix=$dir/rulekeep/filtered" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/from-dropin/f" ] ||
	[ ! -f "$overlap" ] || [ -s "$overlap" ] || [ "$(cat "$cfg/rulekeep.scans")" != /proc ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/*\ntmpcleaner: rule source: %s' "$dir" "$overlap")" ]; then
	echo 'FAIL: --check --with-sources must name the original drop-in after one protection scan'
	fail=1
fi
rm -f "$duplicate"
# A comment before a CRLF rule line cannot supply its source.
printf '# source: %s\r\nx %s/rulekeep/*\r\n' "$duplicate" "$dir" > "$overlap"
status=0
check_out=$(TMPCLEANER_AGE=12h TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/from-dropin/f" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || ! grep -Fxq "tmpcleaner: rule source: $overlap" "$cfg/check.err"; then
	echo 'FAIL: --check --with-sources must ignore a source comment before a CRLF rule'
	fail=1
fi
printf 'x %s/rulekeep/*\n' "$dir" > "$overlap"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/keep/f" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/keep/f" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/keep\ntmpcleaner: rule source: %s/rulekeep.conf' "$dir" "$cfg")" ]; then
	echo 'FAIL: --check --with-sources must name the main config file that holds the keeping rule'
	fail=1
fi
rm -f "$overlap"
package_root=$cfg/rulekeep-root
package_source=$package_root/usr/lib/tmpfiles.d/package.conf
mkdir -p "${package_source%/*}"
printf '# /usr/lib/tmpfiles.d/unrelated.conf\r\nx %s/rulekeep/from-package\r\n' "$dir" > "$package_source"
status=0
check_out=$(CAT_SHIM_ROOT=$package_root TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/from-package/f" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/from-package/f" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/from-package\ntmpcleaner: rule source: %s' "$dir" "$package_source")" ]; then
	echo 'FAIL: --check --with-sources must name the package file that holds the keeping rule'
	fail=1
fi
printf 'x %s/rulekeep/*\n' "$dir" > "$overlap"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/new" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/new" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: not old enough, or kept by a configuration rule\ntmpcleaner: cleanup rule: d %s/rulekeep - - - amM:12h\ntmpcleaner: rule source: %s/rulekeep.conf' "$dir" "$cfg")" ]; then
	echo 'FAIL: --check --with-sources on a path kept by age alone must name only its cleanup rule and source'
	fail=1
fi
status=0
printf '%s\0' "$dir/rulekeep/keep/f" | TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check0 --with-sources >"$cfg/check.out" 2>"$cfg/check.err" || status=$?
if [ "$status" -ne 2 ] || [ -s "$cfg/check.out" ]; then
	echo 'FAIL: --check0 --with-sources must exit 2'
	fail=1
fi
for name in keep/f job-1/f new keep/new mixed; do
	case "$name" in
		keep/f) expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/keep" ;;
		job-1/f) expected_err="tmpcleaner: kept by configuration rule: x $dir/rulekeep/job-*" ;;
		*) expected_err='tmpcleaner: not old enough, or kept by a configuration rule' ;;
	esac
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/$name" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/$name" ] ||
		[ "$(cat "$cfg/check.err")" != "$expected_err" ]; then
		echo "FAIL: --check must handle overlapping x rules for rulekeep/$name"
		fail=1
	fi
done
rm -rf "$cfg/rulekeep.conf.d"
printf 'kept\n' > "$dir/rulekeep/xonly"
printf 'kept\n' > "$dir/rulekeep/overridden/sub/f"
old "$dir/rulekeep/xonly" "$dir/rulekeep/overridden/sub/f" "$dir/rulekeep/overridden/sub" "$dir/rulekeep/overridden"
printf 'd %s/rulekeep - - - amM:12h\n' "$dir" > "$cfg/rulekeep-xonly.conf"
printf 'X %s/rulekeep/xonly - - - amM:12h\nX %s/rulekeep/xonly - - - amM:12h\n' "$dir" "$dir" > "$cfg/rulekeep.cat"
status=0
check_out=$(CAT_SHIM_OUT=$cfg/rulekeep.cat TMPCLEANER_CONF=$cfg/rulekeep-xonly.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/xonly" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/xonly" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: X $dir/rulekeep/xonly - - - amM:12h" ]; then
	echo 'FAIL: --check must name a duplicate package X rule'
	fail=1
fi
# Standalone X and aged x cleanup roots must keep attributing child exclusions
# (including --with-sources) without regressing aged-x overrides or unparsed globs.
mkdir -p "$dir/rulekeep/job-1/sub" "$cfg/rulekeep-standalone-x.conf.d" "$cfg/rulekeep-standalone-aged.conf.d"
printf 'kept\n' > "$dir/rulekeep/job-1/old"
printf 'new\n' > "$dir/rulekeep/job-1/fresh"
printf 'kept\n' > "$dir/rulekeep/job-1/sub/old"
old "$dir/rulekeep/job-1/old" "$dir/rulekeep/job-1/sub/old" "$dir/rulekeep/job-1/sub" "$dir/rulekeep/job-1"
standalone_x_keep=$cfg/rulekeep-standalone-x.conf.d/50-old.conf
standalone_x_overlap=$cfg/rulekeep-standalone-x.conf.d/60-overlap.conf
printf 'X %s/rulekeep/job-1 - - - amM:12h\n' "$dir" > "$cfg/rulekeep-standalone-x.conf"
printf 'x %s/rulekeep/job-1/old\n' "$dir" > "$standalone_x_keep"
for standalone_case in single overlap; do
	if [ "$standalone_case" = overlap ]; then
		printf 'x %s/rulekeep/job-1/o*\n' "$dir" > "$standalone_x_overlap"
	fi
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-standalone-x.conf sh "$here/tmpcleaner" \
		--check "$dir/rulekeep/job-1/old" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/old" ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $dir/rulekeep/job-1/old" ]; then
		echo "FAIL: --check must attribute child x rule under standalone X ($standalone_case)"
		fail=1
	fi
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-standalone-x.conf sh "$here/tmpcleaner" \
		--check "$dir/rulekeep/job-1/old" --with-sources 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/old" ] ||
		[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-1/old\ntmpcleaner: rule source: %s' "$dir" "$standalone_x_keep")" ]; then
		echo "FAIL: --check --with-sources must attribute child x rule under standalone X ($standalone_case)"
		fail=1
	fi
done
standalone_aged_keep=$cfg/rulekeep-standalone-aged.conf.d/50-old.conf
standalone_aged_overlap=$cfg/rulekeep-standalone-aged.conf.d/60-overlap.conf
standalone_aged_nested=$cfg/rulekeep-standalone-aged.conf.d/70-nested.conf
printf 'x %s/rulekeep/job-1 - - - amM:12h\n' "$dir" > "$cfg/rulekeep-standalone-aged.conf"
printf 'x %s/rulekeep/job-1/old\n' "$dir" > "$standalone_aged_keep"
for standalone_case in single overlap; do
	if [ "$standalone_case" = overlap ]; then
		printf 'x %s/rulekeep/job-1/o*\nx %s/rulekeep/job-1/fresh\n' "$dir" "$dir" > "$standalone_aged_overlap"
	fi
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-standalone-aged.conf sh "$here/tmpcleaner" \
		--check "$dir/rulekeep/job-1/old" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/old" ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $dir/rulekeep/job-1/old" ]; then
		echo "FAIL: --check must attribute child x rule under standalone aged x ($standalone_case)"
		fail=1
	fi
	status=0
	check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-standalone-aged.conf sh "$here/tmpcleaner" \
		--check "$dir/rulekeep/job-1/old" --with-sources 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/old" ] ||
		[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-1/old\ntmpcleaner: rule source: %s' "$dir" "$standalone_aged_keep")" ]; then
		echo "FAIL: --check --with-sources must attribute child x rule under standalone aged x ($standalone_case)"
		fail=1
	fi
done
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-standalone-aged.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-1/fresh" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/fresh" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: not old enough, or kept by a configuration rule\ntmpcleaner: cleanup rule: x %s/rulekeep/job-1 - - - amM:12h\ntmpcleaner: rule source: %s/rulekeep-standalone-aged.conf' "$dir" "$cfg")" ]; then
	echo 'FAIL: --check --with-sources must name only the standalone aged x cleanup rule for a fresh file under it'
	fail=1
fi
printf 'x %s/rulekeep/job-1/sub - - - amM:7d\nx %s/rulekeep/job-1/sub/old\n' "$dir" "$dir" > "$standalone_aged_nested"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-standalone-aged.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-1/sub/old" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/sub/old" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-1/sub - - - amM:7d\ntmpcleaner: rule source: %s' "$dir" "$standalone_aged_nested")" ]; then
	echo 'FAIL: --check --with-sources must attribute a longer nested aged x rule under standalone aged x'
	fail=1
fi
printf 'd %s/rulekeep - - - amM:12h\nx %s/rulekeep/job-1 - - - amM:7d\nx %s/rulekeep/job-1/old\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-aged-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-aged-override.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-1/old" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/old" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-1 - - - amM:7d\ntmpcleaner: rule source: %s/rulekeep-aged-override.conf' "$dir" "$cfg")" ]; then
	echo 'FAIL: --check must preserve attribution when a longer aged x overrides a shorter parent d rule'
	fail=1
fi
printf 'd %s/rulekeep/job-1 - - - amM:12h\nx %s/rulekeep/job-1/old\nx %s/rulekeep/job-1/[[:alpha:]]*\nX %s/rulekeep/job-1/[[:alpha:]]*\n' \
	"$dir" "$dir" "$dir" "$dir" > "$cfg/rulekeep-unparsed.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-unparsed.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-1/old" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/old" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-1/old\ntmpcleaner: rule source: %s/rulekeep-unparsed.conf' "$dir" "$cfg")" ]; then
	echo 'FAIL: --check must preserve attribution when an unparsed glob exclusion overlaps a matched rule'
	fail=1
fi
# Three nested aged x drivers (two shorter active drivers plus a longer blocking
# driver) must exercise multi-driver subset retention and attribute the 7d rule.
mkdir -p "$dir/rulekeep/job-1/sub/deep" "$cfg/rulekeep-multi-driver.conf.d"
printf 'kept\n' > "$dir/rulekeep/job-1/sub/deep/old"
old "$dir/rulekeep/job-1/sub/deep/old" "$dir/rulekeep/job-1/sub/deep" "$dir/rulekeep/job-1/sub" "$dir/rulekeep/job-1"
multi_driver_nested=$cfg/rulekeep-multi-driver.conf.d/50-seven-day.conf
printf 'x %s/rulekeep/job-1 - - - amM:1h\nx %s/rulekeep/job-1/sub - - - amM:2h\n' "$dir" "$dir" > "$cfg/rulekeep-multi-driver.conf"
printf 'x %s/rulekeep/job-1/sub/deep - - - amM:7d\nx %s/rulekeep/job-1/sub/deep/old\n' "$dir" "$dir" > "$multi_driver_nested"
status=0
check_out=$(CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/rulekeep-multi-driver.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-1/sub/deep/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/sub/deep/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $dir/rulekeep/job-1/sub/deep - - - amM:7d" ]; then
	echo 'FAIL: --check must attribute the blocking aged x rule when multiple active aged x drivers are retained'
	fail=1
fi
status=0
check_out=$(CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/rulekeep-multi-driver.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-1/sub/deep/old" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-1/sub/deep/old" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-1/sub/deep - - - amM:7d\ntmpcleaner: rule source: %s' "$dir" "$multi_driver_nested")" ]; then
	echo 'FAIL: --check --with-sources must attribute the blocking aged x rule when multiple active aged x drivers are retained'
	fail=1
fi
# An unparsed-glob aged X cleanup driver (omitted from keep-candidates and
# keep-ancestor-x) must be retained so overlapping child x rules still attribute.
mkdir -p "$dir/rulekeep/job-a" "$cfg/rulekeep-unparsed-x.conf.d"
printf 'kept\n' > "$dir/rulekeep/job-a/old"
old "$dir/rulekeep/job-a/old" "$dir/rulekeep/job-a"
unparsed_x_keep=$cfg/rulekeep-unparsed-x.conf.d/50-old.conf
unparsed_x_overlap=$cfg/rulekeep-unparsed-x.conf.d/60-overlap.conf
printf 'X %s/rulekeep/job-[a-z]* - - - amM:12h\n' "$dir" > "$cfg/rulekeep-unparsed-x.conf"
printf 'x %s/rulekeep/job-a/old\n' "$dir" > "$unparsed_x_keep"
printf 'x %s/rulekeep/job-a/o*\n' "$dir" > "$unparsed_x_overlap"
status=0
check_out=$(CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/rulekeep-unparsed-x.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-a/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-a/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $dir/rulekeep/job-a/old" ]; then
	echo 'FAIL: --check must retain an unparsed-glob aged X driver and attribute the first overlapping child x rule'
	fail=1
fi
status=0
check_out=$(CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$cfg/rulekeep-unparsed-x.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/job-a/old" --with-sources 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/job-a/old" ] ||
	[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: x %s/rulekeep/job-a/old\ntmpcleaner: rule source: %s' "$dir" "$unparsed_x_keep")" ]; then
	echo 'FAIL: --check --with-sources must retain an unparsed-glob aged X driver and attribute the first overlapping child x rule'
	fail=1
fi
rm -rf "$cfg/rulekeep-standalone-x.conf" "$cfg/rulekeep-standalone-x.conf.d" \
	"$cfg/rulekeep-standalone-aged.conf" "$cfg/rulekeep-standalone-aged.conf.d" \
	"$cfg/rulekeep-aged-override.conf" "$cfg/rulekeep-unparsed.conf" \
	"$cfg/rulekeep-multi-driver.conf" "$cfg/rulekeep-multi-driver.conf.d" \
	"$cfg/rulekeep-unparsed-x.conf" "$cfg/rulekeep-unparsed-x.conf.d"
printf 'd %s/rulekeep - - - amM:12h\nx %s/rulekeep/overridden\nd %s/rulekeep/overridden - - - amM:12h\nx %s/rulekeep/overridden/sub\n' \
	"$dir" "$dir" "$dir" "$dir" > "$cfg/rulekeep-override.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-override.conf sh "$here/tmpcleaner" \
	--check "$dir/rulekeep/overridden/sub/f" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/overridden/sub/f" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $dir/rulekeep/overridden/sub" ]; then
	echo 'FAIL: --check must skip an overridden outer x rule and name the deeper keeping x rule'
	fail=1
fi
status=0
check_out=$(shim env FIND_SHIM_CHECK_LOG="$cfg/find-multi.log" TMPCLEANER_CONF=$cfg/rulekeep-override.conf \
	sh "$here/tmpcleaner" --check "$dir/rulekeep/overridden/sub" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/overridden/sub" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: x $dir/rulekeep/overridden/sub" ] ||
	[ "$(wc -l < "$cfg/find-multi.log")" -ne 1 ]; then
	echo 'FAIL: --check on a directory with multiple candidate x rules must walk descendants once'
	fail=1
fi
rm -f "$cfg/find-multi.log"
# Overriding aged x, same-path aged-before-unaged x, and unparsed-glob aged or
# inheriting X rules under a parent d rule must skip overridden/shadowed outer x
# rules and attribute the actual keeping rule and source file.
mkdir -p "$dir/rulekeep/override-drivers/a/sub/deep" \
	"$cfg/rulekeep-override-aged.conf.d" \
	"$cfg/rulekeep-override-shadow.conf.d" \
	"$cfg/rulekeep-override-unshadow.conf.d" \
	"$cfg/rulekeep-override-unparsed-aged.conf.d" \
	"$cfg/rulekeep-override-unparsed-inherit.conf.d" \
	"$cfg/rulekeep-override-multi.conf.d"
printf 'kept\n' > "$dir/rulekeep/override-drivers/a/kept"
printf 'other\n' > "$dir/rulekeep/override-drivers/a/other"
printf 'kept\n' > "$dir/rulekeep/override-drivers/a/sub/kept"
printf 'other\n' > "$dir/rulekeep/override-drivers/a/sub/other"
printf 'kept\n' > "$dir/rulekeep/override-drivers/a/sub/deep/kept"
old "$dir/rulekeep/override-drivers/a/kept" "$dir/rulekeep/override-drivers/a/other" \
	"$dir/rulekeep/override-drivers/a/sub/kept" "$dir/rulekeep/override-drivers/a/sub/other" \
	"$dir/rulekeep/override-drivers/a/sub/deep/kept" "$dir/rulekeep/override-drivers/a/sub/deep" \
	"$dir/rulekeep/override-drivers/a/sub" "$dir/rulekeep/override-drivers/a" \
	"$dir/rulekeep/override-drivers"
override_aged_keep=$cfg/rulekeep-override-aged.conf.d/50-keep.conf
printf 'd %s/rulekeep/override-drivers - - - amM:12h\nx %s/rulekeep/override-drivers/a\nx %s/rulekeep/override-drivers/a/sub - - - amM:12h\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-override-aged.conf"
printf 'x %s/rulekeep/override-drivers/a/sub/kept\n' "$dir" > "$override_aged_keep"
override_shadow_keep=$cfg/rulekeep-override-shadow.conf.d/50-keep.conf
printf 'd %s/rulekeep/override-drivers - - - amM:12h\nx %s/rulekeep/override-drivers/a - - - amM:12h\nx %s/rulekeep/override-drivers/a\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-override-shadow.conf"
printf 'x %s/rulekeep/override-drivers/a/kept\n' "$dir" > "$override_shadow_keep"
override_unshadow_keep=$cfg/rulekeep-override-unshadow.conf.d/50-keep.conf
printf 'd %s/rulekeep/override-drivers - - - amM:12h\nx %s/rulekeep/override-drivers/a\nx %s/rulekeep/override-drivers/a - - - amM:12h\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-override-unshadow.conf"
printf 'x %s/rulekeep/override-drivers/a/kept\n' "$dir" > "$override_unshadow_keep"
override_unparsed_aged_keep=$cfg/rulekeep-override-unparsed-aged.conf.d/50-keep.conf
printf 'd %s/rulekeep/override-drivers - - - amM:12h\nx %s/rulekeep/override-drivers/a\nX %s/rulekeep/override-drivers/a/[a-z]* - - - amM:12h\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-override-unparsed-aged.conf"
printf 'x %s/rulekeep/override-drivers/a/sub/kept\n' "$dir" > "$override_unparsed_aged_keep"
override_unparsed_inherit_keep=$cfg/rulekeep-override-unparsed-inherit.conf.d/50-keep.conf
printf 'd %s/rulekeep/override-drivers - - - amM:12h\nx %s/rulekeep/override-drivers/a\nX %s/rulekeep/override-drivers/a/[a-z]*\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-override-unparsed-inherit.conf"
printf 'x %s/rulekeep/override-drivers/a/sub/kept\n' "$dir" > "$override_unparsed_inherit_keep"
override_multi_keep=$cfg/rulekeep-override-multi.conf.d/50-seven-day.conf
printf 'd %s/rulekeep/override-drivers - - - amM:12h\nx %s/rulekeep/override-drivers/a\nx %s/rulekeep/override-drivers/a/sub - - - amM:12h\n' \
	"$dir" "$dir" "$dir" > "$cfg/rulekeep-override-multi.conf"
printf 'x %s/rulekeep/override-drivers/a/sub/deep - - - amM:7d\nx %s/rulekeep/override-drivers/a/sub/deep/kept\n' \
	"$dir" "$dir" > "$override_multi_keep"
for override_case in aged shadow unshadow unparsed-aged unparsed-inherit multi; do
	case "$override_case" in
		aged)
			override_conf=$cfg/rulekeep-override-aged.conf
			override_target=$dir/rulekeep/override-drivers/a/sub/kept
			override_rule="x $dir/rulekeep/override-drivers/a/sub/kept"
			override_src=$override_aged_keep
			;;
		shadow)
			override_conf=$cfg/rulekeep-override-shadow.conf
			override_target=$dir/rulekeep/override-drivers/a/kept
			override_rule="x $dir/rulekeep/override-drivers/a/kept"
			override_src=$override_shadow_keep
			;;
		unshadow)
			override_conf=$cfg/rulekeep-override-unshadow.conf
			override_target=$dir/rulekeep/override-drivers/a/kept
			override_rule="x $dir/rulekeep/override-drivers/a"
			override_src=$cfg/rulekeep-override-unshadow.conf
			;;
		unparsed-aged)
			override_conf=$cfg/rulekeep-override-unparsed-aged.conf
			override_target=$dir/rulekeep/override-drivers/a/sub/kept
			override_rule="x $dir/rulekeep/override-drivers/a/sub/kept"
			override_src=$override_unparsed_aged_keep
			;;
		unparsed-inherit)
			[ "$backend_major" -ge 262 ] || continue
			override_conf=$cfg/rulekeep-override-unparsed-inherit.conf
			override_target=$dir/rulekeep/override-drivers/a/sub/kept
			override_rule="x $dir/rulekeep/override-drivers/a/sub/kept"
			override_src=$override_unparsed_inherit_keep
			;;
		multi)
			override_conf=$cfg/rulekeep-override-multi.conf
			override_target=$dir/rulekeep/override-drivers/a/sub/deep/kept
			override_rule="x $dir/rulekeep/override-drivers/a/sub/deep - - - amM:7d"
			override_src=$override_multi_keep
			;;
	esac
	status=0
	check_out=$(CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$override_conf sh "$here/tmpcleaner" \
		--check "$override_target" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $override_target" ] ||
		[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: $override_rule" ]; then
		echo "FAIL: --check must preserve overriding cleanup drivers under a parent d rule ($override_case)"
		fail=1
	fi
	status=0
	check_out=$(CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF=$override_conf sh "$here/tmpcleaner" \
		--check "$override_target" --with-sources 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $override_target" ] ||
		[ "$(cat "$cfg/check.err")" != "$(printf 'tmpcleaner: kept by configuration rule: %s\ntmpcleaner: rule source: %s' "$override_rule" "$override_src")" ]; then
		echo "FAIL: --check --with-sources must preserve overriding cleanup drivers under a parent d rule ($override_case)"
		fail=1
	fi
done
rm -rf "$cfg/rulekeep-override-aged.conf" "$cfg/rulekeep-override-aged.conf.d" \
	"$cfg/rulekeep-override-shadow.conf" "$cfg/rulekeep-override-shadow.conf.d" \
	"$cfg/rulekeep-override-unshadow.conf" "$cfg/rulekeep-override-unshadow.conf.d" \
	"$cfg/rulekeep-override-unparsed-aged.conf" "$cfg/rulekeep-override-unparsed-aged.conf.d" \
	"$cfg/rulekeep-override-unparsed-inherit.conf" "$cfg/rulekeep-override-unparsed-inherit.conf.d" \
	"$cfg/rulekeep-override-multi.conf" "$cfg/rulekeep-override-multi.conf.d"
# Unsupported bracket sets must not abort the reason matcher for a path kept by age.
printf 'd %s/rulekeep - - - amM:24h\nx %s/rulekeep/[z-a]*\nx %s/rulekeep/[!]-A]\nx %s/rulekeep/[]a]\n' \
	"$dir" "$dir" "$dir" "$dir" > "$cfg/rulekeep.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep.conf sh "$here/tmpcleaner" --check "$dir/rulekeep/5" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/5" ] ||
	[ "$(cat "$cfg/check.err")" != 'tmpcleaner: not old enough, or kept by a configuration rule' ]; then
	echo 'FAIL: --check must skip unsupported bracket sets and give the generic reason without awk errors'
	fail=1
fi
suggest_awkward=$(mktemp -d '/tmp/tmpcleaner-suggest *"dir.XXXXXX')
touch "$suggest_awkward/old"
old "$suggest_awkward/old" "$suggest_awkward"
printf 'd /tmp - - - amM:12h\nx /tmp/.tmpcleaner-keep\n' > "$cfg/rulekeep-suggest.conf"
suggest_rule=$(TMPCLEANER_CONF=$cfg/rulekeep-suggest.conf sh "$here/tmpcleaner" --suggest-exclusions |
	A=$suggest_awkward LC_ALL=C gawk '$0 == "# 2 entries would be removed under " ENVIRON["A"] { if (getline > 0) print; exit }')
printf '%s\n' "$suggest_rule" >> "$cfg/rulekeep-suggest.conf"
status=0
check_out=$(TMPCLEANER_CONF=$cfg/rulekeep-suggest.conf sh "$here/tmpcleaner" --check "$suggest_awkward/old" 2>"$cfg/check.err") || status=$?
if [ -z "$suggest_rule" ] || [ "$status" -ne 1 ] || [ "$check_out" != "kept: $suggest_awkward/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by configuration rule: $suggest_rule" ]; then
	echo 'FAIL: --check must name an escaped exclusion rule printed by --suggest-exclusions'
	fail=1
fi
# %T, %b, and literal ] exclusions (including --suggest-exclusions output and
# package rules) must attribute both x and X rules and their sources, while
# unsupported specifiers and age-kept paths stay on the generic reason.
spec_boot_id=$(tr -d '-' < /proc/sys/kernel/random/boot_id)
spec_krel=$(uname -r)
spec_rel=${dir#/tmp/}/rulekeep/spec
spec_pkg_root=$cfg/rulekeep-spec-root
spec_pkg_source=$spec_pkg_root/usr/lib/tmpfiles.d/spec.conf
mkdir -p "$dir/rulekeep/spec/temp-dir" "$dir/rulekeep/spec/boot-$spec_boot_id-svc" \
	"$dir/rulekeep/spec/right]bracket" "$dir/rulekeep/spec/pct%%keep" "${spec_pkg_source%/*}"
printf 'kept\n' > "$dir/rulekeep/spec/temp-dir/old"
printf 'new\n' > "$dir/rulekeep/spec/temp-dir/fresh"
printf 'kept\n' > "$dir/rulekeep/spec/temp-xonly"
printf 'kept\n' > "$dir/rulekeep/spec/boot-$spec_boot_id-svc/old"
printf 'kept\n' > "$dir/rulekeep/spec/bootx-$spec_boot_id-svc"
printf 'kept\n' > "$dir/rulekeep/spec/right]bracket/old"
printf 'kept\n' > "$dir/rulekeep/spec/right]xonly"
printf 'kept\n' > "$dir/rulekeep/spec/pct%%keep/old"
printf 'kept\n' > "$dir/rulekeep/spec/kernel-$spec_krel"
old "$dir/rulekeep/spec/temp-dir/old" "$dir/rulekeep/spec/temp-dir" "$dir/rulekeep/spec/temp-xonly" \
	"$dir/rulekeep/spec/boot-$spec_boot_id-svc/old" "$dir/rulekeep/spec/boot-$spec_boot_id-svc" \
	"$dir/rulekeep/spec/bootx-$spec_boot_id-svc" "$dir/rulekeep/spec/right]bracket/old" \
	"$dir/rulekeep/spec/right]bracket" "$dir/rulekeep/spec/right]xonly" \
	"$dir/rulekeep/spec/pct%%keep/old" "$dir/rulekeep/spec/pct%%keep" \
	"$dir/rulekeep/spec/kernel-$spec_krel" "$dir/rulekeep/spec"
printf 'd %s/rulekeep/spec - - - amM:12h\nX %%T/%s/temp-xonly\nX %s/rulekeep/spec/bootx-%%b-*\nX %s/rulekeep/spec/right]xonly\nx "%s/rulekeep/spec/pct%%%%%%%%keep"\nx %s/rulekeep/spec/kernel-%%v\n' \
	"$dir" "$spec_rel" "$dir" "$dir" "$dir" "$dir" > "$cfg/rulekeep-spec.conf"
printf 'x %%T/%s/temp-dir\nx %s/rulekeep/spec/boot-%%b-*\n' \
	"$spec_rel" "$dir" > "$spec_pkg_source"
bracket_suggest=$(env -u TMPDIR -u TEMP -u TMP CAT_SHIM_ROOT="$spec_pkg_root" TMPCLEANER_CONF="$cfg/rulekeep-spec.conf" \
	sh "$here/tmpcleaner" --suggest-exclusions |
	A="$dir/rulekeep/spec/right]bracket" LC_ALL=C gawk '$0 == "# 2 entries would be removed under " ENVIRON["A"] { if (getline > 0) print; exit }')
if [ "$bracket_suggest" != "x \"$dir/rulekeep/spec/right]bracket\"" ]; then
	echo 'FAIL: --suggest-exclusions must emit an unescaped lone ] exclusion rule'
	fail=1
fi
printf '%s\n' "$bracket_suggest" >> "$cfg/rulekeep-spec.conf"
for spec_case in temp-dir/old temp-xonly "boot-$spec_boot_id-svc/old" "bootx-$spec_boot_id-svc" \
	'right]bracket/old' 'right]xonly' 'pct%%keep/old' temp-dir/fresh "kernel-$spec_krel"; do
	spec_rule=
	spec_src=
	case "$spec_case" in
		temp-dir/old)
			spec_rule="x %T/$spec_rel/temp-dir"
			spec_src=$spec_pkg_source
			;;
		temp-xonly)
			spec_rule="X %T/$spec_rel/temp-xonly"
			spec_src=$cfg/rulekeep-spec.conf
			;;
		"boot-$spec_boot_id-svc/old")
			spec_rule="x $dir/rulekeep/spec/boot-%b-*"
			spec_src=$spec_pkg_source
			;;
		"bootx-$spec_boot_id-svc")
			spec_rule="X $dir/rulekeep/spec/bootx-%b-*"
			spec_src=$cfg/rulekeep-spec.conf
			;;
		'right]bracket/old')
			spec_rule=$bracket_suggest
			spec_src=$cfg/rulekeep-spec.conf
			;;
		'right]xonly')
			spec_rule="X $dir/rulekeep/spec/right]xonly"
			spec_src=$cfg/rulekeep-spec.conf
			;;
		'pct%%keep/old')
			spec_rule="x \"$dir/rulekeep/spec/pct%%%%keep\""
			spec_src=$cfg/rulekeep-spec.conf
			;;
	esac
	if [ -n "$spec_rule" ]; then
		expected_plain="tmpcleaner: kept by configuration rule: $spec_rule"
		expected_src=$(printf '%s\ntmpcleaner: rule source: %s' "$expected_plain" "$spec_src")
	else
		expected_plain='tmpcleaner: not old enough, or kept by a configuration rule'
		# --with-sources also names the governing cleanup rule and its file.
		expected_src=$(printf '%s\ntmpcleaner: cleanup rule: d %s - - - amM:12h\ntmpcleaner: rule source: %s' \
			"$expected_plain" "$dir/rulekeep/spec" "$cfg/rulekeep-spec.conf")
	fi
	status=0
	check_out=$(env -u TMPDIR -u TEMP -u TMP CAT_SHIM_ROOT="$spec_pkg_root" TMPCLEANER_CONF="$cfg/rulekeep-spec.conf" \
		sh "$here/tmpcleaner" --check "$dir/rulekeep/spec/$spec_case" 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/spec/$spec_case" ] ||
		[ "$(cat "$cfg/check.err")" != "$expected_plain" ]; then
		echo "FAIL: --check must handle %T, %b, literal ], %% and unsupported specifiers ($spec_case)"
		fail=1
	fi
	status=0
	check_out=$(env -u TMPDIR -u TEMP -u TMP CAT_SHIM_ROOT="$spec_pkg_root" TMPCLEANER_CONF="$cfg/rulekeep-spec.conf" \
		sh "$here/tmpcleaner" --check "$dir/rulekeep/spec/$spec_case" --with-sources 2>"$cfg/check.err") || status=$?
	if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/rulekeep/spec/$spec_case" ] ||
		[ "$(cat "$cfg/check.err")" != "$expected_src" ]; then
		echo "FAIL: --check --with-sources must attribute %T, %b, literal ] and %% rules ($spec_case)"
		fail=1
	fi
done
rm -rf "$dir/rulekeep" "$suggest_awkward" "$cfg/rulekeep-suggest.conf" "$cfg/rulekeep-spec.conf" "$spec_pkg_root"
suggest_awkward=
status=0
shim env FIND_SHIM_FAIL=markers-unreadable TMPCLEANER_CONF=$cfg/marker.conf \
	TMPCLEANER_METRICS=$cfg/marker-with.prom sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ ! -e "$dir/job/old" ] || [ ! -e "$marker_top/old" ] || [ -e "$dir/symlink-job/old" ]; then
	echo 'FAIL: real run must keep regular .tmpcleaner-keep directories and remove symlinked-marker contents'
	fail=1
fi
rm -f "$dir/job/.tmpcleaner-keep" "$marker_top/.tmpcleaner-keep" "$ctrl_job/.tmpcleaner-keep"
old "$dir/job" "$marker_top" "$ctrl_job"
status=0
TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-without.prom \
	sh "$here/tmpcleaner" >/dev/null 2>&1 || status=$?
if [ "$status" -ne 0 ] || [ -e "$dir/job/old" ] || [ -e "$marker_top/old" ] || [ -e "$ctrl_job/old" ]; then
	echo 'FAIL: removing .tmpcleaner-keep must let the next run remove the aged files'
	fail=1
fi
marked_with=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/marker-with.prom" 2>/dev/null || :)
marked_without=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/marker-without.prom" 2>/dev/null || :)
case "$marked_with" in ''|*[!0-9]*) marked_with=-1 ;; esac
case "$marked_without" in ''|*[!0-9]*) marked_without=-1 ;; esac
if [ "$((marked_with - marked_without))" -ne 3 ]; then
	echo 'FAIL: tmpcleaner_marked_directories must count regular markers and drop when they are removed'
	fail=1
fi
# Misplaced markers at depth 1 (/tmp/.tmpcleaner-keep) or depths 4-6 warn on
# stderr without protecting anything or altering complete-scan handling, while
# depth 2-3 markers stay silent and protect their directories.
mkdir -p "$dir/job/deep" "$marker_top"
touch "$marker_top/.tmpcleaner-keep" "$marker_top/old" \
	"$dir/job/deep/.tmpcleaner-keep" "$dir/job/deep/old"
old "$marker_top/.tmpcleaner-keep" "$marker_top/old" "$marker_top" \
	"$dir/job/deep/.tmpcleaner-keep" "$dir/job/deep/old" "$dir/job/deep" "$dir/job"
status=0
shim env FIND_SHIM_DEPTH_ONE_MARKER=1 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --dry-run > /dev/null 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq 'tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: /tmp/.tmpcleaner-keep' "$cfg/marker.err" ||
	! grep -Fxq "tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: $dir/job/deep/.tmpcleaner-keep" "$cfg/marker.err" ||
	grep -Fq "ignored .tmpcleaner-keep at unsupported depth: $marker_top/.tmpcleaner-keep" "$cfg/marker.err" ||
	grep -Fq 'tmpcleaner: ... and ' "$cfg/marker.err" ||
	grep -Fq "Would remove \"$marker_top/old\"" "$cfg/marker.err" ||
	! grep -Fq "Would remove \"$dir/job/deep/old\"" "$cfg/marker.err"; then
	echo 'FAIL: --dry-run must warn on /tmp-level and depth-4 markers, keep depth-2 markers quiet, and leave misplaced marker directories unprotected'
	fail=1
fi
status=0
shim env FIND_SHIM_DEPTH_ONE_MARKER=1 markers_warned=1 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --dry-run > /dev/null 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq 'tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: /tmp/.tmpcleaner-keep' "$cfg/marker.err" ||
	! grep -Fxq "tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: $dir/job/deep/.tmpcleaner-keep" "$cfg/marker.err"; then
	echo 'FAIL: --dry-run must still warn on misplaced markers when markers_warned=1 is set in the environment'
	fail=1
fi
# TMPCLEANER_MARKER_DEPTH=3 lets a marker one level deeper keep its directory
# in every mode, while the default still warns about it and cleans below it.
status=0
shim env TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --dry-run > /dev/null 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] ||
	grep -Fq "ignored .tmpcleaner-keep at unsupported depth: $dir/job/deep/.tmpcleaner-keep" "$cfg/marker.err" ||
	grep -Fq "Would remove \"$dir/job/deep/old\"" "$cfg/marker.err" ||
	grep -Fq "Would remove \"$marker_top/old\"" "$cfg/marker.err"; then
	echo 'FAIL: TMPCLEANER_MARKER_DEPTH=3 --dry-run must keep a depth-3 marked directory without a misplaced-marker warning'
	fail=1
fi
for marker_depth_value in 3 ''; do
	status=0
	shim env TMPCLEANER_MARKER_DEPTH="$marker_depth_value" TMPCLEANER_CONF=$cfg/marker.conf \
		sh "$here/tmpcleaner" --print-markers0 > "$cfg/marker.markers0" 2>"$cfg/marker.err" || status=$?
	if [ "$status" -ne 0 ] ||
		! DEPTH=$marker_depth_value DEEP=$dir/job/deep TOP=$marker_top LC_ALL=C gawk '
			BEGIN { RS = "\0" }
			$0 == ENVIRON["DEEP"] { deep++ }
			$0 == ENVIRON["TOP"] { top++ }
			END { exit !(deep == (ENVIRON["DEPTH"] == 3) && top == 1) }
		' "$cfg/marker.markers0"; then
		echo 'FAIL: --print-markers0 must export a depth-3 marker directory only under TMPCLEANER_MARKER_DEPTH=3'
		fail=1
	fi
done
status=0
check_out=$(shim env TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --check "$dir/job/deep/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 1 ] || [ "$check_out" != "kept: $dir/job/deep/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: kept by a .tmpcleaner-keep marker in $dir/job/deep" ]; then
	echo 'FAIL: TMPCLEANER_MARKER_DEPTH=3 --check must name a depth-3 .tmpcleaner-keep marker'
	fail=1
fi
status=0
printf '%s\0' "$dir/job/deep/old" | shim env TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --check0 > "$cfg/marker.check0" 2>"$cfg/check.err" || status=$?
if [ "$status" -ne 1 ] || ! printf 'kept\0%s\0' "$dir/job/deep/old" | cmp -s - "$cfg/marker.check0"; then
	echo 'FAIL: TMPCLEANER_MARKER_DEPTH=3 --check0 must keep a depth-3 marked directory'
	fail=1
fi
status=0
check_out=$(shim env TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --check "$dir/job/deep/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/job/deep/old" ]; then
	echo 'FAIL: --check must report a file below a depth-3 marker as removable by default'
	fail=1
fi
# The marker is 13 hours old, so a 1h expiry lapses it and the note names it.
status=0
check_out=$(shim env TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --check "$dir/job/deep/old" 2>"$cfg/check.err") || status=$?
if [ "$status" -ne 0 ] || [ "$check_out" != "would be removed: $dir/job/deep/old" ] ||
	[ "$(cat "$cfg/check.err")" != "tmpcleaner: note: the .tmpcleaner-keep marker in $dir/job/deep expired under TMPCLEANER_MARKER_AGE" ]; then
	echo 'FAIL: TMPCLEANER_MARKER_DEPTH=3 --check must note an expired depth-3 .tmpcleaner-keep marker'
	fail=1
fi
for marker_depth_value in 3 ''; do
	status=0
	shim env TMPCLEANER_MARKER_DEPTH="$marker_depth_value" TMPCLEANER_MARKER_AGE=1h TMPCLEANER_CONF=$cfg/marker.conf \
		sh "$here/tmpcleaner" --print-expired-markers0 > "$cfg/marker.expired0" 2>"$cfg/marker.err" || status=$?
	if [ "$status" -ne 0 ] ||
		grep -Fq 'expired under TMPCLEANER_MARKER_AGE' "$cfg/marker.err" ||
		! DEPTH=$marker_depth_value DEEP="$dir/job/deep/.tmpcleaner-keep" TOP="$marker_top/.tmpcleaner-keep" LC_ALL=C gawk '
			BEGIN { RS = "\0" }
			RT != "\0" { bad = 1 }
			prev != "" && $0 <= prev { bad = 1 }
			{ prev = $0 }
			$0 == ENVIRON["DEEP"] { deep++ }
			$0 == ENVIRON["TOP"] { top++ }
			END { exit !(deep == (ENVIRON["DEPTH"] == 3) && top == 1 && !bad) }
		' "$cfg/marker.expired0"; then
		echo 'FAIL: --print-expired-markers0 must export a depth-3 expired marker only under TMPCLEANER_MARKER_DEPTH=3'
		fail=1
	fi
done
rm -f "$cfg/marker.expired0"
for marker_depth_value in 1 6 0 x ' ' '3 ' "3${nl}"; do
	for marker_depth_mode in real --check; do
		set --
		expected_status=1
		[ "$marker_depth_mode" != --check ] || { set -- --check "$dir/job/deep/old"; expected_status=2; }
		status=0
		shim env TMPCLEANER_MARKER_DEPTH="$marker_depth_value" TMPCLEANER_CONF=$cfg/marker.conf \
			sh "$here/tmpcleaner" "$@" > /dev/null 2>"$cfg/marker.err" || status=$?
		if [ "$status" -ne "$expected_status" ] || [ ! -e "$dir/job/deep/old" ] || [ ! -e "$marker_top/old" ] ||
			[ "$(cat "$cfg/marker.err")" != "tmpcleaner: invalid TMPCLEANER_MARKER_DEPTH: $(printf '%s' "$marker_depth_value" | tr '\n' '?')" ]; then
			echo 'FAIL: invalid TMPCLEANER_MARKER_DEPTH must stop before cleaning with the usual error status'
			fail=1
		fi
	done
done
status=0
shim env TMPCLEANER_MARKER_DEPTH=3 TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-with.prom \
	sh "$here/tmpcleaner" > /dev/null 2>"$cfg/marker.err" || status=$?
kept_deep=0
[ ! -e "$dir/job/deep/old" ] || kept_deep=1
marked_with=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/marker-with.prom" 2>/dev/null || :)
status_without=0
shim env TMPCLEANER_MARKER_DEPTH= TMPCLEANER_CONF=$cfg/marker.conf TMPCLEANER_METRICS=$cfg/marker-without.prom \
	sh "$here/tmpcleaner" > /dev/null 2>"$cfg/marker-default.err" || status_without=$?
marked_without=$(LC_ALL=C gawk '$1 == "tmpcleaner_marked_directories" { print $2; exit }' "$cfg/marker-without.prom" 2>/dev/null || :)
case "$marked_with" in ''|*[!0-9]*) marked_with=-1 ;; esac
case "$marked_without" in ''|*[!0-9]*) marked_without=-1 ;; esac
if [ "$status" -ne 0 ] || [ "$kept_deep" -ne 1 ] || [ "$((marked_with - marked_without))" -ne 1 ] ||
	grep -Fq "ignored .tmpcleaner-keep at unsupported depth: $dir/job/deep/.tmpcleaner-keep" "$cfg/marker.err"; then
	echo 'FAIL: TMPCLEANER_MARKER_DEPTH=3 real run must keep a depth-3 marked directory and count it'
	fail=1
fi
if [ "$status_without" -ne 0 ] || [ -e "$dir/job/deep/old" ] || [ ! -e "$marker_top/old" ] ||
	! grep -Fxq "tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: $dir/job/deep/.tmpcleaner-keep" "$cfg/marker-default.err"; then
	echo 'FAIL: an empty TMPCLEANER_MARKER_DEPTH must warn about a depth-3 marker and clean its old file'
	fail=1
fi
rm -f "$cfg/marker-default.err" "$cfg/marker.check0"
# TMPCLEANER_MARKER_DEPTH=5 keeps a depth-5 marked directory, raises the
# misplaced-marker walk to file depth 7 so a depth-6 marker warns without
# protecting its directory, and stops before file depth 8.
mkdir -p "$dir/job/d5/a/b" "$dir/job/d6/a/b/c" "$dir/job/d7/a/b/c/d"
touch "$dir/job/d5/a/b/.tmpcleaner-keep" "$dir/job/d5/a/b/old" \
	"$dir/job/d6/a/b/c/.tmpcleaner-keep" "$dir/job/d6/a/b/c/old" \
	"$dir/job/d7/a/b/c/d/.tmpcleaner-keep"
old "$dir/job/d5/a/b/.tmpcleaner-keep" "$dir/job/d5/a/b/old" "$dir/job/d5/a/b" "$dir/job/d5/a" "$dir/job/d5" \
	"$dir/job/d6/a/b/c/.tmpcleaner-keep" "$dir/job/d6/a/b/c/old" "$dir/job/d6/a/b/c" "$dir/job/d6/a/b" "$dir/job/d6/a" "$dir/job/d6" \
	"$dir/job/d7/a/b/c/d/.tmpcleaner-keep" "$dir/job/d7/a/b/c/d" "$dir/job/d7/a/b/c" "$dir/job/d7/a/b" "$dir/job/d7/a" "$dir/job/d7" \
	"$dir/job"
status=0
shim env TMPCLEANER_MARKER_DEPTH=5 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --dry-run > /dev/null 2>"$cfg/marker.err" || status=$?
if [ "$status" -ne 0 ] ||
	grep -Fq "ignored .tmpcleaner-keep at unsupported depth: $dir/job/d5/a/b/.tmpcleaner-keep" "$cfg/marker.err" ||
	! grep -Fxq "tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: $dir/job/d6/a/b/c/.tmpcleaner-keep" "$cfg/marker.err" ||
	grep -Fq "ignored .tmpcleaner-keep at unsupported depth: $dir/job/d7/a/b/c/d/.tmpcleaner-keep" "$cfg/marker.err" ||
	grep -Fq "Would remove \"$dir/job/d5/a/b/old\"" "$cfg/marker.err" ||
	! grep -Fq "Would remove \"$dir/job/d6/a/b/c/old\"" "$cfg/marker.err"; then
	echo 'FAIL: TMPCLEANER_MARKER_DEPTH=5 --dry-run must keep a depth-5 marked directory, warn on a depth-6 marker without protecting it, and stop before file depth 8'
	fail=1
fi
rm -rf "$dir/job/d5" "$dir/job/d6" "$dir/job/d7"
# Restore the depth-3 fixture the default run cleaned for the checks below.
mkdir -p "$dir/job/deep"
touch "$dir/job/deep/.tmpcleaner-keep" "$dir/job/deep/old"
old "$dir/job/deep/.tmpcleaner-keep" "$dir/job/deep/old" "$dir/job/deep" "$dir/job"
# More than 5 misplaced markers cap individual warnings at 5 (masking control
# bytes as ?) and append the "... and N more" summary; depth > 6 is not scanned.
ctrl_misplaced="$dir/job/$(printf 'd\001\t\177')/.tmpcleaner-keep"
ctrl_misplaced_shown="$dir/job/d???/.tmpcleaner-keep"
mkdir -p "${ctrl_misplaced%/*}" \
	"$dir/job/m1" "$dir/job/m2" "$dir/job/m3" "$dir/job/m4/d5" "$dir/job/m5/d5/d6" "$dir/job/m6/d5/d6/d7"
touch "$ctrl_misplaced" \
	"$dir/job/m1/.tmpcleaner-keep" \
	"$dir/job/m2/.tmpcleaner-keep" \
	"$dir/job/m3/.tmpcleaner-keep" \
	"$dir/job/m4/d5/.tmpcleaner-keep" \
	"$dir/job/m5/d5/d6/.tmpcleaner-keep" \
	"$dir/job/m6/d5/d6/d7/.tmpcleaner-keep"
: > "$cfg/marker-cap.err"
journal_stream=$(stat -L -c '%d:%i' "$cfg/marker-cap.err")
status=0
JOURNAL_STREAM=$journal_stream TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --dry-run > /dev/null 2>"$cfg/marker-cap.err" || status=$?
if [ "$status" -ne 0 ] ||
	[ "$(grep -c '^<4>tmpcleaner: ignored \.tmpcleaner-keep at unsupported depth: ' "$cfg/marker-cap.err")" -ne 5 ] ||
	! grep -Fxq "<4>tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: $ctrl_misplaced_shown" "$cfg/marker-cap.err" ||
	! grep -Fxq '<4>tmpcleaner: ... and 2 more' "$cfg/marker-cap.err" ||
	grep -Fq 'd7/.tmpcleaner-keep' "$cfg/marker-cap.err"; then
	echo 'FAIL: misplaced marker warning must mask control bytes, cap at 5 with journal tag, report "... and N more", and stop at depth 6'
	fail=1
fi
# TMPCLEANER_REQUIRE_COMPLETE_SCAN behaviour is unchanged by misplaced markers
# or failures in the best-effort misplaced-marker walk.
rm -rf "${ctrl_misplaced%/*}" "$dir/job/m1" "$dir/job/m2" "$dir/job/m3" "$dir/job/m4" "$dir/job/m5" "$dir/job/m6" "$marker_top"
marker_top=
mkdir -p "$dir/kept"
touch "$dir/kept/.tmpcleaner-keep" "$dir/kept/old"
old "$dir/kept/.tmpcleaner-keep" "$dir/kept/old" "$dir/kept"
printf 'd %s - - - amM:12h\nd %s/job - - - amM:12h\n' "$dir" "$dir" > "$cfg/marker.conf"
status=0
shim env FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" --dry-run > /dev/null 2>"$cfg/marker-strict.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq "tmpcleaner: ignored .tmpcleaner-keep at unsupported depth: $dir/job/deep/.tmpcleaner-keep" "$cfg/marker-strict.err" ||
	grep -Fq "Would remove \"$dir/kept/old\"" "$cfg/marker-strict.err" ||
	! grep -Fq "Would remove \"$dir/job/deep/old\"" "$cfg/marker-strict.err"; then
	echo 'FAIL: TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 must succeed when misplaced markers are present'
	fail=1
fi
status=0
shim env FIND_SHIM_FAIL=markers-warn-fail FIND_SHIM_ROOT="$dir" TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 \
	TMPCLEANER_METRICS=$cfg/marker-strict.prom TMPCLEANER_CONF=$cfg/marker.conf \
	sh "$here/tmpcleaner" > /dev/null 2>"$cfg/marker-strict.err" || status=$?
if [ "$status" -ne 0 ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 0' "$cfg/marker-strict.prom" ||
	[ -e "$dir/job/deep/old" ] || [ ! -e "$dir/kept/old" ]; then
	echo 'FAIL: a failure in the best-effort misplaced-marker walk must not set partial walk metrics or abort TMPCLEANER_REQUIRE_COMPLETE_SCAN=1'
	fail=1
fi
mkdir -p "$dir/job/deep"
touch "$dir/job/deep/old"
old "$dir/job/deep/old" "$dir/job/deep"
status=0
shim env FIND_SHIM_FAIL=markers-partial FIND_SHIM_ROOT="$dir" FIND_SHIM_PARTIAL_MARKER="$dir/kept" \
	TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 TMPCLEANER_METRICS=$cfg/marker-strict.prom \
	TMPCLEANER_CONF=$cfg/marker.conf sh "$here/tmpcleaner" > /dev/null 2>"$cfg/marker-strict.err" || status=$?
if [ "$status" -ne 1 ] ||
	! grep -Fxq 'tmpcleaner_partial_protection_walk 1' "$cfg/marker-strict.prom" ||
	! grep -Fq 'cannot apply path protections; nothing was removed' "$cfg/marker-strict.err" ||
	[ ! -e "$dir/job/deep/old" ]; then
	echo 'FAIL: TMPCLEANER_REQUIRE_COMPLETE_SCAN=1 must still refuse partial depth 2-3 marker walks'
	fail=1
fi
rm -rf "$dir/job" "$dir/kept" "$dir/symlink-job" "$ctrl_job" "$cfg/marker.conf" "$cfg/marker.inuse" "$cfg/marker.markers0" "$cfg/marker.out" "$cfg/marker.err" "$cfg/marker-cap.err" "$cfg/marker-strict.err" "$cfg/marker-strict.prom" "$cfg/check.err" "$cfg/marker-with.prom" "$cfg/marker-without.prom"

# Counts, listings and metrics include every age-cleanup type and deduplicate
# overlapping roots. Boot-only rules and static exclusions remain untouched.
count_root=$(mktemp -d "$dir/counts.XXXXXX")
mkdir "$cfg/count-source"
: > "$cfg/count.conf"
: > "$cfg/count.expected"
for count_type in e D v q Q C d- 'd!'; do
	count_path=$count_root/$count_type
	mkdir "$count_path"
	touch "$count_path/old"
	old "$count_path/old"
	if [ "$count_type" = C ]; then
		printf 'C "%s" - - - amM:12h %s\n' "$count_path" "$cfg/count-source" >> "$cfg/count.conf"
	else
		printf "%s '%s' - - - amM:12h\n" "$count_type" "$count_path" >> "$cfg/count.conf"
	fi
	[ "$count_type" = 'd!' ] || printf 'tmpcleaner: removed: %s/old\n' "$count_path" >> "$cfg/count.expected"
done
touch "$count_root/e/kept"
old "$count_root/e/kept"
printf 'x %s/e/kept\n' "$count_root" >> "$cfg/count.conf"
count_nested=$count_root/overlap/nested
mkdir -p "$count_nested"
ln -s . "$count_root/alias"
count_held=$count_nested/'o*d'
printf '12345' > "$count_nested/old"
ln "$count_nested/old" "$count_nested/hard"
old "$count_nested/old" "$count_held"
printf 'd %s/overlap/ - - - amM:12h\nD %s/overlap//nested/ - - - amM:12h\n' "$count_root" "$count_root" >> "$cfg/count.conf"
printf 'd %s/alias/overlap/nested - - - amM:12h\n' "$count_root" >> "$cfg/count.conf"
# The shim unlinks this one-byte symlink, reached only as a rule's final component.
ln -s e "$count_root/link"
printf 'r %s/alias/link\n' "$count_root" >> "$cfg/count.conf"
printf 'tmpcleaner: removed: %s\n' "$count_nested/old" "$count_nested/hard" "$count_root/link" >> "$cfg/count.expected"
if ! TMPCLEANER_CONF=$cfg/count.conf sh "$here/tmpcleaner" --dry-run "--prefix=$count_root/alias/overlap" \
	3< "$count_held" >/dev/null 2> "$cfg/count.log" ||
	! grep -Fxq 'tmpcleaner: would remove 2 files and 0 directories (about 10 bytes)' "$cfg/count.log"; then
	echo 'FAIL: the aliased preview must count only the two eligible siblings of the held file'
	fail=1
fi
# Selecting both overlapping aliases announces the same two hard links twice; count each once.
if ! TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/count.conf sh "$here/tmpcleaner" --dry-run \
	"--prefix=$count_root/overlap" "--prefix=$count_root/alias/overlap" \
	3< "$count_held" >/dev/null 2> "$cfg/count.log" ||
	! grep -Fxq "Would remove \"$count_nested/old\"" "$cfg/count.log" ||
	! grep -Fxq "Would remove \"$count_root/alias/overlap/nested/old\"" "$cfg/count.log" ||
	! grep -Fxq 'tmpcleaner: would remove 2 files and 0 directories (about 10 bytes)' "$cfg/count.log" ||
	! grep -Fxq "tmpcleaner:   2 (10 bytes) under $dir" "$cfg/count.log"; then
	echo 'FAIL: overlapping alias dry-run must count each file and its bytes once while keeping hard links separate'
	fail=1
fi
if ! TMPCLEANER_CONF=$cfg/count.conf sh "$here/tmpcleaner" --print-removable0 \
	"--prefix=$count_root/overlap" "--prefix=$count_root/alias/overlap" \
	3< "$count_held" > "$cfg/count.out" 2> "$cfg/count.log" ||
	! printf '%s\0' "$count_nested/hard" "$count_nested/old" | cmp -s - "$cfg/count.out"; then
	echo 'FAIL: overlapping alias --print-removable0 must export each stable pathname once'
	fail=1
fi
count_files=10 count_dirs=0 count_bytes=11
r_direct_ok=0
if [ "$backend_major" -ge 262 ]; then
	touch "$count_root/r"
	r_probe_status=0
	printf 'r %s/r - - - amM:12h\n' "$count_root" |
		systemd-tmpfiles --clean --dry-run - >/dev/null 2> "$cfg/r-probe.err" || r_probe_status=$?
	if [ "$r_probe_status" -eq 73 ] && grep -Fq 'unsafe path transition' "$cfg/r-probe.err"; then
		rm -f "$count_root/r" "$cfg/r-probe.err"
		echo 'SKIP: r/R age-cleanup count check (unsafe / -> /tmp transition in user namespace)'
	else
		r_direct_ok=1
		rm -f "$cfg/r-probe.err"
		mkdir "$count_root/R"
		touch "$count_root/R/old"
		printf '12' > "$count_root/r"
		printf '345' > "$count_root/R-file"
		old "$count_root/r" "$count_root/R-file" "$count_root/R/old" "$count_root/R"
		printf 'r %s/r - - - amM:12h\nR %s/R - - - amM:12h\nR %s/R-file - - - amM:12h\n' \
			"$count_root" "$count_root" "$count_root" > "$cfg/direct.conf"
		cat "$cfg/direct.conf" >> "$cfg/count.conf"
		for target in "$count_root/r" "$count_root/R-file" "$count_root/R"; do
			if ! check_out=$(TMPCLEANER_CONF=$cfg/direct.conf sh "$here/tmpcleaner" --check "$target") ||
				[ "$check_out" != "would be removed: $target" ]; then
				echo "FAIL: --check must report the direct removal of $target"
				fail=1
			fi
		done
		set -- "$count_root/R" "$count_root/R-file" "$count_root/R/old" "$count_root/r"
		printf '%s\0' "$@" > "$cfg/direct.paths"
		if ! TMPCLEANER_CONF=$cfg/direct.conf sh "$here/tmpcleaner" --check0 < "$cfg/direct.paths" > "$cfg/direct.out" ||
			! printf 'removed\0%s\0' "$@" | cmp -s - "$cfg/direct.out"; then
			echo 'FAIL: --check0 must report each direct target and its removed descendants'
			fail=1
		fi
		# Repeat two target messages as overlapping rules could do.
		direct_repeat=$(printf 'Would remove file "%s".\nWould remove directory "%s".' "$count_root/R-file" "$count_root/R")
		if ! CLEAN_SHIM_STDERR=$direct_repeat TMPCLEANER_CONF=$cfg/direct.conf sh "$here/tmpcleaner" --print-removable0 \
			> "$cfg/direct.out" 2> "$cfg/direct.err" || ! cmp -s "$cfg/direct.paths" "$cfg/direct.out"; then
			echo 'FAIL: --print-removable0 must export each direct target and its removed descendants once'
			fail=1
		fi
		if ! CLEAN_SHIM_STDERR=$direct_repeat TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/direct.conf \
			sh "$here/tmpcleaner" --dry-run > /dev/null 2> "$cfg/direct.err" ||
			! grep -Fxq 'tmpcleaner: would remove 3 files and 1 directories (about 5 bytes)' "$cfg/direct.err" ||
			! grep -Fxq "tmpcleaner:   4 (5 bytes) under $dir" "$cfg/direct.err"; then
			echo 'FAIL: --dry-run must count direct removals and their bytes once'
			fail=1
		fi
		status=0
		suggest_out=$(TMPCLEANER_CONF=$cfg/direct.conf sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/direct.err") || status=$?
		if [ "$status" -ne 0 ] ||
			[ "$suggest_out" != "$(printf '# 1 entries would be removed under %s\nx "%s"' "$count_root/R/old" "$count_root/R/old")" ] ||
			! grep -Fq "Edit its cleanup rule (r $count_root/r - - - amM:12h)" "$cfg/direct.err" ||
			! grep -Fq "Edit its cleanup rule (R $count_root/R-file - - - amM:12h)" "$cfg/direct.err" ||
			! grep -Fq "Edit its cleanup rule (R $count_root/R - - - amM:12h)" "$cfg/direct.err"; then
			echo 'FAIL: suggestions must name the direct removal rules to edit and protect the removable child'
			fail=1
		fi
		rm -f "$cfg/direct.conf" "$cfg/direct.err" "$cfg/direct.paths" "$cfg/direct.out"
		printf 'tmpcleaner: removed: %s\n' "$count_root/r" "$count_root/R-file" "$count_root/R/old" >> "$cfg/count.expected"
		printf 'tmpcleaner: removed directory: %s\n' "$count_root/R" >> "$cfg/count.expected"
		count_files=$((count_files + 3)) count_dirs=1 count_bytes=$((count_bytes + 5))
	fi
fi
printf 'tmpcleaner: %s files and %s directories disappeared during the run\n' "$count_files" "$count_dirs" >> "$cfg/count.expected"
status=0
TMPDIR=$count_root/d- TMPCLEANER_CONF=$cfg/count.conf TMPCLEANER_LIST=1 TMPCLEANER_METRICS=$cfg/count.prom \
	CLEAN_SHIM_POST_UNLINK=$count_root/link sh "$here/tmpcleaner" 3< "$count_held" > "$cfg/count.out" 2> "$cfg/count.log" || status=$?
LC_ALL=C sort "$cfg/count.expected" > "$cfg/count.expected-sorted"
LC_ALL=C sort "$cfg/count.log" > "$cfg/count.actual-sorted"
if [ "$status" -ne 0 ] || [ -s "$cfg/count.out" ] ||
	! cmp -s "$cfg/count.expected-sorted" "$cfg/count.actual-sorted" ||
	! grep -Fxq "tmpcleaner_removed_files $count_files" "$cfg/count.prom" ||
	! grep -Fxq "tmpcleaner_removed_directories $count_dirs" "$cfg/count.prom" ||
	! grep -Fxq "tmpcleaner_removed_bytes $count_bytes" "$cfg/count.prom" ||
	[ ! -f "$count_held" ] || [ ! -e "$count_root/d!/old" ] || [ ! -e "$count_root/e/kept" ]; then
	echo 'FAIL: overlapping cleanup roots must keep the held child and report exact deduplicated removals'
	fail=1
fi
while IFS= read -r count_line; do
	case "$count_line" in
		'tmpcleaner: removed: '*) count_path=${count_line#'tmpcleaner: removed: '} ;;
		'tmpcleaner: removed directory: '*) count_path=${count_line#'tmpcleaner: removed directory: '} ;;
		*) continue ;;
	esac
	[ ! -e "$count_path" ] || { echo "FAIL: counted fixture still exists: $count_path"; fail=1; }
done < "$cfg/count.expected"
rm -rf "$count_root" "$cfg/count-source"
# Overlapping aliases count files, leaf symlinks, directories and bytes once while
# keeping distinct hard-link names separate, and a redirected parent symlink between
# walks must never publish surviving files as removed.
alias_root=$(mktemp -d "$dir/alias-acct.XXXXXX")
mkdir -p "$alias_root/real/sub/empty" "$alias_root/real/sub/blocked"
printf '12345' > "$alias_root/real/sub/old"
ln "$alias_root/real/sub/old" "$alias_root/real/sub/hard"
ln -s old "$alias_root/real/sub/leaf"
printf 'kept' > "$alias_root/real/sub/blocked/fresh"
old "$alias_root/real/sub/old" "$alias_root/real/sub/empty" "$alias_root/real/sub/blocked"
touch -h -d '13 hours ago' "$alias_root/real/sub/leaf"
ln -s "$alias_root/real" "$alias_root/alias-a"
ln -s "$alias_root/real" "$alias_root/alias-b"
printf 'd %s/alias-a/sub - - - amM:12h\nd %s/alias-b/sub - - - amM:12h\n' \
	"$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
if ! TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq "Would remove \"$alias_root/alias-a/sub/old\"" "$cfg/alias-acct.err" ||
	! grep -Fxq "Would remove \"$alias_root/alias-b/sub/old\"" "$cfg/alias-acct.err" ||
	! grep -Fxq 'tmpcleaner: would remove 3 files and 1 directories (about 13 bytes)' "$cfg/alias-acct.err" ||
	! grep -Fxq "tmpcleaner:   4 (13 bytes) under $dir" "$cfg/alias-acct.err"; then
	echo 'FAIL: dual overlapping aliases must count hard links, leaf symlinks, directories and bytes once in --dry-run'
	fail=1
fi
if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --print-removable0 \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" ||
	! printf '%s\0' "$alias_root/real/sub/empty" "$alias_root/real/sub/hard" \
		"$alias_root/real/sub/leaf" "$alias_root/real/sub/old" | cmp -s - "$cfg/alias-acct.out"; then
	echo 'FAIL: dual overlapping aliases must export stable pathnames once in --print-removable0'
	fail=1
fi
alias_suggest_expected=$(printf '# 1 entries (5 bytes) would be removed under %s\nx "%s"\nx "%s"\n# 1 entries (5 bytes) would be removed under %s\nx "%s"\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\nx "%s"\n# 1 entries (0 bytes) would be removed under %s\nx "%s"\nx "%s"\n' \
	"$alias_root/real/sub/hard" "$alias_root/alias-a/sub/hard" "$alias_root/alias-b/sub/hard" \
	"$alias_root/real/sub/old" "$alias_root/alias-a/sub/old" "$alias_root/alias-b/sub/old" \
	"$alias_root/real/sub/leaf" "$alias_root/alias-a/sub/leaf" "$alias_root/alias-b/sub/leaf" \
	"$alias_root/real/sub/empty" "$alias_root/alias-a/sub/empty" "$alias_root/alias-b/sub/empty")
status=0
alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$alias_suggest_expected" ]; then
	echo 'FAIL: dual overlapping aliases must deduplicate counts and bytes and emit lexical rules in --suggest-exclusions'
	fail=1
fi
printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
	grep -Fq 'Would remove "' "$cfg/alias-acct.err" || grep -Fq '/empty"' "$cfg/alias-acct.err"; then
	echo 'FAIL: applying dual-alias suggestions must prevent removals on the next --dry-run'
	fail=1
fi
printf 'd %s/alias-a/sub - - - mM:12h\nd %s/alias-b/sub - - - mM:12h\n%s\n' \
	"$alias_root" "$alias_root" "$alias_suggest_out" > "$cfg/alias-acct.conf"
if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
	grep -Fq 'Would remove "' "$cfg/alias-acct.err" || grep -Fq '/empty"' "$cfg/alias-acct.err" ||
	! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: 0 files and 0 directories disappeared during the run' "$cfg/alias-acct.err" ||
	[ ! -f "$alias_root/real/sub/old" ] || [ ! -f "$alias_root/real/sub/hard" ] ||
	[ ! -L "$alias_root/real/sub/leaf" ] || [ ! -d "$alias_root/real/sub/empty" ] ||
	[ ! -f "$alias_root/real/sub/blocked/fresh" ]; then
	echo 'FAIL: applying dual-alias suggestions must keep every entry on mM --dry-run and real cleanup'
	fail=1
fi
printf 'd %s/alias-a/sub - - - mM:12h\n' "$alias_root" > "$cfg/alias-acct.conf"
alias_single_expected=$(printf '# 1 entries (5 bytes) would be removed under %s\nx "%s"\n# 1 entries (5 bytes) would be removed under %s\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\n# 1 entries (0 bytes) would be removed under %s\nx "%s"\n' \
	"$alias_root/alias-a/sub/hard" "$alias_root/alias-a/sub/hard" \
	"$alias_root/alias-a/sub/old" "$alias_root/alias-a/sub/old" \
	"$alias_root/alias-a/sub/leaf" "$alias_root/alias-a/sub/leaf" \
	"$alias_root/alias-a/sub/empty" "$alias_root/alias-a/sub/empty")
status=0
alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$alias_single_expected" ]; then
	echo 'FAIL: single-alias d rule must emit lexical exclusion paths in --suggest-exclusions'
	fail=1
fi
printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
	grep -Fq 'Would remove "' "$cfg/alias-acct.err" || grep -Fq '/empty"' "$cfg/alias-acct.err" ||
	! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: 0 files and 0 directories disappeared during the run' "$cfg/alias-acct.err" ||
	[ ! -f "$alias_root/real/sub/old" ] || [ ! -f "$alias_root/real/sub/hard" ] ||
	[ ! -L "$alias_root/real/sub/leaf" ] || [ ! -d "$alias_root/real/sub/empty" ]; then
	echo 'FAIL: applying single-alias d suggestions must prevent removals on --dry-run and real cleanup'
	fail=1
fi
mkdir -p "$alias_root/real/job-1/logs"
printf 'abc' > "$alias_root/real/job-1/logs/old"
old "$alias_root/real/job-1/logs/old" "$alias_root/real/job-1/logs"
printf 'X %s/alias-a/job-* - - - mM:12h\n' "$alias_root" > "$cfg/alias-acct.conf"
alias_x_expected=$(printf '# 2 entries (3 bytes) would be removed under %s\nx "%s"\n' \
	"$alias_root/alias-a/job-1/logs" "$alias_root/alias-a/job-1/logs")
status=0
alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$alias_x_expected" ]; then
	echo 'FAIL: single-alias X glob rule must emit lexical exclusion paths in --suggest-exclusions'
	fail=1
fi
printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
	grep -q '^Would remove' "$cfg/alias-acct.err" ||
	! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: 0 files and 0 directories disappeared during the run' "$cfg/alias-acct.err" ||
	[ ! -f "$alias_root/real/job-1/logs/old" ]; then
	echo 'FAIL: applying single-alias X glob suggestions must prevent removals on --dry-run and real cleanup'
	fail=1
fi
mkdir -p "$alias_root/real/nest/sub/deep"
printf '1234' > "$alias_root/real/nest/sub/deep/old"
old "$alias_root/real/nest/sub/deep/old" "$alias_root/real/nest/sub/deep"
printf 'd %s/real/nest - - - mM:12h\nd %s/alias-a/nest/sub - - - mM:12h\n' \
	"$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
alias_nest_expected=$(printf '# 2 entries (4 bytes) would be removed under %s\nx "%s"\nx "%s"\n' \
	"$alias_root/real/nest/sub/deep" "$alias_root/alias-a/nest/sub/deep" "$alias_root/real/nest/sub/deep")
status=0
alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$alias_nest_expected" ]; then
	echo 'FAIL: overlapping nested aliased roots must deduplicate counts and emit both lexical rules'
	fail=1
fi
printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
	grep -q '^Would remove' "$cfg/alias-acct.err" ||
	! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
	> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
	! grep -Fxq 'tmpcleaner: 0 files and 0 directories disappeared during the run' "$cfg/alias-acct.err" ||
	[ ! -f "$alias_root/real/nest/sub/deep/old" ]; then
	echo 'FAIL: applying overlapping nested aliased suggestions must prevent removals on --dry-run and real cleanup'
	fail=1
fi
# Two overlong aliases in one group that shorten to the same ancestor must emit
# one x rule per group, warn once for that ancestor, and skip the old spill files.
alias_overlong_part=$(printf '%0200d' 0 | tr 0 ']')
alias_overlong_base=$alias_root/overlong
alias_overlong_level=0
while [ "$alias_overlong_level" -lt 11 ]; do
	alias_overlong_base=$alias_overlong_base/$alias_overlong_part
	alias_overlong_level=$((alias_overlong_level + 1))
done
alias_overlong_ancestor="$alias_overlong_base/pct%tab${tab}end"
alias_overlong_conf_ancestor="$alias_overlong_base/pct%%tab${tab}end"
mkdir -p "$alias_overlong_ancestor/real/sub"
printf '12' > "$alias_overlong_ancestor/real/sub/a"
printf '345' > "$alias_overlong_ancestor/real/sub/b"
old "$alias_overlong_ancestor/real/sub/a" "$alias_overlong_ancestor/real/sub/b"
ln -s "$alias_overlong_ancestor/real" "$alias_overlong_ancestor/alias-a*"
ln -s "$alias_overlong_ancestor/real" "$alias_overlong_ancestor/alias-b*"
printf 'd "%s/alias-a*/sub" - - - amM:12h\nd "%s/alias-b*/sub" - - - amM:12h\n' \
	"$alias_overlong_conf_ancestor" "$alias_overlong_conf_ancestor" > "$cfg/alias-acct.conf"
alias_overlong_preview=$(printf '<6>Would remove "%s/alias-a*/sub/a"\n<6>Would remove "%s/alias-b*/sub/a"\n<6>Would remove "%s/alias-a*/sub/b"\n<6>Would remove "%s/alias-b*/sub/b"\n' \
	"$alias_overlong_ancestor" "$alias_overlong_ancestor" "$alias_overlong_ancestor" "$alias_overlong_ancestor")
alias_overlong_rule='x "'"$alias_overlong_base"'/pct%%tab\x09end"'
alias_overlong_shown="$alias_overlong_base/pct%tab?end"
alias_overlong_expected=$(printf '# 1 entries (3 bytes) would be removed under %s\n%s\n# 1 entries (2 bytes) would be removed under %s\n%s\n' \
	"$alias_overlong_shown/real/sub/b" "$alias_overlong_rule" \
	"$alias_overlong_shown/real/sub/a" "$alias_overlong_rule")
alias_overlong_warn="tmpcleaner: exclusion exceeds the tmpfiles path limit, using ancestor $alias_overlong_shown"
status=0
alias_suggest_out=$(MKTEMP_SHIM_FAIL=no-suggest-spill CLEAN_SHIM_STDERR=$alias_overlong_preview CLEAN_SHIM_STATUS=0 \
	TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$alias_overlong_expected" ] ||
	[ "$(cat "$cfg/alias-acct.err")" != "$alias_overlong_warn" ]; then
	echo 'FAIL: overlong aliased suggestions must deduplicate per group, warn once, and format without spill files'
	fail=1
fi
rm -rf "$alias_root/overlong"
# A refused aliased d root must not split entries cleaned by an active parent rule.
mkdir -p "$alias_root/real/refused-d/sub"
printf '12' > "$alias_root/real/refused-d/sub/old1"
printf '345' > "$alias_root/real/refused-d/sub/old2"
old "$alias_root/real/refused-d/sub/old1" "$alias_root/real/refused-d/sub/old2" \
	"$alias_root/real/refused-d/sub" "$alias_root/real/refused-d"
printf 'd %s/real/refused-d - - - mM:12h\nd %s/alias-a/refused-d/sub - - - mM:12h\n' \
	"$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
refused_d_preview=$(printf '<28>Detected unsafe path transition %s/alias-a (owned by testuser) -> / (owned by root) during canonicalization of %s/alias-a/refused-d/sub.\n<30>Would remove "%s/real/refused-d/sub/old1"\n<30>Would remove "%s/real/refused-d/sub/old2"\n<30>Would remove directory "%s/real/refused-d/sub"\n' \
	"$alias_root" "${alias_root#/}" "$alias_root" "$alias_root" "$alias_root")
refused_d_expected=$(printf '# 3 entries (5 bytes) would be removed under %s\nx "%s"\n' \
	"$alias_root/real/refused-d/sub" "$alias_root/real/refused-d/sub")
status=0
alias_suggest_out=$(CLEAN_SHIM_STDERR=$refused_d_preview CLEAN_SHIM_STATUS=73 \
	TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
	sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$refused_d_expected" ]; then
	echo 'FAIL: --suggest-exclusions must not group entries under a refused aliased d root'
	fail=1
fi
if [ "$backend_major" -ge 262 ]; then
	# Direct aged r/R rules suppress ineffective x suggestions for every spelling
	# of the same stable target while keeping valid exclusions for R directory children,
	# but only when systemd-tmpfiles actually applies the r/R rule rather than refusing it.
	mkdir -p "$alias_root/real/direct/R-dir" "$alias_root/real/direct-multi"
	ln -s real "$alias_root/alias-direct-a"
	ln -s real "$alias_root/alias-direct-b"
	printf '12' > "$alias_root/real/direct/r-file"
	printf '345' > "$alias_root/real/direct/R-file"
	printf '6789' > "$alias_root/real/direct/R-dir/old"
	printf 'abc' > "$alias_root/real/direct/kept-by-x"
	printf 'z' > "$alias_root/real/direct-multi/target"
	printf 'ok' > "$alias_root/real/direct-multi/kept"
	old "$alias_root/real/direct/r-file" "$alias_root/real/direct/R-file" \
		"$alias_root/real/direct/R-dir/old" "$alias_root/real/direct/R-dir" \
		"$alias_root/real/direct/kept-by-x" "$alias_root/real/direct" \
		"$alias_root/real/direct-multi/target" "$alias_root/real/direct-multi/kept" \
		"$alias_root/real/direct-multi"
	for direct_alias_case in d-real-r-alias d-alias-r-real; do
		if [ "$direct_alias_case" = d-real-r-alias ]; then
			d_base=$alias_root/real/direct
			r_base=$alias_root/alias-direct-a/direct
		else
			d_base=$alias_root/alias-direct-a/direct
			r_base=$alias_root/real/direct
		fi
		printf 'd %s - - - mM:12h\nr %s/r-file - - - mM:12h\nR %s/R-file - - - mM:12h\nR %s/R-dir - - - mM:12h\n' \
			"$d_base" "$r_base" "$r_base" "$r_base" > "$cfg/alias-acct.conf"
		if [ "$r_direct_ok" = 1 ]; then
			direct_alias_expected=$(printf '# 1 entries (4 bytes) would be removed under %s\nx "%s"\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\n' \
				"$alias_root/real/direct/R-dir/old" "$alias_root/alias-direct-a/direct/R-dir/old" "$alias_root/real/direct/R-dir/old" \
				"$d_base/kept-by-x" "$d_base/kept-by-x")
		else
			direct_alias_expected=$(printf '# 2 entries (4 bytes) would be removed under %s\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\n# 1 entries (2 bytes) would be removed under %s\nx "%s"\n' \
				"$d_base/R-dir" "$d_base/R-dir" \
				"$d_base/R-file" "$d_base/R-file" \
				"$d_base/kept-by-x" "$d_base/kept-by-x" \
				"$d_base/r-file" "$d_base/r-file")
		fi
		status=0
		alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
			sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
		if [ "$r_direct_ok" = 1 ]; then
			if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$direct_alias_expected" ] ||
				[ "$(wc -l < "$cfg/alias-acct.err")" -ne 3 ] ||
				! grep -Fxq "tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (r $r_base/r-file - - - mM:12h)." "$cfg/alias-acct.err" ||
				! grep -Fxq "tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (R $r_base/R-file - - - mM:12h)." "$cfg/alias-acct.err" ||
				! grep -Fxq "tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (R $r_base/R-dir - - - mM:12h)." "$cfg/alias-acct.err"; then
				echo "FAIL: --suggest-exclusions must suppress ineffective x rules for aliased direct r/R targets ($direct_alias_case)"
				fail=1
			fi
			printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
			if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
				> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
				! grep -Fxq 'tmpcleaner: would remove 2 files and 0 directories (about 5 bytes)' "$cfg/alias-acct.err" ||
				grep -Fq '/R-dir/old"' "$cfg/alias-acct.err" || grep -Fq '/kept-by-x"' "$cfg/alias-acct.err"; then
				echo "FAIL: applying suggested exclusions alongside aliased r/R rules must keep R children and sibling entries ($direct_alias_case)"
				fail=1
			fi
		else
			if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$direct_alias_expected" ]; then
				echo "FAIL: --suggest-exclusions must suggest x rules without warnings when r/R rules are refused ($direct_alias_case)"
				fail=1
			fi
			printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
			status=0
			TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
				> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
			if [ "$status" -ne 73 ] || [ -s "$cfg/alias-acct.out" ] ||
				! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
				grep -q '^Would remove' "$cfg/alias-acct.err"; then
				echo "FAIL: applying suggested exclusions for refused r/R rules must keep every entry on --dry-run ($direct_alias_case)"
				fail=1
			fi
		fi
	done
	# Multiple direct r/R rules targeting the same stable path through different aliases
	# must suppress x suggestions and warn for each active rule in deterministic order.
	printf 'd %s/real/direct-multi - - - mM:12h\nr %s/alias-direct-b/direct-multi/target - - - mM:12h\nR %s/alias-direct-a/direct-multi/target - - - mM:12h\n' \
		"$alias_root" "$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
	if [ "$r_direct_ok" = 1 ]; then
		direct_multi_expected=$(printf '# 1 entries would be removed under %s\nx "%s"\n' \
			"$alias_root/real/direct-multi/kept" "$alias_root/real/direct-multi/kept")
		direct_multi_err_expected=$(printf '%s\n%s' \
			"tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (R $alias_root/alias-direct-a/direct-multi/target - - - mM:12h)." \
			"tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (r $alias_root/alias-direct-b/direct-multi/target - - - mM:12h).")
	else
		direct_multi_expected=$(printf '# 1 entries would be removed under %s\nx "%s"\n# 1 entries would be removed under %s\nx "%s"\n' \
			"$alias_root/real/direct-multi/kept" "$alias_root/real/direct-multi/kept" \
			"$alias_root/real/direct-multi/target" "$alias_root/real/direct-multi/target")
		direct_multi_err_expected=
	fi
	status=0
	alias_suggest_out=$(TMPCLEANER_CONF=$cfg/alias-acct.conf \
		sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$direct_multi_expected" ] ||
		[ "$(cat "$cfg/alias-acct.err")" != "$direct_multi_err_expected" ]; then
		echo 'FAIL: multiple aliased direct r/R rules for one target must warn only for active rules in deterministic order'
		fail=1
	fi
	if [ "$r_direct_ok" = 0 ]; then
		printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
		status=0
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
			> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
		if [ "$status" -ne 73 ] || [ -s "$cfg/alias-acct.out" ] ||
			! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
			grep -q '^Would remove' "$cfg/alias-acct.err"; then
			echo 'FAIL: applying suggested exclusions when all aliased r/R rules are refused must keep every entry on --dry-run'
			fail=1
		fi
	fi
	# An absolute user-owned alias whose r/R rules systemd-tmpfiles refuses must emit
	# ordinary x suggestions under the d spelling and no "x rule cannot protect" warning.
	printf 'd %s/real/direct - - - mM:12h\nr %s/alias-a/direct/r-file - - - mM:12h\nR %s/alias-a/direct/R-file - - - mM:12h\nR %s/alias-a/direct/R-dir - - - mM:12h\n' \
		"$alias_root" "$alias_root" "$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
	direct_refused_expected=$(printf '# 2 entries (4 bytes) would be removed under %s\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\n# 1 entries (3 bytes) would be removed under %s\nx "%s"\n# 1 entries (2 bytes) would be removed under %s\nx "%s"\n' \
		"$alias_root/real/direct/R-dir" "$alias_root/real/direct/R-dir" \
		"$alias_root/real/direct/R-file" "$alias_root/real/direct/R-file" \
		"$alias_root/real/direct/kept-by-x" "$alias_root/real/direct/kept-by-x" \
		"$alias_root/real/direct/r-file" "$alias_root/real/direct/r-file")
	r_abs_refused=0
	r_abs_probe_status=0
	printf 'r %s/alias-a/direct/r-file - - - mM:12h\n' "$alias_root" |
		systemd-tmpfiles --clean --dry-run - >/dev/null 2> "$cfg/alias-acct.probe" || r_abs_probe_status=$?
	if [ "$r_abs_probe_status" -eq 73 ] && grep -Fq 'unsafe path transition' "$cfg/alias-acct.probe"; then
		r_abs_refused=1
	fi
	rm -f "$cfg/alias-acct.probe"
	if [ "$r_abs_refused" = 1 ]; then
		status=0
		alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
			sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
		if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$direct_refused_expected" ]; then
			echo 'FAIL: --suggest-exclusions must suggest x rules without warnings when an absolute alias r/R rule is refused'
			fail=1
		fi
		printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
		status=0
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
			> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
		if [ "$status" -ne 73 ] || [ -s "$cfg/alias-acct.out" ] ||
			! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
			grep -q '^Would remove' "$cfg/alias-acct.err"; then
			echo 'FAIL: applying suggested exclusions for a refused absolute alias r/R rule must keep every entry on --dry-run'
			fail=1
		fi
		if [ "$r_direct_ok" = 1 ]; then
			printf 'd %s/real/direct-multi - - - mM:12h\nr %s/alias-direct-b/direct-multi/target - - - mM:12h\nR %s/alias-a/direct-multi/target - - - mM:12h\n' \
				"$alias_root" "$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
			status=0
			alias_suggest_out=$(TMPCLEANER_CONF=$cfg/alias-acct.conf \
				sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
			if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$(printf '# 1 entries would be removed under %s\nx "%s"\n' \
				"$alias_root/real/direct-multi/kept" "$alias_root/real/direct-multi/kept")" ] ||
				[ "$(cat "$cfg/alias-acct.err")" != "tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (r $alias_root/alias-direct-b/direct-multi/target - - - mM:12h)." ]; then
				echo 'FAIL: mixed active and refused aliased r/R rules must warn only for the active rule'
				fail=1
			fi
		fi
	fi
	# Exercise refused, mixed active/refused, and forged info-priority unsafe-transition
	# preview lines deterministically regardless of host / ownership.
	printf 'd %s/real/direct - - - mM:12h\nr %s/alias-a/direct/r-file - - - mM:12h\nR %s/alias-a/direct/R-file - - - mM:12h\nR %s/alias-a/direct/R-dir - - - mM:12h\n' \
		"$alias_root" "$alias_root" "$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
	direct_refused_preview=$(printf '<28>Detected unsafe path transition %s/alias-a (owned by testuser) -> / (owned by root) during canonicalization of %s/alias-a/direct.\n<30>Would remove "%s/real/direct/R-dir/old"\n<30>Would remove directory "%s/real/direct/R-dir"\n<30>Would remove "%s/real/direct/R-file"\n<30>Would remove "%s/real/direct/kept-by-x"\n<30>Would remove "%s/real/direct/r-file"\n' \
		"$alias_root" "${alias_root#/}" "$alias_root" "$alias_root" "$alias_root" "$alias_root" "$alias_root")
	status=0
	alias_suggest_out=$(CLEAN_SHIM_STDERR=$direct_refused_preview CLEAN_SHIM_STATUS=73 \
		TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
		sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.err" ] || [ "$alias_suggest_out" != "$direct_refused_expected" ]; then
		echo 'FAIL: --suggest-exclusions must ignore refused r/R roots reported by unsafe path transition diagnostics'
		fail=1
	fi
	printf 'd %s/real/direct-multi - - - mM:12h\nr %s/alias-direct-b/direct-multi/target - - - mM:12h\nR %s/alias-a/direct-multi/target - - - mM:12h\n' \
		"$alias_root" "$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
	direct_mixed_preview=$(printf '<28>Detected unsafe path transition %s/alias-a (owned by testuser) -> / (owned by root) during canonicalization of %s/alias-a/direct-multi.\n<28>Detected unsafe path transition %s/alias-direct-b (owned by testuser) -> / (owned by root) during canonicalization of %s/alias-direct-b/direct-multi-sibling.\n<30>Would remove "%s/alias-direct-b/direct-multi/target".\n<30>Would remove "%s/real/direct-multi/kept"\n<30>Would remove "%s/real/direct-multi/target"\n' \
		"$alias_root" "${alias_root#/}" "$alias_root" "${alias_root#/}" "$alias_root" "$alias_root" "$alias_root")
	status=0
	alias_suggest_out=$(CLEAN_SHIM_STDERR=$direct_mixed_preview CLEAN_SHIM_STATUS=73 \
		TMPCLEANER_CONF=$cfg/alias-acct.conf \
		sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$(printf '# 1 entries would be removed under %s\nx "%s"\n' \
		"$alias_root/real/direct-multi/kept" "$alias_root/real/direct-multi/kept")" ] ||
		[ "$(cat "$cfg/alias-acct.err")" != "tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (r $alias_root/alias-direct-b/direct-multi/target - - - mM:12h)." ]; then
		echo 'FAIL: unsafe path transition diagnostics must suppress warnings only for matching refused roots'
		fail=1
	fi
	printf 'd %s/real/direct-multi - - - mM:12h\nr %s/alias-direct-b/direct-multi/target - - - mM:12h\n' \
		"$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
	direct_forged_preview=$(printf '<30>Detected unsafe path transition %s/alias-direct-b (owned by testuser) -> / (owned by root) during canonicalization of %s/alias-direct-b/direct-multi.\n<30>Would remove "%s/alias-direct-b/direct-multi/target".\n<30>Would remove "%s/real/direct-multi/kept"\n<30>Would remove "%s/real/direct-multi/target"\n' \
		"$alias_root" "${alias_root#/}" "$alias_root" "$alias_root" "$alias_root")
	status=0
	alias_suggest_out=$(CLEAN_SHIM_STDERR=$direct_forged_preview CLEAN_SHIM_STATUS=0 \
		TMPCLEANER_CONF=$cfg/alias-acct.conf \
		sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$(printf '# 1 entries would be removed under %s\nx "%s"\n' \
		"$alias_root/real/direct-multi/kept" "$alias_root/real/direct-multi/kept")" ] ||
		[ "$(cat "$cfg/alias-acct.err")" != "tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (r $alias_root/alias-direct-b/direct-multi/target - - - mM:12h)." ]; then
		echo 'FAIL: info-priority preview lines must never suppress direct r/R warnings'
		fail=1
	fi
	# An active aliased lowercase r directory rule removes only an empty target
	# itself; it does not clean children, so children still group under the active
	# parent rule while the directory target keeps its direct-rule warning.
	mkdir -p "$alias_root/real/direct-r/dir"
	printf '12' > "$alias_root/real/direct-r/dir/old1"
	printf '345' > "$alias_root/real/direct-r/dir/old2"
	old "$alias_root/real/direct-r/dir/old1" "$alias_root/real/direct-r/dir/old2" \
		"$alias_root/real/direct-r/dir" "$alias_root/real/direct-r"
	printf 'd %s/real/direct-r - - - mM:12h\nr %s/alias-direct-a/direct-r/dir - - - mM:12h\n' \
		"$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
	direct_r_expected=$(printf '# 2 entries (5 bytes) would be removed under %s\nx "%s"\n' \
		"$alias_root/real/direct-r/dir" "$alias_root/real/direct-r/dir")
	direct_r_err_expected="tmpcleaner: an x rule cannot protect this entry. Edit its cleanup rule (r $alias_root/alias-direct-a/direct-r/dir - - - mM:12h)."
	direct_r_preview=$(printf '<30>Would remove "%s/real/direct-r/dir/old1"\n<30>Would remove "%s/real/direct-r/dir/old2"\n<30>Would remove directory "%s/real/direct-r/dir"\n' \
		"$alias_root" "$alias_root" "$alias_root")
	status=0
	alias_suggest_out=$(CLEAN_SHIM_STDERR=$direct_r_preview CLEAN_SHIM_STATUS=0 \
		TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
		sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
	if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$direct_r_expected" ] ||
		[ "$(cat "$cfg/alias-acct.err")" != "$direct_r_err_expected" ]; then
		echo 'FAIL: --suggest-exclusions must not split children under an active aliased lowercase r directory rule (preview)'
		fail=1
	fi
	if [ "$r_direct_ok" = 1 ]; then
		status=0
		alias_suggest_out=$(TMPCLEANER_TOP=bytes TMPCLEANER_CONF=$cfg/alias-acct.conf \
			sh "$here/tmpcleaner" --suggest-exclusions 2> "$cfg/alias-acct.err") || status=$?
		if [ "$status" -ne 0 ] || [ "$alias_suggest_out" != "$direct_r_expected" ] ||
			[ "$(cat "$cfg/alias-acct.err")" != "$direct_r_err_expected" ]; then
			echo 'FAIL: --suggest-exclusions must not split children under an active aliased lowercase r directory rule'
			fail=1
		fi
		printf '%s\n' "$alias_suggest_out" >> "$cfg/alias-acct.conf"
		if ! TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" --dry-run \
			> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || [ -s "$cfg/alias-acct.out" ] ||
			! grep -Fxq 'tmpcleaner: would remove 0 files and 0 directories (about 0 bytes)' "$cfg/alias-acct.err" ||
			grep -q '^Would remove' "$cfg/alias-acct.err"; then
			echo 'FAIL: applying suggested exclusions alongside an active aliased lowercase r directory rule must keep its children on --dry-run'
			fail=1
		fi
	fi
fi
mkdir -p "$alias_root/dir-a/nested/sub" "$alias_root/dir-b/nested/sub" "$alias_root/dir-empty"
printf 'surviving' > "$alias_root/dir-a/nested/sub/keep"
printf 'd %s/parent-alias/nested/sub - - - amM:12h\n' "$alias_root" > "$cfg/alias-acct.conf"
for redirect_case in to-b:0 to-b:42 to-empty:0 to-dangling:0 unlink:0; do
	redirect_kind=${redirect_case%:*} backend_status=${redirect_case#*:}
	expected_failure=null
	[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
	case "$redirect_kind" in
		to-b) redirect_target=$alias_root/dir-b ;;
		to-empty) redirect_target=$alias_root/dir-empty ;;
		to-dangling) redirect_target=$alias_root/missing-target ;;
		unlink) redirect_target='' ;;
	esac
	ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
	: > "$cfg/summary.prom"
	status=0
	FIND_SHIM_ROOT="$dir" CLEAN_SHIM_POST_STATUS=$backend_status CLEAN_SHIM_POST_REDIRECT_LINK=$alias_root/parent-alias \
		CLEAN_SHIM_POST_REDIRECT_TARGET=$redirect_target \
		TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
		> "$cfg/alias-acct.out" 2> "$cfg/summary.err" || status=$?
	if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/alias-acct.out" ] ||
		[ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
		! grep -Fq 'tmpcleaner: removal counts unavailable: a cleanup root parent changed between snapshots' "$cfg/summary.err" ||
		! summary_ok "$backend_status" "$expected_failure" 0 0 0 false ||
		! summary_metrics_ok 0 0 0 0; then
		echo "FAIL: redirecting a parent symlink ($redirect_kind, status $backend_status) must withhold removals without reporting surviving files"
		fail=1
	fi
	ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
	status=0
	CLEAN_SHIM_POST_STATUS=$backend_status CLEAN_SHIM_POST_REDIRECT_LINK=$alias_root/parent-alias \
		CLEAN_SHIM_POST_REDIRECT_TARGET=$redirect_target \
		TMPCLEANER_LIST=1 TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
		> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
	if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/alias-acct.out" ] ||
		[ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
		grep -Eq '^tmpcleaner: (removed|  [0-9]+ |[0-9]+ files and )' "$cfg/alias-acct.err" ||
		! grep -Fq 'tmpcleaner: removal counts unavailable: a cleanup root parent changed between snapshots' "$cfg/alias-acct.err"; then
		echo "FAIL: redirecting a parent symlink ($redirect_kind, status $backend_status) must not publish prose disappearance records"
		fail=1
	fi
done
for redirect_mode in --print-removable0 --suggest-exclusions; do
	ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
	status=0
	CLEAN_SHIM_POST_REDIRECT_LINK=$alias_root/parent-alias CLEAN_SHIM_POST_REDIRECT_TARGET=$alias_root/dir-b \
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" "$redirect_mode" \
		> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/alias-acct.out" ] ||
		! grep -Fq 'snapshot parent changed during the preview' "$cfg/alias-acct.err"; then
		echo "FAIL: redirecting a parent symlink during $redirect_mode must abort without publishing paths"
		fail=1
	fi
done
# Redirecting a parent symlink outside /tmp between snapshots must skip walking
# the outside target (parent_state=outside) and withhold removal counts.
scope_outside=$(outside_tmpdir tmpcleaner-alias-outside)
mkdir -p "$scope_outside/nested/sub"
printf 'untouched\n' > "$scope_outside/nested/sub/sentinel"
for backend_status in 0 42; do
	expected_failure=null
	[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
	ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
	: > "$cfg/summary.prom"
	: > "$cfg/alias-acct.walks"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/alias-acct.walks \
		CLEAN_SHIM_POST_STATUS=$backend_status CLEAN_SHIM_POST_REDIRECT_LINK=$alias_root/parent-alias \
		CLEAN_SHIM_POST_REDIRECT_TARGET=$scope_outside \
		TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
		> "$cfg/alias-acct.out" 2> "$cfg/summary.err" || status=$?
	if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/alias-acct.out" ] ||
		[ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
		[ "$(cat "$scope_outside/nested/sub/sentinel")" != untouched ] ||
		[ "$(cat "$cfg/alias-acct.walks")" != "$(printf '%s\n%s\n%s' "$dir" "$dir" "$alias_root/dir-a/nested/sub")" ] ||
		! grep -Fq 'tmpcleaner: removal counts unavailable: a cleanup root parent changed between snapshots' "$cfg/summary.err" ||
		! grep -Fxq "tmpcleaner_last_exit_status $backend_status" "$cfg/summary.prom" ||
		! summary_ok "$backend_status" "$expected_failure" 0 0 0 false ||
		! summary_metrics_ok 0 0 0 0; then
		echo "FAIL: redirecting a parent symlink outside /tmp (status $backend_status) must skip walking outside and withhold counts"
		fail=1
	fi
	ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
	: > "$cfg/alias-acct.walks"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/alias-acct.walks \
		CLEAN_SHIM_POST_STATUS=$backend_status CLEAN_SHIM_POST_REDIRECT_LINK=$alias_root/parent-alias \
		CLEAN_SHIM_POST_REDIRECT_TARGET=$scope_outside \
		TMPCLEANER_LIST=1 TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
		> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
	if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/alias-acct.out" ] ||
		[ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
		[ "$(cat "$scope_outside/nested/sub/sentinel")" != untouched ] ||
		[ "$(cat "$cfg/alias-acct.walks")" != "$(printf '%s\n%s\n%s' "$dir" "$dir" "$alias_root/dir-a/nested/sub")" ] ||
		grep -Eq '^tmpcleaner: (removed|  [0-9]+ |[0-9]+ files and )' "$cfg/alias-acct.err" ||
		! grep -Fq 'tmpcleaner: removal counts unavailable: a cleanup root parent changed between snapshots' "$cfg/alias-acct.err"; then
		echo "FAIL: redirecting a parent symlink outside /tmp (status $backend_status) must not walk outside or publish prose records"
		fail=1
	fi
done
for redirect_mode in --print-removable0 --suggest-exclusions; do
	ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
	: > "$cfg/alias-acct.walks"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir FIND_SHIM_CHECK_LOG=$cfg/alias-acct.walks \
		CLEAN_SHIM_POST_REDIRECT_LINK=$alias_root/parent-alias CLEAN_SHIM_POST_REDIRECT_TARGET=$scope_outside \
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" "$redirect_mode" \
		> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
	expected_outside_err='snapshot parent changed during the preview'
	[ "$redirect_mode" != --print-removable0 ] || expected_outside_err='snapshot after the preview is incomplete'
	if [ "$status" -ne 1 ] || [ -s "$cfg/alias-acct.out" ] ||
		[ "$(cat "$scope_outside/nested/sub/sentinel")" != untouched ] ||
		[ "$(cat "$cfg/alias-acct.walks")" != "$(printf '%s\n%s\n%s' "$dir" "$dir" "$alias_root/parent-alias/nested/sub")" ] ||
		! grep -Fq "$expected_outside_err" "$cfg/alias-acct.err"; then
		echo "FAIL: redirecting a parent symlink outside /tmp during $redirect_mode must skip outside walk and abort"
		fail=1
	fi
done
rm -rf "$scope_outside" "$cfg/alias-acct.walks"
scope_outside=
# Structural root-map errors in parent_mappings_unchanged() must exit 2
# ("the snapshot comparison failed") while preserving cleanup and backend status,
# and same-parent outside/empty-parent map states must still trigger exit 1.
map_root=$alias_root/parent-alias/nested/sub
map_parent=$alias_root/dir-a/nested
: > "$cfg/map-empty"
printf 'ok' > "$cfg/map-trunc-state"
printf 'ok\0' > "$cfg/map-trunc-root"
printf 'ok\0%s' "$map_root" > "$cfg/map-trunc-root-nul"
printf 'ok\0%s\0' "$map_root" > "$cfg/map-trunc-parent"
printf 'ok\0%s\0%s' "$map_root" "$map_parent" > "$cfg/map-trunc-nul"
printf 'ok\0%s\0%s\0' "$alias_root/other-alias/nested/sub" "$map_parent" > "$cfg/map-root-mismatch"
printf 'ok\0%s\0%s\0ok\0%s\0%s\0' "$map_root" "$map_parent" "$map_root" "$map_parent" > "$cfg/map-extra"
printf 'outside\0%s\0%s\0' "$map_root" "$map_parent" > "$cfg/map-outside"
printf 'ok\0%s\0\0' "$map_root" > "$cfg/map-empty-before"
printf 'ok\0%s\0\0' "$map_root" > "$cfg/map-empty-after"
ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
for map_err_case in \
	before-dir before-empty before-trunc-state before-trunc-root before-trunc-root-nul before-trunc-parent before-trunc-nul \
	after-dir after-empty after-trunc-state after-trunc-root after-trunc-root-nul after-trunc-parent after-trunc-nul \
	root-mismatch after-extra; do
	case "$map_err_case" in
		before-dir) set -- "AWK_SHIM_BEFORE_MAP=$cfg" "AWK_SHIM_AFTER_MAP=$cfg/map-empty" ;;
		before-empty) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-empty" ;;
		before-trunc-state) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-trunc-state" ;;
		before-trunc-root) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-trunc-root" ;;
		before-trunc-root-nul) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-trunc-root-nul" ;;
		before-trunc-parent) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-trunc-parent" ;;
		before-trunc-nul) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-trunc-nul" ;;
		after-dir) set -- "AWK_SHIM_AFTER_MAP=$cfg" ;;
		after-empty) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-empty" ;;
		after-trunc-state) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-trunc-state" ;;
		after-trunc-root) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-trunc-root" ;;
		after-trunc-root-nul) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-trunc-root-nul" ;;
		after-trunc-parent) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-trunc-parent" ;;
		after-trunc-nul) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-trunc-nul" ;;
		root-mismatch) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-root-mismatch" ;;
		after-extra) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-extra" ;;
	esac
	for backend_status in 0 42; do
		expected_failure=null
		[ "$backend_status" -eq 0 ] || expected_failure='"backend"'
		printf 'visible' > "$alias_root/dir-a/nested/sub/seen"
		old "$alias_root/dir-a/nested/sub/seen"
		: > "$cfg/summary.prom"
		status=0
		env "$@" CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_POST_STATUS=$backend_status \
			TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
			TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
			> "$cfg/alias-acct.out" 2> "$cfg/summary.err" || status=$?
		if [ "$status" -ne "$backend_status" ] || [ -s "$cfg/alias-acct.out" ] ||
			[ -e "$alias_root/dir-a/nested/sub/seen" ] || [ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
			! grep -Fq 'tmpcleaner: removal counts unavailable: the snapshot comparison failed' "$cfg/summary.err" ||
			grep -Fq 'a cleanup root parent changed between snapshots' "$cfg/summary.err" ||
			! grep -Fxq "tmpcleaner_last_exit_status $backend_status" "$cfg/summary.prom" ||
			! summary_ok "$backend_status" "$expected_failure" 0 0 0 false ||
			! summary_metrics_ok 0 0 0 0; then
			echo "FAIL: malformed root-map comparison ($map_err_case, status $backend_status) must report snapshot comparison failure and preserve backend status"
			fail=1
		fi
	done
done
for map_prose_case in before-trunc-nul root-mismatch after-extra; do
	case "$map_prose_case" in
		before-trunc-nul) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-trunc-nul" ;;
		root-mismatch) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-root-mismatch" ;;
		after-extra) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-extra" ;;
	esac
	printf 'visible' > "$alias_root/dir-a/nested/sub/seen"
	old "$alias_root/dir-a/nested/sub/seen"
	status=0
	env "$@" CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_POST_STATUS=42 \
		TMPCLEANER_LIST=1 TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
		> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
	if [ "$status" -ne 42 ] || [ -s "$cfg/alias-acct.out" ] ||
		[ -e "$alias_root/dir-a/nested/sub/seen" ] || [ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
		grep -Eq '^tmpcleaner: (removed|  [0-9]+ |[0-9]+ files and )' "$cfg/alias-acct.err" ||
		! grep -Fq 'tmpcleaner: removal counts unavailable: the snapshot comparison failed' "$cfg/alias-acct.err"; then
		echo "FAIL: malformed root-map comparison ($map_prose_case) must not publish prose disappearance records"
		fail=1
	fi
	printf 'visible' > "$alias_root/dir-a/nested/sub/seen"
	old "$alias_root/dir-a/nested/sub/seen"
	for preview_map_mode in --print-removable0 --suggest-exclusions; do
		status=0
		env "$@" CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/alias-acct.conf \
			sh "$here/tmpcleaner" "$preview_map_mode" \
			> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
		expected_map_err='tmpcleaner: cannot generate exclusion suggestions'
		[ "$preview_map_mode" != --print-removable0 ] ||
			expected_map_err='tmpcleaner: --print-removable0 could not verify the preview against the snapshots'
		if [ "$status" -ne 1 ] || [ -s "$cfg/alias-acct.out" ] ||
			! grep -Fxq "$expected_map_err" "$cfg/alias-acct.err" ||
			grep -Fq 'parent changed' "$cfg/alias-acct.err"; then
			echo "FAIL: malformed root-map comparison ($map_prose_case) during $preview_map_mode must report a verification failure without publishing paths"
			fail=1
		fi
	done
done
for map_state_case in before-outside after-outside empty-parent; do
	case "$map_state_case" in
		before-outside) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-outside" ;;
		after-outside) set -- "AWK_SHIM_AFTER_MAP=$cfg/map-outside" ;;
		empty-parent) set -- "AWK_SHIM_BEFORE_MAP=$cfg/map-empty-before" "AWK_SHIM_AFTER_MAP=$cfg/map-empty-after" ;;
	esac
	printf 'visible' > "$alias_root/dir-a/nested/sub/seen"
	old "$alias_root/dir-a/nested/sub/seen"
	: > "$cfg/summary.prom"
	status=0
	env "$@" CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_POST_STATUS=0 \
		TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
		TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
		> "$cfg/alias-acct.out" 2> "$cfg/summary.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/alias-acct.out" ] ||
		[ -e "$alias_root/dir-a/nested/sub/seen" ] || [ ! -f "$alias_root/dir-a/nested/sub/keep" ] ||
		! grep -Fq 'tmpcleaner: removal counts unavailable: a cleanup root parent changed between snapshots' "$cfg/summary.err" ||
		! summary_ok 0 null 0 0 0 false || ! summary_metrics_ok 0 0 0 0; then
		echo "FAIL: parent_mappings_unchanged() must reject $map_state_case even when resolved parents match"
		fail=1
	fi
	for preview_map_mode in --print-removable0 --suggest-exclusions; do
		printf 'visible' > "$alias_root/dir-a/nested/sub/seen"
		old "$alias_root/dir-a/nested/sub/seen"
		status=0
		env "$@" CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/alias-acct.conf \
			sh "$here/tmpcleaner" "$preview_map_mode" \
			> "$cfg/alias-acct.out" 2> "$cfg/alias-acct.err" || status=$?
		if [ "$status" -ne 1 ] || [ -s "$cfg/alias-acct.out" ] ||
			! grep -Fxq "tmpcleaner: $preview_map_mode snapshot parent changed during the preview" "$cfg/alias-acct.err" ||
			grep -Fq 'could not verify' "$cfg/alias-acct.err" ||
			grep -Fq 'cannot generate exclusion suggestions' "$cfg/alias-acct.err"; then
			echo "FAIL: a changed parent mapping ($map_state_case) during $preview_map_mode must report the parent change"
			fail=1
		fi
	done
done
rm -f "$alias_root/dir-a/nested/sub/seen" "$cfg/map-empty" "$cfg/map-trunc-state" "$cfg/map-trunc-root" \
	"$cfg/map-trunc-root-nul" "$cfg/map-trunc-parent" "$cfg/map-trunc-nul" \
	"$cfg/map-root-mismatch" "$cfg/map-extra" "$cfg/map-outside" "$cfg/map-empty-before" "$cfg/map-empty-after"
# Deleting a nested directory beneath an unchanged parent symlink still publishes complete counts.
rm -f "$alias_root/dir-a/nested/sub/keep"
printf '1234' > "$alias_root/dir-a/nested/sub/old"
old "$alias_root/dir-a/nested/sub/old" "$alias_root/dir-a/nested/sub" "$alias_root/dir-a/nested"
ln -sfn "$alias_root/dir-a" "$alias_root/parent-alias"
printf 'd %s/dir-a - - - amM:12h\nd %s/parent-alias/nested/sub - - - amM:12h\n' \
	"$alias_root" "$alias_root" > "$cfg/alias-acct.conf"
: > "$cfg/summary.prom"
status=0
FIND_SHIM_ROOT="$dir" TMPCLEANER_LIST=nul TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=$cfg/summary.prom \
	TMPCLEANER_CONF=$cfg/alias-acct.conf sh "$here/tmpcleaner" \
	> "$cfg/alias-acct.out" 2> "$cfg/summary.err" || status=$?
if [ "$status" -ne 0 ] || [ -e "$alias_root/dir-a/nested" ] ||
	! summary_ok 0 null 1 2 4 true || ! summary_metrics_ok 1 2 4 1; then
	echo 'FAIL: removing a nested parent directory under an unchanged alias must still report complete counts'
	fail=1
fi
rm -rf "$alias_root" "$cfg/alias-acct.conf" "$cfg/alias-acct.out" "$cfg/alias-acct.err" "$cfg/summary.err" "$cfg/summary.prom"

# TMPDIR reaches scratch through a symlink. Its physical name can contain glob and control bytes.
# The single-quoted root also exercises the removal-count parser.
ln -s "$dir" "$cfg/scratch-alias"
for scratch_name in . 'scratch[ab]' 'scratch*?' "$(printf 'scratch\001\t\nend')"; do
	dir3=$(mktemp -d "$dir/scratch.XXXXXX")
	scratch_dir=$dir3/$scratch_name
	mkdir -p "$scratch_dir"
	printf "d '%s' - - - amM:0\\n" "$dir3" > "$cfg/conf3"
	touch "$dir3/f"
	status=0
	scratch_log=$(TMPDIR=$cfg/scratch-alias/${dir3##*/}/$scratch_name TMPCLEANER_AGE=0 TMPCLEANER_CONF=$cfg/conf3 \
		TMPCLEANER_METRICS=$cfg/scratch.prom sh "$here/tmpcleaner" 2>&1) || status=$?
	if [ "$status" -ne 0 ] || [ "$scratch_log" != 'tmpcleaner: 1 files and 0 directories disappeared during the run' ] ||
		! grep -Fxq 'tmpcleaner_counts_available 1' "$cfg/scratch.prom" ||
		! grep -Fxq 'tmpcleaner_removed_files 1' "$cfg/scratch.prom" ||
		[ -e "$dir3/f" ] || [ ! -d "$scratch_dir" ] || [ -n "$(find "$scratch_dir" -mindepth 1 -print -quit)" ]; then
		echo 'FAIL: a zero-age run with a symlinked TMPDIR must publish complete counts and leave no scratch files'
		fail=1
	fi
	rm -rf "$dir3" "$cfg/conf3" "$cfg/scratch.prom"
done
rm -f "$cfg/scratch-alias"
# Relative TMPDIR paths (relative directories and relative symlinks to them) must
# produce valid absolute exclusions, omit scratch from inventories, clean eligible
# siblings, and remove scratch on exit even when cleanup deletes a relative symlink.
for rel_case in dot subdir symlink symlink-removed; do
	dir3=$(mktemp -d "$dir/scratch-rel.XXXXXX")
	scratch_dir=$dir3/scratch-target
	mkdir "$scratch_dir"
	rel_cwd=$(mktemp -d "$dir/scratch-cwd.XXXXXX")
	printf "d '%s' - - - amM:0\\n" "$dir3" > "$cfg/conf3"
	touch "$dir3/f"
	expected_files=1
	case "$rel_case" in
		dot)
			rel_run_cwd=$scratch_dir
			rel_tmpdir=.
			expected_lexical=$scratch_dir
			;;
		subdir)
			rel_run_cwd=$rel_cwd
			rel_tmpdir="../${dir3##*/}/scratch-target"
			expected_lexical=$scratch_dir
			;;
		symlink)
			ln -s "../${dir3##*/}/scratch-target" "$rel_cwd/scratch-link"
			rel_run_cwd=$rel_cwd
			rel_tmpdir=scratch-link
			expected_lexical=$rel_cwd/scratch-link
			;;
		symlink-removed)
			ln -s scratch-target "$dir3/scratch-link"
			rel_run_cwd=$rel_cwd
			rel_tmpdir="../${dir3##*/}/scratch-link"
			expected_lexical=$dir3/scratch-link
			expected_files=2
			;;
	esac
	status=0
	(cd "$rel_run_cwd" && TMPDIR=$rel_tmpdir TMPCLEANER_AGE=0 TMPCLEANER_CONF=$cfg/conf3 \
		sh "$here/tmpcleaner" --print-rules) > "$cfg/scratch.rules" 2> "$cfg/scratch.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/scratch.err" ] ||
		! has_scratch_under "$expected_lexical" < "$cfg/scratch.rules" ||
		! has_scratch_under "$scratch_dir" < "$cfg/scratch.rules" ||
		! LC_ALL=C gawk '
			/^[[:space:]]*[xX][[:space:]]/ {
				line = $0
				sub(/^[[:space:]]*[xX][[:space:]]+/, "", line)
				if (line !~ /^["\047]?\//) bad = 1
			}
			END { exit bad }
		' "$cfg/scratch.rules" ||
		[ -n "$(find "$scratch_dir" -mindepth 1 -print -quit)" ]; then
		echo "FAIL: relative TMPDIR ($rel_case) must produce valid absolute exclusions and remove scratch on exit"
		fail=1
	fi
	for inv_opt in --print-in-use0 --print-holders0 --print-markers0 --print-expired-markers0 --print-removable0; do
		status=0
		(cd "$rel_run_cwd" && TMPDIR=$rel_tmpdir TMPCLEANER_AGE=0 TMPCLEANER_CONF=$cfg/conf3 \
			sh "$here/tmpcleaner" "$inv_opt") > "$cfg/scratch.inv" 2> "$cfg/scratch.err" || status=$?
		if [ "$status" -ne 0 ] ||
			{ [ "$inv_opt" != --print-removable0 ] && [ -s "$cfg/scratch.err" ]; } ||
			{ [ "$inv_opt" = --print-removable0 ] && { grep -Fq "$scratch_dir/" "$cfg/scratch.err" || grep -Fq "$expected_lexical/" "$cfg/scratch.err"; }; } ||
			! INV_OPT=$inv_opt REL_CASE=$rel_case PHYS=$scratch_dir LEX=$expected_lexical SIBLING=$dir3/f LC_ALL=C gawk '
				BEGIN {
					RS = "\0"
					opt = ENVIRON["INV_OPT"]
					rel_case = ENVIRON["REL_CASE"]
					phys = ENVIRON["PHYS"]
					lex = ENVIRON["LEX"]
					sibling = ENVIRON["SIBLING"]
				}
				{
					if (opt == "--print-holders0" && NR % 2 == 0) next
					if (substr($0, 1, 1) != "/" ||
						index($0, phys "/") == 1 ||
						index($0, lex "/") == 1) bad = 1
					if ((opt == "--print-in-use0" || opt == "--print-holders0") &&
						rel_case != "dot" && ($0 == phys || $0 == lex)) bad = 1
					if ($0 == sibling) saw_sibling = 1
				}
				END {
					if (opt == "--print-holders0" && NR % 2 != 0) bad = 1
					if (opt == "--print-removable0" && !saw_sibling) bad = 1
					exit bad
				}
			' "$cfg/scratch.inv" ||
			[ -n "$(find "$scratch_dir" -mindepth 1 -print -quit)" ]; then
			echo "FAIL: relative TMPDIR ($rel_case) must omit scratch from $inv_opt and remove scratch on exit"
			fail=1
		fi
	done
	status=0
	scratch_log=$(cd "$rel_run_cwd" && TMPDIR=$rel_tmpdir TMPCLEANER_AGE=0 TMPCLEANER_CONF=$cfg/conf3 \
		TMPCLEANER_METRICS=$cfg/scratch.prom sh "$here/tmpcleaner" 2>&1) || status=$?
	if [ "$status" -ne 0 ] ||
		[ "$scratch_log" != "tmpcleaner: $expected_files files and 0 directories disappeared during the run" ] ||
		! grep -Fxq 'tmpcleaner_counts_available 1' "$cfg/scratch.prom" ||
		! grep -Fxq "tmpcleaner_removed_files $expected_files" "$cfg/scratch.prom" ||
		[ -e "$dir3/f" ] || [ ! -d "$scratch_dir" ] ||
		[ -n "$(find "$scratch_dir" -mindepth 1 -print -quit)" ]; then
		echo "FAIL: relative TMPDIR ($rel_case) must clean eligible siblings, publish complete counts, and remove scratch on exit"
		fail=1
	fi
	if [ "$rel_case" = symlink-removed ] && [ -L "$dir3/scratch-link" ]; then
		echo 'FAIL: cleanup should remove the eligible relative symlink while retaining the physical scratch directory'
		fail=1
	fi
	rm -rf "$dir3" "$rel_cwd" "$cfg/conf3" "$cfg/scratch.prom" "$cfg/scratch.rules" "$cfg/scratch.err" "$cfg/scratch.inv"
done

# NUL removal listings preserve hostile bytes, directories and overlapping roots.
list_root=$(mktemp -d "$dir/list-nul.XXXXXX")
printf 'd %s - - - amM:12h\nd %s/ - - - amM:12h\n' "$list_root" "$list_root" > "$cfg/list.conf"
touch "$list_root/held"
old "$list_root/held"
# shellcheck disable=SC2217 # sleep holds this file open for protection
sleep infinity < "$list_root/held" & list_pid=$!; pids="$pids $list_pid"
tries=0
until [ "/proc/$list_pid/fd/0" -ef "$list_root/held" ]; do
	tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: NUL listing holder did not start'; exit 1; }
	sleep 0.01
done
for list_status in 0 42; do
	: > "$cfg/list.expected"
	for list_name in "line${nl}end" 'back\slash' 'glob[*]?' "$(printf 'control\001\tend')"; do
		touch "$list_root/$list_name"
		old "$list_root/$list_name"
		printf '%s\0' "$list_root/$list_name" >> "$cfg/list.expected"
	done
	mkdir "$list_root/gone-dir"
	old "$list_root/gone-dir"
	printf '%s\0' "$list_root/gone-dir" >> "$cfg/list.expected"
	status=0
	TMPDIR=$list_root TMPCLEANER_CONF=$cfg/list.conf TMPCLEANER_LIST=nul TMPCLEANER_METRICS=$cfg/list.prom \
		CLEAN_SHIM_STDOUT=backend-output CLEAN_SHIM_POST_STATUS=$list_status sh "$here/tmpcleaner" \
		> "$cfg/list.out" 2> "$cfg/list.err" || status=$?
	LC_ALL=C sort -z "$cfg/list.expected" > "$cfg/list.expected-sorted"
	LC_ALL=C sort -z "$cfg/list.out" > "$cfg/list.actual-sorted"
	if [ "$status" -ne "$list_status" ] || ! cmp -s "$cfg/list.expected-sorted" "$cfg/list.actual-sorted" ||
		[ "$(grep -c '^tmpcleaner: [0-9]' "$cfg/list.err")" -ne 1 ] ||
		! grep -Fxq 'tmpcleaner: 4 files and 1 directories disappeared during the run' "$cfg/list.err" ||
		! grep -Fxq backend-output "$cfg/list.err" ||
		! grep -Fxq "tmpcleaner_last_exit_status $list_status" "$cfg/list.prom" ||
		! grep -Fxq 'tmpcleaner_removed_files 4' "$cfg/list.prom" ||
		! grep -Fxq 'tmpcleaner_removed_directories 1' "$cfg/list.prom" ||
		[ ! -e "$list_root/held" ] || [ -n "$(find "$list_root" -mindepth 1 ! -name held -print -quit)" ]; then
		echo 'FAIL: NUL listings must export only exact unique disappearances and preserve backend status/metrics'
		fail=1
	fi
done
status=0
TMPCLEANER_CONF=$cfg/list.conf TMPCLEANER_LIST=nul sh "$here/tmpcleaner" > "$cfg/list.out" 2> "$cfg/list.err" || status=$?
if [ "$status" -ne 0 ] || [ -s "$cfg/list.out" ] ||
	[ "$(cat "$cfg/list.err")" != 'tmpcleaner: 0 files and 0 directories disappeared during the run' ]; then
	echo 'FAIL: empty NUL listing must keep stdout empty and log one summary'
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg/list.conf TMPCLEANER_LIST=nul CAT_SHIM_FAIL=1 sh "$here/tmpcleaner" \
	> "$cfg/list.out" 2> "$cfg/list.err" || status=$?
if [ "$status" -ne 1 ] || [ -s "$cfg/list.out" ]; then
	echo 'FAIL: a pre-clean failure must not export removals'
	fail=1
fi
# NUL listing selection leaves previews in their normal formats and never cleans.
printf 'd %s - - - amM:12h\n' "$list_root" > "$cfg/list.conf"
for list_preview in rules dry check; do
	case "$list_preview" in
		rules) set -- --print-rules ;;
		dry) set -- --dry-run ;;
		check) set -- --check "$list_root/held" ;;
	esac
	status=0
	TMPCLEANER_CONF=$cfg/list.conf TMPCLEANER_LIST=nul CLEAN_SHIM_STDOUT=backend-output sh "$here/tmpcleaner" "$@" \
		> "$cfg/list.out" 2> "$cfg/list.err" || status=$?
	case "$list_preview" in
		rules) [ "$status" -eq 0 ] && grep -Fq "d $list_root " "$cfg/list.out" ;;
		dry) [ "$status" -eq 0 ] && grep -Fxq backend-output "$cfg/list.out" ;;
		check) [ "$status" -eq 1 ] && grep -Fxq "kept: $list_root/held" "$cfg/list.out" ;;
	esac || { echo "FAIL: NUL listing must preserve $list_preview preview output"; fail=1; }
done
kill "$list_pid"; wait "$list_pid" 2>/dev/null || :
forget_pid "$list_pid"
rm -rf "$list_root"

# Equivalent quoted, C-escaped and modified directory actions must produce
# identical removal lists, counts, bytes, suggestions and age overrides as plain d.
act_dir_root=$(mktemp -d "$dir/action-dir.XXXXXX")
for act_variant in plain dquoted squoted hex dmod; do
	act_sub=$act_dir_root/$act_variant
	case "$act_variant" in
		plain) act_tok='d' ;;
		dquoted) act_tok='"d"' ;;
		squoted) act_tok="'d'" ;;
		hex) act_tok='\x64' ;;
		dmod) act_tok='"d-"' ;;
	esac
	mkdir -p "$act_sub/gone-dir" "$act_sub/kept-dir"
	printf 'alpha' > "$act_sub/old-file"
	printf 'beta12' > "$act_sub/gone-dir/nested"
	printf 'stay' > "$act_sub/kept-dir/fresh"
	old "$act_sub/old-file" "$act_sub/gone-dir/nested" "$act_sub/gone-dir" "$act_sub/kept-dir"
	printf '%s %s - - - amM:12h\n' "$act_tok" "$act_sub" > "$cfg/act-$act_variant.conf"
	status=0
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/act-$act_variant.conf" sh "$here/tmpcleaner" --print-removable0 \
		> "$cfg/act-$act_variant.rem0.raw" 2> "$cfg/act-$act_variant.rem0.err" || status=$?
	if [ "$status" -ne 0 ]; then
		echo "FAIL: --print-removable0 failed for directory action spelling $act_variant"
		fail=1
	fi
	tr '\0' '\n' < "$cfg/act-$act_variant.rem0.raw" | sed "s#$act_sub#ROOT#g" > "$cfg/act-$act_variant.rem0"
	status=0
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/act-$act_variant.conf" sh "$here/tmpcleaner" --dry-run \
		> /dev/null 2> "$cfg/act-$act_variant.dry.raw" || status=$?
	if [ "$status" -ne 0 ]; then
		echo "FAIL: --dry-run failed for directory action spelling $act_variant"
		fail=1
	fi
	grep '^tmpcleaner: would remove ' "$cfg/act-$act_variant.dry.raw" > "$cfg/act-$act_variant.dry"
	status=0
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/act-$act_variant.conf" sh "$here/tmpcleaner" --suggest-exclusions \
		> "$cfg/act-$act_variant.sug.raw" 2> "$cfg/act-$act_variant.sug.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/act-$act_variant.sug.err" ]; then
		echo "FAIL: --suggest-exclusions failed for directory action spelling $act_variant"
		fail=1
	fi
	sed "s#$act_sub#ROOT#g" "$cfg/act-$act_variant.sug.raw" > "$cfg/act-$act_variant.sug"
	if ! CAT_SHIM_OUT=/dev/null TMPCLEANER_AGE=2h TMPCLEANER_CONF="$cfg/act-$act_variant.conf" sh "$here/tmpcleaner" --print-rules |
		grep -Fxq "$act_tok $act_sub - - - amM:2h"; then
		echo "FAIL: TMPCLEANER_AGE must override duration for directory action spelling $act_variant"
		fail=1
	fi
	status=0
	FIND_SHIM_ROOT="$dir" CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/act-$act_variant.conf" TMPCLEANER_LIST=nul \
		TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS="$cfg/act-$act_variant.prom" sh "$here/tmpcleaner" \
		> "$cfg/act-$act_variant.nul.raw" 2> "$cfg/act-$act_variant.json" || status=$?
	if [ "$status" -ne 0 ] || [ -e "$act_sub/old-file" ] || [ -e "$act_sub/gone-dir" ] || [ ! -f "$act_sub/kept-dir/fresh" ]; then
		echo "FAIL: real cleanup failed for directory action spelling $act_variant"
		fail=1
	fi
	tr '\0' '\n' < "$cfg/act-$act_variant.nul.raw" | sed "s#$act_sub#ROOT#g" > "$cfg/act-$act_variant.nul"
	grep -E '^tmpcleaner_(removed_files|removed_directories|removed_bytes|counts_available) ' "$cfg/act-$act_variant.prom" > "$cfg/act-$act_variant.metrics"
	# Also verify prose list mode (TMPCLEANER_LIST=1) produces identical removal lines and summary.
	mkdir -p "$act_sub/gone-dir"
	printf 'alpha' > "$act_sub/old-file"
	printf 'beta12' > "$act_sub/gone-dir/nested"
	old "$act_sub/old-file" "$act_sub/gone-dir/nested" "$act_sub/gone-dir"
	status=0
	CAT_SHIM_OUT=/dev/null TMPCLEANER_CONF="$cfg/act-$act_variant.conf" TMPCLEANER_LIST=1 sh "$here/tmpcleaner" \
		> "$cfg/act-$act_variant.list.out" 2> "$cfg/act-$act_variant.list.raw" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/act-$act_variant.list.out" ] || [ -e "$act_sub/old-file" ] || [ -e "$act_sub/gone-dir" ]; then
		echo "FAIL: TMPCLEANER_LIST=1 cleanup failed for directory action spelling $act_variant"
		fail=1
	fi
	sed "s#$act_sub#ROOT#g" "$cfg/act-$act_variant.list.raw" | LC_ALL=C sort > "$cfg/act-$act_variant.list"
	if [ "$act_variant" = plain ]; then
		if [ "$(cat "$cfg/act-plain.dry")" != 'tmpcleaner: would remove 2 files and 1 directories (about 11 bytes)' ] ||
			[ "$(cat "$cfg/act-plain.json")" != '{"tmpcleaner":"run","exit_status":0,"failure":null,"removed_files":2,"removed_directories":1,"removed_bytes":11,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}' ]; then
			echo 'FAIL: plain directory action baseline did not record expected counts and bytes'
			fail=1
		fi
	else
		for act_cmp in rem0 dry sug nul json metrics list; do
			if ! cmp -s "$cfg/act-plain.$act_cmp" "$cfg/act-$act_variant.$act_cmp"; then
				echo "FAIL: directory action spelling $act_variant differed from plain d ($act_cmp)"
				fail=1
			fi
		done
	fi
done
rm -rf "$act_dir_root" "$cfg"/act-*

# A representable file keeps its own rule, even one byte past the former cutoff.
deep_root=$dir/deep-cwd
deep_part=$(printf '%0200d' 0)
literal_dir=$deep_root/literal/$deep_part/$deep_part/$deep_part/$deep_part
mkdir -p "$literal_dir"
literal_file=$literal_dir/$(printf '%0*d' "$((1001 - ${#literal_dir} - 1))" 0)
touch "$literal_file" "$literal_dir/old"
old "$literal_file" "$literal_dir/old"

# The trailing * makes every ] need a glob escape. Its parent fits once the
# * is dropped, even though doubling % makes the printed rule exceed PATH_MAX.
escaped_part=$(printf '%0200d' 0 | sed 's/00/%]/g')
escaped_tree=$deep_root/escaped
deep_level=0
while [ "$deep_level" -lt 14 ]; do
	escaped_tree=$escaped_tree/$escaped_part
	deep_level=$((deep_level + 1))
done
escaped_parent=$escaped_tree/line${nl}break
escaped_child="$escaped_parent/held*"
mkdir -p "$escaped_child"
touch "$escaped_child/kept" "$escaped_parent/old" "$escaped_tree/old"
old "$escaped_child/kept" "$escaped_parent/old" "$escaped_tree/old"
escaped_rule_path=$(printf '%s' "$escaped_tree" | sed 's/%/%%/g')'/line\x0abreak'

# Build an ancestor of exactly PATH_MAX-1 bytes, then enter its child by relative lookup.
deep_path_max=$(getconf PATH_MAX "$deep_root")
deep_ancestor=$deep_root
while [ "$((deep_path_max - ${#deep_ancestor}))" -gt 255 ]; do
	deep_ancestor=$deep_ancestor/$deep_part
done
deep_ancestor=$deep_ancestor/$(printf '%0*d' "$((deep_path_max - 2 - ${#deep_ancestor}))" 0)
mkdir -p "$deep_ancestor"
(
	cd "$deep_ancestor"
	mkdir child
	cd -P ./child
	touch kept
	old kept
	# shellcheck disable=SC2217 # sleep holds the literal file and the glob-named directory open
	exec sleep infinity < "$literal_file" 3< "$escaped_child"
) & deep_pid=$!
pids="$pids $deep_pid"
tries=0
# readlink cannot report a cwd longer than PATH_MAX, so wait for the fixture through the link.
until [ -f "/proc/$deep_pid/cwd/kept" ] &&
	[ "$(cat "/proc/$deep_pid/comm" 2>/dev/null)" = sleep ]; do
	tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: deep cwd holder did not start'; exit 1; }
	sleep 0.01
done
deep_sibling=${deep_ancestor%/*}/unprotected
touch "$deep_sibling"
old "$deep_sibling"
printf 'd %s - - - amM:12h\n' "$deep_root" > "$cfg/deep.conf"
status=0
TMPCLEANER_CONF=$cfg/deep.conf sh "$here/tmpcleaner" --print-rules > "$cfg/deep.rules" 2> "$cfg/deep.err" || status=$?
ancestor_warning='tmpcleaner: exclusion exceeds the tmpfiles path limit, using ancestor'
if [ "$status" -ne 0 ] || [ "${#literal_file}" -ne 1001 ] ||
	! grep -Fxq "x \"$literal_file\"" "$cfg/deep.rules"; then
	echo 'FAIL: a 1001-byte literal file must have an exact exclusion'
	fail=1
fi
if [ "$status" -ne 0 ] || [ "${#deep_ancestor}" -ne "$((deep_path_max - 1))" ] ||
	[ "$(grep -Fxc "x \"$deep_ancestor\"" "$cfg/deep.rules")" -ne 1 ] ||
	! grep -Fxq "$ancestor_warning $deep_ancestor" "$cfg/deep.err"; then
	echo 'FAIL: a cwd beyond PATH_MAX must use and name its deepest representable ancestor'
	fail=1
fi
if [ "$status" -ne 0 ] || ! grep -Fxq "x \"$escaped_rule_path\"" "$cfg/deep.rules"; then
	echo 'FAIL: an over-limit glob must produce an exact rule for its deepest representable ancestor'
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg/deep.conf sh "$here/tmpcleaner" > /dev/null 2> "$cfg/deep.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -f "$literal_file" ] || [ -e "$literal_dir/old" ]; then
	echo 'FAIL: a held 1001-byte literal file must survive while its aged sibling is removed'
	fail=1
fi
if [ "$status" -ne 0 ] || [ ! -f "$escaped_child/kept" ] || [ ! -f "$escaped_parent/old" ] ||
	[ -e "$escaped_tree/old" ] || ! grep -Fxq "$ancestor_warning $escaped_tree/line?break" "$cfg/deep.err"; then
	echo 'FAIL: cleanup must protect the substituted subtree, remove its aged sibling and name the ancestor safely'
	fail=1
fi
if [ "$status" -ne 0 ] || [ ! -f "/proc/$deep_pid/cwd/kept" ] || [ -e "$deep_sibling" ]; then
	echo 'FAIL: a cwd beyond PATH_MAX must keep its aged file while unrelated aged files are removed'
	fail=1
fi
kill "$deep_pid"; wait "$deep_pid" 2>/dev/null || :
forget_pid "$deep_pid"
rm -rf "$deep_root"

# Over-limit aliased exclusions under a symlinked parent shorten like direct
# exclusions (without escaping braces), or suppress the symlinked root when no
# strict descendant fits while unrelated cleanup roots still run.
alias_deep_root=$dir/alias-deep
alias_real_sub=$alias_deep_root/real/sub
alias_other_root=$alias_deep_root/other
mkdir -p "$alias_real_sub" "$alias_other_root"
alias_long_link=$alias_deep_root/$deep_part
ln -s "$alias_deep_root/real" "$alias_long_link"
alias_link_sub=$alias_long_link/sub

# Build a canonical file under PATH_MAX whose aliased parent containing literal
# braces has exact length PATH_MAX-1 so escaping braces would over-trim it.
alias_raw_ancestor_canon=$alias_real_sub/'{a,b}'
alias_raw_ancestor_alias=$alias_link_sub/'{a,b}'
while [ "$((deep_path_max - ${#alias_raw_ancestor_alias}))" -gt 255 ]; do
	alias_raw_ancestor_canon=$alias_raw_ancestor_canon/$deep_part
	alias_raw_ancestor_alias=$alias_raw_ancestor_alias/$deep_part
done
alias_raw_tail=$(printf '%0*d' "$((deep_path_max - 2 - ${#alias_raw_ancestor_alias}))" 0)
alias_raw_ancestor_canon=$alias_raw_ancestor_canon/$alias_raw_tail
alias_raw_ancestor_alias=$alias_raw_ancestor_alias/$alias_raw_tail
mkdir -p "$alias_raw_ancestor_canon"
alias_raw_held=$alias_raw_ancestor_canon/held
touch "$alias_raw_held" "$alias_raw_ancestor_canon/old" "${alias_raw_ancestor_canon%/*}/old" "$alias_real_sub/old"
old "$alias_raw_held" "$alias_raw_ancestor_canon/old" "${alias_raw_ancestor_canon%/*}/old" "$alias_real_sub/old"

# A glob-triggered ] chain fits canonically but exceeds PATH_MAX through the
# longer symlinked parent; dropping the trailing * makes its parent fit again.
alias_esc_tree_canon=$alias_real_sub/esc
alias_esc_tree_alias=$alias_link_sub/esc
alias_level=0
while [ "$alias_level" -lt 13 ]; do
	alias_esc_tree_canon=$alias_esc_tree_canon/$escaped_part
	alias_esc_tree_alias=$alias_esc_tree_alias/$escaped_part
	alias_level=$((alias_level + 1))
done
alias_esc_parent_canon=$alias_esc_tree_canon/line${nl}break
alias_esc_child_canon="$alias_esc_parent_canon/held*"
mkdir -p "$alias_esc_child_canon"
touch "$alias_esc_child_canon/kept" "$alias_esc_parent_canon/old" "$alias_esc_tree_canon/old"
old "$alias_esc_child_canon/kept" "$alias_esc_parent_canon/old" "$alias_esc_tree_canon/old"
alias_esc_rule_path=$(printf '%s' "$alias_esc_tree_alias" | sed 's/%/%%/g')'/line\x0abreak'

# When trimming an aliased exclusion reaches the symlinked root itself, suppress
# that root cleanly without leaking pending alias rules/warnings or aborting others.
alias_sup_real=$alias_deep_root/sup-real
mkdir -p "$alias_sup_real/sub/d"
alias_sup_base=$alias_deep_root/sup-links
while [ "$((deep_path_max - 150 - ${#alias_sup_base}))" -gt 255 ]; do
	alias_sup_base=$alias_sup_base/$deep_part
done
mkdir -p "$alias_sup_base"
alias_sup_link=$alias_sup_base/$(printf '%0*d' "$((deep_path_max - 150 - 5 - ${#alias_sup_base}))" 0)
ln -s "$alias_sup_real" "$alias_sup_link"
alias_sup_root=$alias_sup_link/sub
alias_sup_held=$alias_sup_real/sub/$deep_part
alias_sup_nested=$alias_sup_real/sub/d/$deep_part
touch "$alias_sup_held" "$alias_sup_nested" "$alias_sup_real/sub/aged-sibling" "$alias_other_root/old"
old "$alias_sup_held" "$alias_sup_nested" "$alias_sup_real/sub/aged-sibling" "$alias_other_root/old"

# shellcheck disable=SC2217 # sleep holds the deep canonical files and glob directory open
sleep infinity < "$alias_raw_held" 3< "$alias_esc_child_canon" 4< "$alias_sup_held" 5< "$alias_sup_nested" & alias_deep_pid=$!
pids="$pids $alias_deep_pid"
tries=0
until [ "/proc/$alias_deep_pid/fd/0" -ef "$alias_raw_held" ] &&
	[ "/proc/$alias_deep_pid/fd/3" -ef "$alias_esc_child_canon" ] &&
	[ "/proc/$alias_deep_pid/fd/4" -ef "$alias_sup_held" ] &&
	[ "/proc/$alias_deep_pid/fd/5" -ef "$alias_sup_nested" ]; do
	tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo 'FAIL: aliased deep holder did not start'; exit 1; }
	sleep 0.01
done
printf 'd %s - - - amM:12h\nd %s - - - amM:12h\nd %s - - - amM:12h\n' \
	"$alias_link_sub" "$alias_sup_root" "$alias_other_root" > "$cfg/alias-deep.conf"
status=0
TMPCLEANER_CONF=$cfg/alias-deep.conf sh "$here/tmpcleaner" --print-rules > "$cfg/alias-deep.rules" 2> "$cfg/alias-deep.err" || status=$?
if [ "$status" -ne 0 ] || [ "${#alias_raw_ancestor_alias}" -ne "$((deep_path_max - 1))" ] ||
	! grep -Fxq "d $alias_link_sub - - - amM:12h" "$cfg/alias-deep.rules" ||
	! grep -Fxq "d $alias_other_root - - - amM:12h" "$cfg/alias-deep.rules" ||
	! grep -Fxq "x \"$alias_raw_held\"" "$cfg/alias-deep.rules" ||
	[ "$(grep -Fxc "x \"$alias_raw_ancestor_alias\"" "$cfg/alias-deep.rules")" -ne 1 ] ||
	! grep -Fxq "$ancestor_warning $alias_raw_ancestor_alias" "$cfg/alias-deep.err" ||
	grep -Fq "$alias_raw_ancestor_canon" "$cfg/alias-deep.err"; then
	echo 'FAIL: an over-limit aliased exclusion under a symlinked parent must use its deepest representable ancestor without escaping braces'
	fail=1
fi
if [ "$status" -ne 0 ] || ! grep -Fxq "x \"$alias_esc_rule_path\"" "$cfg/alias-deep.rules" ||
	! grep -Fxq "$ancestor_warning $alias_esc_tree_alias/line?break" "$cfg/alias-deep.err" ||
	grep -Fq "$alias_esc_tree_canon" "$cfg/alias-deep.err"; then
	echo 'FAIL: a glob-over-limit aliased exclusion must match x_rule_paths escaping and warn safely'
	fail=1
fi
if [ "$status" -ne 0 ] || grep -Fq "$alias_sup_root" "$cfg/alias-deep.rules" ||
	grep -Fq "$alias_sup_root" "$cfg/alias-deep.err"; then
	echo 'FAIL: an aliased exclusion trimming to the symlinked root must suppress that root without leaking alias rules or warnings'
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg/alias-deep.conf sh "$here/tmpcleaner" --dry-run > /dev/null 2> "$cfg/alias-deep.err" || status=$?
if [ "$status" -ne 0 ]; then
	echo 'FAIL: --dry-run must succeed for over-limit aliased exclusions under symlinked parents'
	fail=1
fi
status=0
TMPCLEANER_CONF=$cfg/alias-deep.conf sh "$here/tmpcleaner" > /dev/null 2> "$cfg/alias-deep.err" || status=$?
if [ "$status" -ne 0 ] || [ ! -f "$alias_raw_held" ] || [ ! -f "$alias_raw_ancestor_canon/old" ] ||
	[ -e "${alias_raw_ancestor_canon%/*}/old" ] || [ -e "$alias_real_sub/old" ] ||
	[ ! -f "$alias_esc_child_canon/kept" ] || [ ! -f "$alias_esc_parent_canon/old" ] ||
	[ -e "$alias_esc_tree_canon/old" ]; then
	echo 'FAIL: symlinked-parent cleanup must protect shortened aliased ancestors and remove unrelated aged siblings'
	fail=1
fi
if [ "$status" -ne 0 ] || [ ! -f "$alias_sup_held" ] || [ ! -f "$alias_sup_nested" ] ||
	[ ! -f "$alias_sup_real/sub/aged-sibling" ] || [ -e "$alias_other_root/old" ]; then
	echo 'FAIL: suppressing an unrepresentable symlinked root must keep its files while cleaning unrelated roots'
	fail=1
fi
kill "$alias_deep_pid"; wait "$alias_deep_pid" 2>/dev/null || :
forget_pid "$alias_deep_pid"
rm -rf "$alias_deep_root" "$cfg/alias-deep.conf" "$cfg/alias-deep.rules" "$cfg/alias-deep.err"

# Narrowed X and aged x glob matches whose quoted_target() escaped length reaches
# PATH_MAX (4096) must stop every mode before running the backend, while a
# 4095-byte escaped match (leaving literal ] unescaped) remains accepted.
glob_deep_root=$dir/glob-deep
glob_deep_other=$glob_deep_root/other
glob_deep_base=$glob_deep_root/base
while [ "$((3900 - ${#glob_deep_base}))" -gt 255 ]; do
	glob_deep_base=$glob_deep_base/$deep_part
done
glob_deep_base=$glob_deep_base/$(printf '%0*d' "$((3900 - 1 - ${#glob_deep_base}))" 0)
glob_deep_stars=$(printf '%095d' 0 | tr 0 '*')
glob_deep_esc_stars=$(printf '%095d' 0 | sed 's/0/\\\\*/g')
glob_deep_fit="$glob_deep_base/fit]$glob_deep_stars"
glob_deep_over="$glob_deep_base/over]$glob_deep_stars"
glob_deep_excl=$glob_deep_base/keep
glob_deep_fit_rule="$glob_deep_base/fit]$glob_deep_esc_stars"
mkdir -p "$glob_deep_other" "$glob_deep_fit" "$glob_deep_over" "$glob_deep_excl"
if [ "${#glob_deep_base}" -ne 3900 ] || [ "${#glob_deep_fit}" -ne 4000 ] || [ "${#glob_deep_over}" -ne 4001 ]; then
	echo 'FAIL: narrowed glob PATH_MAX fixture lengths did not hit the 4095/4096 escaped boundary'
	fail=1
fi
touch "$glob_deep_other/old" "$glob_deep_fit/old" "$glob_deep_over/old" "$glob_deep_excl/old"
old "$glob_deep_other/old" "$glob_deep_fit/old" "$glob_deep_over/old" "$glob_deep_excl/old"
for glob_deep_type in X x; do
	glob_deep_rule="$glob_deep_type \"$glob_deep_base/*\" - - - mM:1h"
	glob_deep_err="tmpcleaner: cannot safely interpret rule with in-use protection: $glob_deep_type glob match exceeds the tmpfiles path limit: $glob_deep_rule"
	printf 'd "%s" - - - mM:12h\n%s\n' "$glob_deep_other" "$glob_deep_rule" > "$cfg/glob-deep.conf"
	rm -f "$cfg/glob-deep.clean"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/glob-deep.clean \
		TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" --print-rules "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/glob-deep.out" ] || [ -e "$cfg/glob-deep.clean" ] ||
		! grep -Fxq -- "$glob_deep_err" "$cfg/glob-deep.err" ||
		! grep -Fxq 'tmpcleaner: cannot apply path protections; nothing was removed' "$cfg/glob-deep.err"; then
		echo "FAIL: --print-rules must refuse an overlong narrowed $glob_deep_type glob match before running the backend"
		fail=1
	fi
	rm -f "$cfg/glob-deep.clean"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/glob-deep.clean \
		TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 1 ] || [ -s "$cfg/glob-deep.out" ] || [ -e "$cfg/glob-deep.clean" ] ||
		[ ! -f "$glob_deep_other/old" ] || [ ! -f "$glob_deep_fit/old" ] ||
		[ ! -f "$glob_deep_over/old" ] || [ ! -f "$glob_deep_excl/old" ] ||
		! grep -Fxq -- "$glob_deep_err" "$cfg/glob-deep.err" ||
		! grep -Fxq 'tmpcleaner: cannot apply path protections; nothing was removed' "$cfg/glob-deep.err"; then
		echo "FAIL: cleanup must refuse an overlong narrowed $glob_deep_type glob match without running the backend"
		fail=1
	fi
	rm -f "$cfg/glob-deep.clean"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/glob-deep.clean \
		TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" --check "$glob_deep_other/old" "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/glob-deep.out" ] || [ -e "$cfg/glob-deep.clean" ] ||
		! grep -Fxq -- "$glob_deep_err" "$cfg/glob-deep.err" ||
		! grep -Fxq 'tmpcleaner: cannot apply path protections; nothing was removed' "$cfg/glob-deep.err"; then
		echo "FAIL: --check must refuse an overlong narrowed $glob_deep_type glob match without printing a verdict"
		fail=1
	fi
	rm -f "$cfg/glob-deep.clean"
	status=0
	printf '%s\0' "$glob_deep_other/old" |
		CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir CLEAN_SHIM_STATUS=99 CLEAN_SHIM_MARKER=$cfg/glob-deep.clean \
		TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" --check0 "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 2 ] || [ -s "$cfg/glob-deep.out" ] || [ -e "$cfg/glob-deep.clean" ] ||
		! grep -Fxq -- "$glob_deep_err" "$cfg/glob-deep.err" ||
		! grep -Fxq 'tmpcleaner: cannot apply path protections; nothing was removed' "$cfg/glob-deep.err"; then
		echo "FAIL: --check0 must refuse an overlong narrowed $glob_deep_type glob match without printing a verdict"
		fail=1
	fi
done
rm -rf "$glob_deep_over"
for glob_deep_type in X x; do
	glob_deep_rule="$glob_deep_type \"$glob_deep_base/*\" - - - mM:1h"
	printf 'd "%s" - - - mM:12h\n%s\n' "$glob_deep_other" "$glob_deep_rule" > "$cfg/glob-deep.conf"
	touch "$glob_deep_other/old" "$glob_deep_fit/old" "$glob_deep_fit/fresh" "$glob_deep_excl/old"
	old "$glob_deep_other/old" "$glob_deep_fit/old" "$glob_deep_excl/old"
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" \
		--print-rules "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/glob-deep.err" ] ||
		! grep -Fxq -- "x \"$glob_deep_base/*\"" "$cfg/glob-deep.out" ||
		! grep -Fxq -- "$glob_deep_type \"$glob_deep_fit_rule\" - - - mM:1h" "$cfg/glob-deep.out" ||
		! grep -Fxq -- "x \"$glob_deep_excl\"" "$cfg/glob-deep.out" ||
		grep -Fxq -- "$glob_deep_type \"$glob_deep_excl\" - - - mM:1h" "$cfg/glob-deep.out"; then
		echo "FAIL: --print-rules must accept a 4095-byte escaped narrowed $glob_deep_type glob match"
		fail=1
	fi
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" \
		--check "$glob_deep_other/old" "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/glob-deep.err" ] ||
		[ "$(cat "$cfg/glob-deep.out")" != "would be removed: $glob_deep_other/old" ]; then
		echo "FAIL: --check must accept a 4095-byte escaped narrowed $glob_deep_type glob match"
		fail=1
	fi
	status=0
	printf '%s\0' "$glob_deep_other/old" |
		CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" \
		--check0 "--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/glob-deep.err" ] ||
		! printf 'removed\0%s\0' "$glob_deep_other/old" | cmp -s - "$cfg/glob-deep.out"; then
		echo "FAIL: --check0 must accept a 4095-byte escaped narrowed $glob_deep_type glob match"
		fail=1
	fi
	status=0
	CAT_SHIM_OUT=/dev/null FIND_SHIM_ROOT=$dir TMPCLEANER_CONF=$cfg/glob-deep.conf sh "$here/tmpcleaner" \
		"--exclude-prefix=$glob_deep_excl" \
		> "$cfg/glob-deep.out" 2> "$cfg/glob-deep.err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$cfg/glob-deep.out" ] ||
		[ -e "$glob_deep_other/old" ] || [ -e "$glob_deep_fit/old" ] ||
		[ ! -f "$glob_deep_fit/fresh" ] || [ ! -f "$glob_deep_excl/old" ] ||
		[ "$(cat "$cfg/glob-deep.err")" != 'tmpcleaner: 2 files and 0 directories disappeared during the run' ]; then
		echo "FAIL: cleanup must accept and clean a 4095-byte escaped narrowed $glob_deep_type glob match"
		fail=1
	fi
done
rm -rf "$glob_deep_root" "$cfg/glob-deep.conf" "$cfg/glob-deep.out" "$cfg/glob-deep.err" "$cfg/glob-deep.clean"

# Omit directory birth time so only ctime can keep a newly extracted empty
# directory, even on a test filesystem that reports birth time.
dir2=$(mktemp -d /tmp/tmpcleaner-test.XXXXXX)
conf2=$cfg/conf2

gawk '$1 == "d" { sub(/B/, "", $6) } { print }' "$here/tmpcleaner.conf" |
	sed "s#/tmp#$dir2#" > "$conf2"
mkdir "$dir2/extracted-dir"
touch "$dir2/extracted.txt"
old "$dir2/extracted.txt" "$dir2/extracted-dir"

run_log=$(TMPCLEANER_CONF=$conf2 sh "$here/tmpcleaner" 2>&1 >/dev/null)
[ -f "$dir2/extracted.txt" ] || { echo "FAIL: extracted.txt should be kept"; fail=1; }
[ -d "$dir2/extracted-dir" ] || { echo "FAIL: extracted-dir should be kept without birth time"; fail=1; }
[ "$run_log" = 'tmpcleaner: 0 files and 0 directories disappeared during the run' ] || {
	echo "FAIL: an unset TMPCLEANER_LIST should log only the usual summary"
	fail=1
}
status=0
mfail_log=$(TMPCLEANER_METRICS="$cfg/missing-dir/metrics.prom" TMPCLEANER_CONF=$conf2 sh "$here/tmpcleaner" 2>&1 >/dev/null) || status=$?
if [ "$status" -ne 0 ] || [ "$(printf '%s\n' "$mfail_log" | wc -l)" -ne 2 ] ||
	! printf '%s\n' "$mfail_log" | grep -Fxq 'tmpcleaner: 0 files and 0 directories disappeared during the run' ||
	! printf '%s\n' "$mfail_log" | grep -Fq 'cannot write metrics'; then
	echo "FAIL: metrics write failure should keep exit status 0 and log one stderr line"
	fail=1
fi
for writefail in destination timestamp; do
	metric_target=$cfg/missing-dir/metrics.prom
	[ "$writefail" != timestamp ] || metric_target=$cfg/metrics.prom
	for cleanfail in '' CAT_SHIM_FAIL=1; do
		status=0
		mfail_log=$(shim env "${cleanfail:-CAT_SHIM_FAIL=}" "DATE_SHIM_FAIL=$([ "$writefail" != timestamp ] || printf 1)" \
			TMPCLEANER_METRICS=$metric_target TMPCLEANER_CONF=$conf2 sh "$here/tmpcleaner" 2>&1 >/dev/null) || status=$?
		expected_status=0
		[ -z "$cleanfail" ] || expected_status=1
		if [ "$status" -ne "$expected_status" ] ||
			[ "$(printf '%s\n' "$mfail_log" | grep -c 'tmpcleaner: cannot write metrics')" -ne 1 ]; then
			echo "FAIL: metrics failure must warn once and preserve original status ($writefail $cleanfail)"
			fail=1
		fi
	done
done

# A .prom directory or directory symlink is never a publication destination.
metric_dest=$cfg/metrics-dest
mkdir -p "$metric_dest/directory.prom"
printf 'retained\n' > "$metric_dest/directory.prom/sentinel"
ln -s directory.prom "$metric_dest/symlink.prom"
cp -a "$metric_dest" "$cfg/metrics-dest.expected"
for metric_target in "$metric_dest/directory.prom" "$metric_dest/symlink.prom"; do
	for backend_status in 0 42; do
		status=0
		mfail_log=$(CLEAN_SHIM_STATUS=$backend_status TMPCLEANER_METRICS=$metric_target TMPCLEANER_CONF=$conf2 \
			sh "$here/tmpcleaner" 2>&1 >/dev/null) || status=$?
		if [ "$status" -ne "$backend_status" ] ||
			[ "$(printf '%s\n' "$mfail_log" | grep -c 'tmpcleaner: cannot write metrics')" -ne 1 ] ||
			[ ! -d "$metric_dest/directory.prom" ] || [ ! -L "$metric_dest/symlink.prom" ] ||
			[ "$(readlink "$metric_dest/symlink.prom")" != directory.prom ] ||
			! diff -r "$cfg/metrics-dest.expected" "$metric_dest" >/dev/null ||
			[ -n "$(find "$metric_dest" -name '.tmpcleaner.*' -print -quit)" ]; then
			echo 'FAIL: directory metrics targets must warn once, preserve status/structure and leave no temporary files'
			fail=1
		fi
	done
done
# A symlink pointing to an existing regular .prom file must not share its prior success timestamp or overwrite its target.
printf 'tmpcleaner_last_success_timestamp_seconds 12345\n' > "$metric_dest/regular.prom"
ln -s regular.prom "$metric_dest/reglink.prom"
status=0
mreg_log=$(CLEAN_SHIM_STATUS=42 TMPCLEANER_METRICS=$metric_dest/reglink.prom TMPCLEANER_CONF=$conf2 \
	sh "$here/tmpcleaner" 2>&1 >/dev/null) || status=$?
if [ "$status" -ne 42 ] ||
	printf '%s\n' "$mreg_log" | grep -Fq 'cannot write metrics' ||
	[ -L "$metric_dest/reglink.prom" ] || [ ! -f "$metric_dest/reglink.prom" ] ||
	! grep -Fxq 'tmpcleaner_last_success_timestamp_seconds 0' "$metric_dest/reglink.prom" ||
	[ "$(cat "$metric_dest/regular.prom")" != 'tmpcleaner_last_success_timestamp_seconds 12345' ]; then
	echo 'FAIL: metrics symlink to regular file must be replaced atomically without inheriting last_success or altering target'
	fail=1
fi

# Reject symlinked, non-directory, and foreign-owned .lck paths, enforce mode 0700 on new
# lock directories, bound flock with -w 10, and remove the staged temp file on lock timeout.
metric_lck=$cfg/metrics-lck
metric_lck_bin=$cfg/metrics-lck-bin
mkdir -m 0700 "$metric_lck" "$metric_lck_bin"
chmod g-s "$metric_lck"
printf 'tmpcleaner_last_success_timestamp_seconds 12345\n' > "$metric_lck_bin/expected.prom"
cat > "$metric_lck_bin/stat" <<SHIM
#!/bin/sh
if [ -n "\${LCK_STAT_TARGET:-}" ]; then
	last=
	for arg do last=\$arg; done
	if [ "\$last" = "\$LCK_STAT_TARGET" ]; then
		[ -z "\${LCK_STAT_MARKER:-}" ] || printf '%s\n' "\$*" >> "\$LCK_STAT_MARKER"
		if [ -n "\${LCK_STAT_UID:-}" ] && [ "\${1:-}" = -c ] && [ "\${2:-}" = %u ]; then
			printf '%s\n' "\$LCK_STAT_UID"
			exit 0
		fi
	fi
fi
exec "$(command -v stat)" "\$@"
SHIM
cat > "$metric_lck_bin/flock" <<SHIM
#!/bin/sh
if [ -n "\${LCK_FLOCK_LOG:-}" ]; then
	seen_wait=0
	prev=
	for arg do
		case "\$prev:\$arg" in
			-w:10) seen_wait=1 ;;
			-w:*) seen_wait=0 ;;
			*:-w10) seen_wait=1 ;;
			*:-w*) seen_wait=0 ;;
		esac
		prev=\$arg
	done
	seen_mtmp=0
	if [ -n "\${LCK_FLOCK_DIR:-}" ]; then
		for tmpf in "\$LCK_FLOCK_DIR"/.tmpcleaner.*; do
			[ ! -f "\$tmpf" ] || seen_mtmp=1
		done
	fi
	printf 'wait=%s mtmp=%s args=%s\n' "\$seen_wait" "\$seen_mtmp" "\$*" >> "\$LCK_FLOCK_LOG"
	if [ -n "\${LCK_FLOCK_FAIL:-}" ]; then
		exit 1
	fi
fi
exec "$(command -v flock)" "\$@"
SHIM
chmod +x "$metric_lck_bin/stat" "$metric_lck_bin/flock"

mkdir -m 0700 "$metric_lck/symlink-target" "$metric_lck/foreign.lck"
printf 'retained\n' > "$metric_lck/symlink-target/sentinel"
ln -s symlink-target "$metric_lck/symlink.lck"
printf 'not-a-lock-dir\n' > "$metric_lck/regular.lck"
foreign_lck_uid=$(($(id -u) + 1))

for lck_case in symlink regular foreign timeout; do
	metric_target=$metric_lck/$lck_case.prom
	metric_lock=$metric_lck/$lck_case.lck
	cp "$metric_lck_bin/expected.prom" "$metric_target"
	for backend_status in 0 42; do
		rm -f "$metric_lck_bin/stat.log" "$metric_lck_bin/flock.log"
		lck_stat_uid=
		lck_flock_fail=
		case "$lck_case" in
			foreign) lck_stat_uid=$foreign_lck_uid ;;
			timeout) lck_flock_fail=1 ;;
		esac
		status=0
		mfail_log=$(umask 000; PATH="$metric_lck_bin:$PATH" \
			LCK_STAT_TARGET=$metric_lock LCK_STAT_MARKER=$metric_lck_bin/stat.log LCK_STAT_UID=$lck_stat_uid \
			LCK_FLOCK_LOG=$metric_lck_bin/flock.log LCK_FLOCK_DIR=$metric_lck LCK_FLOCK_FAIL=$lck_flock_fail \
			FIND_SHIM_ROOT=$dir2 CLEAN_SHIM_STATUS=$backend_status \
			TMPCLEANER_METRICS=$metric_target TMPCLEANER_CONF=$conf2 \
			sh "$here/tmpcleaner" 2>&1 >/dev/null) || status=$?
		if [ "$status" -ne "$backend_status" ] ||
			[ "$(printf '%s\n' "$mfail_log" | grep -c 'tmpcleaner: cannot write metrics')" -ne 1 ] ||
			[ -L "$metric_target" ] || [ ! -f "$metric_target" ] ||
			! cmp -s "$metric_lck_bin/expected.prom" "$metric_target" ||
			[ -n "$(find "$metric_lck" -name '.tmpcleaner.*' -print -quit)" ]; then
			echo "FAIL: .lck guard ($lck_case, status $backend_status) must warn once, preserve status and .prom, and leave no temp files"
			fail=1
		fi
		case "$lck_case" in
			symlink)
				if [ ! -L "$metric_lock" ] || [ "$(readlink "$metric_lock")" != symlink-target ] ||
					[ ! -f "$metric_lck/symlink-target/sentinel" ] ||
					[ -e "$metric_lck_bin/stat.log" ] || [ -e "$metric_lck_bin/flock.log" ]; then
					echo "FAIL: symlinked .lck must be rejected before stat or flock without altering the link (status $backend_status)"
					fail=1
				fi ;;
			regular)
				if [ -L "$metric_lock" ] || [ ! -f "$metric_lock" ] ||
					[ "$(cat "$metric_lock")" != not-a-lock-dir ] ||
					[ -e "$metric_lck_bin/stat.log" ] || [ -e "$metric_lck_bin/flock.log" ]; then
					echo "FAIL: regular-file .lck must be rejected before stat or flock without altering the file (status $backend_status)"
					fail=1
				fi ;;
			foreign)
				if [ -L "$metric_lock" ] || [ ! -d "$metric_lock" ] ||
					[ ! -f "$metric_lck_bin/stat.log" ] ||
					! grep -Fxq -- "-c %u -- $metric_lock" "$metric_lck_bin/stat.log" ||
					[ -e "$metric_lck_bin/flock.log" ]; then
					echo "FAIL: foreign-owned .lck must be rejected after stat ownership check without calling flock (status $backend_status)"
					fail=1
				fi ;;
			timeout)
				if [ -L "$metric_lock" ] || [ ! -d "$metric_lock" ] ||
					[ "$(stat -c %a "$metric_lock")" != 700 ] ||
					[ ! -f "$metric_lck_bin/stat.log" ] ||
					! grep -Fxq -- "-c %u -- $metric_lock" "$metric_lck_bin/stat.log" ||
					[ ! -f "$metric_lck_bin/flock.log" ] ||
					[ "$(wc -l < "$metric_lck_bin/flock.log")" -ne 1 ] ||
					! grep -Eq '^wait=1 mtmp=1 ' "$metric_lck_bin/flock.log"; then
					echo "FAIL: metrics flock timeout must use mode 0700 .lck, pass -w 10, and clean up the staged temp file (status $backend_status)"
					fail=1
				fi ;;
		esac
	done
done
rm -rf "$metric_lck" "$metric_lck_bin"

# The three-way config upgrade that decides whether a reinstall keeps or replaces
# an admin's exclusions.
confdir=$(mktemp -d "$cfg/install-conf.XXXXXX")
confsource=$confdir/source
confdest="$confdir/stage safe"
confpath="$confdest/target [safe]"
mkdir "$confsource"
cp "$here/Makefile" "$here/tmpcleaner.conf" "$confsource"

# Relative install paths must fail before either install target writes anything.
mkdir "$confdir/cwd"
for conf_target in install-conf install; do
	for relative_path in BINDIR=rel/bin CONFDIR=rel/conf UNITDIR=rel/units; do
		path_var=${relative_path%%=*}
		status=0
		conf_log=$(cd "$confdir/cwd" && make -s -C "$confsource" "$conf_target" \
			DESTDIR="$confdest" "$relative_path" 2>&1) || status=$?
		if [ "$status" -eq 0 ] ||
			! printf '%s\n' "$conf_log" | grep -Fq "$path_var must be absolute" ||
			[ -e "$confdest" ] || [ -e "${confdest}rel" ] ||
			[ -e "$confdest/rel" ] || [ -e "$confdir/cwd/rel" ] || [ -e "$confsource/rel" ]; then
			echo "FAIL: $conf_target must reject relative $path_var before writing files"
			fail=1
		fi
	done
done

# Reject every relative uninstall path before removing any staged or cwd files.
for relative_path in BINDIR=rel/bin CONFDIR=rel UNITDIR=rel/units; do
	path_var=${relative_path%%=*}
	uninstall_root=$(mktemp -d "$confdir/uninstall.XXXXXX")
	uninstall_dest=$uninstall_root/stage
	uninstall_bin=/bin uninstall_conf=/conf uninstall_units=/units
	case "$path_var" in
		BINDIR) uninstall_bin=rel/bin ;;
		CONFDIR) uninstall_conf=rel ;;
		UNITDIR) uninstall_units=rel/units ;;
	esac
	mkdir -p "$uninstall_dest$uninstall_conf/tmpcleaner.conf.d" "$uninstall_dest$uninstall_units" \
		"$uninstall_dest$uninstall_bin" "$uninstall_root/cwd/rel"
	touch "$uninstall_dest$uninstall_conf/tmpcleaner.conf" "$uninstall_dest$uninstall_conf/tmpcleaner.conf.default" \
		"$uninstall_dest$uninstall_conf/tmpcleaner.conf.new" "$uninstall_dest$uninstall_conf/tmpcleaner.conf.d/local.conf" \
		"$uninstall_dest$uninstall_units/tmpcleaner.service" "$uninstall_dest$uninstall_units/tmpcleaner.timer" \
		"$uninstall_dest$uninstall_bin/tmpcleaner" "$uninstall_root/cwd/rel/tmpcleaner.conf"
	cp -R "$uninstall_root" "$uninstall_root.expected"
	status=0
	conf_log=$(cd "$uninstall_root/cwd" && make -s -f "$confsource/Makefile" uninstall \
		DESTDIR="$uninstall_dest" BINDIR="$uninstall_bin" CONFDIR="$uninstall_conf" UNITDIR="$uninstall_units" 2>&1) || status=$?
	if [ "$status" -eq 0 ] ||
		! printf '%s\n' "$conf_log" | grep -Fq "$path_var must be absolute" ||
		! diff -r "$uninstall_root.expected" "$uninstall_root" >/dev/null; then
		echo "FAIL: uninstall must reject relative $path_var before removing files"
		fail=1
	fi
	rm -rf "$uninstall_root" "$uninstall_root.expected"
done

make -s -C "$confsource" install-conf DESTDIR="$confdest" CONFDIR='/target [safe]' >/dev/null
cmp -s "$confpath/tmpcleaner.conf" "$here/tmpcleaner.conf" || {
	echo "FAIL: initial install should create tmpcleaner.conf matching shipped file"
	fail=1
}
cmp -s "$confpath/tmpcleaner.conf.default" "$here/tmpcleaner.conf" || {
	echo "FAIL: initial install should create tmpcleaner.conf.default matching shipped file"
	fail=1
}
[ -d "$confpath/tmpcleaner.conf.d" ] || {
	echo "FAIL: initial install should create tmpcleaner.conf.d"
	fail=1
}
[ -z "$(find "$confpath/tmpcleaner.conf.d" -mindepth 1 -print -quit)" ] || {
	echo "FAIL: initial install should leave tmpcleaner.conf.d empty"
	fail=1
}

printf 'd /tmp - - - 12h\nx /tmp/previous-exclusion\n' > "$confpath/tmpcleaner.conf"
cp "$confpath/tmpcleaner.conf" "$confpath/tmpcleaner.conf.default"

# Pause each copy after the cleanup rule, let a reader open the live policy, then fail the copy.
copy_shims=$confdir/copy-shims
mkdir "$copy_shims"
mkfifo "$copy_shims/reader"
cat > "$copy_shims/install" <<SHIM
#!/bin/sh
src= dest=
for arg do
	src=\$dest
	dest=\$arg
done
if [ -f "\$src" ]; then
	if [ -f "$copy_shims/skip-first" ]; then
		rm "$copy_shims/skip-first"
	else
		sed '/^d /q' "\$src" > "\$dest" || exit 1
		cat "$copy_shims/reader" > "\$COPY_OBSERVED"
		exit 1
	fi
fi
exec "$(command -v install)" "\$@"
SHIM
chmod +x "$copy_shims/install"
for copy in first second; do
	copy_dest=$confdir/copy-$copy
	mkdir "$copy_dest"
	cp -R "$confpath" "$copy_dest/conf"
	[ "$copy" = first ] || touch "$copy_shims/skip-first"
	# Opening the FIFO blocks before cat opens the live name. The shim waits for EOF.
	cat "$copy_dest/conf/tmpcleaner.conf" > "$copy_shims/reader" &
	reader=$!
	pids="$pids $reader"
	status=0
	PATH="$copy_shims:$PATH" COPY_OBSERVED="$copy_dest/observed" make -s -C "$confsource" install-conf \
		DESTDIR="$copy_dest" CONFDIR=/conf > "$copy_dest/log" 2>&1 || status=$?
	# Release the reader if installation failed before reaching the shim.
	kill "$reader" 2>/dev/null || :
	wait "$reader" 2>/dev/null || :
	forget_pid "$reader"
	if [ "$status" -eq 0 ] || ! cmp -s "$confpath/tmpcleaner.conf" "$copy_dest/observed" ||
		! diff -r "$confpath" "$copy_dest/conf" >/dev/null; then
		echo "FAIL: interrupted $copy config copy must preserve the complete policy for readers and retries"
		fail=1
	fi
done

make -s -C "$confsource" install-conf DESTDIR="$confdest" CONFDIR='/target [safe]' >/dev/null
cmp -s "$confpath/tmpcleaner.conf" "$here/tmpcleaner.conf" || {
	echo "FAIL: unedited upgrade should update tmpcleaner.conf to shipped file"
	fail=1
}
[ ! -e "$confpath/tmpcleaner.conf.new" ] || {
	echo "FAIL: unedited upgrade should not create tmpcleaner.conf.new"
	fail=1
}

printf 'x /tmp/local-rule\n' >> "$confpath/tmpcleaner.conf"
printf 'x /tmp/local-dropin\n' > "$confpath/tmpcleaner.conf.d/local.conf"
make -s -C "$confsource" install-conf DESTDIR="$confdest" CONFDIR='/target [safe]' >/dev/null
grep -Fxq 'x /tmp/local-rule' "$confpath/tmpcleaner.conf" || {
	echo "FAIL: local rule should survive reinstall"
	fail=1
}
grep -Fxq 'x /tmp/local-dropin' "$confpath/tmpcleaner.conf.d/local.conf" || {
	echo "FAIL: drop-in exclusions should survive reinstall"
	fail=1
}
cmp -s "$confpath/tmpcleaner.conf.new" "$here/tmpcleaner.conf" || {
	echo "FAIL: edited reinstall should create tmpcleaner.conf.new matching shipped file"
	fail=1
}

# Staged install-conf without diffutils: shims for cmp and diff exit 127.
nodiff_dest="$confdir/nodiff stage"
nodiff_path="$nodiff_dest/target [safe]"
nodiff_shims="$confdir/nodiff-shims"
mkdir -p "$nodiff_shims"
printf '#!/bin/sh\nexit 127\n' > "$nodiff_shims/cmp"
printf '#!/bin/sh\nexit 127\n' > "$nodiff_shims/diff"
chmod +x "$nodiff_shims/cmp" "$nodiff_shims/diff"

PATH="$nodiff_shims:$PATH" make -s -C "$confsource" install-conf DESTDIR="$nodiff_dest" CONFDIR='/target [safe]' >/dev/null

sed '$d' "$here/tmpcleaner.conf" > "$nodiff_path/tmpcleaner.conf"
cp "$nodiff_path/tmpcleaner.conf" "$nodiff_path/tmpcleaner.conf.default"
conf_log=$(PATH="$nodiff_shims:$PATH" make -s -C "$confsource" install-conf DESTDIR="$nodiff_dest" CONFDIR='/target [safe]' 2>&1)
cmp -s "$nodiff_path/tmpcleaner.conf" "$here/tmpcleaner.conf" || {
	echo "FAIL: unedited upgrade without diffutils should update tmpcleaner.conf to shipped file"
	fail=1
}
[ ! -e "$nodiff_path/tmpcleaner.conf.new" ] || {
	echo "FAIL: unedited upgrade without diffutils should not create tmpcleaner.conf.new"
	fail=1
}
if printf '%s\n' "$conf_log" | grep -Fq "local changes"; then
	echo "FAIL: unedited upgrade without diffutils should not print merge notice"
	fail=1
fi

printf 'x /tmp/local-rule\n' >> "$nodiff_path/tmpcleaner.conf"
PATH="$nodiff_shims:$PATH" make -s -C "$confsource" install-conf DESTDIR="$nodiff_dest" CONFDIR='/target [safe]' >/dev/null
grep -Fxq 'x /tmp/local-rule' "$nodiff_path/tmpcleaner.conf" || {
	echo "FAIL: local rule should survive reinstall without diffutils"
	fail=1
}
cmp -s "$nodiff_path/tmpcleaner.conf.new" "$here/tmpcleaner.conf" || {
	echo "FAIL: edited reinstall without diffutils should create tmpcleaner.conf.new matching shipped file"
	fail=1
}

# A failed checksum must leave the edited config, saved default and pending merge intact.
cat > "$nodiff_shims/sha256sum" <<SHIM
#!/bin/sh
case "\$SHA256SUM_SHIM_FAIL" in
	all) exit 1 ;;
	empty) exit 0 ;;
esac
# The selected input reports failure even though it produced a digest.
"$(command -v sha256sum)" "\$@" || exit 1
[ ! /dev/stdin -ef "\$SHA256SUM_SHIM_FAIL" ]
SHIM
chmod +x "$nodiff_shims/sha256sum"
checksum_expected=$confdir/checksum-expected
cp -R "$nodiff_path" "$checksum_expected"
printf '# Previous default\n' > "$checksum_expected/tmpcleaner.conf.default"
printf '# Pending merge\n' > "$checksum_expected/tmpcleaner.conf.new"
for checksum_fail in "$nodiff_path/tmpcleaner.conf" "$nodiff_path/tmpcleaner.conf.default" \
	"$confsource/tmpcleaner.conf" all empty; do
	cp -R "$checksum_expected/." "$nodiff_path"
	status=0
	conf_log=$(SHA256SUM_SHIM_FAIL="$checksum_fail" PATH="$nodiff_shims:$PATH" make -s -C "$confsource" install-conf \
		DESTDIR="$nodiff_dest" CONFDIR='/target [safe]' 2>&1) || status=$?
	if [ "$status" -eq 0 ] || ! printf '%s\n' "$conf_log" | grep -Fq 'cannot compute checksum' ||
		! diff -r "$checksum_expected" "$nodiff_path" >/dev/null; then
		echo "FAIL: checksum failure ($checksum_fail) should abort the upgrade and preserve the config files"
		fail=1
	fi
done
[ -z "$(find "$confsource" -mindepth 1 ! -name Makefile ! -name tmpcleaner.conf -print -quit)" ] || {
	echo "FAIL: config install should not create files in the source directory"
	fail=1
}
rm -rf "$confdir"

# Staged install (package build): honors DESTDIR, PREFIX and UNITDIR, rewrites
# ExecStart in the installed unit, and never invokes systemctl.
staged=$(mktemp -d "$cfg/install.XXXXXX")
staged_dest="$staged/root safe"
staged_units="/usr/lib/systemd units"
mkdir "$staged/fakes"
cat > "$staged/fakes/systemctl" <<'SHIM'
#!/bin/sh
set -eu
staged=${0%/fakes/systemctl}
printf '%s\n' "$*" >> "$staged/systemctl.log"
[ "$*" != "${SYSTEMCTL_FAIL:-}" ] || exit 1
case "$*" in
	'disable tmpcleaner.timer') [ "$2" != "${SYSTEMCTL_ABSENT:-}" ] || exit 1 ;;
	'disable --now tmpcleaner.timer'|'stop tmpcleaner.timer'|'stop tmpcleaner.service')
		unit=${3:-$2}
		[ "$unit" != "${SYSTEMCTL_ABSENT:-}" ] || exit 5
		if [ "$unit" = tmpcleaner.service ] && [ -e "$staged/$unit.active" ]; then
			# An active cleaner must still have its files when its stop job completes.
			[ ! -e "$staged/tmpcleaner.timer.active" ] && [ -x "$BINDIR/tmpcleaner" ] &&
				[ -f "$UNITDIR/tmpcleaner.service" ] && [ -f "$UNITDIR/tmpcleaner.timer" ] &&
				[ -f "$CONFDIR/tmpcleaner.conf.default" ] || exit 1
		fi
		rm -f "$staged/$unit.active" ;;
	'show -p LoadState --value '*)
		if [ "$5" = "${SYSTEMCTL_ABSENT:-}" ]; then echo not-found; else echo loaded; fi ;;
	'show -p ActiveState --value '*)
		if [ -e "$staged/$5.active" ]; then echo active; else echo inactive; fi ;;
	daemon-reload|'enable --now tmpcleaner.timer') ;;
	*) exit 64 ;;
esac
SHIM
chmod +x "$staged/fakes/systemctl"
PATH="$staged/fakes:$PATH" make -s -C "$here" install DESTDIR="$staged_dest" PREFIX=/usr UNITDIR="$staged_units" >/dev/null
[ -x "$staged_dest/usr/bin/tmpcleaner" ] || {
	echo "FAIL: staged install should install executable /usr/bin/tmpcleaner"
	fail=1
}
if ! grep -Fxq 'ExecStart="/usr/bin/tmpcleaner"' "$staged_dest$staged_units/tmpcleaner.service" ||
	grep -Fq '/usr/local' "$staged_dest$staged_units/tmpcleaner.service"; then
	echo "FAIL: staged install should rewrite ExecStart to /usr/bin/tmpcleaner"
	fail=1
fi
if grep -q TMPCLEANER_CONF "$staged_dest$staged_units/tmpcleaner.service"; then
	echo "FAIL: an install with the default CONFDIR must not set TMPCLEANER_CONF"
	fail=1
fi
PATH="$staged/fakes:$PATH" make -s -C "$here" install DESTDIR="$staged/custom-conf" PREFIX=/usr \
	UNITDIR=/units CONFDIR='/opt/my 50%conf' >/dev/null
if [ "$(grep TMPCLEANER_CONF "$staged/custom-conf/units/tmpcleaner.service")" != \
	'Environment="TMPCLEANER_CONF=/opt/my 50%%conf/tmpcleaner.conf"' ]; then
	echo "FAIL: an install with a custom CONFDIR must point the unit at its config"
	fail=1
fi
[ -f "$staged_dest$staged_units/tmpcleaner.timer" ] || {
	echo "FAIL: staged install should install tmpcleaner.timer"
	fail=1
}
[ -f "$staged_dest/etc/tmpcleaner/tmpcleaner.conf" ] || {
	echo "FAIL: staged install should install /etc/tmpcleaner/tmpcleaner.conf"
	fail=1
}
[ -d "$staged_dest/etc/tmpcleaner/tmpcleaner.conf.d" ] || {
	echo "FAIL: staged install should install /etc/tmpcleaner/tmpcleaner.conf.d"
	fail=1
}
[ -z "$(find "$staged_dest/etc/tmpcleaner/tmpcleaner.conf.d" -mindepth 1 -print -quit)" ] || {
	echo "FAIL: staged install should leave /etc/tmpcleaner/tmpcleaner.conf.d empty"
	fail=1
}
[ ! -e "$staged/systemctl.log" ] || {
	echo "FAIL: staged install must not call systemctl"
	fail=1
}
PATH="$staged/fakes:$PATH" make -s -C "$here" uninstall DESTDIR="$staged_dest" PREFIX=/usr UNITDIR="$staged_units" >/dev/null
if [ -e "$staged_dest/usr/bin/tmpcleaner" ] ||
	[ -e "$staged_dest$staged_units/tmpcleaner.service" ] ||
	[ -e "$staged_dest$staged_units/tmpcleaner.timer" ] ||
	[ -e "$staged_dest/etc/tmpcleaner/tmpcleaner.conf.default" ] ||
	[ ! -f "$staged_dest/etc/tmpcleaner/tmpcleaner.conf" ] ||
	[ ! -d "$staged_dest/etc/tmpcleaner/tmpcleaner.conf.d" ]; then
	echo "FAIL: staged uninstall should remove binary, units and .default while keeping config and drop-ins by default"
	fail=1
fi
PATH="$staged/fakes:$PATH" make -s -C "$here" uninstall KEEP_CONFIG=0 DESTDIR="$staged_dest" PREFIX=/usr UNITDIR="$staged_units" >/dev/null
if [ -e "$staged_dest/etc/tmpcleaner" ]; then
	echo "FAIL: staged uninstall with KEEP_CONFIG=0 should remove CONFDIR"
	fail=1
fi
[ ! -e "$staged/systemctl.log" ] || {
	echo "FAIL: staged uninstall must not call systemctl"
	fail=1
}

# Spaced uninstall paths stay single operands. Run from an owned directory so
# even the old split relative operands can only reach disposable fixtures.
for uninstall_case in confdir destdir; do
	uninstall_root=$(mktemp -d "$cfg/uninstall.XXXXXX")
	uninstall_work=$uninstall_root/work
	if [ "$uninstall_case" = confdir ]; then
		uninstall_dest=$uninstall_root/stage
		uninstall_conf='/target safe' uninstall_units='/units safe' uninstall_bin='/bin safe'
		uninstall_prefix=$uninstall_dest/target
	else
		uninstall_dest="$uninstall_root/stage safe"
		uninstall_conf=/target uninstall_units=/units uninstall_bin=/bin
		uninstall_prefix=$uninstall_root/stage
	fi
	mkdir -p "$uninstall_dest$uninstall_conf/tmpcleaner.conf.d" "$uninstall_dest$uninstall_units" "$uninstall_dest$uninstall_bin" \
		"$uninstall_prefix" "$uninstall_work/safe/target" "$uninstall_work/safe/units" "$uninstall_work/safe/bin" "$uninstall_root/shim"
	touch "$uninstall_dest$uninstall_conf/real.conf" "$uninstall_dest$uninstall_conf/tmpcleaner.conf" \
		"$uninstall_dest$uninstall_conf/tmpcleaner.conf.default" "$uninstall_dest$uninstall_conf/tmpcleaner.conf.new" \
		"$uninstall_dest$uninstall_conf/tmpcleaner.conf.d/x.conf" "$uninstall_dest$uninstall_units/tmpcleaner.service" \
		"$uninstall_dest$uninstall_units/tmpcleaner.timer" "$uninstall_dest$uninstall_bin/tmpcleaner" \
		"$uninstall_prefix/unrelated" "$uninstall_work/safe/unrelated" "$uninstall_work/safe/target/unrelated" \
		"$uninstall_work/safe/units/tmpcleaner.service" "$uninstall_work/safe/units/tmpcleaner.timer" "$uninstall_work/safe/bin/tmpcleaner"
	cat > "$uninstall_root/shim/systemctl" <<'SHIM'
#!/bin/sh
: > "$UNINSTALL_SYSTEMCTL_MARKER"
exit 1
SHIM
	chmod +x "$uninstall_root/shim/systemctl"
	status=0
	(cd "$uninstall_work" && PATH="$uninstall_root/shim:$PATH" UNINSTALL_SYSTEMCTL_MARKER=$uninstall_root/systemctl.called \
		make -s -f "$here/Makefile" uninstall KEEP_CONFIG=0 DESTDIR="$uninstall_dest" CONFDIR="$uninstall_conf" \
		UNITDIR="$uninstall_units" BINDIR="$uninstall_bin") > "$uninstall_root/log" 2>&1 || status=$?
	if [ "$status" -ne 0 ] || [ ! -d "$uninstall_dest$uninstall_conf" ] || [ ! -e "$uninstall_dest$uninstall_conf/real.conf" ] ||
		[ -e "$uninstall_dest$uninstall_conf/tmpcleaner.conf" ] || [ -e "$uninstall_dest$uninstall_conf/tmpcleaner.conf.default" ] ||
		[ -e "$uninstall_dest$uninstall_conf/tmpcleaner.conf.new" ] || [ -e "$uninstall_dest$uninstall_conf/tmpcleaner.conf.d" ] ||
		[ -e "$uninstall_dest$uninstall_units/tmpcleaner.service" ] || [ -e "$uninstall_dest$uninstall_units/tmpcleaner.timer" ] ||
		[ -e "$uninstall_dest$uninstall_bin/tmpcleaner" ] || [ -e "$uninstall_root/systemctl.called" ] ||
		[ ! -e "$uninstall_prefix/unrelated" ] || [ ! -e "$uninstall_work/safe/unrelated" ] ||
		[ ! -e "$uninstall_work/safe/target/unrelated" ] || [ ! -e "$uninstall_work/safe/units/tmpcleaner.service" ] ||
		[ ! -e "$uninstall_work/safe/units/tmpcleaner.timer" ] || [ ! -e "$uninstall_work/safe/bin/tmpcleaner" ]; then
		echo "FAIL: staged uninstall must preserve path boundaries and skip systemctl ($uninstall_case)"
		fail=1
	fi
	rm -rf "$uninstall_root"
done

# A sibling sharing DESTDIR's name prefix is outside it. Check the whole fixture
# so a late refusal cannot hide an earlier config write or unit removal.
for link_operation in install-conf install uninstall purge; do
	link_goal=$link_operation
	link_keep=1
	if [ "$link_operation" = purge ]; then link_goal=uninstall; link_keep=0; fi
	link_paths='conf conf/tmpcleaner.conf.default'
	if [ "$link_operation" != uninstall ]; then
		link_paths="$link_paths conf/tmpcleaner.conf conf/tmpcleaner.conf.new conf/tmpcleaner.conf.d"
	fi
	if [ "$link_goal" != install-conf ]; then
		link_paths="$link_paths bin bin/tmpcleaner units units/tmpcleaner.service units/tmpcleaner.timer"
	fi
	for link_path in $link_paths; do
		link_root=$(mktemp -d "$staged/escape.XXXXXX")
		link_dest=$link_root/stage
		link_outside=$link_root/stage-other
		mkdir -p "$link_dest/conf/tmpcleaner.conf.d" "$link_dest/units" "$link_dest/bin" "$link_outside"
		chmod 700 "$link_dest/conf/tmpcleaner.conf.d"
		printf 'local config\n' > "$link_dest/conf/tmpcleaner.conf"
		touch "$link_dest/conf/tmpcleaner.conf.default" "$link_dest/conf/unrelated.conf" \
			"$link_dest/conf/tmpcleaner.conf.new" "$link_dest/conf/tmpcleaner.conf.d/local.conf" \
			"$link_dest/units/tmpcleaner.service" "$link_dest/units/tmpcleaner.timer" "$link_dest/bin/tmpcleaner"
		mv "$link_dest/$link_path" "$link_outside/target"
		ln -s "$link_outside/target" "$link_dest/$link_path"
		if [ "$link_path" = bin ]; then
			# The outside directory entry can itself point back into the stage.
			mv "$link_outside/target/tmpcleaner" "$link_dest/original"
			ln -s "$link_dest/original" "$link_outside/target/tmpcleaner"
		fi
		cp -a "$link_root" "$link_root.expected"
		status=0
		PATH="$staged/fakes:$PATH" make -s -C "$here" "$link_goal" DESTDIR="$link_dest" \
			BINDIR=/bin CONFDIR=/conf UNITDIR=/units KEEP_CONFIG="$link_keep" >/dev/null 2>&1 || status=$?
		if [ "$status" -eq 0 ] || ! diff -r --no-dereference "$link_root.expected" "$link_root" >/dev/null ||
			[ "$(stat -Lc %a "$link_dest/conf/tmpcleaner.conf.d")" != 700 ] ||
			[ -e "$staged/systemctl.log" ]; then
			echo "FAIL: staged $link_operation must refuse escaping $link_path before changing files"
			fail=1
		fi
		rm -rf "$link_root" "$link_root.expected"
	done
done

# Install and purge through internal links, including a symlink naming DESTDIR.
link_root=$(mktemp -d "$staged/internal.XXXXXX")
link_dest=$link_root/stage
mkdir -p "$link_root/real/config" "$link_root/real/programs" "$link_root/real/services"
ln -s real "$link_dest"
ln -s config "$link_dest/conf"
ln -s "$link_root/real/programs" "$link_dest/bin"
ln -s services "$link_dest/units"
touch "$link_dest/config/unrelated.conf"
cp -a "$link_root/real" "$link_root/expected"
PATH="$staged/fakes:$PATH" make -s -C "$here" install DESTDIR="$link_dest" \
	BINDIR=/bin CONFDIR=/conf UNITDIR=/units ENABLE_TIMER=1 >/dev/null
if [ ! -x "$link_dest/programs/tmpcleaner" ] || [ ! -f "$link_dest/services/tmpcleaner.service" ] ||
	! cmp -s "$here/tmpcleaner.timer" "$link_dest/services/tmpcleaner.timer" ||
	! cmp -s "$here/tmpcleaner.conf" "$link_dest/config/tmpcleaner.conf" ||
	! cmp -s "$here/tmpcleaner.conf" "$link_dest/config/tmpcleaner.conf.default" ||
	[ ! -d "$link_dest/config/tmpcleaner.conf.d" ] || [ -e "$staged/systemctl.log" ]; then
	echo 'FAIL: staged install must install through internal directory links and skip systemctl'
	fail=1
fi
touch "$link_dest/config/tmpcleaner.conf.new" "$link_dest/config/tmpcleaner.conf.d/local.conf"
PATH="$staged/fakes:$PATH" make -s -C "$here" uninstall DESTDIR="$link_dest" KEEP_CONFIG=0 \
	BINDIR=/bin CONFDIR=/conf UNITDIR=/units >/dev/null
if [ ! -L "$link_dest" ] || ! diff -r --no-dereference "$link_root/expected" "$link_root/real" >/dev/null ||
	[ -e "$staged/systemctl.log" ]; then
	echo 'FAIL: staged purge must preserve internal directory links and unrelated files and skip systemctl'
	fail=1
fi
rm -rf "$link_root"

for staged_timer in 0 1; do
	PATH="$staged/fakes:$PATH" make -s -C "$here" install "ENABLE_TIMER=$staged_timer" \
		DESTDIR="$staged_dest" PREFIX=/usr UNITDIR="$staged_units" >/dev/null
	if [ ! -x "$staged_dest/usr/bin/tmpcleaner" ] || [ ! -f "$staged_dest$staged_units/tmpcleaner.service" ] ||
		[ ! -f "$staged_dest$staged_units/tmpcleaner.timer" ] || [ ! -f "$staged_dest/etc/tmpcleaner/tmpcleaner.conf" ] ||
		[ -e "$staged/systemctl.log" ]; then
		echo "FAIL: staged install with ENABLE_TIMER=$staged_timer must install files without service actions"
		fail=1
	fi
done
mkdir "$staged_dest/etc/tmpcleaner/local dir"
printf 'local\000bytes\n' > "$staged_dest/etc/tmpcleaner/local dir/notes"
printf 'pending defaults\n' > "$staged_dest/etc/tmpcleaner/tmpcleaner.conf.new"
cp -a "$staged_dest/etc/tmpcleaner" "$staged/config.expected"
rm "$staged/config.expected/tmpcleaner.conf.default"
PATH="$staged/fakes:$PATH" make -s -C "$here" uninstall KEEP_CONFIG=1 \
	DESTDIR="$staged_dest" PREFIX=/usr UNITDIR="$staged_units" >/dev/null
if ! diff -r "$staged/config.expected" "$staged_dest/etc/tmpcleaner" >/dev/null ||
	[ -e "$staged_dest/usr/bin/tmpcleaner" ] || [ -e "$staged_dest$staged_units/tmpcleaner.service" ] ||
	[ -e "$staged_dest$staged_units/tmpcleaner.timer" ] || [ -e "$staged/systemctl.log" ]; then
	echo 'FAIL: staged KEEP_CONFIG=1 must preserve the config tree except .default and remove binary/units without service actions'
	fail=1
fi

# Invalid executable paths fail generation before installing binary or units.
for bad_bin in "$staged/bad'quote" "$staged/bad\"quote" "$staged/bad\\slash" \
	"$staged/bad${tab}tab" "$staged/bad$(printf '\001')control" "$staged/bad$(printf '\177')delete" \
	"$staged/bad${nl}newline" relative/bin; do
	status=0
	PATH="$staged/fakes:$PATH" make -s -C "$here" install DESTDIR="$staged/refused" BINDIR="$bad_bin" \
		CONFDIR=/conf UNITDIR=/units > "$staged/refused.log" 2>&1 || status=$?
	if [ "$status" -eq 0 ] || [ -e "$staged/refused$bad_bin/tmpcleaner" ] ||
		[ -e "$staged/refused/units/tmpcleaner.service" ] || [ -e "$staged/systemctl.log" ] ||
		! grep -Eq 'BINDIR must be absolute|paths cannot contain newlines' "$staged/refused.log"; then
		echo 'FAIL: unsupported executable path must fail clearly before binary/unit installation'
		fail=1
	fi
done
status=0
PATH="$staged/fakes:$PATH" make -s -C "$here" install DESTDIR="$staged/refused-conf" BINDIR=/bin \
	CONFDIR=relative/conf UNITDIR=/units > "$staged/refused.log" 2>&1 || status=$?
if [ "$status" -eq 0 ] || [ -e "$staged/refused-conf/bin/tmpcleaner" ] ||
	[ -e "$staged/refused-conf/units/tmpcleaner.service" ] ||
	! grep -q 'CONFDIR must be absolute' "$staged/refused.log"; then
	echo 'FAIL: a relative CONFDIR must fail clearly before binary/unit installation'
	fail=1
fi
previous_config=$staged/previous-config
mkdir "$staged/failing-tools" "$previous_config"
printf '#!/bin/sh\nexit 17\n' > "$staged/failing-tools/gawk"
chmod +x "$staged/failing-tools/gawk"
printf 'd /tmp - - - 12h\nx /tmp/previous-exclusion\n' > "$previous_config/tmpcleaner.conf"
cp "$previous_config/tmpcleaner.conf" "$previous_config/tmpcleaner.conf.default"
for extra_goal in '' install-conf; do
	failed_dest=$staged/generator-failed${extra_goal:+-both}
	mkdir "$failed_dest"
	cp -R "$previous_config" "$failed_dest/conf"
	status=0
	PATH="$staged/failing-tools:$staged/fakes:$PATH" make -s -j2 -C "$here" ${extra_goal:+"$extra_goal"} install \
		DESTDIR="$failed_dest" BINDIR=/bin CONFDIR=/conf UNITDIR=/units > "$failed_dest.log" 2>&1 || status=$?
	if [ "$status" -eq 0 ] || [ -e "$failed_dest/bin/tmpcleaner" ] ||
		[ -e "$failed_dest/units/tmpcleaner.service" ] || [ -e "$staged/systemctl.log" ] ||
		! diff -r "$previous_config" "$failed_dest/conf" >/dev/null; then
		echo "FAIL: failed unit generation (${extra_goal:+$extra_goal }install) must preserve config and skip binary, unit and service updates"
		fail=1
	fi
done

# Unstaged install/uninstall (empty DESTDIR): invokes systemctl in order and
# honors custom PREFIX, BINDIR, CONFDIR, and UNITDIR without touching source files.
custom_suffix=" '\"\\ %n \$HOME &|;${tab}$(printf '\001')"
custom_bin="$staged/bin %n \$HOME &|;"
custom_conf=$staged/conf$custom_suffix
custom_units=$staged/units$custom_suffix
# GNU make command-line values need each literal dollar doubled.
make_bin=$(printf '%s' "$custom_bin" | sed 's/\$/$$/g')
make_conf=$(printf '%s' "$custom_conf" | sed 's/\$/$$/g')
make_units=$(printf '%s' "$custom_units" | sed 's/\$/$$/g')
PATH="$staged/fakes:$PATH" make -s -C "$here" install \
	PREFIX="$staged/prefix" \
	BINDIR="$make_bin" \
	CONFDIR="$make_conf" \
	UNITDIR="$make_units" >/dev/null
[ -x "$custom_bin/tmpcleaner" ] || {
	echo "FAIL: unstaged install should install executable in custom BINDIR"
	fail=1
}
if command -v systemd-analyze >/dev/null; then
	if ! systemd-analyze verify --man=no "$custom_units/tmpcleaner.service" > "$staged/verify.log" 2>&1; then
		echo 'FAIL: generated service must resolve the literal installed executable'
		cat "$staged/verify.log"
		fail=1
	fi
else
	echo 'SKIP: generated service verification (systemd-analyze unavailable)'
fi
grep -v '^ExecStart=' "$here/tmpcleaner.service" > "$staged/unit.expected"
grep -v '^ExecStart=\|^Environment="TMPCLEANER_CONF=' "$custom_units/tmpcleaner.service" > "$staged/unit.actual"
# systemd decodes \\, \", \xHH and %% inside the quoted value.
conf_line=$(printf '%s' "$custom_conf/tmpcleaner.conf" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/%/%%/g' \
	-e "s/$tab/\\\\x09/g" -e "s/$(printf '\001')/\\\\x01/g")
if [ "$(grep '^Environment="TMPCLEANER_CONF=' "$custom_units/tmpcleaner.service")" != \
	"Environment=\"TMPCLEANER_CONF=$conf_line\"" ]; then
	echo 'FAIL: service generation must encode a custom CONFDIR for systemd'
	fail=1
fi
if ! cmp -s "$staged/unit.expected" "$staged/unit.actual" ||
	[ "$(stat -c %a "$custom_units/tmpcleaner.service")" != 644 ]; then
	echo 'FAIL: service generation must preserve other lines and installation mode'
	fail=1
fi
[ -f "$custom_units/tmpcleaner.timer" ] || {
	echo "FAIL: unstaged install should install tmpcleaner.timer in custom UNITDIR"
	fail=1
}
[ -f "$custom_conf/tmpcleaner.conf" ] || {
	echo "FAIL: unstaged install should install tmpcleaner.conf in custom CONFDIR"
	fail=1
}
if [ ! -f "$staged/systemctl.log" ] ||
	[ "$(cat "$staged/systemctl.log")" != daemon-reload ]; then
	echo "FAIL: unstaged install should only run daemon-reload by default"
	fail=1
fi
: > "$staged/systemctl.log"
PATH="$staged/fakes:$PATH" make -s -C "$here" install ENABLE_TIMER=1 \
	BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" >/dev/null
if [ "$(cat "$staged/systemctl.log")" != "$(printf 'daemon-reload\nenable --now tmpcleaner.timer')" ]; then
	echo 'FAIL: ENABLE_TIMER=1 must run daemon-reload then enable --now tmpcleaner.timer'
	fail=1
fi
printf 'x /tmp/local-install-rule\n' >> "$custom_conf/tmpcleaner.conf"
cp "$custom_conf/tmpcleaner.conf" "$staged/edited.conf"
: > "$staged/systemctl.log"
PATH="$staged/fakes:$PATH" make -s -C "$here" install ENABLE_TIMER=0 \
	BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" >/dev/null
if [ "$(cat "$staged/systemctl.log")" != daemon-reload ] ||
	[ ! -x "$custom_bin/tmpcleaner" ] || [ ! -f "$custom_units/tmpcleaner.service" ] || [ ! -f "$custom_units/tmpcleaner.timer" ] ||
	! cmp -s "$staged/edited.conf" "$custom_conf/tmpcleaner.conf" ||
	! cmp -s "$here/tmpcleaner.conf" "$custom_conf/tmpcleaner.conf.new"; then
	echo 'FAIL: ENABLE_TIMER=0 must install files, preserve edited config and only reload systemd'
	fail=1
fi
for invalid_timer in '' 2 yes '0 1' '1 0' 00; do
	: > "$staged/systemctl.log"
	status=0
	PATH="$staged/fakes:$PATH" make -s -C "$here" install "ENABLE_TIMER=$invalid_timer" \
		BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" > "$staged/invalid-timer.log" 2>&1 || status=$?
	if [ "$status" -eq 0 ] || [ -s "$staged/systemctl.log" ] ||
		! grep -Fq 'ENABLE_TIMER must be 0 or 1' "$staged/invalid-timer.log"; then
		echo 'FAIL: invalid ENABLE_TIMER must fail before service actions'
		fail=1
	fi
done
mkdir "$custom_conf/local dir"
printf 'local\000bytes\n' > "$custom_conf/local dir/notes"
cp -a "$custom_conf" "$staged/custom-config.expected"
for invalid_keep in '' 2 yes '0 1' '1 0' 00; do
	: > "$staged/systemctl.log"
	status=0
	PATH="$staged/fakes:$PATH" make -s -C "$here" uninstall "KEEP_CONFIG=$invalid_keep" \
		BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" > "$staged/invalid-keep.log" 2>&1 || status=$?
	if [ "$status" -eq 0 ] || [ -s "$staged/systemctl.log" ] ||
		[ ! -x "$custom_bin/tmpcleaner" ] || [ ! -f "$custom_units/tmpcleaner.service" ] ||
		[ ! -f "$custom_units/tmpcleaner.timer" ] || ! diff -r "$staged/custom-config.expected" "$custom_conf" >/dev/null ||
		! grep -Fq 'KEEP_CONFIG must be 0 or 1' "$staged/invalid-keep.log"; then
		echo 'FAIL: invalid KEEP_CONFIG must fail before any removal or service action'
		fail=1
	fi
done
for failed_action in 'disable tmpcleaner.timer' 'stop tmpcleaner.timer' 'stop tmpcleaner.service' \
	'show -p ActiveState --value tmpcleaner.service'; do
	: > "$staged/systemctl.log"
	touch "$staged/tmpcleaner.timer.active" "$staged/tmpcleaner.service.active"
	status=0
	PATH="$staged/fakes:$PATH" SYSTEMCTL_FAIL="$failed_action" make -s -C "$here" uninstall KEEP_CONFIG=0 \
		BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" > "$staged/failed-stop.log" 2>&1 || status=$?
	if [ "$status" -eq 0 ] || ! grep -Fxq "$failed_action" "$staged/systemctl.log" ||
		grep -Fxq daemon-reload "$staged/systemctl.log" || [ ! -x "$custom_bin/tmpcleaner" ] ||
		[ ! -f "$custom_units/tmpcleaner.service" ] || [ ! -f "$custom_units/tmpcleaner.timer" ] ||
		! diff -r "$staged/custom-config.expected" "$custom_conf" >/dev/null; then
		echo "FAIL: uninstall must preserve files and skip daemon-reload when systemctl $failed_action fails"
		fail=1
	fi
done
uninstall_actions=$(printf '%s\n' 'disable tmpcleaner.timer' 'stop tmpcleaner.timer' 'stop tmpcleaner.service' daemon-reload)
rm "$staged/custom-config.expected/tmpcleaner.conf.default"
: > "$staged/systemctl.log"
touch "$staged/tmpcleaner.timer.active" "$staged/tmpcleaner.service.active"
PATH="$staged/fakes:$PATH" make -s -C "$here" uninstall \
	BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" >/dev/null
if [ -e "$custom_bin/tmpcleaner" ] || [ -e "$custom_units/tmpcleaner.service" ] ||
	[ -e "$custom_units/tmpcleaner.timer" ] || ! diff -r "$staged/custom-config.expected" "$custom_conf" >/dev/null ||
	[ -e "$staged/tmpcleaner.timer.active" ] || [ -e "$staged/tmpcleaner.service.active" ] ||
	[ "$(sed '/^show /d' "$staged/systemctl.log")" != "$uninstall_actions" ]; then
	echo 'FAIL: unstaged uninstall must stop the timer and active cleaner before removal and preserve the config tree except .default'
	fail=1
fi
PATH="$staged/fakes:$PATH" make -s -C "$here" install \
	BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" >/dev/null
: > "$staged/systemctl.log"
touch "$staged/tmpcleaner.service.active"
PATH="$staged/fakes:$PATH" SYSTEMCTL_ABSENT=tmpcleaner.timer make -s -C "$here" uninstall KEEP_CONFIG=1 \
	BINDIR="$make_bin" CONFDIR="$make_conf" UNITDIR="$make_units" >/dev/null
if [ -e "$custom_bin/tmpcleaner" ] || [ -e "$custom_units/tmpcleaner.service" ] ||
	[ -e "$custom_units/tmpcleaner.timer" ] || ! diff -r "$staged/custom-config.expected" "$custom_conf" >/dev/null ||
	[ -e "$staged/tmpcleaner.service.active" ] ||
	[ "$(sed '/^show /d; /tmpcleaner\.timer$/d' "$staged/systemctl.log")" != "$(printf 'stop tmpcleaner.service\ndaemon-reload')" ]; then
	echo 'FAIL: with an absent timer, KEEP_CONFIG=1 must still stop the cleaner and preserve the config tree except .default'
	fail=1
fi
rm -rf "$custom_conf/local dir"
: > "$staged/systemctl.log"
touch "$staged/tmpcleaner.timer.active"
PATH="$staged/fakes:$PATH" SYSTEMCTL_ABSENT=tmpcleaner.service make -s -C "$here" uninstall \
	ENABLE_TIMER=0 KEEP_CONFIG=0 \
	PREFIX="$staged/prefix" \
	BINDIR="$make_bin" \
	CONFDIR="$make_conf" \
	UNITDIR="$make_units" >/dev/null
if [ -e "$custom_bin/tmpcleaner" ] ||
	[ -e "$custom_units/tmpcleaner.service" ] ||
	[ -e "$custom_units/tmpcleaner.timer" ] ||
	[ -e "$custom_conf" ]; then
	echo "FAIL: unstaged uninstall with KEEP_CONFIG=0 should remove binary, units, and custom CONFDIR"
	fail=1
fi
if [ -e "$staged/tmpcleaner.timer.active" ] ||
	[ "$(sed '/^show /d; /tmpcleaner\.service$/d' "$staged/systemctl.log")" != "$(printf 'disable tmpcleaner.timer\nstop tmpcleaner.timer\ndaemon-reload')" ]; then
	echo 'FAIL: with an absent service, uninstall must still disable and stop the timer before reloading systemd'
	fail=1
fi
grep -Fxq 'ExecStart=/usr/local/bin/tmpcleaner' "$here/tmpcleaner.service" || {
	echo "FAIL: install/uninstall must leave source tmpcleaner.service unchanged"
	fail=1
}
rm -rf "$staged"

setdf ' 50%     -'
preview_root=$(mktemp -d /tmp/tmpcleaner-preview.XXXXXX)
preview_checkout=$preview_root/checkout
preview_work=$preview_root/work
preview_target=$preview_root/target
preview_report=$preview_work/preview.txt
mkdir -p "$preview_checkout" "$preview_work" "$preview_target"
cp "$here/Makefile" "$here/tmpcleaner" "$preview_checkout/"
printf 'previous checkout preview\n' > "$preview_root/preview.expected"
cp "$preview_root/preview.expected" "$preview_checkout/preview.txt"
printf 'd %s - - - amM:12h\n' "$preview_target" > "$preview_work/tmpcleaner.conf"
printf 'stale\n' > "$preview_target/old.txt"
old "$preview_target/old.txt"
make_preview() (
	umask 000
	CAT_SHIM_OUT=/dev/null make -s -C "$preview_work" preview
)
private_preview_report() {
	[ ! -L "$preview_report" ] && [ -f "$preview_report" ] &&
		[ "$(stat -c %a "$preview_report")" = 600 ]
}
cp "$preview_work/tmpcleaner.conf" "$preview_root/linked.conf"
ln -s "$preview_root/linked.conf" "$preview_report"
(
	# Run the fixture from a checkout where the developer already ran make preview.
	here=$preview_checkout
	cd "$here" || exit 1
	cp Makefile tmpcleaner "$preview_work/" || exit 1
	fail=0
	for preview_status in 0 73; do
		status=0
		CLEAN_SHIM_POST_STATUS=$preview_status make_preview > "$preview_root/out" 2> "$preview_root/err" || status=$?
		if [ "$status" -ne 0 ] || ! private_preview_report || [ -s "$preview_root/err" ] ||
			! cmp -s "$preview_work/tmpcleaner.conf" "$preview_root/linked.conf" ||
			! grep -Fq "Would remove \"$preview_target/old.txt\"" "$preview_report" ||
			! grep -q '^tmpcleaner: would remove [1-9][0-9]* files and [0-9][0-9]* directories.*; see preview\.txt$' "$preview_root/out" ||
			[ ! -e "$preview_target/old.txt" ]; then
			echo "FAIL: make preview (rc=$preview_status) must preserve the link target, publish a private report and print the summary"
			fail=1
		fi
		rm -f "$preview_report" || exit 1
	done
	# An inherited TMPCLEANER_CONF_D must not replace the checkout's drop-ins.
	status=0
	TMPCLEANER_CONF_D=$preview_root/missing.d make_preview > "$preview_root/out" 2> "$preview_root/err" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$preview_root/err" ] ||
		! grep -Fq "Would remove \"$preview_target/old.txt\"" "$preview_report"; then
		echo 'FAIL: make preview must ignore an inherited TMPCLEANER_CONF_D and read the checkout configuration'
		fail=1
	fi
	rm -f "$preview_report" || exit 1
	ln -s "$preview_target" "$preview_report" || exit 1
	status=0
	CLEAN_SHIM_STDOUT='fatal preview backend error' CLEAN_SHIM_STATUS=65 \
		make_preview > "$preview_root/out.fail" 2> "$preview_root/err.fail" || status=$?
	if [ "$status" -eq 0 ] || ! private_preview_report || [ -s "$preview_root/out.fail" ] ||
		! grep -Fq 'fatal preview backend error' "$preview_report" ||
		! grep -Fq 'fatal preview backend error' "$preview_root/err.fail" ||
		grep -Fq '; see preview.txt' "$preview_root/err.fail"; then
		echo "FAIL: make preview must publish a private report and dump it to stderr on non-73 backend error"
		fail=1
	fi
	exit "$fail"
) || fail=1
if ! cmp -s "$preview_root/preview.expected" "$preview_checkout/preview.txt"; then
	echo 'FAIL: preview fixtures must preserve the existing checkout report'
	fail=1
fi
rm -rf "$preview_root"
preview_root=

# Exercise package discovery up to the archive mount passed to docker run.
qualify_root=$cfg/qualify-package
archive="$qualify_root/Arch packages/linux-tmpcleaner.pkg.tar.zst"
other_archive=$qualify_root/linux-tmpcleaner-debug.pkg.tar.zst
mkdir -p "$qualify_root/bin" "$qualify_root/Arch packages"
touch "$archive" "$other_archive"
printf '#!/bin/sh\nexit 0\n' > "$qualify_root/bin/aurgen"
cat > "$qualify_root/bin/makepkg" <<'SHIM'
#!/bin/sh
[ "$*" = --packagelist ] || exit 2
printf '%s\n' "$MAKEPKG_LIST"
exit "$MAKEPKG_STATUS"
SHIM
cat > "$qualify_root/bin/docker" <<'SHIM'
#!/bin/sh
case "$1" in
	info|image) exit 0 ;;
	run) printf '%s\n' "$@" > "$DOCKER_RUN_LOG"; exit 42 ;;
	*) exit 1 ;;
esac
SHIM
chmod +x "$qualify_root/bin/aurgen" "$qualify_root/bin/makepkg" "$qualify_root/bin/docker"
qualify_package() {
	PATH="$qualify_root/bin:$PATH" MAKEPKG_LIST=$1 MAKEPKG_STATUS=$2 DOCKER_RUN_LOG=$qualify_root/run \
		sh "$here/tests/qualify-package.sh"
}
if qualify_package "$other_archive" 1 >/dev/null 2>&1 || [ -e "$qualify_root/run" ]; then
	echo 'FAIL: package qualification must reject a failed package list before starting a container'
	fail=1
fi
pkglist=$(printf '%s\n' "$archive.missing" "$archive" "$other_archive")
status=0
qualify_package "$pkglist" 0 >/dev/null 2>&1 || status=$?
if [ "$status" -ne 42 ] || ! grep -Fxq -- "$archive:/pkg/linux-tmpcleaner.pkg.tar:ro" "$qualify_root/run"; then
	echo 'FAIL: package qualification must mount the first existing archive with its complete path'
	fail=1
fi

# post_install text lives in aur/linux-tmpcleaner.install and is printed verbatim.
# Its commands should match the AUR installation example.
timer_unit=$(basename "$here/tmpcleaner.timer")
install_steps=$(gawk '
	/^```sh$/ { block = ""; in_sh = 1; next }
	in_sh && /^```$/ {
		if (block ~ /--suggest-exclusions/) { printf "%s", block; exit }
		in_sh = 0
	}
	in_sh { block = block $0 "\n" }
' "$here/docs/installation.md")
install_status=0
install_out=$(gawk '
	/^post_install\(\)/ { post = 1; next }
	post && /cat <<\047AURGEN_MESSAGES\047/ { msgs = 1; next }
	msgs && /^AURGEN_MESSAGES$/ { exit }
	msgs { print }
' "$here/aur/linux-tmpcleaner.install") || install_status=$?
install_expected=$(printf '%s\n' \
	'tmpcleaner: the timer is not enabled automatically.' \
	'In the editor, remove suggestions for paths you want cleaned.' \
	"$install_steps")
if [ "$install_status" -ne 0 ] || [ "$install_out" != "$install_expected" ]; then
	echo 'FAIL: post_install must print the documented AUR installation sequence'
	fail=1
fi

# Every documented copy of the suggest, review, preview and enable block should repeat
# the sequence tested above, with the source-install path folded to the AUR command name.
for snippet_doc in README.md docs/installation.md docs/what-gets-deleted.md; do
	case $snippet_doc in
	docs/what-gets-deleted.md) snippet_tail=0 ;;
	*) snippet_tail=1 ;;
	esac
	snippet_status=0
	install_steps=$install_steps gawk -v check_tail="$snippet_tail" '
		function keep_start(line) { return line ~ /^[[:space:]]*keep_conf=/ }
		function keep_stop(line) { return line ~ /sudoedit "\$keep_conf" &&$/ }
		BEGIN {
			n = split(ENVIRON["install_steps"], ref, "\n")
			for (i = 1; i <= n; i++) {
				if (!start && keep_start(ref[i])) start = i
				if (start && !stop && keep_stop(ref[i])) stop = i
			}
			if (!start || !stop) bad = 1
			for (i = start; i <= stop; i++) core = core ref[i] "\n"
			for (i = stop + 1; i <= n; i++) tail = tail ref[i] "\n"
		}
		/^```sh$/ { block = ""; in_sh = 1; next }
		in_sh && /^```$/ {
			in_sh = 0
			if (block !~ /--suggest-exclusions/) next
			found++
			m = split(block, got, "\n")
			s = e = 0
			for (i = 1; i < m; i++) {
				if (!s && keep_start(got[i])) s = i
				if (s && !e && keep_stop(got[i])) e = i
			}
			if (!s || !e) { bad = 1; next }
			have = ""
			for (i = s; i <= e; i++) have = have got[i] "\n"
			if (have != core) bad = 1
			if (check_tail) {
				rest = ""
				for (i = e + 1; i < m; i++) rest = rest got[i] "\n"
				if (rest != tail) bad = 1
			}
			next
		}
		in_sh {
			line = $0
			gsub("/usr/local/bin/tmpcleaner", "tmpcleaner", line)
			block = block line "\n"
		}
		END { if (bad || !found || in_sh) exit 1 }
	' "$here/$snippet_doc" || snippet_status=$?
	if [ "$snippet_status" -ne 0 ]; then
		echo "FAIL: $snippet_doc must repeat the tested exclusion setup sequence in every --suggest-exclusions block"
		fail=1
	fi
done

# Exercise aur/linux-tmpcleaner.install migration detection and mask preservation
# hermetically against a temporary fixture root tree.
install_hook_root="$cfg/aur install=hook"
(
	fail=0
	pkg_bin=$install_hook_root/usr/bin/tmpcleaner
	pkg_service=$install_hook_root/usr/lib/systemd/system/tmpcleaner.service
	pkg_timer=$install_hook_root/usr/lib/systemd/system/tmpcleaner.timer
	src_bin=$install_hook_root/usr/local/bin/tmpcleaner
	src_service=$install_hook_root/etc/systemd/system/tmpcleaner.service
	src_timer=$install_hook_root/etc/systemd/system/tmpcleaner.timer
	hook_fixtures=$install_hook_root/fixtures
	hook_out=$hook_fixtures/out
	hook_err=$hook_fixtures/err
	hook_expected=$hook_fixtures/expected

	mkdir -p "$install_hook_root/usr/bin" \
		"$install_hook_root/usr/lib/systemd/system" \
		"$install_hook_root/usr/local/bin" \
		"$install_hook_root/etc/systemd/system" \
		"$hook_fixtures"

	install -m755 -- "$here/tmpcleaner" "$pkg_bin"
	cp -- "$here/tmpcleaner.timer" "$pkg_timer"
	sed 's|^ExecStart=/usr/local/bin/tmpcleaner$|ExecStart="/usr/bin/tmpcleaner"|' \
		"$here/tmpcleaner.service" > "$hook_fixtures/pkg-quoted.service"
	sed 's|^ExecStart=/usr/local/bin/tmpcleaner$|ExecStart=/usr/bin/tmpcleaner|' \
		"$here/tmpcleaner.service" > "$hook_fixtures/pkg-unquoted.service"
	sed 's|^ExecStart=/usr/local/bin/tmpcleaner$|ExecStart="/usr/local/bin/tmpcleaner"|' \
		"$here/tmpcleaner.service" > "$hook_fixtures/src-quoted.service"
	cp -- "$here/tmpcleaner.service" "$hook_fixtures/src-legacy.service"
	if ! grep -Fxq 'ExecStart="/usr/bin/tmpcleaner"' "$hook_fixtures/pkg-quoted.service" ||
		! grep -Fxq 'ExecStart=/usr/bin/tmpcleaner' "$hook_fixtures/pkg-unquoted.service" ||
		! grep -Fxq 'ExecStart="/usr/local/bin/tmpcleaner"' "$hook_fixtures/src-quoted.service" ||
		! grep -Fxq 'ExecStart=/usr/local/bin/tmpcleaner' "$hook_fixtures/src-legacy.service"; then
		echo 'FAIL: could not build AUR install-hook service fixtures'
		exit 1
	fi
	cp -- "$hook_fixtures/pkg-quoted.service" "$pkg_service"

	hook_clear() {
		rm -rf -- "$src_bin" "$src_service" "$src_timer"
	}
	hook_snapshot() {
		for hook_path in "$src_bin" "$src_service" "$src_timer"; do
			if [ -L "$hook_path" ]; then
				printf 'L %s -> %s\n' "$hook_path" "$(readlink -- "$hook_path")"
			elif [ -d "$hook_path" ]; then
				printf 'D %s %s\n' "$hook_path" "$(stat -c '%a' -- "$hook_path")"
			elif [ -f "$hook_path" ]; then
				printf 'F %s %s %s\n' "$hook_path" "$(stat -c '%a:%s' -- "$hook_path")" "$(sha256sum < "$hook_path")"
			elif [ -e "$hook_path" ]; then
				printf 'O %s\n' "$hook_path"
			else
				printf 'M %s\n' "$hook_path"
			fi
		done
	}
	hook_override_line() {
		printf 'Keeping local override %s: it takes precedence over the package. Compare it with your source checkout if migrating.\n' "$1"
	}
	hook_mask_line() {
		printf 'Keeping systemd mask %s in place.\n' "$1"
	}
	hook_warning_block() {
		printf '%s\n' 'WARNING: tmpcleaner source install left in place:' \
			'These files match the default source install and take precedence over the package.' \
			'To migrate, stop any active source timer and service. If replacing an enabled source timer, disable it first.' \
			'Remove only copies you installed from source. Keep any wrapper still used by a local unit.'
		printf '  sudo rm -- %s\n' "$@"
		printf '%s\n' 'Then run sudo systemctl daemon-reload and restore the previous state of any timer you replaced.'
	}
	run_hook_match() (
		TMPCLEANER_INSTALL_ROOT=$install_hook_root
		export TMPCLEANER_INSTALL_ROOT
		# shellcheck source=aur/linux-tmpcleaner.install
		. "$here/aur/linux-tmpcleaner.install"
		matches_source_install "$1"
	)
	check_hook_fn() {
		hook_case=$1
		hook_fn=$2
		hook_root=${3:-$install_hook_root}
		hook_before=$(hook_snapshot)
		hook_status=0
		(
			TMPCLEANER_INSTALL_ROOT=$hook_root
			export TMPCLEANER_INSTALL_ROOT
			# shellcheck source=aur/linux-tmpcleaner.install
			. "$here/aur/linux-tmpcleaner.install"
			"$hook_fn"
		) > "$hook_out" 2> "$hook_err" || hook_status=$?
		hook_after=$(hook_snapshot)
		if [ "$hook_status" -ne 0 ] || [ -s "$hook_err" ] ||
			! cmp -s "$hook_expected" "$hook_out" || [ "$hook_after" != "$hook_before" ]; then
			echo "FAIL: AUR install hook ($hook_fn: $hook_case) did not produce expected output or modified files"
			fail=1
		fi
	}

	# Unset TMPCLEANER_INSTALL_ROOT must work under set -eu and reject unknown paths.
	if ! (
		unset TMPCLEANER_INSTALL_ROOT
		# shellcheck source=aur/linux-tmpcleaner.install
		. "$here/aur/linux-tmpcleaner.install"
		! matches_source_install /nonexistent/tmpcleaner.other
	) 2> "$hook_err" || [ -s "$hook_err" ]; then
		echo 'FAIL: AUR install hook must work under set -eu when TMPCLEANER_INSTALL_ROOT is unset'
		fail=1
	fi

	# Clean fixture root: no source-install paths present.
	hook_clear
	: > "$hook_expected"
	check_hook_fn 'clean system' warn_source_install
	check_hook_fn 'clean system' post_upgrade
	printf '%s\n' "$install_expected" > "$hook_expected"
	check_hook_fn 'clean system' post_install

	# Full default source install with modern quoted ExecStart= (with and without trailing slash on root).
	install -m755 -- "$pkg_bin" "$src_bin"
	cp -- "$hook_fixtures/src-quoted.service" "$src_service"
	cp -- "$pkg_timer" "$src_timer"
	hook_warning_block /usr/local/bin/tmpcleaner /etc/systemd/system/tmpcleaner.service /etc/systemd/system/tmpcleaner.timer > "$hook_expected"
	check_hook_fn 'full quoted source install' warn_source_install
	check_hook_fn 'full quoted source install with trailing root slash' warn_source_install "$install_hook_root/"
	check_hook_fn 'full quoted source install' post_upgrade
	{
		printf '%s\n' "$install_expected"
		hook_warning_block /usr/local/bin/tmpcleaner /etc/systemd/system/tmpcleaner.service /etc/systemd/system/tmpcleaner.timer
	} > "$hook_expected"
	check_hook_fn 'full quoted source install' post_install

	# Legacy unquoted ExecStart=/usr/local/bin/tmpcleaner against quoted packaged unit.
	hook_clear
	cp -- "$hook_fixtures/src-legacy.service" "$src_service"
	hook_warning_block /etc/systemd/system/tmpcleaner.service > "$hook_expected"
	check_hook_fn 'legacy unquoted service against quoted package' warn_source_install

	# Unquoted packaged ExecStart=/usr/bin/tmpcleaner against both quoted and legacy source units.
	cp -- "$hook_fixtures/pkg-unquoted.service" "$pkg_service"
	for hook_svc_kind in quoted legacy; do
		cp -- "$hook_fixtures/src-$hook_svc_kind.service" "$src_service"
		if ! run_hook_match /etc/systemd/system/tmpcleaner.service 2> "$hook_err" || [ -s "$hook_err" ]; then
			echo "FAIL: matches_source_install must accept $hook_svc_kind source service against unquoted packaged unit"
			fail=1
		fi
		hook_warning_block /etc/systemd/system/tmpcleaner.service > "$hook_expected"
		check_hook_fn "$hook_svc_kind service against unquoted package" warn_source_install
	done
	cp -- "$hook_fixtures/pkg-quoted.service" "$pkg_service"

	# Service mismatch cases: CRLF, missing final newline (RT), extra lines, truncation,
	# edited lines, and wrong ExecStart paths must all be kept as local overrides.
	hook_clear
	hook_override_line /etc/systemd/system/tmpcleaner.service > "$hook_expected"
	for hook_bad_svc in crlf-all crlf-exec-quoted crlf-exec-legacy no-trailing-nl \
		extra-blank-line extra-override-lines truncated modified-line \
		packaged-exec-quoted packaged-exec-unquoted custom-exec; do
		case "$hook_bad_svc" in
			crlf-all)
				gawk '{ printf "%s\r\n", $0 }' "$hook_fixtures/src-quoted.service" > "$src_service" ;;
			crlf-exec-quoted)
				gawk '/^ExecStart=/ { printf "%s\r\n", $0; next } { print }' "$hook_fixtures/src-quoted.service" > "$src_service" ;;
			crlf-exec-legacy)
				gawk '/^ExecStart=/ { printf "%s\r\n", $0; next } { print }' "$hook_fixtures/src-legacy.service" > "$src_service" ;;
			no-trailing-nl)
				gawk 'NR > 1 { printf "\n" } { printf "%s", $0 }' "$hook_fixtures/src-quoted.service" > "$src_service" ;;
			extra-blank-line)
				{ cat -- "$hook_fixtures/src-quoted.service"; printf '\n'; } > "$src_service" ;;
			extra-override-lines)
				{ cat -- "$hook_fixtures/src-quoted.service"; printf '\n[Service]\nNice=10\n'; } > "$src_service" ;;
			truncated)
				sed '$d' "$hook_fixtures/src-quoted.service" > "$src_service" ;;
			modified-line)
				sed 's/^Nice=19$/Nice=10/' "$hook_fixtures/src-quoted.service" > "$src_service"
				if cmp -s "$hook_fixtures/src-quoted.service" "$src_service"; then
					echo 'FAIL: could not construct modified-line service fixture'
					exit 1
				fi ;;
			packaged-exec-quoted)
				cp -- "$hook_fixtures/pkg-quoted.service" "$src_service" ;;
			packaged-exec-unquoted)
				cp -- "$hook_fixtures/pkg-unquoted.service" "$src_service" ;;
			custom-exec)
				sed 's|^ExecStart=.*|ExecStart="/opt/bin/tmpcleaner"|' "$hook_fixtures/src-quoted.service" > "$src_service" ;;
		esac
		if run_hook_match /etc/systemd/system/tmpcleaner.service 2> "$hook_err" || [ -s "$hook_err" ]; then
			echo "FAIL: matches_source_install must reject mismatched service ($hook_bad_svc)"
			fail=1
		fi
		check_hook_fn "mismatched service ($hook_bad_svc)" warn_source_install
	done

	# Symmetric RT != eol check: packaged service without final newline vs installed with final newline.
	gawk 'NR > 1 { printf "\n" } { printf "%s", $0 }' "$hook_fixtures/pkg-quoted.service" > "$pkg_service"
	cp -- "$hook_fixtures/src-quoted.service" "$src_service"
	if run_hook_match /etc/systemd/system/tmpcleaner.service 2> "$hook_err" || [ -s "$hook_err" ]; then
		echo 'FAIL: matches_source_install must reject service when packaged unit lacks final newline and installed has one'
		fail=1
	fi
	check_hook_fn 'packaged without trailing newline vs installed with one' warn_source_install

	# Packaged service without ExecStart=/usr/bin/tmpcleaner must fail (!source_exec in END).
	grep -v '^ExecStart=' "$hook_fixtures/pkg-quoted.service" > "$pkg_service"
	cp -- "$pkg_service" "$src_service"
	if run_hook_match /etc/systemd/system/tmpcleaner.service 2> "$hook_err" || [ -s "$hook_err" ]; then
		echo 'FAIL: matches_source_install must reject service when ExecStart is absent'
		fail=1
	fi
	check_hook_fn 'packaged service without ExecStart' warn_source_install
	cp -- "$hook_fixtures/pkg-quoted.service" "$pkg_service"

	# Non-executable /usr/local/bin/tmpcleaner (identical bytes, 0644) must be kept as local override.
	hook_clear
	install -m644 -- "$pkg_bin" "$src_bin"
	if run_hook_match /usr/local/bin/tmpcleaner 2> "$hook_err" || [ -s "$hook_err" ]; then
		echo 'FAIL: matches_source_install must reject non-executable /usr/local/bin/tmpcleaner'
		fail=1
	fi
	hook_override_line /usr/local/bin/tmpcleaner > "$hook_expected"
	check_hook_fn 'non-executable wrapper' warn_source_install

	# Locally modified executable wrapper and locally modified timer must be kept as local overrides.
	hook_clear
	{ cat -- "$pkg_bin"; printf '# local wrapper tweak\n'; } > "$src_bin"
	chmod 755 -- "$src_bin"
	sed 's/^OnBootSec=5min$/OnBootSec=2h/' "$pkg_timer" > "$src_timer"
	if cmp -s "$pkg_timer" "$src_timer"; then
		echo 'FAIL: could not construct modified timer fixture'
		exit 1
	fi
	if run_hook_match /usr/local/bin/tmpcleaner 2> "$hook_err" || [ -s "$hook_err" ] ||
		run_hook_match /etc/systemd/system/tmpcleaner.timer 2> "$hook_err" || [ -s "$hook_err" ]; then
		echo 'FAIL: matches_source_install must reject locally modified wrapper and timer'
		fail=1
	fi
	{
		hook_override_line /usr/local/bin/tmpcleaner
		hook_override_line /etc/systemd/system/tmpcleaner.timer
	} > "$hook_expected"
	check_hook_fn 'modified wrapper and timer' warn_source_install

	# Direct and chained /dev/null symlinks preserve systemd masks.
	hook_clear
	ln -s /dev/null "$src_service"
	ln -s /dev/null "$install_hook_root/etc/systemd/system/mask-target"
	ln -s mask-target "$src_timer"
	{
		hook_mask_line /etc/systemd/system/tmpcleaner.service
		hook_mask_line /etc/systemd/system/tmpcleaner.timer
	} > "$hook_expected"
	check_hook_fn '/dev/null symlink masks' warn_source_install
	rm -f -- "$install_hook_root/etc/systemd/system/mask-target"

	# 0-byte empty regular files preserve systemd masks for both unit files.
	hook_clear
	: > "$src_service"
	: > "$src_timer"
	{
		hook_mask_line /etc/systemd/system/tmpcleaner.service
		hook_mask_line /etc/systemd/system/tmpcleaner.timer
	} > "$hook_expected"
	check_hook_fn '0-byte regular-file masks' warn_source_install

	# /usr/local/bin/tmpcleaner is never treated as a systemd mask (symlink to /dev/null or 0-byte file).
	hook_clear
	ln -s /dev/null "$src_bin"
	hook_override_line /usr/local/bin/tmpcleaner > "$hook_expected"
	check_hook_fn '/dev/null symlink wrapper' warn_source_install
	hook_clear
	: > "$src_bin"
	chmod 755 -- "$src_bin"
	check_hook_fn '0-byte executable wrapper' warn_source_install

	# Symlinks to packaged files must be kept as local overrides, never suggested for removal.
	hook_clear
	ln -s "$pkg_bin" "$src_bin"
	ln -s "$pkg_service" "$src_service"
	ln -s "$pkg_timer" "$src_timer"
	{
		hook_override_line /usr/local/bin/tmpcleaner
		hook_override_line /etc/systemd/system/tmpcleaner.service
		hook_override_line /etc/systemd/system/tmpcleaner.timer
	} > "$hook_expected"
	check_hook_fn 'symlinks to packaged files' warn_source_install

	# Symlink to a matching source service and dangling symlinks must also be kept as local overrides.
	hook_clear
	ln -s "$install_hook_root/missing-wrapper" "$src_bin"
	ln -s "$hook_fixtures/src-quoted.service" "$src_service"
	ln -s "$install_hook_root/missing-timer" "$src_timer"
	check_hook_fn 'dangling symlinks and symlink to matching source service' warn_source_install

	# Non-regular files (directories) at source-install paths must be kept as local overrides.
	hook_clear
	mkdir -- "$src_bin" "$src_service" "$src_timer"
	check_hook_fn 'directories at source-install paths' warn_source_install

	# Mixed state: matching wrapper, modified service override, and 0-byte timer mask.
	hook_clear
	install -m755 -- "$pkg_bin" "$src_bin"
	{ cat -- "$hook_fixtures/src-quoted.service"; printf '\n[Service]\nNice=10\n'; } > "$src_service"
	: > "$src_timer"
	{
		hook_override_line /etc/systemd/system/tmpcleaner.service
		hook_mask_line /etc/systemd/system/tmpcleaner.timer
		hook_warning_block /usr/local/bin/tmpcleaner
	} > "$hook_expected"
	check_hook_fn 'mixed wrapper, override, and 0-byte mask' warn_source_install
	check_hook_fn 'mixed wrapper, override, and 0-byte mask' post_upgrade
	{
		printf '%s\n' "$install_expected"
		hook_override_line /etc/systemd/system/tmpcleaner.service
		hook_mask_line /etc/systemd/system/tmpcleaner.timer
		hook_warning_block /usr/local/bin/tmpcleaner
	} > "$hook_expected"
	check_hook_fn 'mixed wrapper, override, and 0-byte mask' post_install

	exit "$fail"
) || fail=1
rm -rf -- "$install_hook_root"

# pre_remove text should match the systemctl commands in the AUR uninstall snippet.
service_unit=$(basename "$here/tmpcleaner.service")
uninstall_status=0
uninstall_steps=$(LC_ALL=C gawk '
	!in_sh && /^## / { in_uninstall = ($0 == "## Uninstall"); in_aur = 0; next }
	!in_sh && in_uninstall && /^### / { in_aur = ($0 == "### Arch Linux (AUR)"); next }
	!in_sh && in_aur && /^```sh$/ { in_sh = 1; found = 1; next }
	in_sh && /^```$/ { in_sh = 0; exit }
	in_sh {
		line = $0
		sub(/^[[:space:]]+/, "", line)
		sub(/[[:space:]]*&&[[:space:]]*$/, "", line)
		if (line ~ /(^|[[:space:]])systemctl([[:space:]]|$)/) {
			if (saw_pacman) bad = 1
			print line
			count++
		} else if (line == "sudo pacman -R linux-tmpcleaner") {
			saw_pacman = 1
		} else if (line != "") {
			bad = 1
		}
	}
	END { if (!found || in_sh || !count || !saw_pacman || bad) exit 1 }
' "$here/docs/installation.md") || uninstall_status=$?
uninstall_cmds_expected=$(printf '%s\n' \
	"sudo systemctl disable $timer_unit" \
	"sudo systemctl stop $timer_unit" \
	"sudo systemctl stop $service_unit")
pre_remove_status=0
pre_remove_out=$(LC_ALL=C gawk '
	/^pre_remove\(\)/ { pre = 1; next }
	pre && !msgs && /^}/ { exit }
	pre && !msgs && /cat <<\047AURGEN_MESSAGES\047/ { msgs = 1; next }
	msgs && /^AURGEN_MESSAGES$/ { found = 1; exit }
	msgs { print }
	END { if (!found) exit 1 }
' "$here/aur/linux-tmpcleaner.install") || pre_remove_status=$?
pre_remove_expected=$(printf '%s\n' \
	'==> linux-tmpcleaner: disable the timer and stop active units before removing:' \
	"$uninstall_steps")
if [ "$uninstall_status" -ne 0 ] || [ "$pre_remove_status" -ne 0 ] ||
	[ "$uninstall_steps" != "$uninstall_cmds_expected" ] ||
	[ "$pre_remove_out" != "$pre_remove_expected" ]; then
	echo 'FAIL: pre_remove must print the documented AUR uninstall systemctl sequence'
	fail=1
fi

# Run the documented commands with a scratch keep file and record each privileged step.
install_keep=$cfg/install-keep.conf
install_log=$cfg/install-steps.log
mkdir "$cfg/install-tmp" "$cfg/install-bin"
for install_tool in mktemp tee rm; do
	ln -s "$(command -v "$install_tool")" "$cfg/install-bin/$install_tool"
done
run_install_steps() (
	export PATH="$cfg/install-bin" TMPDIR="$cfg/install-tmp"
	sudo() {
		case "$*" in
			'tmpcleaner --dry-run') echo preview >> "$install_log" ;;
			'tmpcleaner --suggest-exclusions')
				echo suggest >> "$install_log"
				echo 'x /tmp/first'
				[ "$suggest_status" -eq 0 ] || return "$suggest_status"
				echo 'x /tmp/second' ;;
			'tee -a /etc/tmpcleaner/tmpcleaner.conf.d/50-keep.conf')
				echo append >> "$install_log"
				tee -a "$install_keep" ;;
			"systemctl enable --now $timer_unit") echo enable >> "$install_log" ;;
			*) return 2 ;;
		esac
	}
	sudoedit() {
		[ "$*" = /etc/tmpcleaner/tmpcleaner.conf.d/50-keep.conf ] && echo review >> "$install_log"
	}
	eval "$install_steps"
)
for suggest_status in 1 0; do
	: > "$install_log"
	echo 'x /tmp/existing' > "$install_keep"
	cp "$install_keep" "$cfg/install-keep.expected"
	expected_steps=$(printf '%s\n' preview suggest)
	if [ "$suggest_status" -eq 0 ]; then
		printf '%s\n' 'x /tmp/first' 'x /tmp/second' >> "$cfg/install-keep.expected"
		expected_steps=$(printf '%s\n' "$expected_steps" append review preview enable)
	fi
	status=0
	run_install_steps >/dev/null || status=1
	if [ "$status" -ne "$suggest_status" ] || ! cmp -s "$install_keep" "$cfg/install-keep.expected" ||
		[ "$(cat "$install_log")" != "$expected_steps" ] ||
		[ -n "$(find "$cfg/install-tmp" -mindepth 1 -print -quit)" ]; then
		echo "FAIL: install instructions (suggestions rc=$suggest_status) must gate append, review, preview and enablement and remove the temporary file"
		fail=1
	fi
done
aur_depends=$(gawk '
	/^  depends:$/ { deps = 1; next }
	deps && /^    - / { print; next }
	deps { exit }
' "$here/aur/aurgen.install.yaml")
# Each runtime tool docs/installation.md requires (diffutils is optional) must be a package dependency.
requirements_line=$(grep -F 'GNU coreutils' "$here/docs/installation.md")
for dep in 'systemd>=256' 'coreutils>=8.32' findutils gawk grep sed util-linux; do
	grep -Fxq "    - '$dep'" <<EOF_DEPS || {
$aur_depends
EOF_DEPS
		echo "FAIL: aur/aurgen.install.yaml must list $dep in package.depends"
		fail=1
	}
done
for tool in 'coreutils >= 8.32' findutils gawk grep sed util-linux; do
	case $requirements_line in
	*"$tool"*) ;;
	*)
		echo "FAIL: docs/installation.md requirements must name $tool, matching the AUR depends"
		fail=1
		;;
	esac
done

timer_triggers=$(gawk '
	/^\[Timer\]$/ { timer = 1; next }
	timer && (/^```$/ || /^\[/) { exit }
	timer && /^On/ { print }
' "$here/docs/status-and-logs.md")
timer_expected=$(printf '%s\n' 'OnUnitActiveSec=' 'OnBootSec=5min' 'OnUnitActiveSec=1h')
if [ "$timer_triggers" != "$timer_expected" ]; then
	echo 'FAIL: hourly timer example must reset the triggers, restore the boot trigger and set the hourly interval in order'
	fail=1
fi

# All internal markdown links and heading anchors in README.md and docs/*.md
# resolve relative to the containing file's directory, and no doc carries a
# local-environment path prefix.
check_doc_links() {
	LC_ALL=C gawk '
function slug(s,    out) {
	out = tolower(s)
	gsub(/[^a-z0-9_ -]/, "", out)
	gsub(/ /, "-", out)
	return out
}
function check_file(path,    line, status) {
	if (path in file_exists) return file_exists[path]
	while ((status = (getline line < path)) > 0) {
		if (match(line, /^#{1,6}[ \t]+/)) {
			sub(/^#{1,6}[ \t]+/, "", line)
			sub(/[ \t]+#*[ \t]*$/, "", line)
			headings[path, slug(line)] = 1
		}
	}
	close(path)
	file_exists[path] = (status == 0)
	return file_exists[path]
}
{
	if ($0 ~ /\/(home|Users)\/[A-Za-z0-9._-]+/ || $0 ~ /\/root\//) {
		printf "FAIL: environment fingerprint in %s:%d: %s\n", FILENAME, FNR, $0
		bad = 1
	}
	line = $0
	dir = FILENAME
	sub(/\/[^\/]+$/, "", dir)
	while (match(line, /\[[^\[\]]*\]\([^()]+\)/)) {
		token = substr(line, RSTART, RLENGTH)
		line = substr(line, RSTART + RLENGTH)
		sub(/^\[[^\[\]]*\]\(/, "", token)
		sub(/\)$/, "", token)
		if (token ~ /^https?:\/\//) continue
		links++
		frag = ""
		target = token
		if (index(token, "#") > 0) {
			frag = substr(token, index(token, "#") + 1)
			target = substr(token, 1, index(token, "#") - 1)
		}
		resolved = (target == "") ? FILENAME : dir "/" target
		if (!check_file(resolved)) {
			printf "FAIL: broken markdown link in %s:%d: %s -> %s\n", FILENAME, FNR, token, resolved
			bad = 1
		} else if (frag != "" && !((resolved, frag) in headings)) {
			printf "FAIL: broken markdown anchor in %s:%d: %s (#%s in %s)\n", FILENAME, FNR, token, frag, resolved
			bad = 1
		}
	}
}
END {
	# Guards the scanner itself: the docs link to each other, so zero means it parsed nothing.
	if (!links) {
		print "FAIL: no internal markdown links scanned"
		bad = 1
	}
	exit bad ? 1 : 0
}
	' "$@"
}
check_doc_links "$here/README.md" "$here"/docs/*.md || fail=1

doc_dir="$cfg/reader's \$HOME checkout"
doc_target='guide "$draft".md'
doc_readme=$doc_dir/README.md
mkdir "$doc_dir"
printf '# First heading\n' > "$doc_dir/$doc_target"
printf '[guide](%s#first-heading)\n[empty](empty.md)\n' "$doc_target" > "$doc_readme"

# Check the same link before and after its empty target exists.
if doc_out=$(check_doc_links "$doc_readme") ||
	[ "$doc_out" != "FAIL: broken markdown link in $doc_readme:2: empty.md -> $doc_dir/empty.md" ]; then
	echo 'FAIL: documentation check must report the missing target'
	fail=1
fi
: > "$doc_dir/empty.md"
check_doc_links "$doc_readme" || fail=1

# Every mutation anchor in tests/test-mutations.sh must match tmpcleaner
# exactly once so refactoring tmpcleaner cannot silently break the driver.
check_mutation_anchors() {
	MUTATIONS=$1 TARGET=$2 LC_ALL=C gawk '
BEGIN {
	mutations = ENVIRON["MUTATIONS"]
	target = ENVIRON["TARGET"]
	while ((status = (getline line < target)) > 0) buf = buf line "\n"
	close(target)
	if (status < 0) {
		printf "FAIL: cannot read mutation target: %s\n", target
		exit 1
	}
	while ((status = (getline line < mutations)) > 0) {
		if (!in_cases) {
			if (line ~ /^cases\(\)[[:space:]]*[{][[:space:]]*$/) {
				in_cases = 1
				found_cases++
			}
			continue
		}
		if (!in_heredoc) {
			if (line ~ /^[[:space:]]*cat[[:space:]]+<<\047[A-Za-z0-9_]+\047[[:space:]]*$/) {
				delim = line
				sub(/.*<<\047/, "", delim)
				sub(/\047[[:space:]]*$/, "", delim)
				in_heredoc = 1
			} else if (line ~ /^[[:space:]]*[}][[:space:]]*$/) {
				in_cases = 0
			}
			continue
		}
		if (line == delim) {
			in_heredoc = 0
			in_cases = 0
			closed_cases++
			continue
		}
		if (line == "") continue
		nf = split(line, field, "\t")
		name = field[1]
		old = field[2]
		rep = field[3]
		expect = field[4]
		cases++
		if (nf != 4 || name == "" || old == "" || rep == "" || expect == "") {
			printf "FAIL: malformed mutation case in %s: %s\n", mutations, line
			bad = 1
			continue
		}
		count = 0
		rest = buf
		while ((pos = index(rest, old)) > 0) {
			count++
			rest = substr(rest, pos + length(old))
		}
		if (count != 1) {
			printf "FAIL: mutation anchor %s matched %d times in %s\n", name, count, target
			bad = 1
		}
	}
	close(mutations)
	if (status < 0) {
		printf "FAIL: cannot read mutation driver: %s\n", mutations
		exit 1
	}
	if (found_cases != 1 || closed_cases != 1 || in_heredoc || cases == 0) {
		printf "FAIL: could not parse mutation cases from %s\n", mutations
		bad = 1
	}
	exit bad ? 1 : 0
}
	'
}
# Skip the live anchor check while test-mutations.sh runs a mutated copy so a
# surviving mutant still exits 0 and is reported as SURVIVED rather than ERROR.
if [ "${TMPCLEANER_MUTATING:-0}" != 1 ]; then
	check_mutation_anchors "$here/tests/test-mutations.sh" "$here/tmpcleaner" || fail=1
fi

mut_dir=$cfg/mutation-anchors
mkdir "$mut_dir"
printf 'unique_guard()\ndup_guard()\ndup_guard()\n' > "$mut_dir/target"
{
	printf '%s\n' 'cases() {'
	printf '\t%s\n' "cat <<'CASES'"
	printf '%s\t%s\t%s\t%s\n' \
		ok-case 'unique_guard()' false 'FAIL: ok' \
		missing-case 'absent_guard()' false 'FAIL: missing' \
		dup-case 'dup_guard()' false 'FAIL: dup'
	printf '%s\n' 'CASES' '}'
} > "$mut_dir/driver.sh"
mut_expected=$(printf '%s\n' \
	"FAIL: mutation anchor missing-case matched 0 times in $mut_dir/target" \
	"FAIL: mutation anchor dup-case matched 2 times in $mut_dir/target")
if mut_out=$(check_mutation_anchors "$mut_dir/driver.sh" "$mut_dir/target") ||
	[ "$mut_out" != "$mut_expected" ]; then
	echo 'FAIL: mutation anchor check must report missing and duplicate anchors'
	fail=1
fi
printf 'unique_guard()\nabsent_guard()\ndup_guard()\n' > "$mut_dir/target"
check_mutation_anchors "$mut_dir/driver.sh" "$mut_dir/target" || fail=1
: > "$mut_dir/empty.sh"
if mut_out=$(check_mutation_anchors "$mut_dir/empty.sh" "$mut_dir/target") ||
	[ "$mut_out" != "FAIL: could not parse mutation cases from $mut_dir/empty.sh" ]; then
	echo 'FAIL: mutation anchor check must fail when no mutation cases are parsed'
	fail=1
fi

if [ -e "$noawkdir/called" ]; then
	echo 'FAIL: tests/test.sh must invoke gawk explicitly when awk on PATH fails'
	fail=1
fi
[ "$fail" = 0 ] && echo "PASS"
exit "$fail"
