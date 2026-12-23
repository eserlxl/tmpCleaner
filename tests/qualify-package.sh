#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Qualify the AUR package lifecycle (build from working tree via aurgen,
# install, service run, config-preserving reinstall, removal with .pacsave,
# and migration from a source install, including leftovers)
# in a disposable systemd container.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
image=tmpcleaner-qualify:latest
cid=

cleanup() {
	[ -z "$cid" ] || docker rm -f "$cid" >/dev/null 2>&1 || :
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

if ! command -v aurgen >/dev/null 2>&1; then
	echo 'SKIP: aurgen unavailable'
	exit 77
fi

if ! docker info >/dev/null 2>&1; then
	echo 'SKIP: docker unavailable'
	exit 77
fi

cd "$here"
if ! build_out=$(aurgen --build-only local 2>&1); then
	case "$build_out" in
		*"Missing dependencies"*|*"Failed to install missing dependencies"*)
			printf 'FAIL aurgen build: makepkg would need to install build dependencies:\n%s\n' "$build_out" >&2
			exit 1
			;;
	esac
	printf 'FAIL aurgen build:\n%s\n' "$build_out" >&2
	exit 1
fi

if ! pkglist=$(cd "$here/aur" && makepkg --packagelist); then
	echo 'FAIL aurgen build: makepkg --packagelist failed in aur/' >&2
	exit 1
fi

pkgfile=
while IFS= read -r candidate; do
	if [ -f "$candidate" ]; then
		pkgfile=$candidate
		break
	fi
done <<EOF
$pkglist
EOF

if [ -z "$pkgfile" ]; then
	echo 'FAIL aurgen build: built package file not found via makepkg --packagelist in aur/' >&2
	exit 1
fi

if ! docker image inspect "$image" >/dev/null 2>&1; then
	docker build --network host -t "$image" - <<'EOF'
FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed make
EOF
fi

cid=$(docker run -d \
	--network none \
	--cgroupns=private \
	--security-opt writable-cgroups=true \
	-e container=docker \
	--tmpfs /run \
	--tmpfs /run/lock \
	--tmpfs /tmp \
	-v "$pkgfile:/pkg/linux-tmpcleaner.pkg.tar:ro" \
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
	status_path=$1
	status_forbid=$2
	shift 2
	status_rc=0
	status_err_msg=
	if [ -n "$status_path" ]; then
		status_out=$(env PATH="$status_path" /usr/bin/tmpcleaner --status 2>&1) || status_rc=$?
	else
		status_out=$(/usr/bin/tmpcleaner --status 2>&1) || status_rc=$?
	fi
	if [ "$status_rc" -ne 0 ]; then
		status_err_msg="/usr/bin/tmpcleaner --status${status_path:+ (PATH=$status_path)} exited $status_rc: $status_out"
		return 1
	fi
	if printf '%s\n' "$status_out" | grep -Eq -- "$status_forbid"; then
		status_err_msg="unexpected --status warning or diagnostic${status_path:+ (PATH=$status_path)}: $status_out"
		return 1
	fi
	for status_want do
		if ! printf '%s\n' "$status_out" | grep -Fxq -- "$status_want"; then
			status_err_msg="/usr/bin/tmpcleaner --status${status_path:+ (PATH=$status_path)} missing '$status_want': $status_out"
			return 1
		fi
	done
	return 0
}

pkg=/pkg/linux-tmpcleaner.pkg.tar

# (1) pacman -U --noconfirm installs /usr/bin/tmpcleaner,
# /usr/lib/systemd/system/tmpcleaner.service and .timer,
# /etc/tmpcleaner/tmpcleaner.conf, /etc/tmpcleaner/tmpcleaner.conf.d and the license,
# the package lists the manual page and the guides (pacman can be set up not to extract them),
# the service's ExecStart names /usr/bin/tmpcleaner, tmpcleaner.timer is not enabled,
# .default is absent, and live /usr/bin/tmpcleaner --status passes with no warnings.
# A clean install prints no source-install warning.
if ! out=$(pacman -U --noconfirm "$pkg" 2>&1); then
	fail_check "pacman -U install" "$out"
elif printf '%s\n' "$out" | grep -Fq 'WARNING: tmpcleaner source install left in place'; then
	fail_check "pacman -U install" "unexpected source-install warning: $out"
elif [ ! -x /usr/bin/tmpcleaner ]; then
	fail_check "pacman -U install" "/usr/bin/tmpcleaner not installed"
elif [ ! -f /usr/lib/systemd/system/tmpcleaner.service ] || [ ! -f /usr/lib/systemd/system/tmpcleaner.timer ]; then
	fail_check "pacman -U install" "systemd units missing under /usr/lib/systemd/system"
elif [ ! -f /etc/tmpcleaner/tmpcleaner.conf ]; then
	fail_check "pacman -U install" "/etc/tmpcleaner/tmpcleaner.conf missing"
elif [ ! -d /etc/tmpcleaner/tmpcleaner.conf.d ]; then
	fail_check "pacman -U install" "/etc/tmpcleaner/tmpcleaner.conf.d missing"
elif [ -e /etc/tmpcleaner/tmpcleaner.conf.default ] || pacman -Qlq linux-tmpcleaner 2>/dev/null | grep -Fxq '/etc/tmpcleaner/tmpcleaner.conf.default'; then
	fail_check "pacman -U install" "/etc/tmpcleaner/tmpcleaner.conf.default is present or packaged"
elif ! pacman -Qlq linux-tmpcleaner 2>/dev/null | grep -Eq '^/usr/share/licenses/linux-tmpcleaner/.+'; then
	fail_check "pacman -U install" "license missing under /usr/share/licenses/linux-tmpcleaner"
elif ! pacman -Qlq linux-tmpcleaner 2>/dev/null | grep -Eq '^/usr/share/man/man8/tmpcleaner\.8(\.gz)?$' ||
	! pacman -Qlq linux-tmpcleaner 2>/dev/null | grep -Fxq '/usr/share/doc/tmpcleaner/cli-reference.md'; then
	fail_check "pacman -U install" "manual page or guides missing from the package"
elif ! grep -Eq '^ExecStart="?/usr/bin/tmpcleaner"?$' /usr/lib/systemd/system/tmpcleaner.service; then
	fail_check "pacman -U install" "ExecStart in /usr/lib/systemd/system/tmpcleaner.service does not name /usr/bin/tmpcleaner"
else
	lic=$(pacman -Qlq linux-tmpcleaner | grep -E '^/usr/share/licenses/linux-tmpcleaner/.+' | head -n 1)
	enabled=$(systemctl is-enabled tmpcleaner.timer 2>/dev/null || :)
	active=$(systemctl is-active tmpcleaner.timer 2>/dev/null || :)
	if [ ! -f "$lic" ]; then
		fail_check "pacman -U install" "license file $lic missing on disk"
	elif [ "$enabled" = enabled ] || [ "$active" = active ]; then
		fail_check "pacman -U install" "tmpcleaner.timer state is enabled=$enabled active=$active"
	elif ! check_status '' '^(warning|systemd|tmpcleaner):' \
		'config: /etc/tmpcleaner/tmpcleaner.conf: valid' \
		'timer: tmpcleaner.timer disabled, inactive (dead); start it with: systemctl enable --now tmpcleaner.timer' \
		'timer last trigger: never' \
		'timer next run: not scheduled' \
		'service: tmpcleaner.service from /usr/lib/systemd/system/tmpcleaner.service' \
		'service command: /usr/bin/tmpcleaner' \
		'rehearsal: off' \
		'last run: none recorded'; then
		fail_check "pacman -U install" "$status_err_msg"
	else
		pass "pacman -U install"
	fi
fi

# (2) tmpcleaner --dry-run exits 0 and systemctl start tmpcleaner.service succeeds.
if ! out=$(/usr/bin/tmpcleaner --dry-run 2>&1); then
	fail_check "dry-run and service start" "tmpcleaner --dry-run failed: ${out:-non-zero exit}"
elif ! out=$(systemctl start tmpcleaner.service 2>&1); then
	fail_check "dry-run and service start" "systemctl start tmpcleaner.service failed: $out"
else
	pass "dry-run and service start"
fi

# (3) After appending a local x rule to /etc/tmpcleaner/tmpcleaner.conf,
# reinstalling the same package with pacman -U --noconfirm keeps that rule.
printf '\nx /tmp/qualify-package-keep\n' >> /etc/tmpcleaner/tmpcleaner.conf
if ! out=$(pacman -U --noconfirm "$pkg" 2>&1); then
	fail_check "pacman -U reinstall keeps config" "$out"
elif ! grep -qx 'x /tmp/qualify-package-keep' /etc/tmpcleaner/tmpcleaner.conf; then
	fail_check "pacman -U reinstall keeps config" "reinstall overwrote edited /etc/tmpcleaner/tmpcleaner.conf"
else
	pass "pacman -U reinstall keeps config"
fi

# (4) pacman -R --noconfirm linux-tmpcleaner removes the binary and units and
# leaves the edited config as /etc/tmpcleaner/tmpcleaner.conf.pacsave.
if ! out=$(pacman -R --noconfirm linux-tmpcleaner 2>&1); then
	fail_check "pacman -R remove" "$out"
elif [ -e /usr/bin/tmpcleaner ] || [ -e /usr/lib/systemd/system/tmpcleaner.service ] || [ -e /usr/lib/systemd/system/tmpcleaner.timer ]; then
	fail_check "pacman -R remove" "binary or systemd units left behind after removal"
elif [ -e /etc/tmpcleaner/tmpcleaner.conf ]; then
	fail_check "pacman -R remove" "/etc/tmpcleaner/tmpcleaner.conf still present after removal"
elif [ ! -f /etc/tmpcleaner/tmpcleaner.conf.pacsave ]; then
	fail_check "pacman -R remove" "/etc/tmpcleaner/tmpcleaner.conf.pacsave was not written"
elif ! grep -qx 'x /tmp/qualify-package-keep' /etc/tmpcleaner/tmpcleaner.conf.pacsave; then
	fail_check "pacman -R remove" "/etc/tmpcleaner/tmpcleaner.conf.pacsave missing local rule"
else
	pass "pacman -R remove"
fi

# (5) A source install followed by default uninstall leaves an edited config
# that pacman -U --noconfirm preserves without filesystem conflicts, writing .pacnew.
cp -R /src /build
cd /build
if pacman -Q linux-tmpcleaner >/dev/null 2>&1; then
	fail_check "source install then package" "package still installed before source install"
elif ! out=$(make install 2>&1); then
	fail_check "source install then package" "make install failed: $out"
else
	printf '\nx /tmp/qualify-source-keep\n' >> /etc/tmpcleaner/tmpcleaner.conf
	if ! out=$(make uninstall 2>&1); then
		fail_check "source install then package" "make uninstall failed: $out"
	elif ! out=$(pacman -U --noconfirm "$pkg" 2>&1); then
		fail_check "source install then package" "$out"
	elif ! grep -qx 'x /tmp/qualify-source-keep' /etc/tmpcleaner/tmpcleaner.conf; then
		fail_check "source install then package" "package install overwrote source config's local rule"
	elif [ ! -f /etc/tmpcleaner/tmpcleaner.conf.pacnew ]; then
		fail_check "source install then package" "/etc/tmpcleaner/tmpcleaner.conf.pacnew was not written"
	elif grep -qx 'x /tmp/qualify-source-keep' /etc/tmpcleaner/tmpcleaner.conf.pacnew; then
		fail_check "source install then package" "/etc/tmpcleaner/tmpcleaner.conf.pacnew contains local rule"
	else
		pass "source install then package"
	fi
fi
rm -f /etc/tmpcleaner/tmpcleaner.conf.pacnew

# (6) Check migration advice on a fresh install and a same-version upgrade.
source_bin=/usr/local/bin/tmpcleaner
source_service=/etc/systemd/system/tmpcleaner.service
source_timer=/etc/systemd/system/tmpcleaner.timer

migration_files() {
	for path in "$source_bin" "$source_service" "$source_timer"; do
		if [ -L "$path" ]; then
			printf '%s -> %s\n' "$path" "$(readlink "$path")"
		elif [ -f "$path" ]; then
			sha256sum "$path"
		fi
	done
}

check_shadowed_status() {
	check_status "$1" "$2" \
		'config: /etc/tmpcleaner/tmpcleaner.conf: valid' \
		'warning: /etc/systemd/system/tmpcleaner.timer shadows /usr/lib/systemd/system/tmpcleaner.timer' \
		'service: tmpcleaner.service from /etc/systemd/system/tmpcleaner.service' \
		'warning: /etc/systemd/system/tmpcleaner.service shadows /usr/lib/systemd/system/tmpcleaner.service' \
		'service command: /usr/local/bin/tmpcleaner' \
		"$3" \
		'rehearsal: off'
}

# With both installs present, /usr/local/bin ahead of /usr/bin on PATH matches
# the service command so --status warns about the extra /usr/bin copy; without
# /usr/local/bin on PATH, command -v resolves to /usr/bin so --status warns of
# the PATH mismatch instead.
check_migration_status() {
	check_shadowed_status /usr/local/bin:/usr/bin:/bin \
		'^(systemd|tmpcleaner):|tmpcleaner on PATH is|\.pacnew' \
		'warning: another tmpcleaner is installed at /usr/bin/tmpcleaner; the service runs /usr/local/bin/tmpcleaner' &&
	check_shadowed_status /usr/bin:/bin \
		'^(systemd|tmpcleaner):|another tmpcleaner is installed at|\.pacnew' \
		'warning: tmpcleaner on PATH is /usr/bin/tmpcleaner, but the service runs /usr/local/bin/tmpcleaner'
}

check_migration() {
	scenario=$1
	shift
	before=$(migration_files)
	expected=$(
		# Follow the hook's path order: a mask notice for a /dev/null symlink,
		# an override notice for any other existing path not passed for removal.
		for path in "$source_bin" "$source_service" "$source_timer"; do
			[ -e "$path" ] || [ -L "$path" ] || continue
			if [ "$path" != "$source_bin" ] && [ -L "$path" ] && [ "$(readlink "$path")" = /dev/null ]; then
				printf 'Keeping systemd mask %s in place.\n' "$path"
				continue
			fi
			case " $* " in
			*" $path "*) ;;
			*)
				printf 'Keeping local override %s: it takes precedence over the package. Compare it with your source checkout if migrating.\n' "$path"
				;;
			esac
		done
		if [ "$#" -gt 0 ]; then
			printf '%s\n' 'WARNING: tmpcleaner source install left in place:'
			printf '  sudo rm -- %s\n' "$@"
		fi
		# make install wrote these before the first scenario and no scenario removes them.
		printf '  sudo rm -- %s\n' /etc/tmpcleaner/tmpcleaner.conf.default /usr/local/share/man/man8/tmpcleaner.8
		printf '  sudo rm -r -- %s\n' /usr/local/share/doc/tmpcleaner
	)
	for transaction in install upgrade; do
		if ! out=$(pacman -U --noconfirm "$pkg" 2>&1); then
			fail_check "$scenario ($transaction)" "$out"
			exit 1
		fi
		advice=$(printf '%s\n' "$out" | grep -E \
			'Keeping systemd mask |Keeping local override |WARNING: tmpcleaner source install left in place|sudo rm |make uninstall|systemctl unmask|Delete the listed files' || :)
		if [ "$advice" != "$expected" ]; then
			fail_check "$scenario ($transaction)" "unexpected migration advice: $out"
		elif [ "$(migration_files)" != "$before" ]; then
			fail_check "$scenario ($transaction)" "local files or symlinks changed"
		elif [ "$scenario" = "source install left in place" ] && ! check_migration_status; then
			fail_check "$scenario ($transaction)" "$status_err_msg"
		else
			pass "$scenario ($transaction)"
		fi
	done
	if ! out=$(pacman -R --noconfirm linux-tmpcleaner 2>&1); then
		fail_check "$scenario" "package removal failed: $out"
		exit 1
	fi
}

if ! out=$(pacman -R --noconfirm linux-tmpcleaner 2>&1); then
	fail_check "source install left in place" "package removal failed: $out"
elif ! out=$(make install 2>&1); then
	fail_check "source install left in place" "make install failed: $out"
else
	check_migration "source install left in place" "$source_bin" "$source_service" "$source_timer"

	# The custom service still has the source ExecStart. Only the wrapper matches.
	printf '\n[Service]\nNice=10\n' >> "$source_service"
	rm "$source_timer"
	ln -s /dev/null "$source_timer"
	check_migration "source wrapper with custom service and masked timer" "$source_bin"

	# A local symlink can even point to a byte-for-byte match.
	rm "$source_bin" "$source_timer"
	ln -s /usr/bin/tmpcleaner "$source_bin"
	sed 's/^OnBootSec=5min$/OnBootSec=2h/' tmpcleaner.timer > "$source_timer"
	check_migration "administrator units"

	rm "$source_bin" "$source_service" "$source_timer"
	ln -s /dev/null "$source_service"
	ln -s /dev/null "$source_timer"
	check_migration "masked units"
fi

exit "$fail"
IN_CONTAINER
