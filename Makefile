PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
CONFDIR ?= /etc/tmpcleaner
UNITDIR ?= /etc/systemd/system
MANDIR ?= $(PREFIX)/share/man
DOCDIR ?= $(PREFIX)/share/doc/tmpcleaner
DESTDIR ?=
ENABLE_TIMER ?= 0
ifneq ($(ENABLE_TIMER),0)
ifneq ($(ENABLE_TIMER),1)
$(error ENABLE_TIMER must be 0 or 1)
endif
endif
KEEP_CONFIG ?= 1
ifneq ($(KEEP_CONFIG),0)
ifneq ($(KEEP_CONFIG),1)
$(error KEEP_CONFIG must be 0 or 1)
endif
endif
define newline


endef
shell_quote = $(if $(findstring $(newline),$(1)),$(error source-install paths cannot contain newlines),'$(subst ','"'"',$(1))')

# Written out because uninstall can run from another directory. package.keep in
# aur/aurgen.install.yaml names the same guides.
guides = cli-reference.md configuration.md installation.md status-and-logs.md what-gets-deleted.md
# $(1) is DESTDIR, or empty for check_install_paths, which adds it itself.
doc_paths = $(call shell_quote,$(1)$(MANDIR)/man8/tmpcleaner.8) \
	$(foreach file,$(guides),$(call shell_quote,$(1)$(DOCDIR)/$(file)))
program_paths = $(call shell_quote,$(BINDIR)/tmpcleaner) \
	$(foreach file,tmpcleaner.service tmpcleaner.timer,$(call shell_quote,$(UNITDIR)/$(file))) \
	$(call doc_paths,)
local_config_paths = $(foreach file,tmpcleaner.conf tmpcleaner.conf.new tmpcleaner.conf.d,$(call shell_quote,$(CONFDIR)/$(file)))

# realpath --relative-base prints an absolute path for anything outside the
# canonical stage. Check parents too, since install -D can create them.
define check_install_paths
@case $(call shell_quote,$(BINDIR)) in /*) ;; *) echo "make: BINDIR must be absolute" >&2; exit 1 ;; esac
@case $(call shell_quote,$(CONFDIR)) in /*) ;; *) echo "make: CONFDIR must be absolute" >&2; exit 1 ;; esac
@case $(call shell_quote,$(UNITDIR)) in /*) ;; *) echo "make: UNITDIR must be absolute" >&2; exit 1 ;; esac
@case $(call shell_quote,$(MANDIR)) in /*) ;; *) echo "make: MANDIR must be absolute" >&2; exit 1 ;; esac
@case $(call shell_quote,$(DOCDIR)) in /*) ;; *) echo "make: DOCDIR must be absolute" >&2; exit 1 ;; esac
@stage=$(call shell_quote,$(DESTDIR)); [ -n "$$stage" ] || exit 0; \
for path in $(call shell_quote,$(CONFDIR)/tmpcleaner.conf.default) $(1); do \
	while [ -n "$$path" ]; do \
		relative=$$(realpath -m --relative-base="$$stage" -- "$$stage$$path") || exit 1; \
		case "$$relative" in /*) printf 'make: destination escapes DESTDIR: %s\n' "$$stage$$path" >&2; exit 1 ;; esac; \
		path=$${path%/*}; \
	done; \
done
endef

# A file operand must name the exact destination rather than copying into a directory.
install_file = install -DT

# aurgen reads this line without running make. It would take a line of a define block above for the
# first rule, and the package would run a bare make, which installs, in its build step.
.DEFAULT_GOAL := install

# The wrapper reads /etc/tmpcleaner by default, so the unit names any other CONFDIR.
install:
	$(call check_install_paths,$(program_paths) $(local_config_paths))
	@unit=$$(TMPCLEANER_EXEC=$(call shell_quote,$(BINDIR)/tmpcleaner) TMPCLEANER_CONFDIR=$(call shell_quote,$(CONFDIR)) LC_ALL=C gawk '\
		BEGIN { \
			path = ENVIRON["TMPCLEANER_EXEC"]; \
			if (substr(path, 1, 1) != "/" || path ~ /[[:cntrl:]\\\042\047]/) { \
				print "make install: BINDIR must be absolute and contain no quotes, backslashes or control bytes" > "/dev/stderr"; exit 1 \
			} \
			confdir = ENVIRON["TMPCLEANER_CONFDIR"]; \
			if (substr(confdir, 1, 1) != "/") { \
				print "make install: CONFDIR must be absolute" > "/dev/stderr"; exit 1 \
			} \
			while (length(confdir) > 1 && substr(confdir, length(confdir), 1) == "/") \
				confdir = substr(confdir, 1, length(confdir) - 1); \
			for (i = 1; i < 32; i++) escape[sprintf("%c", i)] = sprintf("\\x%02x", i); \
			escape[sprintf("%c", 127)] = "\\x7f"; escape[sprintf("%c", 92)] = "\\\\"; \
			escape[sprintf("%c", 34)] = "\\\""; escape["%"] = "%%"; \
		} \
		/^ExecStart=\/usr\/local\/bin\/tmpcleaner$$/ { \
			encoded = path; gsub(/%/, "%%", encoded); \
			$$0 = "ExecStart=\"" encoded "\""; found = 1; \
			if (confdir != "/etc/tmpcleaner") { \
				encoded = ""; \
				for (i = 1; i <= length(confdir); i++) { c = substr(confdir, i, 1); encoded = encoded (c in escape ? escape[c] : c) } \
				$$0 = $$0 "\nEnvironment=\"TMPCLEANER_CONF=" (confdir == "/" ? "" : encoded) "/tmpcleaner.conf\"" \
			} \
		} \
		{ print } END { if (!found) exit 1 }' tmpcleaner.service && printf x) && \
		$(install_config) && \
		$(install_file) -m755 -- tmpcleaner $(call shell_quote,$(DESTDIR)$(BINDIR)/tmpcleaner) && \
		printf '%s' "$${unit%x}" | $(install_file) -m644 -- /dev/stdin $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.service)
	$(install_file) -m644 -- tmpcleaner.timer $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.timer)
	$(install_file) -m644 -- tmpcleaner.8 $(call shell_quote,$(DESTDIR)$(MANDIR)/man8/tmpcleaner.8)
	for guide in $(guides); do $(install_file) -m644 -- "docs/$$guide" $(call shell_quote,$(DESTDIR)$(DOCDIR))/"$$guide" || exit 1; done
ifeq ($(DESTDIR),)
	systemctl daemon-reload
ifeq ($(ENABLE_TIMER),1)
	systemctl enable --now tmpcleaner.timer
endif
endif

# Finish both copies before publishing the policy or updating its comparison copy.
define install_config
{ \
	c=$(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf); dest=$$c; \
	checksum() { \
		sum=$$(sha256sum < "$$1") && [ -n "$$sum" ] || { \
			printf 'make: cannot compute checksum for %s\n' "$$1" >&2; return 1; \
		}; \
		printf '%s\n' "$$sum"; \
	}; \
	if [ -e "$$c" ]; then \
		live_sum=$$(checksum "$$c") || exit 1; \
		default_sum=; \
		if [ -e "$$c.default" ]; then \
			default_sum=$$(checksum "$$c.default") || exit 1; \
		fi; \
		if [ "$$live_sum" != "$$default_sum" ]; then \
			shipped_sum=$$(checksum tmpcleaner.conf) || exit 1; \
			if [ "$$live_sum" != "$$shipped_sum" ]; then dest=$$c.new; fi; \
		fi; \
	fi; \
	install -dm755 -- "$$c.d" || exit 1; \
	config_tmp= default_tmp=; \
	trap 'rm -f -- "$$config_tmp" "$$default_tmp"' EXIT; \
	trap 'exit 1' HUP INT TERM; \
	config_tmp=$$(mktemp -- "$$c.XXXXXX") && \
	default_tmp=$$(mktemp -- "$$c.default.XXXXXX") && \
	install -Tm644 -- tmpcleaner.conf "$$config_tmp" && \
	install -Tm644 -- "$$config_tmp" "$$default_tmp" && \
	mv -fT -- "$$config_tmp" "$$dest" && \
	mv -fT -- "$$default_tmp" "$$c.default" && \
	trap - EXIT HUP INT TERM && \
	if [ "$$dest" != "$$c" ]; then \
		LIVE_CONF=$$c PROGRAM=$(call shell_quote,$(DESTDIR)$(BINDIR)/tmpcleaner) LC_ALL=C gawk ' \
			function masked(s) { gsub(/[[:cntrl:]]/, "?", s); return s } \
			function shell_word(s) { \
				if (s !~ /[^[:alnum:]\/._-]/) return s; \
				gsub(/\047/, "\047\\\047\047", s); return "\047" s "\047" \
			} \
			BEGIN { \
				conf = masked(ENVIRON["LIVE_CONF"]); program = masked(ENVIRON["PROGRAM"]); \
				print "Notice: " conf " has local changes; new defaults installed as " conf ".new (please merge)"; \
				print "Review it with: " \
					(conf == "/etc/tmpcleaner/tmpcleaner.conf" ? "" : "TMPCLEANER_CONF=" shell_word(conf) " ") \
					shell_word(program) " --check-config --review-defaults=new"; \
				if (fflush() != 0) exit 1 \
			}' && \
		{ ! command -v diff >/dev/null || diff -u -- "$$c" "$$dest" || true; }; \
	fi; \
}
endef

# When both goals are named, install owns the config update in either order and under -j.
ifneq ($(filter install,$(MAKECMDGOALS)),)
install-conf: install
else
install-conf:
	$(call check_install_paths,$(local_config_paths))
	@$(install_config)
endif

# $(1) is CONFDIR or DOCDIR, which can be a shared directory or a link to one. A trailing / or /.
# would hide the link from -L, and rmdir refuses a path that ends in /.
define remove_empty_dir
@dir=$(call shell_quote,$(DESTDIR)$(1)); \
while case "$$dir" in */|*/.) ;; *) false ;; esac; do dir=$${dir%/*}; done; \
if [ -d "$$dir" ] && [ ! -L "$$dir" ]; then rmdir --ignore-fail-on-non-empty -- "$$dir"; fi
endef

uninstall:
	$(call check_install_paths,$(program_paths) $(if $(filter 0,$(KEEP_CONFIG)),$(local_config_paths)))
ifeq ($(DESTDIR),)
# Separate stop jobs report each failure and wait for the unit to finish stopping.
	@unit_file_missing() { \
		load_state=$$(systemctl show -p LoadState --value "$$1") && [ "$$load_state" = not-found ]; \
	}; \
	systemctl disable tmpcleaner.timer || unit_file_missing tmpcleaner.timer || exit 1; \
	for unit in tmpcleaner.timer tmpcleaner.service; do \
		systemctl stop "$$unit" || unit_file_missing "$$unit" || exit 1; \
		active_state=$$(systemctl show -p ActiveState --value "$$unit") || exit 1; \
		case "$$active_state" in \
			inactive|failed) ;; \
			*) printf '%s\n' "make uninstall: $$unit is $$active_state after stop" >&2; exit 1 ;; \
		esac; \
	done
endif
	rm -f -- $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.service) $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.timer)
	rm -f -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.default)
ifeq ($(KEEP_CONFIG),0)
	rm -f -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf) $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.new)
	rm -rf -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.d)
	$(call remove_empty_dir,$(CONFDIR))
endif
	rm -f -- $(call shell_quote,$(DESTDIR)$(BINDIR)/tmpcleaner)
ifeq ($(DESTDIR),)
	systemctl daemon-reload
endif
	rm -f -- $(call doc_paths,$(DESTDIR))
	$(call remove_empty_dir,$(DOCDIR))

test:
	sh tests/test.sh

# Hermetic smoke checks for makepkg check(); test is the full developer suite.
check-package:
	sh tests/check-package.sh

# Previews the checkout's tmpcleaner.conf (and ./tmpcleaner.conf.d), never /etc/tmpcleaner.
# 73 is systemd-tmpfiles' status when an unprivileged preview cannot open root-only dirs.
# Keep the report open across the rename so concurrent previews print their own output.
preview:
	@tmp=$$(umask 077; mktemp ./.preview.txt.XXXXXX) || exit 1; \
	trap 'rm -f -- "$$tmp"' EXIT; \
	trap 'exit 1' HUP INT TERM; \
	rc=0; TMPCLEANER_CONF=./tmpcleaner.conf TMPCLEANER_CONF_D= sh ./tmpcleaner --dry-run > "$$tmp" 2>&1 || rc=$$?; \
	exec < "$$tmp" || exit 1; \
	mv -fT -- "$$tmp" preview.txt || exit 1; \
	trap - EXIT HUP INT TERM; \
	if [ $$rc -ne 0 ] && [ $$rc -ne 73 ]; then cat >&2; exit $$rc; fi; \
	LC_ALL=C gawk ' \
		/^tmpcleaner: would remove [0-9]+ files and [0-9]+ directories/ { summary = $$0 } \
		END { \
			print (summary != "" ? summary "; see preview.txt" : "see preview.txt"); \
			if (fflush() != 0) exit 1 \
		}'

# Warning level and above; notes and style hints stay advisory.
# Dataflow analysis of the 24k-line suite peaks above 25 GB of memory, so the
# suite alone is checked without it (about 600 MB); shipped code keeps it.
lint:
	shellcheck -s sh -S warning tmpcleaner tests/check-package.sh tests/test-mutations.sh tests/qualify-container.sh tests/qualify-package.sh aur/linux-tmpcleaner.install
	shellcheck -s sh -S warning --extended-analysis=false tests/test.sh

mutate:
	sh tests/test-mutations.sh$(if $(JOBS), -j $(call shell_quote,$(JOBS)))

mutate-fast:
	python3 tests/mutate-fast.py$(if $(JOBS), -j $(call shell_quote,$(JOBS)))

.PHONY: install install-conf uninstall test check-package preview lint mutate mutate-fast
