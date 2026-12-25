#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Qualify the installed tmpCleaner service, timer, --status output, journal output,
# metrics and source install/uninstall/reinstall lifecycle in disposable systemd containers:
# Arch Linux, then Debian with an older systemd and dash as sh. An argument selects one of them.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
case ${1-} in
'')
	sh "$0" arch && sh "$0" debian
	exit
	;;
arch)
	image=tmpcleaner-qualify:latest
	tmp_options=mode=1777
	;;
debian)
	image=tmpcleaner-qualify-debian:latest
	# Before systemd 262 a run needs a mount namespace to keep directory access times, which
	# Docker's default rights refuse. It needs none on a /tmp that does not update them.
	tmp_options=mode=1777,nodiratime
	;;
*)
	echo "usage: $0 [arch|debian]" >&2
	exit 2
	;;
esac
cid=

cleanup() {
	[ -z "$cid" ] || docker rm -fv "$cid" >/dev/null 2>&1 || :
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

if ! docker info >/dev/null 2>&1; then
	echo 'SKIP: docker unavailable'
	exit 77
fi

if ! docker image inspect "$image" >/dev/null 2>&1; then
	case $1 in
	arch)
		docker build --network host -t "$image" - <<'EOF'
FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed make
EOF
		;;
	debian)
		docker build --network host -t "$image" - <<'EOF'
FROM debian:stable
RUN apt-get update && apt-get install -y --no-install-recommends gawk make mount systemd
EOF
		;;
	esac
fi
echo "== $1"

# ramfs lets the installed selector run on a filesystem without birth time. The inner quotes keep
# a comma inside one volume option.
cid=$(docker run -d \
	--network none \
	--cgroupns=private \
	--security-opt writable-cgroups=true \
	-e container=docker \
	--tmpfs /run \
	--tmpfs /run/lock \
	--mount "type=volume,dst=/tmp,volume-driver=local,volume-opt=type=ramfs,volume-opt=device=ramfs,\"volume-opt=o=$tmp_options\",volume-nocopy" \
	-v "$here:/src:ro" \
	"$image" /usr/lib/systemd/systemd)

booted=0
i=0
while [ "$i" -lt 60 ]; do
	state=$(docker exec "$cid" systemctl is-system-running 2>/dev/null || :)
	case "$state" in
		running|degraded)
			booted=1
			break
			;;
	esac
	i=$((i + 1))
	sleep 1
done

if [ "$booted" -ne 1 ]; then
	echo "FAIL boot: systemctl is-system-running remained '${state:-unknown}'"
	exit 1
fi

docker exec -i "$cid" sh -eu <<'IN_CONTAINER'
fail=0
pass() {
	printf 'PASS %s\n' "$1"
}
fail_check() {
	printf 'FAIL %s: %s\n' "$1" "$2"
	fail=1
}
check_status() {
	status_rc=0
	status_err_msg=
	status_out=$(/usr/local/bin/tmpcleaner --status 2>&1) || status_rc=$?
	if [ "$status_rc" -ne 0 ]; then
		status_err_msg="tmpcleaner --status exited $status_rc: $status_out"
		return 1
	fi
	if printf '%s\n' "$status_out" | grep -Eq '^(warning|systemd|tmpcleaner):'; then
		status_err_msg="unexpected --status warning or diagnostic: $status_out"
		return 1
	fi
	for want in \
		'config: /etc/tmpcleaner/tmpcleaner.conf: valid' \
		'service: tmpcleaner.service from /etc/systemd/system/tmpcleaner.service' \
		'service command: /usr/local/bin/tmpcleaner' \
		'rehearsal: off' \
		"$@"; do
		if ! printf '%s\n' "$status_out" | grep -Fxq -- "$want"; then
			status_err_msg="tmpcleaner --status missing '$want': $status_out"
			return 1
		fi
	done
	return 0
}
check_ready_status() {
	status_rc=0
	status_err_msg=
	if ! status_stderr=$(mktemp); then
		status_err_msg='could not create a file for --status stderr'
		return 1
	fi
	status_out=$(/usr/local/bin/tmpcleaner --status --require-ready --max-run-age=1h --json 2>"$status_stderr") || status_rc=$?
	if [ "$status_rc" -ne 0 ] || [ -s "$status_stderr" ]; then
		status_err_msg="tmpcleaner readiness JSON check exited $status_rc: $status_out $(cat "$status_stderr")"
	fi
	rm -f "$status_stderr"
	[ -z "$status_err_msg" ] || return 1
	for want in \
		'"exit_status":0,' \
		'"systemd_available":true,' \
		'"last_run":{"state":"succeeded",' \
		'"warnings":[]'; do
		if ! printf '%s\n' "$status_out" | grep -Fq -- "$want"; then
			status_err_msg="tmpcleaner readiness JSON check missing '$want': $status_out"
			return 1
		fi
	done
	return 0
}

cp -R /src /build
cd /build

# (1) make install with default variables installs the binary, units, config, page and guides,
# leaves tmpcleaner.timer disabled, and passes live --status readiness checks.
if ! out=$(make install 2>&1); then
	fail_check "make install" "$out"
elif [ ! -x /usr/local/bin/tmpcleaner ]; then
	fail_check "make install" "/usr/local/bin/tmpcleaner not installed"
elif [ ! -f /etc/systemd/system/tmpcleaner.service ] || [ ! -f /etc/systemd/system/tmpcleaner.timer ]; then
	fail_check "make install" "systemd units missing under /etc/systemd/system"
elif [ ! -f /etc/tmpcleaner/tmpcleaner.conf ] || [ ! -f /etc/tmpcleaner/tmpcleaner.conf.default ] || [ ! -d /etc/tmpcleaner/tmpcleaner.conf.d ]; then
	fail_check "make install" "configuration files missing under /etc/tmpcleaner"
elif [ ! -f /usr/local/share/man/man8/tmpcleaner.8 ] || [ ! -f /usr/local/share/doc/tmpcleaner/cli-reference.md ]; then
	fail_check "make install" "manual page or guides missing under /usr/local/share"
else
	enabled=$(systemctl is-enabled tmpcleaner.timer 2>/dev/null || :)
	active=$(systemctl is-active tmpcleaner.timer 2>/dev/null || :)
	if [ "$enabled" != disabled ] || [ "$active" = active ]; then
		fail_check "make install" "tmpcleaner.timer state is enabled=$enabled active=$active"
	elif ! check_status \
		'timer: tmpcleaner.timer disabled, inactive (dead); start it with: systemctl enable --now tmpcleaner.timer' \
		'timer last trigger: never' \
		'timer next run: not scheduled' \
		'last run: none recorded'; then
		fail_check "make install" "$status_err_msg"
	else
		status_rc=0
		out=$(/usr/local/bin/tmpcleaner --status --require-ready 2>&1) || status_rc=$?
		if [ "$status_rc" -ne 1 ]; then
			fail_check "make install" "tmpcleaner --status --require-ready exited $status_rc with the timer disabled: $out"
		else
			pass "make install"
		fi
	fi
fi

# (2) tmpcleaner --dry-run exits 0.
if out=$(/usr/local/bin/tmpcleaner --dry-run 2>&1); then
	pass "tmpcleaner --dry-run"
else
	fail_check "tmpcleaner --dry-run" "${out:-non-zero exit}"
fi

# (3) Service, age, protections, journal summary/JSON record and metrics.
# The first run uses the shipped 12h age and supplies the prose journal line.
mkdir -p /etc/systemd/system/tmpcleaner.service.d /var/lib/tmpcleaner-qualify
extracted_dir=$(mktemp -d /tmp/qualify-extracted.XXXXXX)
touch -d '13 hours ago' "$extracted_dir"
if [ "$(stat -c %w "$extracted_dir")" != - ]; then
	svc_err="expected $extracted_dir to have no reported birth time"
elif ! out=$(systemctl start tmpcleaner.service 2>&1); then
	svc_err="initial systemctl start failed: $out"
elif [ ! -d "$extracted_dir" ]; then
	svc_err="fresh empty directory with backdated mtime was removed"
else
	svc_err=
fi

cat > /etc/systemd/system/tmpcleaner.service.d/qualify.conf <<'DROPIN'
[Service]
Environment=TMPCLEANER_AGE=2s TMPCLEANER_SUMMARY=json TMPCLEANER_METRICS=/var/lib/tmpcleaner-qualify/tmpcleaner.prom
ReadWritePaths=/var/lib/tmpcleaner-qualify
DROPIN
systemctl daemon-reload

printf 'x %%T/qualify-job\n' > /usr/lib/tmpfiles.d/zz-tmpcleaner-qualify.conf
rm -rf /tmp/qualify-unprotected /tmp/qualify-open /tmp/qualify-keep /tmp/krb5cc_qualify /tmp/qualify-job /tmp/qualify-job-sibling /tmp/qualify-fresh
printf 'remove-me\n' > /tmp/qualify-unprotected
printf 'held-open\n' > /tmp/qualify-open
sleep 300 < /tmp/qualify-open >/dev/null 2>&1 &
holder_pid=$!
mkdir -p /tmp/qualify-keep
: > /tmp/qualify-keep/.tmpcleaner-keep
printf 'kept-by-marker\n' > /tmp/qualify-keep/file
printf 'kerberos-cache\n' > /tmp/krb5cc_qualify
printf 'kept-by-percent-t\n' > /tmp/qualify-job
printf 'remove-sibling\n' > /tmp/qualify-job-sibling

# Keep the fresh control's mtime beyond the service timeout.
printf 'fresh\n' > /tmp/qualify-fresh
touch -m -d '+1 hour' /tmp/qualify-fresh
sleep 3

if [ -n "$svc_err" ]; then
	:
elif ! preview_out=$(env -u TMPDIR -u TEMP -u TMP -u RUNTIME_DIRECTORY TMPCLEANER_AGE=2s /usr/local/bin/tmpcleaner --dry-run 2>&1); then
	svc_err="manual --dry-run failed: $preview_out"
elif printf '%s\n' "$preview_out" | grep -Fq '"/tmp/qualify-job"'; then
	svc_err="manual --dry-run did not protect /tmp/qualify-job"
elif ! printf '%s\n' "$preview_out" | grep -Eq '^Would remove (file )?"/tmp/qualify-job-sibling"$'; then
	svc_err="manual --dry-run did not select /tmp/qualify-job-sibling for removal"
elif ! out=$(systemctl start tmpcleaner.service 2>&1); then
	svc_err="systemctl start failed: $out"
elif [ -e /tmp/qualify-unprotected ]; then
	svc_err="/tmp/qualify-unprotected was not removed"
elif [ -e "$extracted_dir" ]; then
	svc_err="empty directory with aged ctime and mtime was not removed"
elif [ ! -f /tmp/qualify-open ]; then
	svc_err="/tmp/qualify-open held open by sleep was removed"
elif [ ! -f /tmp/qualify-keep/.tmpcleaner-keep ] || [ ! -f /tmp/qualify-keep/file ]; then
	svc_err="/tmp/qualify-keep fixture was removed"
elif [ ! -f /tmp/krb5cc_qualify ]; then
	svc_err="/tmp/krb5cc_qualify was removed"
elif [ ! -f /tmp/qualify-job ]; then
	svc_err="/tmp/qualify-job protected by %T exclusion was removed"
elif [ -e /tmp/qualify-job-sibling ]; then
	svc_err="/tmp/qualify-job-sibling was not removed"
elif [ ! -f /tmp/qualify-fresh ]; then
	svc_err="/tmp/qualify-fresh was removed"
elif [ ! -f /var/lib/tmpcleaner-qualify/tmpcleaner.prom ]; then
	svc_err="metrics file /var/lib/tmpcleaner-qualify/tmpcleaner.prom was not written"
elif ! grep -qx 'tmpcleaner_last_exit_status 0' /var/lib/tmpcleaner-qualify/tmpcleaner.prom; then
	svc_err="metrics file missing 'tmpcleaner_last_exit_status 0'"
else
	journalctl --sync >/dev/null 2>&1 || :
	logs=$(journalctl -u tmpcleaner.service --no-pager -o cat 2>&1 || :)
	if ! printf '%s\n' "$logs" | grep -Eq '^tmpcleaner: [0-9]+ files and [0-9]+ directories disappeared during the run$'; then
		svc_err="missing prose summary line in journal"
	else
		json_count=$(printf '%s\n' "$logs" | grep -c '^{"tmpcleaner":"run","exit_status":0,"failure":null,"removed_files":[1-9][0-9]*,"removed_directories":[1-9][0-9]*,"removed_bytes":[1-9][0-9]*,"counts_available":true,"pressure_active":false,"partial_protection_walk":false}$' || :)
		if [ "$json_count" -ne 1 ]; then
			svc_err="expected 1 JSON completion record with exit_status 0 in journal (got $json_count)"
		fi
	fi
fi

if [ -z "$svc_err" ]; then
	rm -f /var/lib/tmpcleaner-qualify/service.rules
	cat > /etc/systemd/system/tmpcleaner.service.d/qualify.conf <<'DROPIN'
[Service]
ExecStart=
ExecStart=/usr/local/bin/tmpcleaner --print-rules
StandardOutput=file:/var/lib/tmpcleaner-qualify/service.rules
ReadWritePaths=/var/lib/tmpcleaner-qualify
DROPIN
	systemctl daemon-reload
	if ! out=$(systemctl start tmpcleaner.service 2>&1); then
		svc_err="service --print-rules failed: $out"
	elif ! grep -Eq '^x "/run/tmpcleaner/tmp\.[^"/]+"$' /var/lib/tmpcleaner-qualify/service.rules; then
		svc_err="service did not create scratch under /run/tmpcleaner"
	elif ! grep -Fxq 'x %T/qualify-job' /var/lib/tmpcleaner-qualify/service.rules; then
		svc_err="service rules missing distribution %T exclusion"
	fi
fi

# A probe during a run reads the start timestamp of the activating oneshot. The
# run lasts long enough to exceed a 1s limit and then ends successfully.
if [ -z "$svc_err" ]; then
	cat > /etc/systemd/system/tmpcleaner.service.d/qualify.conf <<'DROPIN'
[Service]
ExecStart=
ExecStart=/usr/bin/sleep 20
DROPIN
	systemctl daemon-reload
	systemctl start tmpcleaner.service &
	start_pid=$!
	# A loaded host can activate the unit late, so wait for evidence instead of a
	# fixed delay: the unit is activating and its run started at least 2s ago.
	run_ready=0
	wait_props=
	wait_deadline=$(($(date +%s) + 15))
	while [ "$(date +%s)" -lt "$wait_deadline" ]; do
		wait_props=$(systemctl show --property=ActiveState,ExecMainStartTimestamp --timestamp=unix tmpcleaner.service 2>&1 || :)
		run_started=$(printf '%s\n' "$wait_props" | sed -n 's/^ExecMainStartTimestamp=@\([1-9][0-9]*\)$/\1/p')
		if printf '%s\n' "$wait_props" | grep -Fxq 'ActiveState=activating' &&
			[ -n "$run_started" ] && [ "$(($(date +%s) - run_started))" -ge 2 ]; then
			run_ready=1
			break
		fi
		sleep 0.2
	done
	if [ "$run_ready" -ne 1 ]; then
		svc_err="timed out after 15s waiting for a run in progress started at least 2s ago: $wait_props"
	else
		props=$(systemctl show --property=ActiveState,Result,ExecMainStartTimestamp --timestamp=unix tmpcleaner.service 2>&1 || :)
		recent_rc=0
		recent_out=$(/usr/local/bin/tmpcleaner --status --max-run-age=1h 2>&1) || recent_rc=$?
		old_rc=0
		old_out=$(/usr/local/bin/tmpcleaner --status --max-run-age=1s 2>&1) || old_rc=$?
		if ! printf '%s\n' "$props" | grep -Fxq 'ActiveState=activating' ||
			! printf '%s\n' "$props" | grep -Fxq 'Result=success' ||
			! printf '%s\n' "$props" | grep -Eq '^ExecMainStartTimestamp=@[1-9][0-9]*$'; then
			svc_err="unexpected properties of a run in progress: $props"
		elif [ "$recent_rc" -ne 0 ] || printf '%s\n' "$recent_out" | grep -Fq -- '--max-run-age='; then
			svc_err="--status --max-run-age=1h exited $recent_rc during a recent run: $recent_out"
		elif [ "$old_rc" -ne 1 ] || ! printf '%s\n' "$old_out" |
			grep -Eq 'max-run-age=1s check failed \(the run in progress started [0-9]+ seconds ago\)$'; then
			svc_err="--status --max-run-age=1s exited $old_rc during an older run: $old_out"
		fi
	fi
	if ! wait "$start_pid" && [ -z "$svc_err" ]; then
		svc_err='the sleeping service run failed'
	fi
fi

kill "$holder_pid" 2>/dev/null || :
wait "$holder_pid" 2>/dev/null || :
rm -rf /tmp/qualify-unprotected /tmp/qualify-open /tmp/qualify-keep /tmp/krb5cc_qualify /tmp/qualify-job /tmp/qualify-job-sibling /tmp/qualify-fresh "$extracted_dir"
rm -rf /etc/systemd/system/tmpcleaner.service.d /var/lib/tmpcleaner-qualify /usr/lib/tmpfiles.d/zz-tmpcleaner-qualify.conf
systemctl daemon-reload

if [ -z "$svc_err" ]; then
	pass "tmpcleaner.service run"
else
	fail_check "tmpcleaner.service run" "$svc_err"
fi

# (4) systemctl enable --now tmpcleaner.timer enables it, lists a next elapse,
# and is reflected in live tmpcleaner --status and readiness JSON output.
# systemd forgot the runs of check 3, because no active unit referred to the service then,
# so one run is started while the timer is active.
if ! out=$({ systemctl enable --now tmpcleaner.timer && systemctl start tmpcleaner.service; } 2>&1); then
	fail_check "tmpcleaner.timer" "$out"
else
	enabled=$(systemctl is-enabled tmpcleaner.timer 2>/dev/null || :)
	active=$(systemctl is-active tmpcleaner.timer 2>/dev/null || :)
	timers=$(systemctl list-timers --no-pager tmpcleaner.timer 2>&1 || :)
	timer_row=$(printf '%s\n' "$timers" | grep 'tmpcleaner\.timer' || :)
	if [ "$enabled" != enabled ] || [ "$active" != active ]; then
		fail_check "tmpcleaner.timer" "state is enabled=$enabled active=$active"
	elif [ -z "$timer_row" ] || printf '%s\n' "$timer_row" | grep -Eq '^[[:space:]]*(-|n/a)([[:space:]]|$)'; then
		fail_check "tmpcleaner.timer" "not listed with a next elapse: $timers"
	elif ! check_status 'timer: tmpcleaner.timer enabled, active (waiting)'; then
		fail_check "tmpcleaner.timer" "$status_err_msg"
	elif ! printf '%s\n' "$status_out" | grep -Eq '^timer next run: [A-Z][a-z]{2} [0-9-]+ [0-9:]+ [^ ]+ \([^[:space:]].* after boot\)$' ||
		printf '%s\n' "$status_out" | grep -Eq '\((n/a|0|infinity) after boot\)$'; then
		fail_check "tmpcleaner.timer" "tmpcleaner --status did not report scheduled timer next run: $status_out"
	elif ! printf '%s\n' "$status_out" | grep -Eq '^last run: succeeded \(exit status 0\) at .+$'; then
		fail_check "tmpcleaner.timer" "tmpcleaner --status did not report succeeded last run: $status_out"
	elif ! check_ready_status; then
		fail_check "tmpcleaner.timer" "$status_err_msg"
	else
		pass "tmpcleaner.timer"
	fi
fi

# (5) make uninstall removes .default and keeps config, make install over an unedited config leaves
# no tmpcleaner.conf.new, make install preserves edited config and writes
# tmpcleaner.conf.new, and make uninstall KEEP_CONFIG=0 removes config.
lifecycle_err=
if ! out=$(make uninstall 2>&1); then
	lifecycle_err="make uninstall failed: $out"
elif [ -e /usr/local/bin/tmpcleaner ] || [ -e /etc/systemd/system/tmpcleaner.service ] || [ -e /etc/systemd/system/tmpcleaner.timer ]; then
	lifecycle_err="make uninstall left binary or units behind"
elif [ -L /etc/systemd/system/timers.target.wants/tmpcleaner.timer ]; then
	# The link dangles without the unit file, so -e would not see it.
	lifecycle_err="make uninstall left tmpcleaner.timer enabled"
elif [ -e /usr/local/share/man/man8/tmpcleaner.8 ] || [ -e /usr/local/share/doc/tmpcleaner ]; then
	lifecycle_err="make uninstall left the manual page or guides behind"
elif [ ! -f /etc/tmpcleaner/tmpcleaner.conf ]; then
	lifecycle_err="make uninstall removed /etc/tmpcleaner/tmpcleaner.conf"
elif [ -e /etc/tmpcleaner/tmpcleaner.conf.default ]; then
	lifecycle_err="make uninstall left /etc/tmpcleaner/tmpcleaner.conf.default behind"
elif ! out=$(make install 2>&1); then
	lifecycle_err="unedited reinstall failed: $out"
elif [ -e /etc/tmpcleaner/tmpcleaner.conf.new ]; then
	lifecycle_err="unedited reinstall created /etc/tmpcleaner/tmpcleaner.conf.new"
else
	printf '\nx /tmp/qualify-local-keep\n' >> /etc/tmpcleaner/tmpcleaner.conf
	if ! out=$(make install 2>&1); then
		lifecycle_err="reinstall failed: $out"
	elif ! grep -qx 'x /tmp/qualify-local-keep' /etc/tmpcleaner/tmpcleaner.conf; then
		lifecycle_err="reinstall overwrote edited /etc/tmpcleaner/tmpcleaner.conf"
	elif [ ! -f /etc/tmpcleaner/tmpcleaner.conf.new ] || [ "$(sha256sum < /build/tmpcleaner.conf)" != "$(sha256sum < /etc/tmpcleaner/tmpcleaner.conf.new)" ]; then
		lifecycle_err="reinstall did not write /etc/tmpcleaner/tmpcleaner.conf.new matching shipped config"
	elif ! out=$(make uninstall KEEP_CONFIG=0 2>&1); then
		lifecycle_err="make uninstall KEEP_CONFIG=0 failed: $out"
	elif [ -e /usr/local/bin/tmpcleaner ] || [ -e /etc/systemd/system/tmpcleaner.service ] || [ -e /etc/systemd/system/tmpcleaner.timer ] || [ -e /etc/tmpcleaner ]; then
		lifecycle_err="make uninstall KEEP_CONFIG=0 left installed files or /etc/tmpcleaner behind"
	elif [ -e /usr/local/share/man/man8/tmpcleaner.8 ] || [ -e /usr/local/share/doc/tmpcleaner ]; then
		lifecycle_err="make uninstall KEEP_CONFIG=0 left the manual page or guides behind"
	fi
fi

if [ -z "$lifecycle_err" ]; then
	pass "install/uninstall lifecycle"
else
	fail_check "install/uninstall lifecycle" "$lifecycle_err"
fi

exit "$fail"
IN_CONTAINER
