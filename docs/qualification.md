# Container qualification

What `tests/qualify-container.sh` proves, how to run and read it, its cost, and the limits of the container environment.

## What it proves

The mandatory unit suite (`tests/test.sh`) runs `tmpcleaner` directly under `PATH` shims with a retargeted scratch directory. Most cases strip birth and status-change letters so the fixtures can be backdated. The extracted-entry case strips only directory birth time (`B`) to test whether ctime keeps an empty directory whose mtime was backdated.

`tests/qualify-container.sh` boots a disposable Arch Linux container with `/usr/lib/systemd/systemd` as PID 1 and verifies five checks end to end:

1. **`make install`**: Installs `/usr/local/bin/tmpcleaner`, `/etc/systemd/system/tmpcleaner.service`, `/etc/systemd/system/tmpcleaner.timer`, `/etc/tmpcleaner/tmpcleaner.conf`, `/etc/tmpcleaner/tmpcleaner.conf.default`, `/etc/tmpcleaner/tmpcleaner.conf.d`, `/usr/local/share/man/man8/tmpcleaner.8` and the user guides in `/usr/local/share/doc/tmpcleaner` with default Makefile variables, reloads `systemd`, and leaves `tmpcleaner.timer` disabled and inactive. It then runs `/usr/local/bin/tmpcleaner --status` against live `systemd` and verifies exit `0` (with no `warning:`, `systemd:`, or `tmpcleaner:` diagnostics), `config: /etc/tmpcleaner/tmpcleaner.conf: valid`, `timer: tmpcleaner.timer disabled, inactive (dead); start it with: systemctl enable --now tmpcleaner.timer`, `timer last trigger: never`, `timer next run: not scheduled`, `service: tmpcleaner.service from /etc/systemd/system/tmpcleaner.service`, `service command: /usr/local/bin/tmpcleaner`, `rehearsal: off`, and `last run: none recorded`. With the timer disabled, `/usr/local/bin/tmpcleaner --status --require-ready` exits `1`.
2. **`tmpcleaner --dry-run`**: Runs the installed `/usr/local/bin/tmpcleaner --dry-run` against `/tmp` and exits `0`.
3. **`tmpcleaner.service` run** exercises the shipped `abcmBCM` selector under the sandbox settings of the shipped `tmpcleaner.service`. On the container's `/tmp` ramfs, `stat -c %w` must report `-` for a newly created empty directory with a 13-hour-old modification time. The directory must survive its first run at the default 12-hour age. Once its ctime is older than the `TMPCLEANER_AGE=2s` override, the next run must remove it, an aged unprotected file, and an aged sibling of a distribution `%T` exclusion (`/tmp/qualify-job-sibling`). An aged file held open by a background `sleep`, an aged directory protected by `.tmpcleaner-keep`, `/tmp/krb5cc_qualify`, `/tmp/qualify-job` (protected by a distribution `x %T/qualify-job` rule in both the manual `--dry-run` preview and the service run), and a newly created file must survive. The preview must also list `/tmp/qualify-job-sibling` for removal.

   The first run logs the prose journal summary. With `TMPCLEANER_SUMMARY=json`, the second run must emit exactly one JSON completion record with `"exit_status":0`. The check also verifies that `TMPCLEANER_METRICS` writes `tmpcleaner_last_exit_status 0` to `/var/lib/tmpcleaner-qualify/tmpcleaner.prom` through `ReadWritePaths=/var/lib/tmpcleaner-qualify`, and that `tmpcleaner.service` still imports `x %T/qualify-job` and creates its scratch directory under `/run/tmpcleaner`.

   Last, the check replaces the service command with `/usr/bin/sleep 20` and probes the run 3 seconds after starting it. `systemd` must report `ActiveState=activating`, `Result=success` and a nonzero Unix `ExecMainStartTimestamp`. `tmpcleaner --status --max-run-age=1h` must exit `0` without a run-age warning. `tmpcleaner --status --max-run-age=1s` must exit `1` with a warning that ends in `max-run-age=1s check failed (the run in progress started N seconds ago)`. The sleeping run must then end successfully.
4. **`tmpcleaner.timer`**: Runs `systemctl enable --now tmpcleaner.timer`, verifies that the timer is enabled, active, and listed with a scheduled next elapse in `systemctl list-timers`, and runs `/usr/local/bin/tmpcleaner --status` again to verify exit `0` (with no `warning:`, `systemd:`, or `tmpcleaner:` diagnostics), `config: /etc/tmpcleaner/tmpcleaner.conf: valid`, `timer: tmpcleaner.timer enabled, active (waiting)`, a scheduled `timer next run:` after boot, `service: tmpcleaner.service from /etc/systemd/system/tmpcleaner.service`, `service command: /usr/local/bin/tmpcleaner`, `rehearsal: off`, and `last run: succeeded (exit status 0) at ...`. It then runs `/usr/local/bin/tmpcleaner --status --require-ready --max-run-age=1h --json` and verifies exit `0`, empty stderr, and a JSON report with `"exit_status":0`, `"systemd_available":true`, `"warnings":[]`, and `last_run.state` set to `succeeded`. This exercises the readiness gate with live timer and service properties and checks the age of the last successful run using systemd’s `ExecMainExitTimestamp=@...` output.
5. **Install/uninstall lifecycle**: Verifies that `make uninstall` disables the timer and removes the binary, units, manual page, guides and `/etc/tmpcleaner/tmpcleaner.conf.default` while preserving `/etc/tmpcleaner/tmpcleaner.conf`; that reinstalling an unedited config creates no `.new`; that a subsequent `make install` keeps local edits to `/etc/tmpcleaner/tmpcleaner.conf` and writes `/etc/tmpcleaner/tmpcleaner.conf.new`; and that `make uninstall KEEP_CONFIG=0` removes the binary, units, manual page, guides and `/etc/tmpcleaner`.

## How to run it

From the repository root on a host with Docker access:

```sh
sh tests/qualify-container.sh
```

The script prints one `PASS <check>` or `FAIL <check>: <detail>` line per check and exits `0` only when all five checks pass:

```text
PASS make install
PASS tmpcleaner --dry-run
PASS tmpcleaner.service run
PASS tmpcleaner.timer
PASS install/uninstall lifecycle
```

If `docker info` fails, the script prints `SKIP: docker unavailable` and exits `77`.

The checkout is bind-mounted read-only at `/src` and copied to `/build` inside the container, so the host working tree and host `/etc`/`/usr/local` are never modified. An `EXIT`/`HUP`/`INT`/`TERM` trap removes the container and its anonymous `/tmp` volume on completion or interruption.

## Cost and gate policy

- **First run**: Builds `tmpcleaner-qualify:latest` from `archlinux:latest` (installing `make` via `docker build --network host` with a Dockerfile on stdin) if the image is not already cached. The build needs network access. The checks then take as long as in a cached run.
- **Cached runs**: Reuses `tmpcleaner-qualify:latest` and runs offline (`--network none`) in roughly 30 seconds plus the container boot. Check 3 alone waits 23 seconds: 3 seconds to age the fixtures and 20 seconds for the sleeping service run. To refresh the base image after an Arch update, remove it with `docker rmi tmpcleaner-qualify:latest` and re-run the script.
- **Optional**: Container qualification is optional and outside the mandatory gate before every push or release (`sh tests/test.sh && make lint`) and the packaging check before a release only (`aurgen test`). Run container qualification when changing `tmpcleaner.service`, `tmpcleaner.timer`, `Makefile` install/uninstall rules, or journal/metrics integration.

## Container limits

- **Shared host kernel and clock**: The container shares the host kernel, `/proc` uptime, and system clock; kernel-specific behavior and real 12-hour wall-clock elapse are not isolated from the host.
- **No network (`--network none`)**: The running container has no network interfaces; image builds use `docker build --network host` so qualification does not depend on Docker bridge networking.
- **Degraded `systemd` state (`systemd-resolved` failing is expected)**: In an unprivileged `--network none` container (`/usr/lib/systemd/systemd` with `--cgroupns=private --security-opt writable-cgroups=true`), `systemd-resolved.service` fails during boot and `systemctl is-system-running` reports `degraded`. The qualification script accepts `running` or `degraded` once boot settles.

## Package lifecycle

`tests/qualify-package.sh` qualifies the AUR package lifecycle (`linux-tmpcleaner`) in the same disposable `systemd` container (`tmpcleaner-qualify:latest`). On the host it first runs `aurgen --build-only local` from the repository root (without `sudo`), rebuilding `aur/PKGBUILD` and `aur/.SRCINFO` from the tracked working tree and building the package archive with `makepkg` before binding that archive read-only into the container.

The checkout is also bind-mounted read-only at `/src` and copied to `/build` inside the container for the source migration checks.

Inside the container it verifies five lifecycle checks and four migration scenarios, each tested on both fresh install and same-version upgrade (13 `PASS` lines in total):

1. **`pacman -U install`**: `pacman -U --noconfirm` installs `/usr/bin/tmpcleaner`, `/usr/lib/systemd/system/tmpcleaner.service`, `/usr/lib/systemd/system/tmpcleaner.timer`, `/etc/tmpcleaner/tmpcleaner.conf`, the drop-in directory `/etc/tmpcleaner/tmpcleaner.conf.d` and the license file under `/usr/share/licenses/linux-tmpcleaner/`, `pacman -Qlq linux-tmpcleaner` lists the manual page and `cli-reference.md`, the installed service's `ExecStart` names `/usr/bin/tmpcleaner`, and `tmpcleaner.timer` is not enabled or active. `/etc/tmpcleaner/tmpcleaner.conf.default` is absent both on disk and in `pacman -Qlq linux-tmpcleaner`. The clean install output contains no source-install warning. It then runs `/usr/bin/tmpcleaner --status` against live `systemd` and verifies exit `0` (with no `warning:`, `systemd:`, or `tmpcleaner:` diagnostics), `config: /etc/tmpcleaner/tmpcleaner.conf: valid`, `timer: tmpcleaner.timer disabled, inactive (dead); start it with: systemctl enable --now tmpcleaner.timer`, `timer last trigger: never`, `timer next run: not scheduled`, `service: tmpcleaner.service from /usr/lib/systemd/system/tmpcleaner.service`, `service command: /usr/bin/tmpcleaner`, `rehearsal: off`, and `last run: none recorded`.
2. **`dry-run and service start`**: `/usr/bin/tmpcleaner --dry-run` exits `0` and `systemctl start tmpcleaner.service` succeeds.
3. **`pacman -U reinstall keeps config`**: After appending a local `x` rule to `/etc/tmpcleaner/tmpcleaner.conf`, reinstalling the package with `pacman -U --noconfirm` preserves that rule via the PKGBUILD `backup` entry.
4. **`pacman -R remove`**: `pacman -R --noconfirm linux-tmpcleaner` removes `/usr/bin/tmpcleaner` and the `systemd` units and leaves the edited configuration as `/etc/tmpcleaner/tmpcleaner.conf.pacsave`.
5. **`source install then package`**: After package removal, runs `make install` from `/build`, appends a local `x` rule to `/etc/tmpcleaner/tmpcleaner.conf`, and runs `make uninstall` with default `KEEP_CONFIG=1`. Installing the package with `pacman -U --noconfirm` then succeeds without filesystem conflicts and preserves the local rule. Because pacman writes `/etc/tmpcleaner/tmpcleaner.conf.pacnew`, the install hook also prints the `--review-defaults=pacnew` command; `tests/test.sh` checks that line, not this scenario.
6. **Migration advice (`install` and `upgrade`)**: Removes the package again with `pacman -R --noconfirm`, runs `make install` from `/build` without uninstalling it, and runs four migration scenarios in sequence (removing the package with `pacman -R --noconfirm` after each). For every scenario, it runs `pacman -U --noconfirm` twice, reporting `<scenario> (install)` for the fresh install (`post_install`) and `<scenario> (upgrade)` for the same-version upgrade (`post_upgrade`). Both transactions must succeed, print the exact expected mask notices, local-override notices and `sudo rm --` commands (with no unexpected removal, `make uninstall`, or `systemctl unmask` advice), and leave local files and symlinks at `/usr/local/bin/tmpcleaner`, `/etc/systemd/system/tmpcleaner.service`, and `/etc/systemd/system/tmpcleaner.timer` unchanged (`sha256sum` for regular files and `readlink` for symlinks). The `/etc/tmpcleaner/tmpcleaner.conf.default` written by `make install` stays in place throughout, so every scenario also expects a final `sudo rm -- /etc/tmpcleaner/tmpcleaner.conf.default` line, separate from the source-install warning:
   - **`source install left in place`**: With the unmodified `make install` files in place, expects no local-override notice, then `WARNING: tmpcleaner source install left in place:` and `sudo rm --` lines for `/usr/local/bin/tmpcleaner`, `/etc/systemd/system/tmpcleaner.service`, and `/etc/systemd/system/tmpcleaner.timer`. On both transactions, it also runs `/usr/bin/tmpcleaner --status` with `PATH=/usr/local/bin:/usr/bin:/bin` and with `PATH=/usr/bin:/bin`, verifying exit `0` (with no `systemd:` or `tmpcleaner:` diagnostics), `config: /etc/tmpcleaner/tmpcleaner.conf: valid`, `service: tmpcleaner.service from /etc/systemd/system/tmpcleaner.service`, `service command: /usr/local/bin/tmpcleaner`, `rehearsal: off`, and both unit-shadowing warnings (`warning: /etc/systemd/system/tmpcleaner.timer shadows /usr/lib/systemd/system/tmpcleaner.timer` and `warning: /etc/systemd/system/tmpcleaner.service shadows /usr/lib/systemd/system/tmpcleaner.service`), together with `warning: another tmpcleaner is installed at /usr/bin/tmpcleaner; the service runs /usr/local/bin/tmpcleaner` (and no `tmpcleaner on PATH is` warning) under `PATH=/usr/local/bin:/usr/bin:/bin`, and `warning: tmpcleaner on PATH is /usr/bin/tmpcleaner, but the service runs /usr/local/bin/tmpcleaner` (and no `another tmpcleaner is installed at` warning) under `PATH=/usr/bin:/bin`.
   - **`source wrapper with custom service and masked timer`**: Appends a `[Service]` `Nice=10` override to `/etc/systemd/system/tmpcleaner.service` (keeping its source `ExecStart`) and replaces `/etc/systemd/system/tmpcleaner.timer` with a symlink to `/dev/null`. Expects `Keeping local override /etc/systemd/system/tmpcleaner.service: it takes precedence over the package. Compare it with your source checkout if migrating.` for the custom service, then `Keeping systemd mask /etc/systemd/system/tmpcleaner.timer in place.`, then a source-install warning whose only `sudo rm --` line is for `/usr/local/bin/tmpcleaner`, leaving the custom service and masked timer untouched.
   - **`administrator units`**: Replaces `/usr/local/bin/tmpcleaner` with a symlink to `/usr/bin/tmpcleaner` (showing a local symlink stays untouched even when its target matches byte for byte) and writes a modified `/etc/systemd/system/tmpcleaner.timer` (`OnBootSec=2h`) alongside the customized service. Expects a local-override notice (`Keeping local override PATH: ...`) for each of `/usr/local/bin/tmpcleaner`, `/etc/systemd/system/tmpcleaner.service`, and `/etc/systemd/system/tmpcleaner.timer`, in that order, with no source-install warning, mask notice, or removal command other than the one for `.default`, and verifies the symlink and customized units stay untouched.
   - **`masked units`**: Removes `/usr/local/bin/tmpcleaner` and symlinks both `/etc/systemd/system/tmpcleaner.service` and `/etc/systemd/system/tmpcleaner.timer` to `/dev/null`. Expects `Keeping systemd mask ... in place.` for both units with no local-override notice, source-install warning, or removal command other than the one for `.default`, and verifies both masks stay untouched.

Run it from the repository root on a host with `aurgen` and Docker access:

```sh
sh tests/qualify-package.sh
```

Like `tests/qualify-container.sh`, this check is optional and requires both `aurgen` and `docker` (exiting `77` with `SKIP: ...` when either is unavailable). Generated files left under `aur/` are gitignored.
