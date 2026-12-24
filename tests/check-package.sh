#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Hermetic package-time smoke checks for makepkg check(): every case exits
# before tmpcleaner reads /proc, df or systemd-tmpfiles, so nothing here
# depends on git, network, root, the user's home or live system state.
# The full suite is tests/test.sh (make test). A first argument "help" stops
# after the --help layout checks; any other argument is ignored.
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d) || exit 1
trap 'rm -rf -- "$home"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
fail=0
extra_arg=

run() {
	env -i PATH="${PATH:-/usr/bin:/bin}" HOME="$home" TMPDIR="$home" LC_ALL=C "$@" sh "$here/tmpcleaner" "$want_arg" ${extra_arg:+"$extra_arg"} > "$home/out" 2>&1
}
expect() {
	want_rc=$1 want_text=$2 want_arg=$3
	shift 3
	run "$@"
	rc=$?
	if [ "$rc" -ne "$want_rc" ] || ! grep -qF -- "$want_text" "$home/out"; then
		echo "FAIL: tmpcleaner $want_arg ($*): rc $rc, want $want_rc and '$want_text'" >&2
		sed 's/^/  /' "$home/out" >&2
		fail=1
	fi
}

sh -n "$here/tmpcleaner" || { echo "FAIL: tmpcleaner does not parse" >&2; fail=1; }
# Start --help once and check every wanted string and the layout in that one output.
want_arg=--help
run
help_rc=$?
mv -- "$home/out" "$home/help"
help_fail=0
while IFS= read -r want_text; do
	if [ "$help_rc" -ne 0 ] || ! grep -qF -- "$want_text" "$home/help"; then
		echo "FAIL: tmpcleaner --help (): rc $help_rc, want 0 and '$want_text'" >&2
		help_fail=1
	fi
done <<'EOF'
Usage: tmpcleaner
Cleanup filters
Cleanup options
(exit 1, or 2 with --check/--check0)
owned by that process's
--check-config   Validate the configuration
--print-missing-exclusions=new|pacnew
--drop-in=[NAME=]FILE
--env-file=FILE
EnvironmentFile=
--print-expired-markers0
TMPCLEANER_CONF_D
--status         Report the systemd-tmpfiles version
--json (a single JSON status record on stdout)
--require-ready
--max-run-age=DURATION
--summary-only           Omit per-path preview lines
summary for the same preview
EOF
if [ "$help_fail" -ne 0 ]; then
	sed 's/^/  /' "$home/help" >&2
	fail=1
fi
if ! LC_ALL=C gawk '
	/^$/ { section = ""; next }
	/^Cleanup filters/ { section = "filters"; if ($0 ~ /(^|[[:space:]])--prefix([=[:space:]]|$)/) bad = 1; next }
	/^Cleanup options/ { section = "options"; if ($0 ~ /--exclude-/) bad = 1; next }
	/^[^[:space:]-]/ { section = "other"; next }
	section == "filters" {
		if ($0 ~ /^  --exclude-prefix=/) has_exclude_prefix = 1
		if ($0 ~ /^  --exclude-from0=/) has_exclude_from0 = 1
		if ($0 ~ /(^|[[:space:]])--prefix([=[:space:]]|$)/) bad = 1
		next
	}
	section == "options" {
		if ($0 ~ /^  --prefix=/) has_prefix = 1
		if ($0 ~ /^  --summary-only[[:space:]]/) has_summary_only = 1
		if ($0 ~ /--exclude-/) bad = 1
		next
	}
	/^[[:space:]]*--(exclude-|prefix([=[:space:]]|$))/ && index($0, "          ") != 1 { bad = 1 }
	END {
		exit !(has_exclude_prefix && has_exclude_from0 && has_prefix && has_summary_only && !bad)
	}
' "$home/help"; then
	echo "FAIL: tmpcleaner --help misclassified --prefix or --exclude-* options" >&2
	fail=1
fi
if [ "${1-}" = help ]; then
	[ "$fail" -eq 0 ] && echo PASS
	exit "$fail"
fi
# The manual page repeats the option names of --help, so neither may name an option that the other lacks.
# --clean is an option of systemd-tmpfiles, and a reader of the page never sees a \" comment.
option_names() {
	sed 's/\\".*//; s/\\-/-/g; s/systemd-tmpfiles --clean//g' "$1" | LC_ALL=C grep -oE -e '--[a-z][a-z0-9-]*' | LC_ALL=C sort -u
}
option_names "$home/help" > "$home/help-options"
option_names "$here/tmpcleaner.8" > "$home/page-options"
if [ ! -s "$home/help-options" ] || [ ! -s "$home/page-options" ] ||
	[ "$(cat "$home/help-options")" != "$(cat "$home/page-options")" ]; then
	echo "FAIL: tmpcleaner --help and tmpcleaner.8 must name the same options" >&2
	LC_ALL=C comm -23 "$home/help-options" "$home/page-options" | sed 's/^/  only in --help: /' >&2
	LC_ALL=C comm -13 "$home/help-options" "$home/page-options" | sed 's/^/  only in tmpcleaner.8: /' >&2
	fail=1
fi
# Both spellings print the version line and nothing else; the dot keeps a missing or extra newline visible.
# run merges the streams, so a second start without stderr proves that the line is on stdout.
version=$(sed -n 's/^VERSION=//p' "$here/tmpcleaner")
[ -n "$version" ] || { echo "FAIL: tmpcleaner has no VERSION= line with a value" >&2; fail=1; }
for want_arg in -V --version; do
	run TMPCLEANER_SUMMARY=json TMPCLEANER_CONF="$home/missing.conf"
	rc=$?
	if [ "$rc" -ne 0 ] || [ "$(cat -- "$home/out" && echo .)" != "$(printf 'tmpcleaner %s\n.' "$version")" ] ||
		[ "$(env -i PATH="${PATH:-/usr/bin:/bin}" sh "$here/tmpcleaner" "$want_arg" 2>/dev/null)" != "tmpcleaner $version" ]; then
		echo "FAIL: tmpcleaner $want_arg must print only its name and version on stdout and exit 0 (rc $rc)" >&2
		sed 's/^/  /' "$home/out" >&2
		fail=1
	fi
done
# The changelog says what --version must print: the first number below [Unreleased], with +dev while
# [Unreleased] has a list entry. $home/out still holds the output of --version.
version=$(sed 's/^tmpcleaner //' "$home/out")
changelog_version=$(LC_ALL=C gawk '
	/^## \[Unreleased\]/ { unreleased = 1; next }
	!unreleased { next }
	/^## / { if (match($0, /^## \[([0-9][^]]*)\]/, heading)) number = heading[1]; exit }
	/^[-*+] / { dev = "+dev" }
	END { if (number == "") exit 1; print number dev }
' "$here/CHANGELOG.md" 2>/dev/null) || changelog_version='a version heading below [Unreleased]'
[ -r "$here/CHANGELOG.md" ] || changelog_version='to exist and be readable'
if [ "$version" != "$changelog_version" ]; then
	echo "FAIL: the version constant and CHANGELOG.md disagree: tmpcleaner --version prints $version, the changelog needs $changelog_version" >&2
	fail=1
fi
expect 2 'unsupported argument: --bogus' --bogus
expect 2 'tmpcleaner: --summary-only requires --dry-run' --summary-only
extra_arg=--summary-only
expect 2 'tmpcleaner: --summary-only requires --dry-run' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
expect 2 'tmpcleaner: --summary-only requires --dry-run' --print-rules TMPCLEANER_CONF="$here/tmpcleaner.conf"
expect 2 'tmpcleaner: --summary-only requires --dry-run' --status TMPCLEANER_CONF="$here/tmpcleaner.conf"
expect 2 'tmpcleaner: --summary-only requires --dry-run' --help
extra_arg=
expect 2 'tmpcleaner: --json requires --status' --json
extra_arg=--json
for mode in -h --help -V --version --dry-run --print-rules --print-in-use0 --print-holders0 \
	--print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions \
	--check --check0 --check-config; do
	expect 2 'tmpcleaner: --json requires --status' "$mode"
done
extra_arg=
expect 2 'tmpcleaner: --require-ready requires --status' --require-ready
extra_arg=--require-ready
for mode in -h --help -V --version --dry-run --print-rules --print-in-use0 --print-holders0 \
	--print-markers0 --print-expired-markers0 --print-removable0 --suggest-exclusions \
	--check --check0 --check-config; do
	expect 2 'tmpcleaner: --require-ready requires --status' "$mode"
done
extra_arg=
expect 1 'invalid TMPCLEANER_PREVIEW (expected 1, summary or empty)' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_PREVIEW=bogus
expect 1 "cannot read $home/missing.conf" --print-rules TMPCLEANER_CONF="$home/missing.conf"
expect 1 "cannot read $home/missing.conf.d" --print-rules TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_CONF_D="$home/missing.conf.d"
expect 1 'invalid TMPCLEANER_AGE: 6 hours' --print-rules TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_AGE='6 hours'
expect 1 'invalid TMPCLEANER_FULL_PERCENT: 101' --print-rules TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_FULL_PERCENT=101
# --check-config refuses bad arguments, a missing file and invalid settings before any scan.
extra_arg=--dry-run
expect 2 'unsupported argument: --dry-run' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg=
expect 2 "unsupported argument: --drop-in=$here/tmpcleaner.conf" "--drop-in=$here/tmpcleaner.conf" TMPCLEANER_CONF="$here/tmpcleaner.conf"
expect 2 "unsupported argument: --drop-in=$here/tmpcleaner.conf" "--drop-in=$here/tmpcleaner.conf" TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_PREVIEW=1
extra_arg='--drop-in=relative.tmp'
expect 2 'unsupported argument: --drop-in=relative.tmp' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--drop-in=50-bad.txt=$here/tmpcleaner.conf"
expect 2 "unsupported argument: --drop-in=50-bad.txt=$here/tmpcleaner.conf" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--drop-in=50-app.conf=$home/missing.tmp"
expect 1 "--drop-in requires a readable regular file: $home/missing.tmp" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
expect 1 "--drop-in requires a readable regular file: $home/missing.tmp" --print-rules TMPCLEANER_CONF="$here/tmpcleaner.conf"
expect 1 "--drop-in requires a readable regular file: $home/missing.tmp" --dry-run TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--drop-in=$home"
expect 1 "--drop-in requires a readable regular file: $home" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg=
expect 1 "cannot read $home/missing.conf" --check-config TMPCLEANER_CONF="$home/missing.conf"
expect 1 "cannot read $home/missing.conf.d" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_CONF_D="$home/missing.conf.d"
expect 1 "cannot read $here/tmpcleaner.conf" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_CONF_D="$here/tmpcleaner.conf"
expect 1 'invalid TMPCLEANER_AGE: 6 hours' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_AGE='6 hours'
expect 1 'invalid TMPCLEANER_MARKER_DEPTH: 9' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_MARKER_DEPTH=9
expect 1 'invalid TMPCLEANER_MAX_SCAN_AGE: 0' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_MAX_SCAN_AGE=0
expect 1 'invalid TMPCLEANER_MAX_SCAN_AGE: 1s' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_MAX_SCAN_AGE=1s
expect 1 'invalid TMPCLEANER_CLEANUP_TIMEOUT: 0' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_CLEANUP_TIMEOUT=0
expect 1 'invalid TMPCLEANER_CLEANUP_TIMEOUT: 1s' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_CLEANUP_TIMEOUT=1s
expect 1 'invalid TMPCLEANER_METRICS (expected absolute *.prom path)' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_METRICS=relative.prom
expect 1 'invalid TMPCLEANER_METRICS (expected absolute *.prom path)' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_METRICS="$home/metrics.txt"
# Export mode accepts staged inputs but requires a pending copy before probing.
printf 'x /tmp/keep\n' > "$home/live.conf"
printf 'TMPCLEANER_CONF="%s/live.conf"\n' "$home" > "$home/export.env"
extra_arg="--env-file=$home/export.env"
expect 1 "no pending default copy: $home/live.conf.pacnew" --print-missing-exclusions=pacnew
extra_arg="--drop-in=50-missing.conf=$home/missing.conf"
expect 1 "--drop-in requires a readable regular file: $home/missing.conf" --print-missing-exclusions=new
extra_arg=
# --print-expired-markers0 refuses extra arguments, a missing file and invalid settings before any scan.
extra_arg=--dry-run
expect 2 'tmpcleaner: --print-expired-markers0 accepts no other arguments' --print-expired-markers0 TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--env-file=$home/missing.env"
expect 2 'tmpcleaner: --print-expired-markers0 accepts no other arguments' --print-expired-markers0 TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg=
expect 1 "cannot read $home/missing.conf" --print-expired-markers0 TMPCLEANER_CONF="$home/missing.conf"
expect 1 'invalid TMPCLEANER_MARKER_AGE: bogus' --print-expired-markers0 TMPCLEANER_CONF="$here/tmpcleaner.conf" TMPCLEANER_MARKER_AGE=bogus
# Reject bad --status options or a missing --env-file before any probe.
extra_arg=--json=true
expect 2 'unsupported argument: --json=true' --status
extra_arg=--require-ready=true
expect 2 'unsupported argument: --require-ready=true' --status
extra_arg=--max-run-age
expect 2 'unsupported argument: --max-run-age' --status
for duration in '' 0 000000min 1234567s +1s 1.5h '1h 30m' 1ms 1M; do
	extra_arg="--max-run-age=$duration"
	expect 2 "invalid --max-run-age: $duration" --status
done
extra_arg=--max-run-age=1h
expect 2 'tmpcleaner: --max-run-age requires --status' --help
expect 2 'tmpcleaner: --max-run-age requires --status' --check
expect 2 'tmpcleaner: --max-run-age requires --status' --dry-run
extra_arg=
expect 2 'tmpcleaner: --max-run-age requires --status' --max-run-age=1h
extra_arg=--dry-run
expect 2 'unsupported argument: --dry-run' --status TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg=--exclude-prefix=/tmp/tmpcleaner-check-package
expect 2 'unsupported argument: --exclude-prefix=/tmp/tmpcleaner-check-package' --status TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--drop-in=$here/tmpcleaner.conf"
expect 2 "unsupported argument: --drop-in=$here/tmpcleaner.conf" --status TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg='--env-file=relative.env'
expect 2 'unsupported argument: --env-file=relative.env' --status TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--env-file=$home/missing.env"
expect 1 "--env-file requires a readable regular file: $home/missing.env" --status TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg=
# --env-file=FILE rejects relative/repeated paths (exit 2), missing/non-regular/malformed files and
# unknown keys (exit 1), validates loaded values, and lets explicit caller env win.
extra_arg='--env-file=relative.env'
expect 2 'unsupported argument: --env-file=relative.env' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--env-file=$home/second.env"
expect 2 '--env-file may only be specified once' "--env-file=$home/first.env" TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--env-file=$home/missing.env"
expect 1 "--env-file requires a readable regular file: $home/missing.env" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
extra_arg="--env-file=$home"
expect 1 "--env-file requires a readable regular file: $home" --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
printf 'PATH=/evil\n' > "$home/badkey.env"
extra_arg="--env-file=$home/badkey.env"
expect 1 'unsupported variable: PATH' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
printf '# comment\n; semi\nTMPCLEANER_AGE="6 hours"\n' > "$home/badage.env"
extra_arg="--env-file=$home/badage.env"
expect 1 'invalid TMPCLEANER_AGE: 6 hours' --check-config TMPCLEANER_CONF="$here/tmpcleaner.conf"
printf 'TMPCLEANER_CONF="%s/from-file.conf"\n' "$home" > "$home/prec.env"
extra_arg="--env-file=$home/prec.env"
expect 1 "cannot read $home/from-env.conf" --check-config TMPCLEANER_CONF="$home/from-env.conf"
extra_arg=

[ "$fail" -eq 0 ] && echo PASS
exit "$fail"
