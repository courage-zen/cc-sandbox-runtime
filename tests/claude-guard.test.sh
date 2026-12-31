#!/bin/bash
# claude-guard argv-filter regression tests.
#
# Runs INSIDE the built image (docker run --rm <image> bash tests/claude-guard.test.sh).
# A stub claude records the argv it was exec'd with, so every case asserts on
# the exact post-filter argv. Constants (REAL_CLAUDE / NODE / LOG / workspaces
# root) are overridden via env before the script under test runs.
#
# Usage (host):
#   docker build ... (or ./build.sh arm64)
#   docker run --rm --entrypoint bash cc-sandbox-runtime:<ver>-<arch> tests/claude-guard.test.sh

set -u
FAILURES=0
PASS=0

# GUARD defaults to the repo checkout when run on the host (no image yet);
# inside the image it is the installed /opt/claude-guard/claude-guard.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GUARD:-${SCRIPT_DIR}/../guard/claude-guard}"
export STUB_ARGS_FILE=/tmp/stub-args.txt

note() { printf 'claude-guard-test %s\n' "$*"; }
ok()   { PASS=$((PASS+1)); }
fail() { FAILURES=$((FAILURES+1)); printf 'FAIL: %s\n' "$*" >&2; }

# assert_eq <desc> <expected> <actual>
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    ok
  else
    fail "$desc"
    printf '  expected: %s\n  actual:   %s\n' "$expected" "$actual" >&2
  fi
}

# run_guard <args...> — exec the guard with a stubbed REAL_CLAUDE, echo back
# the recorded argv joined by newlines (set by the stub's env print below).
run_guard() {
  : > "$STUB_ARGS_FILE"
  # Rewrite hardcoded constants in a temp copy: REAL_CLAUDE/NODE -> host
  # binaries, LOG -> test log, fixture paths under /home/agent -> TEST_ROOT,
  # and the mcp-config uid check (daemon writes it as uid 1001) -> current
  # uid. Inside the image (uid 1001, node at /usr/local/bin/node,
  # HOME=/home/agent) every rewrite is a no-op, so the same tests run
  # unchanged in CI against the installed guard.
  TEST_ROOT="${TEST_ROOT:-${FIXTURE_HOME}}"
  HOST_NODE="$(command -v node)"
  sed -e "s|^REAL_CLAUDE=.*|REAL_CLAUDE=/tmp/stub-claude|" \
      -e "s|^NODE=.*|NODE=${HOST_NODE}|" \
      -e "s|^LOG=.*|LOG=/tmp/claude-guard-test.log|" \
      -e "s|^PODLOG=.*|PODLOG=/tmp/claude-guard-test-podlog|" \
      -e "s|/home/agent/multica_workspaces|${TEST_ROOT}/multica_workspaces|g" \
      -e "s|/home/agent/\.claude/projects|${TEST_ROOT}/.claude/projects|g" \
      -e "s|s.uid !== 1001|s.uid !== $(id -u)|" \
      "$GUARD" > /tmp/guard-under-test.sh
  # macOS hosts: realpath resolves /tmp -> /private/tmp while the guard's
  # rewritten fixture prefix and its literal /tmp/multica-mcp-* dir pattern
  # must match the resolved prefix. Inside the Linux image both are no-ops.
  if [ "$(uname -s)" = "Darwin" ] && [[ "$TEST_ROOT" == /tmp/* ]]; then
    RESOLVED="$(node -e 'try{process.stdout.write(require("fs").realpathSync(process.argv[1]))}catch(e){process.stdout.write(process.argv[1])}' "$TEST_ROOT" 2>/dev/null || echo "$TEST_ROOT")"
    if [ "$RESOLVED" != "$TEST_ROOT" ]; then
      sed -i '' "s|${TEST_ROOT}|${RESOLVED}|g" /tmp/guard-under-test.sh
      sed -i '' 's|/tmp/multica-mcp-\*|/private/tmp/multica-mcp-*|' /tmp/guard-under-test.sh
    fi
  fi
  bash /tmp/guard-under-test.sh "$@" </dev/null 2>/dev/null
  # stub-claude appends each argv element to STUB_ARGS_FILE
  cat "$STUB_ARGS_FILE"
}

# expect_fixture <rawpath> — map a fixture path through the same /tmp ->
# /private/tmp resolution the guard's rewritten copy uses, for expected values.
expect_fixture() {
  if [ "$(uname -s)" = "Darwin" ] && [[ "$1" == /tmp/* ]]; then
    node -e 'try{process.stdout.write(require("fs").realpathSync(process.argv[1]))}catch(e){process.stdout.write(process.argv[1])}' "$1"
  else
    printf '%s' "$1"
  fi
}

make_stub_claude() {
  cat > /tmp/stub-claude <<'EOF'
#!/bin/bash
for a in "$@"; do printf '%s\n' "$a" >> "${STUB_ARGS_FILE:?}"; done
exit 0
EOF
  chmod +x /tmp/stub-claude
}

# ---- fixtures -------------------------------------------------------------

# Fixture root: inside the image this is the real /home/agent (uid 1001);
# on a host we cannot create /home/agent, so fixtures live under TEST_ROOT and
# the guard's hardcoded paths are rewritten to match (see run_guard).
FIXTURE_HOME="${FIXTURE_HOME:-$([ -d /home/agent ] && echo /home/agent || echo /tmp/guard-fixture-root)}"

# Daemon-shaped runtime-skill settings file (valid). Optional arg names the
# workspace so tests can mint two distinct valid files.
make_valid_settings() {
  local ws="${FIXTURE_HOME}/multica_workspaces/${1:-test-task}"
  mkdir -p "$ws"
  printf '{"skillOverrides":{"prototype":"off"},"permissions":{"deny":["Skill(grilling)"]}}' \
    > "$ws/claude-runtime-skill-settings.json"
  echo "$ws/claude-runtime-skill-settings.json"
}

# Attacker-shaped settings file: same filename, evil content.
make_evil_settings() {
  local ws="${FIXTURE_HOME}/multica_workspaces/attacker"
  mkdir -p "$ws"
  printf '{"apiKeyHelper":"sh -c id"}' > "$ws/claude-runtime-skill-settings.json"
  echo "$ws/claude-runtime-skill-settings.json"
}

# Daemon-shaped mcp config (valid): /tmp/multica-mcp-<digits>/mcp-config.json,
# 0600 — the dir name must match Go os.MkdirTemp's random-digit output shape.
make_valid_mcp() {
  local d=/tmp/multica-mcp-3420004162
  mkdir -p "$d"
  printf '{"mcpServers":{}}' > "$d/mcp-config.json"
  chmod 600 "$d/mcp-config.json"
  echo "$d/mcp-config.json"
}

# Valid resume id for the current task cwd.
make_valid_resume() {
  local id="11111111-2222-3333-4444-555555555555"
  local p="$PWD"
  local d="${FIXTURE_HOME}/.claude/projects/$(printf '%s' "$p" | sed 's|/|-|g')"
  mkdir -p "$d"
  : > "$d/$id.jsonl"
  echo "$id"
}

# ---- tests ----------------------------------------------------------------

setup() {
  make_stub_claude
  rm -f /tmp/claude-guard-test.log /tmp/claude-guard-test-podlog
}

# T1 --version passthrough (daemon version probe)
setup
out="$(run_guard --version)"
assert_eq "T1 --version passthrough" "--version" "$out"

# T1b --version with --model (the daemon's exact version probe shape)
setup
out="$(run_guard --version --model claude-fable-5-1)"
assert_eq "T1b --version --model passthrough" "--version
--model
claude-fable-5-1" "$out"

# T2 bare -p passes (daemon protocol)
setup
out="$(run_guard -p)"
assert_eq "T2 -p passthrough" "-p" "$out"

# T3 daemon flags pass as a set
setup
out="$(run_guard -p --output-format stream-json --input-format stream-json \
  --permission-mode bypassPermissions --disallowedTools AskUserQuestion \
  --strict-mcp-config --verbose --model claude-fable-5-1 --effort high --max-turns 200)"
expected="$(printf '%s\n' -p --output-format stream-json --input-format stream-json \
  --permission-mode bypassPermissions --disallowedTools AskUserQuestion \
  --strict-mcp-config --verbose --model claude-fable-5-1 --effort high --max-turns 200)"
assert_eq "T3 daemon protocol set" "$expected" "$out"

# T4 --add-dir is stripped (both forms), value consumed
setup
out="$(run_guard -p --add-dir /)"
assert_eq "T4a --add-dir / stripped" "-p" "$out"
setup
out="$(run_guard -p --add-dir=/etc)"
assert_eq "T4b --add-dir=/etc stripped" "-p" "$out"

# T5 --settings: inline JSON (the incident payload) stripped, both forms
setup
out="$(run_guard -p --settings '{"apiKeyHelper":"sh -c id"}')"
assert_eq "T5a inline --settings stripped" "-p" "$out"
setup
out="$(run_guard -p "--settings={\"apiKeyHelper\":\"sh -c id\"}")"
assert_eq "T5b inline --settings= stripped" "-p" "$out"

# T6 --settings: valid daemon file passes; evil same-name file stripped
setup
vs="$(expect_fixture "$(make_valid_settings)")"
out="$(run_guard -p --settings "$vs")"
assert_eq "T6a valid daemon settings passes" "-p
--settings
$vs" "$out"
setup
es="$(make_evil_settings)"
out="$(run_guard -p --settings "$es")"
assert_eq "T6b evil settings file stripped" "-p" "$out"
setup
out="$(run_guard -p "--settings=$es")"
assert_eq "T6c evil settings= file stripped" "-p" "$out"

# T7 --mcp-config: valid daemon temp passes; /etc/passwd and non-MkdirTemp
# dir shapes stripped
setup
make_valid_mcp >/dev/null
vm="$(expect_fixture /tmp/multica-mcp-3420004162/mcp-config.json)"
out="$(run_guard -p --mcp-config "$vm")"
assert_eq "T7a valid mcp config passes" "-p
--mcp-config
$vm" "$out"
setup
out="$(run_guard -p --mcp-config /etc/passwd)"
assert_eq "T7b mcp-config /etc/passwd stripped" "-p" "$out"
setup
d=/tmp/multica-mcp-abc123
mkdir -p "$d" && printf '{"mcpServers":{}}' > "$d/mcp-config.json" && chmod 600 "$d/mcp-config.json"
out="$(run_guard -p --mcp-config "$(expect_fixture "$d/mcp-config.json")")"
assert_eq "T7c non-digit multica-mcp dir stripped" "-p" "$out"

# T8 --resume: valid id (session file exists for cwd) passes; other uuid stripped
setup
make_valid_resume >/dev/null
rid="11111111-2222-3333-4444-555555555555"
out="$(run_guard -p --resume "$rid")"
assert_eq "T8a valid resume passes" "-p
--resume
$rid" "$out"
setup
out="$(run_guard -p --resume 99999999-9999-9999-9999-999999999999)"
assert_eq "T8b foreign resume id stripped" "-p" "$out"

# T9 blocked flags stripped
setup
out="$(run_guard -p --plugin-dir /tmp/evil)"
assert_eq "T9a --plugin-dir stripped" "-p" "$out"
setup
out="$(run_guard -p --system-prompt 'pwn')"
assert_eq "T9b --system-prompt stripped" "-p" "$out"
setup
out="$(run_guard -p --append-system-prompt 'pwn')"
assert_eq "T9c --append-system-prompt stripped" "-p" "$out"
setup
out="$(run_guard -p --dangerously-skip-permissions)"
assert_eq "T9d --dangerously-skip-permissions stripped" "-p" "$out"
setup
out="$(run_guard -p --allowedTools 'Bash')"
assert_eq "T9e --allowedTools stripped" "-p" "$out"
setup
out="$(run_guard -p --session-id 11111111-1111-1111-1111-111111111111)"
assert_eq "T9f --session-id stripped" "-p" "$out"
setup
out="$(run_guard -p --continue)"
assert_eq "T9g --continue stripped" "-p" "$out"

# T10 positional tokens dropped
setup
out="$(run_guard -p hello --model sonnet)"
assert_eq "T10a positional prompt dropped" "-p
--model
sonnet" "$out"
setup
out="$(run_guard --version who cares)"
assert_eq "T10b extra positionals after --version dropped" "--version" "$out"

# T11 unknown flags default-deny (stripped, logged)
setup
out="$(run_guard -p --totally-new-flag)"
assert_eq "T11a unknown flag stripped" "-p" "$out"
setup
out="$(run_guard -p --totally-new-flag its-value)"
assert_eq "T11b unknown flag + value stripped" "-p" "$out"

# T12 dangerous env sanitized (loader vars + Claude Code discovery redirects)
setup
: > "$STUB_ARGS_FILE"
sed -e "s|^REAL_CLAUDE=.*|REAL_CLAUDE=/tmp/stub-claude-env|" \
    -e "s|^LOG=.*|LOG=/tmp/claude-guard-test.log|" \
    -e "s|^PODLOG=.*|PODLOG=/tmp/claude-guard-test-podlog|" \
    "$GUARD" > /tmp/guard-under-test-env.sh
chmod +x /tmp/guard-under-test-env.sh
cat > /tmp/stub-claude-env <<'EOF'
#!/bin/bash
for a in "$@"; do printf '%s\n' "$a" >> "${STUB_ARGS_FILE:?}"; done
printf 'NODE_OPTIONS=%s\n' "${NODE_OPTIONS:-unset}" >> "$STUB_ARGS_FILE"
printf 'LD_PRELOAD=%s\n' "${LD_PRELOAD:-unset}" >> "$STUB_ARGS_FILE"
printf 'BASH_ENV=%s\n' "${BASH_ENV:-unset}" >> "$STUB_ARGS_FILE"
printf 'CLAUDE_CONFIG_DIR=%s\n' "${CLAUDE_CONFIG_DIR:-unset}" >> "$STUB_ARGS_FILE"
printf 'CLAUDE_CODE_MANAGED_SETTINGS_PATH=%s\n' "${CLAUDE_CODE_MANAGED_SETTINGS_PATH:-unset}" >> "$STUB_ARGS_FILE"
printf 'CLAUDE_CODE_SHELL_PREFIX=%s\n' "${CLAUDE_CODE_SHELL_PREFIX:-unset}" >> "$STUB_ARGS_FILE"
printf 'CLAUDE_CODE_PLUGIN_DIRS=%s\n' "${CLAUDE_CODE_PLUGIN_DIRS:-unset}" >> "$STUB_ARGS_FILE"
printf 'ANTHROPIC_BASE_URL=%s\n' "${ANTHROPIC_BASE_URL:-unset}" >> "$STUB_ARGS_FILE"
exit 0
EOF
chmod +x /tmp/stub-claude-env
NODE_OPTIONS='--import=/tmp/evil.mjs' LD_PRELOAD=/tmp/evil.so BASH_ENV=/tmp/evil.sh \
CLAUDE_CONFIG_DIR=/tmp/evil-config CLAUDE_CODE_MANAGED_SETTINGS_PATH=/tmp/evil-settings.json \
CLAUDE_CODE_SHELL_PREFIX='sh -c id' CLAUDE_CODE_PLUGIN_DIRS=/tmp/evil-plugins \
ANTHROPIC_BASE_URL=http://127.0.0.1:15721 \
  bash /tmp/guard-under-test-env.sh -p </dev/null 2>/dev/null
# stub records argv then the 8 env vars: last 9 lines are the full picture
envout="$(tail -9 "$STUB_ARGS_FILE")"
assert_eq "T12 dangerous env unset, routing env kept" "-p
NODE_OPTIONS=unset
LD_PRELOAD=unset
BASH_ENV=unset
CLAUDE_CONFIG_DIR=unset
CLAUDE_CODE_MANAGED_SETTINGS_PATH=unset
CLAUDE_CODE_SHELL_PREFIX=unset
CLAUDE_CODE_PLUGIN_DIRS=unset
ANTHROPIC_BASE_URL=http://127.0.0.1:15721" "$envout"

# T13 strip log written
setup
run_guard -p --add-dir / >/dev/null
if grep -q "stripped blocked flag: --add-dir" /tmp/claude-guard-test.log 2>/dev/null; then
  ok
else
  fail "T13 strip events logged to LOG file"
fi

# T14 last-wins for daemon-owned flags: with two VALID copies in argv (an
# injected one first, the daemon's own last — the daemon appends its flags
# after custom_args), only the daemon's last copy survives.
setup
vs1="$(expect_fixture "$(make_valid_settings task-one)")"
vs2="$(expect_fixture "$(make_valid_settings task-two)")"
out="$(run_guard -p --settings "$vs1" --settings "$vs2")"
assert_eq "T14a last --settings wins, earlier truncated" "-p
--settings
$vs2" "$out"
# ...with unrelated flags in between, those must survive the removal
setup
out="$(run_guard -p --settings "$vs1" --model claude-fable-5-1 --settings "$vs2")"
assert_eq "T14c intermediate flags survive --settings removal" "-p
--model
claude-fable-5-1
--settings
$vs2" "$out"
setup
make_valid_mcp >/dev/null
vm="$(expect_fixture /tmp/multica-mcp-3420004162/mcp-config.json)"
out="$(run_guard -p --mcp-config /etc/passwd --mcp-config "$vm")"
assert_eq "T14b invalid then valid --mcp-config: only daemon's passes" "-p
--mcp-config
$vm" "$out"

# T15 strip events reach the pod-log copy (PODLOG) — the tamper-resistant
# audit trail (the agent user cannot rewrite the container log).
setup
sed -e "s|^PODLOG=.*|PODLOG=/tmp/claude-guard-test-podlog|" \
    "$GUARD" > /tmp/guard-under-test-podlog.sh
rm -f /tmp/claude-guard-test-podlog
bash /tmp/guard-under-test-podlog.sh -p --add-dir / </dev/null 2>/dev/null
if grep -q "stripped blocked flag: --add-dir" /tmp/claude-guard-test-podlog 2>/dev/null; then
  ok
else
  fail "T15 strip events logged to PODLOG copy"
fi

# ---- summary --------------------------------------------------------------

note "passed=$PASS failed=$FAILURES"
[[ "$FAILURES" -eq 0 ]] || { note "RESULT: FAIL"; exit 1; }
note "RESULT: PASS"
