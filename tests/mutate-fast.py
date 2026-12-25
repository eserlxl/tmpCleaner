#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Run tmpCleaner guard mutations against short suites cut from tests/test.sh.

A fault is killed when its short suite passes on the unchanged program and
exits nonzero on the mutant with the expected text on a FAIL line. Use the
official driver, tests/test-mutations.sh, for FULL rows and final verdicts.
"""

import argparse
from collections import Counter
from concurrent.futures import CancelledError, FIRST_COMPLETED, ThreadPoolExecutor, wait
from functools import lru_cache, partial
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time


# Match a function definition such as check_output() {.
FUNCTION = re.compile(r"(?m)^([a-z_0-9]+)\(\) *\{")
# Match assignments and bindings such as dir=, for mode in, and read -r name value.
VARIABLE_DEFINITION = re.compile(
    r"(?:^|[\s;&|({])([A-Za-z_][A-Za-z_0-9]*)=|\bfor ([A-Za-z_]\w*) (?:in|do)|"
    r"\bread (?:-r )?([A-Za-z_ ]+)"
)
# Match $dir, ${dir}, or ${#dir}, where an unset variable can stop the suite.
REQUIRED_VARIABLE = re.compile(r"\$\{#?([A-Za-z_]\w*)(?!\w)(?!:?[-+=])|\$([A-Za-z_]\w*)")
# Match the variable in an expansion such as ${TMPDIR:-/tmp}.
OPTIONAL_VARIABLE = re.compile(r"\$\{([A-Za-z_]\w*):?[-+=]")
# Match the first component of a fixture path like $cfg/bin/tool, skipping source paths like $here/tests.
FIXTURE_PATH = r"\$(?!here/)([A-Za-z_][A-Za-z_0-9]*/[A-Za-z0-9_.-]+)"
# Match a whole fixture path such as $cfg/bin where the command can create that exact path.
EXACT_PATH = FIXTURE_PATH + r"(?![/A-Za-z0-9_.-])"
# Match a write such as > "$cfg/out".
WRITE_PATH = re.compile(r"(?<!>)>\s*\"?" + EXACT_PATH)
# Match the fixture path in a redirection such as >> "$cfg/bin/tool".
REDIRECT_PATH = re.compile(r">\s*\"?" + FIXTURE_PATH)
# Match an append such as >> "$cfg/out".
APPEND_PATH = re.compile(r">>\s*\"?" + EXACT_PATH)
# Match mkdir in mkdir -p "$cfg/bin".
MKDIR = re.compile(r"\bmkdir\b")
# Match touch in touch "$dir/file".
CREATE_FILE = re.compile(r"\b(?:touch|mkfifo)\b")
# Match cp in cp "$cfg/template" "$dir/file".
COPY_FILE = re.compile(r"\b(?:cp|ln|mv)\b")
# Match old in old "$dir/file".
CHANGE_FILE = re.compile(r"\b(?:chmod|old)\b")
# Match chmod in chmod 700 "$dir/file".
WRITE_COMMAND = re.compile(r"\b(?:touch|cp|ln|mv|mkfifo|chmod|old)\b")
# Match the end of a holder's launch, e.g. sleep 30 & pid=$!.
HOLDER = re.compile(r"&\s*(?:\w+=\$!.*)?$")
# Match arithmetic such as $((count + 1)).
ARITHMETIC = re.compile(r"\$\(\((.*?)\)\)")
# Match a command substitution inside arithmetic, such as $(wc -l < "$file").
SUBSTITUTION = re.compile(r"\$\([^()]*\)")
# Match bare arithmetic names such as count (the regular scan handles $count).
ARITHMETIC_NAME = re.compile(r"(?<![\w$])[A-Za-z_]\w*")
# Match possible helper names such as wait_until in a command line.
HELPER_WORD = re.compile(r"[a-z_0-9]+")
# Match aliases for a fixture tree, e.g. shimdir="$cfg/bin".
PATH_ALIAS = re.compile(r'\b(\w+)="?\$\{?(\w+)\}?/')
# Match the first character of a command after a blank line, e.g. [ "$fail" = 0 ].
COMMAND_START = re.compile(r"[A-Za-z_\[\"$:.]")
# Match a checkpoint such as [ "$fail" = 0 ] || exit 1.
CHECKPOINT = re.compile(r'(?m)^\[ "\$fail" = 0 \] \|\| exit 1$')
# Match fixture cleanups such as rm -rf "$dir/scratch".
REMOVE_FIXTURE = re.compile(r"rm -r?f ")

# The comment above the first part of tests/test.sh that is no setup. Every short suite starts with the setup.
AFTER_SETUP = "# The unshare utility can work even when Python"
# These names are set at the point of use, and can refer to unrelated fixtures in different parts.
LOCAL_VARIABLES = {"dir", "JOURNAL_STREAM", "PATH", "fail", "status", "IFS", "HOME"}


def encode(text):
    return text.encode("utf-8", "surrogateescape")


def read_text(path):
    return path.read_text(encoding="utf-8", errors="surrogateescape")


def write_text(path, text):
    path.write_text(text, encoding="utf-8", errors="surrogateescape")


def required_variables(text):
    return {braced or bare for braced, bare in REQUIRED_VARIABLE.findall(text)}


def shell_complete(text):
    result = subprocess.run(["sh", "-n"], input=encode(text + "\n"), capture_output=True)
    # A shell can warn about an unfinished here-document and still exit zero.
    return result.returncode == 0 and not result.stderr


def cut_parts(suite_text):
    lines = suite_text.split("\n")
    boundaries = [0]
    for index, line in enumerate(lines[1:], start=1):
        if not line or line[0] in " \t}":
            continue
        previous = lines[index - 1]
        starts_comment = line.startswith("#") and not previous.startswith("#")
        starts_command = not previous and COMMAND_START.match(line)
        if starts_comment or starts_command:
            boundaries.append(index)
    boundaries.append(len(lines))

    candidates = ["\n".join(lines[start:end]) for start, end in zip(boundaries, boundaries[1:])]
    parts = []
    start = 0
    with ThreadPoolExecutor(max_workers=2) as workers:
        complete_candidates = list(workers.map(shell_complete, candidates))
    for index, complete in enumerate(complete_candidates):
        end = boundaries[index + 1]
        if complete and start == boundaries[index]:
            parts.append(candidates[index])
        else:
            combined = "\n".join(lines[start:end])
            if not shell_complete(combined):
                continue
            parts.append(combined)
        start = end
    if start != len(lines):
        raise ValueError(f"could not cut a complete shell part starting at line {start + 1}")
    return parts


def fixture_changes(line, paths, exact_paths):
    created = set(WRITE_PATH.findall(line))
    changed = set(APPEND_PATH.findall(line))
    written = set(REDIRECT_PATH.findall(line))
    if MKDIR.search(line):
        created.update(exact_paths)
        changed.update(paths)
        written.update(paths)
    elif CREATE_FILE.search(line):
        created.update(exact_paths)
    elif COPY_FILE.search(line) and exact_paths:
        created.add(exact_paths[-1])
    elif CHANGE_FILE.search(line):
        changed.update(paths)
    if WRITE_COMMAND.search(line):
        written.update(paths)
    if HOLDER.search(line) and not line.rstrip().endswith("&&"):
        changed.update(paths)
    return created, changed, written


def definition_offsets(line):
    offsets = {}
    for match in VARIABLE_DEFINITION.finditer(line):
        for binding in match.groups():
            for name in (binding or "").split():
                offsets.setdefault(name, match.start())
    return offsets


def part_dependencies(part, helpers):
    defined, needed, changed, written = set(), set(), set(), set()
    for line in part.split("\n"):
        paths, exact_paths = set(re.findall(FIXTURE_PATH, line)), re.findall(EXACT_PATH, line)
        created, line_changes, line_writes = fixture_changes(line, paths, exact_paths)
        changed.update(line_changes)
        written.update(line_writes)

        offsets = definition_offsets(line)
        for expression in ARITHMETIC.findall(line):
            names = ARITHMETIC_NAME.findall(SUBSTITUTION.sub("", expression))
            needed.update(set(names) - defined - offsets.keys())
        for match in REQUIRED_VARIABLE.finditer(line):
            name = match.group(1) or match.group(2)
            if name in defined:
                continue
            # Match an assignment that uses its own previous value, e.g. PATH=$PATH:/usr/bin.
            uses_previous = re.search(rf"\b{name}=[^\s;]*\$\{{?{name}\b", line)
            if name not in offsets or offsets[name] > match.start() or uses_previous:
                needed.add(name)
        if not line.lstrip().startswith("rm "):
            needed.update(paths - created - defined)
        needed.update(set(HELPER_WORD.findall(line)) & helpers - defined)
        defined.update(created | offsets.keys() | set(FUNCTION.findall(line)))
    return defined | changed, needed, written


def function_body(suite_text, name):
    # Match the last definition of a helper such as check_output() {.
    definitions = list(re.finditer(rf"(?m)^{name}\(\) *\{{", suite_text))
    body = suite_text[definitions[-1].start():]
    first_newline = body.find("\n")
    # A line ending in } can close a one-line helper, an awk program, or the shell function.
    for closing in re.finditer(r"(?m)\}$", body[:60000]):
        end = closing.end()
        if (first_newline >= end or body[closing.start() - 1] == "\n") and shell_complete(body[:end]):
            return body[:end]
    # Definitions inside here-documents belong to generated scripts.
    return None


def path_family(name, aliases):
    family = {name}
    while True:
        descendants = {alias for alias, parent in aliases if parent in family} - family
        if not descendants:
            return family
        family.update(descendants)


def suite_builder(suite_text, parts):
    names = set(FUNCTION.findall(suite_text))
    ordered_names = sorted(names)
    with ThreadPoolExecutor(max_workers=2) as workers:
        bodies = workers.map(partial(function_body, suite_text), ordered_names)
        functions = {name: body for name, body in zip(ordered_names, bodies) if body}
    helpers = functions.keys()
    definitions, dependencies, writes = [], [], []
    for part in parts:
        defined, needed, written = part_dependencies(part, names)
        definitions.append(defined)
        dependencies.append(needed - (names - helpers))
        writes.append(written)

    aliases = set(PATH_ALIAS.findall(suite_text))
    variable_uses = [required_variables(part) for part in parts]
    setup_end = next((index for index, part in enumerate(parts) if part.startswith(AFTER_SETUP)), None)
    checkpoints = [index for index, part in enumerate(parts) if CHECKPOINT.search(part)]
    if setup_end is None or len(checkpoints) < 3:
        raise ValueError(f"tests/test.sh needs three checkpoints and a comment '{AFTER_SETUP}...'")
    setup = set(range(setup_end))
    setup_definitions = set().union(*definitions[:setup_end]) | LOCAL_VARIABLES
    # The first three checkpoints share a fixture tree and its holder processes.
    core_end = checkpoints[2] + 1
    real_run = []
    for index in range(core_end, len(parts)):
        part = parts[index]
        if ('touch "$dir/old\\\\backslash"' in part or "gone 'old\\backslash'" in part
                or "real run must publish tmpcleaner_marked_directories NaN" in part):
            real_run.append(index)
    real_run = range(real_run[0], real_run[-1] + 1) if real_run else range(0)

    @lru_cache(maxsize=None)
    def uses(index):
        seen = set()
        pending = list(dependencies[index] & helpers)
        required = dependencies[index] - helpers
        optional = set(OPTIONAL_VARIABLE.findall(parts[index]))
        while pending:
            name = pending.pop()
            if name in seen:
                continue
            seen.add(name)
            body = functions[name]
            variables = required_variables(body)
            # Match a helper's assignment, e.g. result=, among names the helper also reads.
            assigned = {variable for variable in variables if re.search(rf"\b{variable}=", body)}
            # Match all fixture redirections, including appends like >> "$cfg/out".
            created = set(re.findall(r">\s*\"?" + EXACT_PATH, body)) | assigned
            required.update((variables | set(re.findall(FIXTURE_PATH, body))) - created)
            optional.update(set(OPTIONAL_VARIABLE.findall(body)) - created)
            pending.extend(set(HELPER_WORD.findall(body)) & helpers)
        return required, optional - required

    def latest_definition(name, before):
        return next((index for index in range(before - 1, -1, -1) if name in definitions[index]), None)

    def build(wanted, core=False):
        pending = list(wanted)
        shared = [index for index in wanted if index < core_end or index in real_run]
        if core and shared:
            last = max(shared)
            pending = sorted(set(wanted) | set(range(setup_end, min(last + 1, core_end)))
                             | {index for index in real_run if index <= last})
        lifted, kept = set(), set()

        def take_definition(name, before):
            defining = latest_definition(name, before)
            if defining is None or defining in setup:
                return
            family = set()
            # Match creation of a fixture root, e.g. cfg=$(mktemp -d ...).
            if "/" not in name and re.search(rf"\b{name}=\$\(mktemp -d", parts[defining]):
                family = path_family(name, aliases)
            if defining not in kept:
                pending.append(defining)
            for index in range(defining + 1, before):
                if index not in kept and (name in writes[index] or family & variable_uses[index]):
                    pending.append(index)

        def lift_helper(name):
            if name in lifted:
                return
            lifted.add(name)
            calls = set(HELPER_WORD.findall(functions[name])) & helpers
            for called in calls - {name} - setup_definitions:
                lift_helper(called)

        while pending:
            while pending:
                index = pending.pop()
                if index in kept or index in setup:
                    continue
                kept.add(index)
                for name in dependencies[index] & helpers - setup_definitions:
                    lift_helper(name)
                required, _ = uses(index)
                needed = (required - definitions[index]) | (dependencies[index] - helpers)
                for name in needed - setup_definitions:
                    take_definition(name, index)
            # A kept part can change an optional variable or a variable already set by the setup.
            for index in sorted(kept):
                required, optional = uses(index)
                updated = (optional | (required & setup_definitions)) - definitions[index] - LOCAL_VARIABLES
                for name in updated:
                    if any(name in definitions[earlier] for earlier in kept if earlier < index):
                        take_definition(name, index)

        body = [*parts[:setup_end], "fail=0"]
        body.extend(functions[name] for name in sorted(lifted))
        available = kept | setup
        for index in range(max(setup_end, min(kept, default=0)), max(kept, default=-1) + 1):
            if index in kept:
                if parts[index]:
                    body.append(parts[index])
                continue
            # Leftover fixtures can change the next check. The setup's cfg lives outside the cleaned tree.
            for line in parts[index].split("\n"):
                if REMOVE_FIXTURE.match(line) and not line.endswith("\\"):
                    variables = required_variables(line) - {"cfg"}
                    if variables and all(latest_definition(name, index + 1) in available
                                         for name in variables):
                        body.append(line)

        suite = "\n".join(body)
        # This check measures the ten-second limit itself.
        if "wait_until must print its FAIL line" not in suite:
            suite = suite.replace('[ "$wait_until_tries" -ge 1000 ]', '[ "$wait_until_tries" -ge 9000 ]')
        return suite + '\n[ "$fail" = 0 ] || exit 1\necho "PASS short suite"\n', len(kept)

    return build, core_end


# Match a diagnostic template in a shell line such as echo "FAIL: $mode failed" >&2.
FAIL_TEMPLATE = re.compile(r"FAIL: ([^\n]*)")
# Strip the closing quote and shell suffix, for example the " >&2 after a diagnostic.
TEMPLATE_END = re.compile(r"(?<!\\)[\"'](?:\s*(?:>&2|;|\||$)|\s*$)")
# Split a template at substitutions such as ${name}, $(date), $mode, or printf's %s and %d.
TEMPLATE_VALUE = re.compile(r"\$\{[^}]*\}|\$\([^)]*\)|\$[A-Za-z_0-9]+|%s|%d")
# Match helpers with either form of body, e.g. report() { or report() (.
MESSAGE_HELPER = re.compile(r"(?m)^([A-Za-z_]\w*)\(\) [{(]")
# Split arguments such as "$st_load-service" at their variable expansions.
ARGUMENT_VALUE = re.compile(r"\$\{[^}]*\}|\$\w+")


def message_patterns(parts, package_checks):
    patterns = []
    for index, part in [*enumerate(parts), (-1, package_checks)]:
        for match in FAIL_TEMPLATE.finditer(part):
            message = TEMPLATE_END.split(match.group(1))[0]
            literals = TEMPLATE_VALUE.split(message)
            if len(literals) > 1 and sum(map(len, literals)) >= 12:
                patterns.append((index, [literal.replace('\\"', '"').replace("\\$", "$").replace("\\`", "`")
                                         for literal in literals]))
    return patterns


def message_score(literals, expected, anchored):
    """Count the most literal characters that line up with a piece of the rendered message."""
    tokens = list(literals[0])
    for literal in literals[1:]:
        tokens.append(None)
        tokens.extend(literal)

    def skip_values(positions):
        for position in sorted(positions):
            while position < len(tokens) and tokens[position] is None:
                score = positions[position]
                if positions.get(position + 1, -1) >= score:
                    break
                positions[position + 1] = score
                position += 1

    scores = {0: 0} if anchored else dict.fromkeys(range(len(tokens)), 0)
    skip_values(scores)
    for character in expected:
        next_scores = {}
        for position, score in scores.items():
            if position == len(tokens):
                continue
            if tokens[position] is None:
                next_scores[position] = max(next_scores.get(position, -1), score)
            elif tokens[position] == character:
                next_scores[position + 1] = max(next_scores.get(position + 1, -1), score + 1)
        scores = next_scores
        if not scores:
            return 0
        skip_values(scores)
    return max(scores.values())


def message_callers(parts, matches, expected):
    """Find the calls to a diagnostic helper that name the case in the expected message."""
    callers = set(matches)
    words = set(re.findall(r"[\w-]{4,}", expected))
    for index in matches - {-1}:
        for helper in MESSAGE_HELPER.findall(parts[index]):
            for word in words:
                if word in parts[index]:
                    continue
                # Match a call naming a case, e.g. check_scope network-listener.
                call = re.compile(rf"(?m)^\s*{helper}\s[^\n]*(?<![\w-]){re.escape(word)}(?![\w-])")
                hits = {number for number, part in enumerate(parts) if call.search(part)}
                if not hits:
                    # Match a first argument built from a variable, e.g. check_scope "$st_load-service".
                    argument = re.compile(rf'(?m)^\s*{helper}\s+"?([^\s"]*\$[^\s"]*)')
                    for number, part in enumerate(parts):
                        for match in argument.finditer(part):
                            literals = ARGUMENT_VALUE.split(match.group(1))
                            # Match the resulting case name, e.g. load-service.
                            expanded = ".+".join(map(re.escape, literals))
                            if max(map(len, literals)) >= 4 and re.fullmatch(expanded, word):
                                hits.add(number)
                if len(hits) <= 3:
                    callers.update(hits)
    return sorted(callers)


def longest_message_piece(parts, joined_parts, expected):
    minimum, maximum = 20, len(expected)
    longest = None
    while minimum <= maximum:
        length = (minimum + maximum) // 2
        for start in range(len(expected) - length + 1):
            piece = expected[start:start + length]
            if piece in joined_parts:
                longest = piece
                minimum = length + 1
                break
        else:
            maximum = length - 1
    return [index for index, part in enumerate(parts) if longest in part] if longest else []


def find_message_parts(parts, joined_parts, patterns, expected):
    message = expected.removeprefix("FAIL: ")
    exact = [index for index, part in enumerate(parts) if message in part]
    if exact:
        return exact
    scores = []
    for index, literals in patterns:
        contains_literal = any(len(piece) >= 8 and piece[:12] in message for piece in literals)
        if contains_literal or literals[0][:12] == message[:12]:
            scores.append((message_score(literals, message, message != expected), index))
    best = max((score for score, _ in scores), default=0)
    if best >= max(12, 0.3 * len(message)):
        return message_callers(parts, {index for score, index in scores if score == best}, message)
    return longest_message_piece(parts, joined_parts, message)


def group_rows(rows, program, parts, package_checks):
    patterns = message_patterns(parts, package_checks)
    joined_parts = "\0".join(parts)
    groups, verdicts = {}, {}
    for name, (old, _, expected) in rows.items():
        matches = program.count(old)
        if matches != 1 or not old:
            verdicts[name] = f"ERROR {name}: replacement anchor matches {matches} times"
            continue
        wanted = find_message_parts(parts, joined_parts, patterns, expected)
        suite_parts = tuple(index for index in wanted if index >= 0)
        # The setup runs the package checks, which print messages such as want 0 and 'Usage:'.
        package_only = wanted == [-1] or (not suite_parts and re.search(r"want \d|and '", expected))
        if not suite_parts and not package_only:
            verdicts[name] = f"FULL {name}: expected text not found in the suite source"
        elif len(suite_parts) > 6:
            verdicts[name] = f"FULL {name}: expected text matches {len(suite_parts)} parts"
        else:
            groups.setdefault(suite_parts, []).append(name)
    return groups, verdicts


def freeze_tree(tree, snapshot):
    files = subprocess.run(["git", "ls-files", "-z", "--cached"], cwd=tree, capture_output=True, check=True)
    digest = hashlib.sha256()
    for filename in dict.fromkeys(files.stdout.split(b"\0")[:-1]):
        relative = Path(os.fsdecode(filename))
        source = tree / relative
        target = snapshot / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target, follow_symlinks=False)
        if target.is_symlink():
            content = os.fsencode(os.readlink(target))
        else:
            content = target.read_bytes()
        digest.update(filename + b"\0")
        digest.update(str(target.lstat().st_mode).encode("ascii") + b"\0")
        digest.update(hashlib.sha256(content).digest())
    return digest.hexdigest()


def read_rows(snapshot):
    driver = read_text(snapshot / "tests/test-mutations.sh")
    # Match the cases() { ... } definition through its closing brace on a line of its own.
    function = re.search(r"(?ms)^cases\(\) \{.*?^\}$", driver)
    if function is None:
        raise ValueError("could not find cases() in tests/test-mutations.sh")
    table = subprocess.run(["sh"], cwd=snapshot, input=encode(function.group() + "\ncases\n"),
                           capture_output=True, check=True).stdout.decode("utf-8", "surrogateescape")
    rows = {}
    for line in table.split("\n"):
        fields = line.split("\t")
        if len(fields) == 4 and fields[0]:
            name, old, new, expected = fields
            rows[name] = old, new, expected
    return rows


# A fault can loop or collect output without end. systemd ends every process of such a run, TERM first.
SCOPE = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=1200M", "-p", "MemorySwapMax=0",
         "-p", "RuntimeMaxSec=600", "-p", "TimeoutStopSec=10", "--"]
# An interrupt sets this, so that no worker starts another suite.
STOPPING = threading.Event()
COPY_IN_BOX = '''
work=$(mktemp -d /tmp/mutate-fast.XXXXXX) &&
cp -R "$1/." "$work" &&
cd "$work" &&
exec sh tests/test.sh
'''


def run_suite(snapshot, out, tag, suite, program, *, host, mutating=False):
    env = {name: value for name, value in os.environ.items() if not name.startswith("TMPCLEANER_")}
    command = [*SCOPE]
    if mutating:
        env["TMPCLEANER_MUTATING"] = "1"
    suite_command = ["env", "--default-signal=INT,QUIT", "sh"]
    log = out / f"{tag}.log"
    with tempfile.TemporaryDirectory(prefix="run.", dir=out) as directory:
        work = Path(directory) / "tree"
        shutil.copytree(snapshot, work, symlinks=True)
        write_text(work / "tests/test.sh", suite)
        write_text(work / "tmpcleaner", program)
        if host:
            command.extend([*suite_command, "tests/test.sh"])
        else:
            # The output directory can itself be under a mount that bubblewrap hides.
            boxed_tree = "/tmp/.mutate-fast-tree"
            command.extend(["bwrap", "--ro-bind", "/", "/", "--tmpfs", "/tmp"])
            if Path("/var/tmp").is_dir():
                command.extend(["--tmpfs", "/var/tmp"])
            command.extend(["--dev", "/dev", "--tmpfs", "/dev/shm", "--proc", "/proc",
                            "--die-with-parent", "--chdir", "/", "--ro-bind", str(work), boxed_tree,
                            *suite_command, "-c", COPY_IN_BOX, "_", boxed_tree])
            env["TMPDIR"] = "/tmp"
        if STOPPING.is_set():
            raise CancelledError
        with log.open("wb") as output:
            status = subprocess.run(command, cwd=work, stdin=subprocess.DEVNULL, stdout=output,
                                    stderr=subprocess.STDOUT, env=env).returncode
    return status, read_text(log)


def passed_control(status, log):
    return status == 0 and any(line in ("PASS", "PASS short suite") for line in log.split("\n"))


def resume_key(tree_key, suite):
    return f"{tree_key} {hashlib.sha256(encode(suite)).hexdigest()}\n"


def saved_log(marker, log, key):
    if marker.is_file() and read_text(marker) == key and log.is_file():
        return read_text(log)
    return ""


def run_control(run, build, core_end, program, out, wanted, member_count, *, resume, tree_key):
    started = time.monotonic()
    group = "g" + hashlib.sha1(encode(repr(wanted))).hexdigest()[:8]
    suite, count = build(wanted)
    shared_fixture = any(index < core_end for index in wanted)
    tag = f"{group}-control"
    marker = out / f"{tag}.passed"
    key = resume_key(tree_key, suite)
    log = saved_log(marker, out / f"{tag}.log", key) if resume and not shared_fixture else ""
    status = 0
    if not passed_control(status, log):
        marker.unlink(missing_ok=True)
        status, log = run(tag, suite, program)
        if shared_fixture and not passed_control(status, log):
            suite, count = build(wanted, core=True)
            status, log = run(tag, suite, program)
        if not shared_fixture and passed_control(status, log):
            write_text(marker, key)
    reason = ""
    if not passed_control(status, log):
        last_line = next((line for line in reversed(log.split("\n")) if line.strip()), "")
        reason = f"rc={status} ({last_line[:160]})"
    report = f"control {group}: {count} parts, {time.monotonic() - started:.0f}s, {member_count} rows"
    print(f"{report}, FAILED {reason}" if reason else report, flush=True)
    return group, suite, reason


def expected_failure(log, expected):
    return any(line.startswith("FAIL: ") and expected in line for line in log.split("\n"))


def run_row(run, out, program, name, row, group, suite, *, resume, tree_key):
    old, new, expected = row
    killed = f"KILLED {name}: {expected[:160]}"
    tag = f"row-{name}"
    log_path = out / f"{tag}.log"
    marker = out / f"{tag}.killed"
    key = resume_key(tree_key, suite)
    if resume and expected_failure(saved_log(marker, log_path, key), expected):
        return killed
    marker.unlink(missing_ok=True)
    status, log = run(tag, suite, program.replace(old, new), mutating=True)
    if status == 0:
        return f"SURVIVED {name}: short suite {group} exited 0 (expected: {expected[:160]})"
    if expected_failure(log, expected):
        write_text(marker, key)
        return killed
    first_failure = next((line for line in log.split("\n") if line.startswith("FAIL: ")), "none")
    return f"ERROR {name}: rc={status} without the expected line; first FAIL: {first_failure[:200]}"


def run_groups(groups, verdicts, rows, control, fault, jobs, out):
    started = time.monotonic()
    print(f"{len(rows)} rows, {len(groups)} short suites, {len(verdicts)} without one", flush=True)
    for verdict in verdicts.values():
        print(verdict, flush=True)
    with ThreadPoolExecutor(max_workers=jobs) as workers:
        controls = {workers.submit(control, wanted, len(members)): members
                    for wanted, members in groups.items()}
        faults = {}
        try:
            while controls or faults:
                ready, _ = wait([*controls, *faults], return_when=FIRST_COMPLETED)
                for future in ready:
                    if future in faults:
                        name = faults.pop(future)
                        verdicts[name] = future.result()
                        print(verdicts[name], flush=True)
                        continue
                    members = controls.pop(future)
                    group, suite, reason = future.result()
                    for name in members:
                        if reason:
                            verdicts[name] = f"FULL {name}: control of {group} failed {reason}"
                            print(verdicts[name], flush=True)
                        else:
                            faults[workers.submit(fault, name, rows[name], group, suite)] = name
        except KeyboardInterrupt:
            # The running suites get the same signal from the terminal.
            STOPPING.set()
            workers.shutdown(wait=False, cancel_futures=True)
            raise
    write_text(out / "verdicts.txt", "".join(f"{verdicts[name]}\n" for name in rows))
    counts = Counter(verdict.split()[0] for verdict in verdicts.values())
    summary = " ".join(f"{kind}={count}" for kind, count in sorted(counts.items()))
    print(f"summary: {summary} of {len(rows)} in {time.monotonic() - started:.0f}s")
    return 0 if counts["KILLED"] == len(rows) else 1


def arguments(parser):
    parser.add_argument("-j", type=int, default=4, metavar="N", dest="jobs")
    parser.add_argument("--host", action="store_true", help="run without bubblewrap")
    parser.add_argument("--out", type=Path, metavar="DIR", help="directory for logs and verdicts")
    parser.add_argument("--resume", action="store_true", help="continue a run of the same tree in DIR")
    parser.add_argument("--plan", action="store_true", help="list short suites and rows without one")
    parser.add_argument("names", nargs="*", metavar="NAME")
    args = parser.parse_intermixed_args()
    if args.jobs < 1:
        parser.error("-j must be a positive integer")
    return args


def check_tools(parser, args):
    tools = ["git", "sh", "cat"]
    if not args.plan:
        tools.extend(["env", "systemd-run"])
        if not args.host:
            tools.extend(["bwrap", "mktemp", "cp"])
    missing = [name for name in tools if shutil.which(name) is None]
    if missing:
        parser.error("missing tools: " + ", ".join(missing))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    args = arguments(parser)
    check_tools(parser, args)
    tree = Path(__file__).resolve().parents[1]
    try:
        with tempfile.TemporaryDirectory(prefix="mutate-fast-tree.") as directory:
            snapshot = Path(directory)
            tree_hash = freeze_tree(tree, snapshot)
            rows = read_rows(snapshot)
            unknown = [name for name in args.names if name not in rows]
            if unknown:
                parser.error("unknown rows: " + " ".join(unknown))
            if args.names:
                selected = set(args.names)
                rows = {name: row for name, row in rows.items() if name in selected}
            program = read_text(snapshot / "tmpcleaner")
            suite_text = read_text(snapshot / "tests/test.sh")
            parts = cut_parts(suite_text)
            build, core_end = suite_builder(suite_text, parts)
            package_checks = read_text(snapshot / "tests/check-package.sh")
            groups, verdicts = group_rows(rows, program, parts, package_checks)
            if args.plan:
                for wanted, members in groups.items():
                    suite, count = build(wanted)
                    print(hashlib.sha256(encode(suite)).hexdigest()[:12], count, *members)
                for verdict in verdicts.values():
                    print(verdict)
                return 0
            out = args.out.resolve() if args.out else Path(tempfile.mkdtemp(prefix="mutate-fast."))
            out.mkdir(parents=True, exist_ok=True)
            print(f"output: {out}", flush=True)
            run = partial(run_suite, snapshot, out, host=args.host)
            tree_key = f"{tree_hash} {'host' if args.host else 'boxed'}"
            control = partial(run_control, run, build, core_end, program, out,
                              resume=args.resume, tree_key=tree_key)
            fault = partial(run_row, run, out, program, resume=args.resume, tree_key=tree_key)
            return run_groups(groups, verdicts, rows, control, fault, args.jobs, out)
    except KeyboardInterrupt:
        return 130
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"mutate-fast: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
