#!/usr/bin/env bash
# =============================================================================
# test-network-policy.sh — Verify network filtering inside a sandbox
#
# Run this script INSIDE the sandbox (via shell or exec) to verify that
# allowed domains are reachable and blocked domains are not.
#
# Usage:
#   ./test-network-policy.sh [--timeout <seconds>]
#
# Exit code: 0 if all tests pass, 1 if any test fails
# =============================================================================
set -euo pipefail

TIMEOUT="${1:-5}"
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

# Test that a domain is reachable (HTTPS)
test_allowed() {
    local domain="$1"
    local url="https://$domain"
    if curl -sf --connect-timeout "$TIMEOUT" --max-time "$((TIMEOUT * 2))" -o /dev/null "$url" 2>/dev/null; then
        log_pass "Allowed domain reachable: $domain"
    else
        log_fail "Allowed domain NOT reachable: $domain (expected reachable)"
    fi
}

# Test that a domain is blocked (HTTPS)
test_blocked() {
    local domain="$1"
    local url="https://$domain"
    if curl -sf --connect-timeout "$TIMEOUT" --max-time "$((TIMEOUT * 2))" -o /dev/null "$url" 2>/dev/null; then
        log_fail "Blocked domain IS reachable: $domain (expected blocked)"
    else
        log_pass "Blocked domain correctly blocked: $domain"
    fi
}

# --- Main ---

echo "============================================"
echo " Network Policy Test Suite"
echo " Timeout: ${TIMEOUT}s per request"
echo "============================================"
echo ""

echo "--- Testing allowed domains ---"
test_allowed "api.anthropic.com"
test_allowed "registry.npmjs.org"
test_allowed "api.github.com"
test_allowed "pypi.org"
test_allowed "github.com"

echo ""
echo "--- Testing blocked domains ---"
test_blocked "example.com"
test_blocked "google.com"
test_blocked "pastebin.com"
test_blocked "httpbin.org"
test_blocked "ifconfig.me"

echo ""
echo "============================================"
echo " Results: $PASS passed, $FAIL failed (out of $TOTAL)"
echo "============================================"

if [[ $FAIL -gt 0 ]]; then
    echo ""
    echo "Some tests failed. Check network policy configuration."
    exit 1
fi

echo ""
echo "All tests passed."
exit 0
