#!/usr/bin/env bash
# =============================================================================
# test-sandbox.sh — Verify sandbox environment is correctly configured
#
# Run this script INSIDE the sandbox (via shell or exec) to verify that
# Docker, Node.js, Claude CLI, git, and filesystem access all work.
#
# Usage:
#   ./test-sandbox.sh
#
# Exit code: 0 if all tests pass, 1 if any test fails
# =============================================================================
set -euo pipefail

PASS=0
FAIL=0
TOTAL=0

# --- Colors ---
if [[ -t 1 ]]; then
    GREEN='\033[0;32m'
    RED='\033[0;31m'
    YELLOW='\033[0;33m'
    NC='\033[0m'
else
    GREEN='' RED='' YELLOW='' NC=''
fi

log_pass() { echo -e "${GREEN}  PASS${NC} $*"; ((PASS++)); ((TOTAL++)); }
log_fail() { echo -e "${RED}  FAIL${NC} $*"; ((FAIL++)); ((TOTAL++)); }
log_info() { echo -e "${YELLOW}  INFO${NC} $*"; }

# --- Test functions ---

test_command_exists() {
    local cmd="$1"
    local desc="${2:-$cmd is available}"
    if command -v "$cmd" &>/dev/null; then
        local version
        version=$("$cmd" --version 2>/dev/null | head -1 || echo "unknown")
        log_pass "$desc ($version)"
    else
        log_fail "$desc — command not found"
    fi
}

test_docker_works() {
    if docker run --rm hello-world &>/dev/null; then
        log_pass "Docker can run containers (hello-world)"
    else
        log_fail "Docker cannot run containers"
    fi
}

test_filesystem_write() {
    local test_dir="/tmp/sandbox-test-$$"
    local test_file="$test_dir/test.txt"
    local content="sandbox-test-$(date +%s)"

    if mkdir -p "$test_dir" && echo "$content" > "$test_file" && [[ "$(cat "$test_file")" == "$content" ]]; then
        log_pass "Filesystem write works (/tmp)"
        rm -rf "$test_dir"
    else
        log_fail "Filesystem write failed (/tmp)"
    fi
}

test_workspace_write() {
    # Try to write in the current directory (should be the workspace)
    local test_file=".sandbox-write-test-$$"
    local content="workspace-test-$(date +%s)"

    if echo "$content" > "$test_file" && [[ "$(cat "$test_file")" == "$content" ]]; then
        log_pass "Workspace is writable ($(pwd))"
        rm -f "$test_file"
    else
        log_fail "Workspace is NOT writable ($(pwd))"
    fi
}

test_git_works() {
    local test_dir="/tmp/git-test-$$"
    if mkdir -p "$test_dir" && cd "$test_dir" && git init &>/dev/null && [[ -d .git ]]; then
        log_pass "Git init works"
        cd - >/dev/null
        rm -rf "$test_dir"
    else
        log_fail "Git init failed"
        cd - >/dev/null 2>&1 || true
    fi
}

test_node_works() {
    local result
    result=$(node -e "console.log(1 + 1)" 2>/dev/null) || true
    if [[ "$result" == "2" ]]; then
        log_pass "Node.js can execute JavaScript"
    else
        log_fail "Node.js execution failed"
    fi
}

# --- Main ---

echo "============================================"
echo " Sandbox Environment Test Suite"
echo "============================================"
echo ""

echo "--- Tool availability ---"
test_command_exists "docker" "Docker is available"
test_command_exists "node" "Node.js is available"
test_command_exists "npm" "npm is available"
test_command_exists "claude" "Claude CLI is available"
test_command_exists "git" "Git is available"
test_command_exists "curl" "curl is available"

echo ""
echo "--- Functional tests ---"
test_docker_works
test_node_works
test_git_works
test_filesystem_write
test_workspace_write

echo ""
echo "--- Environment ---"
log_info "User: $(whoami)"
log_info "Home: $HOME"
log_info "PWD:  $(pwd)"
log_info "Kernel: $(uname -r)"

echo ""
echo "============================================"
echo " Results: $PASS passed, $FAIL failed (out of $TOTAL)"
echo "============================================"

if [[ $FAIL -gt 0 ]]; then
    echo ""
    echo "Some tests failed. Check sandbox configuration."
    exit 1
fi

echo ""
echo "All tests passed."
exit 0
