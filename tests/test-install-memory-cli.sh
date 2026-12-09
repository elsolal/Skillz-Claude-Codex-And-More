#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="$REPO_ROOT/install.sh"
BASE_PATH="$PATH"
for python_candidate in python3 python3.13 python3.12 python3.11 python3.10; do
    if command -v "$python_candidate" >/dev/null 2>&1 \
        && "$python_candidate" -c 'import sys; raise SystemExit(sys.version_info < (3, 10))'; then
        python_directory="$(dirname "$(command -v "$python_candidate")")"
        BASE_PATH="$python_directory:$BASE_PATH"
        break
    fi
done
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/skillz-memory-tests.XXXXXX")"

cleanup() {
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_contains() {
    local file="$1"
    local expected="$2"
    grep -Fq "$expected" "$file" || fail "Expected '$expected' in $file"
}

assert_not_contains() {
    local file="$1"
    local forbidden="$2"
    ! grep -Fiq "$forbidden" "$file" || fail "Did not expect '$forbidden' in $file"
}

assert_task_first_loader() {
    local file="$1"
    assert_contains "$file" "memory context"
    assert_not_contains "$file" "read wiki/index.md first"
    assert_not_contains "$file" "index-first read"
}

assert_installed_task_first_contract() {
    local home="$1"
    assert_task_first_loader "$home/.claude/skills/llm-wiki/SKILL.md"
    assert_task_first_loader "$home/.codex/skills/source-command-wiki-query/SKILL.md"
    assert_task_first_loader "$home/.claude/CLAUDE.md"
    assert_task_first_loader "$home/.codex/AGENTS.md"
    assert_task_first_loader "$home/.gemini/GEMINI.md"
    assert_task_first_loader "$home/.config/opencode/AGENTS.md"
}

assert_verification_tools_at() {
    local skills_root="$1"
    local relative
    for relative in \
        project-probe/scripts/project_probe.py \
        project-probe/scripts/run-python310.sh \
        quality-gate/scripts/gate_verify.py \
        quality-gate/scripts/run-python310.sh; do
        [ -x "$skills_root/$relative" ] || \
            fail "Missing executable verification resource: $relative"
    done
    cmp -s "$REPO_ROOT/scripts/project_probe.py" \
        "$skills_root/project-probe/scripts/project_probe.py" || \
        fail "Installed project_probe.py differs from source"
    cmp -s "$REPO_ROOT/scripts/gate_verify.py" \
        "$skills_root/quality-gate/scripts/gate_verify.py" || \
        fail "Installed gate_verify.py differs from source"
    bash "$skills_root/project-probe/scripts/run-python310.sh" \
        "$skills_root/project-probe/scripts/project_probe.py" --help >/dev/null || \
        fail "Installed project probe cannot execute through its skill-owned selector"
    bash "$skills_root/quality-gate/scripts/run-python310.sh" \
        "$skills_root/quality-gate/scripts/gate_verify.py" --help >/dev/null || \
        fail "Installed gate verifier cannot execute through its skill-owned selector"
}

assert_installed_verification_tools() {
    assert_verification_tools_at "$1/.claude/skills"
}

assert_managed_link() {
    local link="$1"
    local expected_target="$2"
    [ -L "$link" ] || fail "Expected managed symlink: $link"
    [ "$(readlink "$link")" = "$expected_target" ] || \
        fail "Unexpected target for $link: $(readlink "$link")"
}

assert_absent() {
    local path="$1"
    [ ! -e "$path" ] && [ ! -L "$path" ] || fail "Expected path to be absent: $path"
}

new_home() {
    local name="$1"
    local home="$TEST_ROOT/$name"
    mkdir -p "$home/.codex" "$home/.local/bin"
    printf '%s\n' "$home"
}

run_installer() {
    local home="$1"
    local path_value="$2"
    local log="$3"
    shift 3
    HOME="$home" PATH="$path_value" bash "$INSTALLER" "$@" --no-wiki >"$log" 2>&1
}

run_installer_expect_failure() {
    local home="$1"
    local path_value="$2"
    local log="$3"
    shift 3
    if HOME="$home" PATH="$path_value" bash "$INSTALLER" "$@" --no-wiki >"$log" 2>&1; then
        fail "Installer unexpectedly succeeded: $*"
    fi
}

write_third_party_binary() {
    local path="$1"
    printf '#!/usr/bin/env bash\necho third-party-memory\n' >"$path"
    chmod +x "$path"
}

test_install_update_and_uninstall() {
    local home log expected_target skillz_output alias_output deny_bin command test_path project
    local claude_manifest codex_manifest
    home="$(new_home happy-path)"
    log="$home/install.log"
    expected_target="$home/.claude/skills/llm-wiki/bin/memory"
    deny_bin="$home/deny-downloads"
    mkdir -p "$deny_bin"
    for command in qmd npm bun curl; do
        printf '#!/usr/bin/env bash\necho "%s invoked" >>"$HOME/unexpected-download-command"\nexit 97\n' "$command" \
            >"$deny_bin/$command"
        chmod +x "$deny_bin/$command"
    done
    test_path="$home/.local/bin:$deny_bin:$BASE_PATH"

    run_installer "$home" "$test_path" "$log" install all

    local instructions
    for instructions in .codex/AGENTS.md .gemini/GEMINI.md .config/opencode/AGENTS.md .agents/AGENTS.md; do
        assert_not_contains "$home/$instructions" "TaskCreate"
        assert_not_contains "$home/$instructions" "subagent Explore"
        assert_contains "$home/$instructions" "Valider le plan"
        assert_contains "$home/$instructions" "gate file PASS"
        printf '%s\n' "Personal rule for $instructions" >> "$home/$instructions"
    done
    assert_contains "$home/.claude/CLAUDE.md" "TaskCreate"
    cat >> "$home/.claude/CLAUDE.md" <<'RULES'

<!-- portly:managed-rule:start -->
Always use Portly for development servers.
<!-- portly:managed-rule:end -->
Private Claude-only note.
RULES

    assert_managed_link "$home/.local/bin/skillz-memory" "$expected_target"
    assert_managed_link "$home/.local/bin/memory" "$expected_target"
    [ -L "$home/.codex/skills/llm-wiki" ] || fail "Codex provider mirror was not installed"
    [ -L "$home/.gemini/skills/llm-wiki" ] || fail "Gemini provider mirror was not installed"
    [ -L "$home/.config/opencode/skills/llm-wiki" ] || fail "OpenCode provider mirror was not installed"
    [ -L "$home/.agents/skills/llm-wiki" ] || fail "Generic agents provider mirror was not installed"
    assert_installed_task_first_contract "$home"
    assert_installed_verification_tools "$home"
    assert_absent "$home/unexpected-download-command"
    skillz_output="$(HOME="$home" PATH="$test_path" skillz-memory --version)"
    alias_output="$(HOME="$home" PATH="$test_path" memory --version)"
    [ -n "$skillz_output" ] || fail "skillz-memory --version returned no output"
    [ "$skillz_output" = "$alias_output" ] || fail "CLI aliases returned different versions"

    claude_manifest="$(
        cd "$REPO_ROOT"
        HOME="$home" PATH="$test_path" \
            "$home/.claude/skills/llm-wiki/bin/memory" manifest --json
    )"
    codex_manifest="$(
        cd "$REPO_ROOT"
        HOME="$home" PATH="$test_path" \
            "$home/.codex/skills/llm-wiki/bin/memory" manifest --json
    )"
    [ "$claude_manifest" = "$codex_manifest" ] || \
        fail "Claude and Codex consumed different memory manifest envelopes"
    printf '%s' "$claude_manifest" | python3 -c '
import json
import sys

payload = json.load(sys.stdin)
assert payload["schema_version"] == 1
assert payload["command"] == "manifest"
assert payload["status"] == "ready"
assert payload["project_id"] == "skillz-claude"
assert payload["data"]["manifest_schema_version"] == 1
assert payload["data"]["stores"]["project"]["collection"] == "elsolal-wiki"
'

    run_installer "$home" "$test_path" "$log" update all
    for instructions in .claude/CLAUDE.md .codex/AGENTS.md .gemini/GEMINI.md .config/opencode/AGENTS.md .agents/AGENTS.md; do
        cp "$home/$instructions" "$home/$instructions.first"
    done
    run_installer "$home" "$test_path" "$log" update all
    for instructions in .codex/AGENTS.md .gemini/GEMINI.md .config/opencode/AGENTS.md .agents/AGENTS.md; do
        cmp "$home/$instructions.first" "$home/$instructions" || fail "Update drift: $instructions"
        assert_contains "$home/$instructions" "Personal rule for $instructions"
        assert_contains "$home/$instructions" "Always use Portly"
        assert_not_contains "$home/$instructions" "Private Claude-only note."
        assert_not_contains "$home/$instructions" "TaskCreate"
    done
    cmp "$home/.claude/CLAUDE.md.first" "$home/.claude/CLAUDE.md" || fail "Claude update drift"
    assert_managed_link "$home/.local/bin/skillz-memory" "$expected_target"
    assert_managed_link "$home/.local/bin/memory" "$expected_target"
    assert_installed_task_first_contract "$home"
    assert_installed_verification_tools "$home"
    [ "$(grep -c '^binary:skillz-memory$' "$home/.claude/.skillz-manifest")" -eq 1 ] || \
        fail "skillz-memory manifest entry is not idempotent"
    [ "$(grep -c '^binary:memory$' "$home/.claude/.skillz-manifest")" -eq 1 ] || \
        fail "memory manifest entry is not idempotent"

    project="$home/project-install"
    mkdir -p "$project"
    run_installer "$home" "$test_path" "$log" install "$project" --providers codex
    assert_verification_tools_at "$project/.claude/skills"

    run_installer "$home" "$test_path" "$log" uninstall all
    assert_absent "$home/.local/bin/skillz-memory"
    assert_absent "$home/.local/bin/memory"
}

test_memory_collision_is_preserved() {
    local home log third_party before after expected_target
    home="$(new_home memory-collision)"
    log="$home/install.log"
    third_party="$home/.local/bin/memory"
    expected_target="$home/.claude/skills/llm-wiki/bin/memory"
    write_third_party_binary "$third_party"
    before="$(cksum "$third_party")"

    run_installer "$home" "$home/.local/bin:$BASE_PATH" "$log" install all

    after="$(cksum "$third_party")"
    [ "$before" = "$after" ] || fail "Third-party memory binary was modified"
    [ ! -L "$third_party" ] || fail "Third-party memory binary became a symlink"
    assert_managed_link "$home/.local/bin/skillz-memory" "$expected_target"
    assert_contains "$log" "skillz-memory"
    ! grep -q '^binary:memory$' "$home/.claude/.skillz-manifest" || \
        fail "Unmanaged memory binary was recorded as managed"

    run_installer "$home" "$home/.local/bin:$BASE_PATH" "$log" uninstall all
    [ -x "$third_party" ] || fail "Third-party memory binary was removed by uninstall"
    [ "$($third_party)" = "third-party-memory" ] || fail "Third-party memory binary changed after uninstall"
}

test_replaced_alias_is_not_reclaimed() {
    local home log alias before expected_target
    home="$(new_home replaced-alias)"
    log="$home/install.log"
    alias="$home/.local/bin/memory"
    expected_target="$home/.claude/skills/llm-wiki/bin/memory"

    run_installer "$home" "$home/.local/bin:$BASE_PATH" "$log" install claude
    assert_managed_link "$alias" "$expected_target"
    rm -f "$alias"
    write_third_party_binary "$alias"
    before="$(cksum "$alias")"

    run_installer "$home" "$home/.local/bin:$BASE_PATH" "$log" update claude
    [ "$before" = "$(cksum "$alias")" ] || fail "Replaced alias was reclaimed during update"
    [ ! -L "$alias" ] || fail "Replaced alias became managed again"
    assert_contains "$log" "skillz-memory"
    ! grep -q '^binary:memory$' "$home/.claude/.skillz-manifest" || \
        fail "Replaced alias remained recorded as managed"

    run_installer "$home" "$home/.local/bin:$BASE_PATH" "$log" uninstall claude
    [ -x "$alias" ] || fail "Replacement binary was removed by uninstall"
}

test_reserved_name_collision_fails_safely() {
    local home log binary before
    home="$(new_home reserved-collision)"
    log="$home/install.log"
    binary="$home/.local/bin/skillz-memory"
    write_third_party_binary "$binary"
    before="$(cksum "$binary")"

    run_installer_expect_failure "$home" "$home/.local/bin:$BASE_PATH" "$log" install claude
    [ "$before" = "$(cksum "$binary")" ] || fail "Reserved third-party binary was modified"
    assert_contains "$log" "skillz-memory"
}

test_path_diagnostic_keeps_install_usable() {
    local home log expected_target
    home="$(new_home path-diagnostic)"
    log="$home/install.log"
    expected_target="$home/.claude/skills/llm-wiki/bin/memory"

    run_installer "$home" "$BASE_PATH" "$log" install claude
    assert_managed_link "$home/.local/bin/skillz-memory" "$expected_target"
    assert_contains "$log" "PATH"
    HOME="$home" PATH="$BASE_PATH" "$home/.local/bin/skillz-memory" --version >/dev/null
}

test_python_version_is_enforced() {
    local home log fake_bin
    home="$(new_home old-python)"
    log="$home/install.log"
    fake_bin="$home/fake-bin"
    mkdir -p "$fake_bin"
    printf '#!/usr/bin/env bash\necho "Python 3.9.0" >&2\nexit 1\n' >"$fake_bin/python3"
    chmod +x "$fake_bin/python3"

    run_installer_expect_failure "$home" "$fake_bin:$BASE_PATH" "$log" install claude
    assert_contains "$log" "Python 3.10"
    [ ! -e "$home/.local/bin/skillz-memory" ] || fail "CLI installed with unsupported Python"
}

test_install_update_and_uninstall
test_memory_collision_is_preserved
test_replaced_alias_is_not_reclaimed
test_reserved_name_collision_fails_safely
test_path_diagnostic_keeps_install_usable
test_python_version_is_enforced

echo "PASS: memory CLI installer acceptance suite"
