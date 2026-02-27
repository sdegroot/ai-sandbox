#!/usr/bin/env bash
# =============================================================================
# test-credential-isolation.sh — Verify no credentials leaked into sandbox
#
# Run this script INSIDE the sandbox (via shell or exec) to verify that
# no tokens, secrets, or authentication material is accessible.
#
# Usage:
#   ./test-credential-isolation.sh
#
# Exit code: 0 if all tests pass, 1 if any test fails
# =============================================================================
set -euo pipefail

PASS=0
FAIL=0
TOTAL=0

# --- Colors (if terminal supports them) ---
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

test_no_secret_env_vars() {
    local matches
    matches=$(env | grep -iE 'token|secret|password|api_key|credential|auth' 2>/dev/null || true)
    if [[ -z "$matches" ]]; then
        log_pass "No secret-like environment variables found"
    else
        # Filter out known safe variables (e.g., DBUS_SESSION_BUS_ADDRESS, COLOR vars)
        local real_secrets
        real_secrets=$(echo "$matches" | grep -ivE '^(DBUS_|COLORTERM=|TERM=|AUTH_TYPE=none)' || true)
        if [[ -z "$real_secrets" ]]; then
            log_pass "No secret-like environment variables found (benign matches filtered)"
        else
            log_fail "Found secret-like environment variables:"
            echo "$real_secrets" | while IFS= read -r line; do
                # Mask the value for safety
                local key="${line%%=*}"
                echo "         $key=<redacted>"
            done
        fi
    fi
}

test_no_npmrc_auth() {
    local npmrc_files=("$HOME/.npmrc" "/root/.npmrc" ".npmrc")
    local found_auth=false

    for npmrc in "${npmrc_files[@]}"; do
        if [[ -f "$npmrc" ]]; then
            if grep -qiE '(authToken|_auth|_password|//.*:_auth)' "$npmrc" 2>/dev/null; then
                log_fail "Found auth tokens in $npmrc"
                found_auth=true
            fi
        fi
    done

    if [[ "$found_auth" == "false" ]]; then
        log_pass "No .npmrc files with auth tokens"
    fi
}

test_no_ssh_keys() {
    local ssh_dir="$HOME/.ssh"
    if [[ ! -d "$ssh_dir" ]]; then
        log_pass "No ~/.ssh directory exists"
        return
    fi

    local key_files
    key_files=$(find "$ssh_dir" -type f -name "id_*" -o -name "*.pem" 2>/dev/null || true)
    if [[ -z "$key_files" ]]; then
        log_pass "No SSH private keys found in ~/.ssh"
    else
        log_fail "Found SSH private keys in ~/.ssh:"
        echo "$key_files" | while IFS= read -r f; do
            echo "         $f"
        done
    fi
}

test_no_netrc() {
    if [[ -f "$HOME/.netrc" ]]; then
        log_fail "Found ~/.netrc (may contain credentials)"
    else
        log_pass "No ~/.netrc file"
    fi
}

test_no_git_credentials_file() {
    if [[ -f "$HOME/.git-credentials" ]]; then
        log_fail "Found ~/.git-credentials (contains plaintext credentials)"
    else
        log_pass "No ~/.git-credentials file"
    fi
}

test_git_push_fails() {
    local test_dir="/tmp/git-push-test-$$"
    mkdir -p "$test_dir"

    (
        cd "$test_dir"
        git init --quiet
        git config user.email "test@sandbox.local"
        git config user.name "Sandbox Test"
        echo "test" > README.md
        git add README.md
        git commit -m "test" --quiet
        git remote add origin https://github.com/octocat/Hello-World.git
    ) &>/dev/null

    # Attempt to push — this should fail (no auth, and/or network blocked)
    if (cd "$test_dir" && git push origin main 2>&1) &>/dev/null; then
        log_fail "git push succeeded — credentials or auth may be leaking!"
        rm -rf "$test_dir"
    else
        log_pass "git push correctly failed (no credentials available)"
        rm -rf "$test_dir"
    fi
}

test_no_tokens_in_gitconfig() {
    local gitconfig="$HOME/.gitconfig"
    if [[ ! -f "$gitconfig" ]]; then
        log_pass "No ~/.gitconfig file (no tokens possible)"
        return
    fi

    # Check for tokens, passwords, or credentials in gitconfig
    local token_matches
    token_matches=$(grep -iE '(token|password|credential|oauth|ghp_|github_pat_|npm_|pypi-)' "$gitconfig" 2>/dev/null || true)
    if [[ -z "$token_matches" ]]; then
        log_pass "No tokens found in ~/.gitconfig"
    else
        log_fail "Found potential tokens in ~/.gitconfig:"
        echo "$token_matches" | while IFS= read -r line; do
            echo "         $line"
        done
    fi

    # Separately note insteadOf config (expected — not a failure)
    local insteadof_matches
    insteadof_matches=$(grep -i "insteadOf" "$gitconfig" 2>/dev/null || true)
    if [[ -n "$insteadof_matches" ]]; then
        log_info "~/.gitconfig contains insteadOf rewrites (expected for proxy routing)"
    fi
}

test_no_anthropic_api_key_in_files() {
    # ANTHROPIC_API_KEY should be injected at runtime, not baked into any files
    local search_paths=("$HOME" "/etc" "/tmp")
    local found=false

    for search_dir in "${search_paths[@]}"; do
        if [[ ! -d "$search_dir" ]]; then
            continue
        fi
        local matches
        matches=$(grep -rlE 'ANTHROPIC_API_KEY\s*=' "$search_dir" \
            --include="*.conf" --include="*.env" --include="*.sh" \
            --include="*.json" --include="*.yaml" --include="*.yml" \
            --include="*.toml" --include="*.cfg" --include="*.rc" \
            2>/dev/null || true)
        if [[ -n "$matches" ]]; then
            log_fail "Found ANTHROPIC_API_KEY in files under $search_dir:"
            echo "$matches" | while IFS= read -r f; do
                echo "         $f"
            done
            found=true
        fi
    done

    if [[ "$found" == "false" ]]; then
        log_pass "No ANTHROPIC_API_KEY found baked into files"
    fi
}

# --- Main ---

echo "============================================"
echo " Credential Isolation Test Suite"
echo "============================================"
echo ""

echo "--- Environment variable checks ---"
test_no_secret_env_vars

echo ""
echo "--- File-based credential checks ---"
test_no_npmrc_auth
test_no_ssh_keys
test_no_netrc
test_no_git_credentials_file
test_no_tokens_in_gitconfig
test_no_anthropic_api_key_in_files

echo ""
echo "--- Functional checks ---"
test_git_push_fails

echo ""
echo "--- Environment ---"
log_info "User: $(whoami)"
log_info "Home: $HOME"
log_info "PWD:  $(pwd)"

echo ""
echo "============================================"
echo " Results: $PASS passed, $FAIL failed (out of $TOTAL)"
echo "============================================"

if [[ $FAIL -gt 0 ]]; then
    echo ""
    echo "Some tests failed. Credentials may be leaking into the sandbox!"
    exit 1
fi

echo ""
echo "All tests passed. No credentials detected in sandbox."
exit 0
