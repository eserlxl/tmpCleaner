PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
CONFDIR ?= /etc/tmpcleaner
UNITDIR ?= /etc/systemd/system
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

program_paths = $(call shell_quote,$(BINDIR)/tmpcleaner) \
	$(foreach file,tmpcleaner.service tmpcleaner.timer,$(call shell_quote,$(UNITDIR)/$(file)))
local_config_paths = $(foreach file,tmpcleaner.conf tmpcleaner.conf.new tmpcleaner.conf.d,$(call shell_quote,$(CONFDIR)/$(file)))

# realpath --relative-base prints an absolute path for anything outside the
# canonical stage. Check parents too, since install -D can create them.
define check_install_paths
@case $(call shell_quote,$(BINDIR)) in /*) ;; *) echo "make: BINDIR must be absolute" >&2; exit 1 ;; esac
@case $(call shell_quote,$(CONFDIR)) in /*) ;; *) echo "make: CONFDIR must be absolute" >&2; exit 1 ;; esac
@case $(call shell_quote,$(UNITDIR)) in /*) ;; *) echo "make: UNITDIR must be absolute" >&2; exit 1 ;; esac
@stage=$(call shell_quote,$(DESTDIR)); [ -n "$$stage" ] || exit 0; \
for path in $(call shell_quote,$(CONFDIR)/tmpcleaner.conf.default) $(1); do \
	while [ -n "$$path" ]; do \
		relative=$$(realpath -m --relative-base="$$stage" -- "$$stage$$path") || exit 1; \
		case "$$relative" in /*) printf 'make: destination escapes DESTDIR: %s\n' "$$stage$$path" >&2; exit 1 ;; esac; \
		path=$${path%/*}; \
	done; \
done
endef

# A staged file operand must name the exact destination checked above.
install_file = install -D $(if $(DESTDIR),-T)

# Check program paths before install-conf writes, including when both goals are named.
install: parent_goal = install
# The wrapper reads /etc/tmpcleaner by default, so the unit names any other CONFDIR.
install: install-conf
# An enclosing makefile may already have run install-conf as a separate prerequisite.
ifeq ($(filter install,$(or $(MAKECMDGOALS),$(.DEFAULT_GOAL))),)
	$(call check_install_paths,$(program_paths))
endif
	@unit=$$(TMPCLEANER_EXEC=$(call shell_quote,$(BINDIR)/tmpcleaner) TMPCLEANER_CONFDIR=$(call shell_quote,$(CONFDIR)) LC_ALL=C awk '\
		BEGIN { \
			path = ENVIRON["TMPCLEANER_EXEC"]; \
			if (substr(path, 1, 1) != "/" || path ~ /[[:cntrl:]\\\042\047]/) { \
				print "make install: BINDIR must be absolute and contain no quotes, backslashes or control bytes" > "/dev/stderr"; exit 1 \
			} \
			confdir = ENVIRON["TMPCLEANER_CONFDIR"]; \
			if (substr(confdir, 1, 1) != "/") { \
				print "make install: CONFDIR must be absolute" > "/dev/stderr"; exit 1 \
			} \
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
				$$0 = $$0 "\nEnvironment=\"TMPCLEANER_CONF=" encoded "/tmpcleaner.conf\"" \
			} \
		} \
		{ print } END { if (!found) exit 1 }' tmpcleaner.service && printf x) && \
		$(install_file) -m755 -- tmpcleaner $(call shell_quote,$(DESTDIR)$(BINDIR)/tmpcleaner) && \
		printf '%s' "$${unit%x}" | $(install_file) -m644 -- /dev/stdin $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.service)
	$(install_file) -m644 -- tmpcleaner.timer $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.timer)
ifeq ($(DESTDIR),)
	systemctl daemon-reload
ifeq ($(ENABLE_TIMER),1)
	systemctl enable --now tmpcleaner.timer
endif
endif

install-conf:
	$(call check_install_paths,$(local_config_paths) $(if $(filter install,$(parent_goal) $(MAKECMDGOALS)),$(program_paths)))
	@install -dm755 -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.d)
	@c=$(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf); \
	if [ ! -e "$$c" ] || { [ -e "$$c.default" ] && [ "$$(sha256sum < "$$c")" = "$$(sha256sum < "$$c.default")" ]; } || [ "$$(sha256sum < tmpcleaner.conf)" = "$$(sha256sum < "$$c")" ]; then \
		$(install_file) -m644 -- tmpcleaner.conf "$$c" && \
		$(install_file) -m644 -- tmpcleaner.conf "$$c.default"; \
	else \
		$(install_file) -m644 -- tmpcleaner.conf "$$c.new" && \
		$(install_file) -m644 -- tmpcleaner.conf "$$c.default" && \
		echo "Notice: $$c has local changes; new defaults installed as $$c.new (please merge)" && \
		{ ! command -v diff >/dev/null || diff -u -- "$$c" "$$c.new" || true; }; \
	fi

uninstall:
	$(call check_install_paths,$(program_paths) $(if $(filter 0,$(KEEP_CONFIG)),$(local_config_paths)))
ifeq ($(DESTDIR),)
	-systemctl disable --now tmpcleaner.timer
endif
	rm -f -- $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.service) $(call shell_quote,$(DESTDIR)$(UNITDIR)/tmpcleaner.timer)
	rm -f -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.default)
ifeq ($(KEEP_CONFIG),0)
	rm -f -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf) $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.new)
	rm -rf -- $(call shell_quote,$(DESTDIR)$(CONFDIR)/tmpcleaner.conf.d)
	if [ -d $(call shell_quote,$(DESTDIR)$(CONFDIR)) ] && [ ! -L $(call shell_quote,$(DESTDIR)$(CONFDIR)) ]; then rmdir --ignore-fail-on-non-empty -- $(call shell_quote,$(DESTDIR)$(CONFDIR)); fi
endif
	rm -f -- $(call shell_quote,$(DESTDIR)$(BINDIR)/tmpcleaner)
ifeq ($(DESTDIR),)
	systemctl daemon-reload
endif

test:
	sh tests/test.sh

# Hermetic smoke checks for makepkg check(); test is the full developer suite.
check-package:
	sh tests/check-package.sh

# 73 is systemd-tmpfiles' status when an unprivileged preview cannot open root-only dirs.
# Keep the report open across the rename so concurrent previews print their own output.
preview:
	@tmp=$$(umask 077; mktemp ./.preview.txt.XXXXXX) || exit 1; \
	trap 'rm -f -- "$$tmp"' EXIT; \
	trap 'exit 1' HUP INT TERM; \
	rc=0; TMPCLEANER_CONF=./tmpcleaner.conf sh ./tmpcleaner --dry-run > "$$tmp" 2>&1 || rc=$$?; \
	exec < "$$tmp" || exit 1; \
	mv -fT -- "$$tmp" preview.txt || exit 1; \
	trap - EXIT; \
	if [ $$rc -ne 0 ] && [ $$rc -ne 73 ]; then cat >&2; exit $$rc; fi; \
	echo "$$(grep '^tmpcleaner: would remove'); see preview.txt"

# Warning level and above; notes and style hints stay advisory.
lint:
	shellcheck -s sh -S warning tmpcleaner tests/test.sh tests/check-package.sh tests/test-mutations.sh tests/qualify-container.sh tests/qualify-package.sh aur/linux-tmpcleaner.install

mutate:
	sh tests/test-mutations.sh

.PHONY: install install-conf uninstall test check-package preview lint mutate
