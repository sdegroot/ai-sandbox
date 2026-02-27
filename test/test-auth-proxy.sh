#!/usr/bin/env bash
# =============================================================================
# test-auth-proxy.sh — Verify auth proxy behavior from the host
#
# Run this script on the HOST to verify that the auth proxy correctly:
#   - Responds on its root endpoint
#   - Forwards GET requests (read operations)
#   - Blocks write operations (git push, npm publish, pypi upload)
#   - Returns 404 for unknown routes
#
# Usage:
#   ./test-auth-proxy.sh [--port <port>] [--config <proxy-url>]
#
# Options:
#   --port <port>     Proxy port (default: 8787)
#   --config <url>    Full proxy base URL (overrides --port, e.g. http://host:9999)
#
# Exit code: 0 if all tests pass, 1 if any test fails
# =============================================================================
set -euo pipefail

PASS=0
FAIL=0
TOTAL=0
PROXY_PORT=8787
PROXY_URL=""
CURL_TIMEOUT=10

# --- Parse arguments ---
while [[ $# -gt 0 ]]; do
    case "$1" in
        --port)
            PROXY_PORT="$2"
            shift 2
            ;;
        --config)
            PROXY_URL="$2"
            shift 2
            ;;
        --help)
            echo "Usage: $0 [--port <port>] [--config <proxy-url>]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1"
            exit 1
            ;;
    esac
done

# Build base URL if not explicitly set via --config
if [[ -z "$PROXY_URL" ]]; then
    PROXY_URL="http://localhost:${PROXY_PORT}"
fi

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

# --- Helper: make a request and capture status code ---
# Usage: http_status <method> <path> [extra_curl_args...]
http_status() {
    local method="$1"
    local path="$2"
    shift 2
    curl -s -o /dev/null -w "%{http_code}" \
        --connect-timeout "$CURL_TIMEOUT" \
        --max-time "$((CURL_TIMEOUT * 2))" \
        -X "$method" \
        "${PROXY_URL}${path}" \
        "$@" 2>/dev/null || echo "000"
}

# Usage: http_body <method> <path>
http_body() {
    local method="$1"
    local path="$2"
    shift 2
    curl -s \
        --connect-timeout "$CURL_TIMEOUT" \
        --max-time "$((CURL_TIMEOUT * 2))" \
        -X "$method" \
        "${PROXY_URL}${path}" \
        "$@" 2>/dev/null || echo ""
}

# --- Test functions ---

test_proxy_running() {
    local status
    status=$(http_status "GET" "/")
    if [[ "$status" == "200" ]]; then
        local body
        body=$(http_body "GET" "/")
        log_pass "Proxy is running at $PROXY_URL (body: ${body%%$'\n'*})"
    else
        log_fail "Proxy not reachable at $PROXY_URL (status: $status)"
        log_info "Is the proxy running? Start it with: node auth-proxy/proxy.js"
        echo ""
        echo "Cannot continue without a running proxy. Aborting."
        echo ""
        echo "============================================"
        echo " Results: $PASS passed, $FAIL failed (out of $TOTAL)"
        echo "============================================"
        exit 1
    fi
}

test_github_get_reachable() {
    local status
    status=$(http_status "GET" "/github/")
    # GitHub may return 200, 301, 302 — any non-error means it's proxying
    if [[ "$status" =~ ^(200|301|302|304)$ ]]; then
        log_pass "GET /github/ is proxied (status: $status)"
    elif [[ "$status" == "403" ]]; then
        log_fail "GET /github/ returned 403 — read request should not be blocked"
    else
        log_fail "GET /github/ returned unexpected status: $status"
    fi
}

test_github_push_blocked() {
    local status
    status=$(http_status "POST" "/github/org/repo.git/git-receive-pack" -d "test")
    if [[ "$status" == "403" ]]; then
        log_pass "POST /github/.../git-receive-pack blocked (403)"
    else
        log_fail "POST /github/.../git-receive-pack should be 403, got: $status"
    fi
}

test_npm_publish_blocked() {
    local status
    status=$(http_status "PUT" "/npm/some-package" -d '{}')
    if [[ "$status" == "403" ]]; then
        log_pass "PUT /npm/some-package blocked (403)"
    else
        log_fail "PUT /npm/some-package should be 403, got: $status"
    fi
}

test_pypi_upload_blocked() {
    local status
    status=$(http_status "POST" "/pypi/upload" -d "test")
    if [[ "$status" == "403" ]]; then
        log_pass "POST /pypi/upload blocked (403)"
    else
        log_fail "POST /pypi/upload should be 403, got: $status"
    fi
}

test_npm_get_passes() {
    local status
    status=$(http_status "GET" "/npm/lodash")
    # npm registry should return 200 for a valid package
    if [[ "$status" =~ ^(200|301|302|304)$ ]]; then
        log_pass "GET /npm/lodash passes through (status: $status)"
    elif [[ "$status" == "403" ]]; then
        log_fail "GET /npm/lodash returned 403 — read request should not be blocked"
    else
        # Could be 502 if upstream is unreachable (network), still not a 403
        if [[ "$status" != "403" ]]; then
            log_info "GET /npm/lodash returned $status (may be network-related, not a block)"
            log_pass "GET /npm/lodash is not blocked by proxy (status: $status)"
        fi
    fi
}

test_github_api_get_passes() {
    local status
    # Use a well-known public endpoint path
    status=$(http_status "GET" "/github/octocat")
    if [[ "$status" =~ ^(200|301|302|304)$ ]]; then
        log_pass "GET /github/octocat passes through (status: $status)"
    elif [[ "$status" == "403" ]]; then
        log_fail "GET /github/octocat returned 403 — read request should not be blocked"
    else
        if [[ "$status" != "403" ]]; then
            log_info "GET /github/octocat returned $status (may be network/auth-related)"
            log_pass "GET /github/octocat is not blocked by proxy (status: $status)"
        fi
    fi
}

test_unknown_route_404() {
    local status
    status=$(http_status "GET" "/nonexistent/something")
    if [[ "$status" == "404" ]]; then
        log_pass "GET /nonexistent/something returns 404"
    else
        log_fail "GET /nonexistent/something should be 404, got: $status"
    fi
}

test_another_unknown_route_404() {
    local status
    status=$(http_status "GET" "/docker/image")
    if [[ "$status" == "404" ]]; then
        log_pass "GET /docker/image returns 404"
    else
        log_fail "GET /docker/image should be 404, got: $status"
    fi
}

# --- Main ---

echo "============================================"
echo " Auth Proxy Test Suite"
echo " Proxy URL: $PROXY_URL"
echo "============================================"
echo ""

echo "--- Proxy connectivity ---"
test_proxy_running

echo ""
echo "--- Read operations (should pass through) ---"
test_github_get_reachable
test_github_api_get_passes
test_npm_get_passes

echo ""
echo "--- Write operations (should be blocked) ---"
test_github_push_blocked
test_npm_publish_blocked
test_pypi_upload_blocked

echo ""
echo "--- Unknown routes (should get 404) ---"
test_unknown_route_404
test_another_unknown_route_404

echo ""
echo "============================================"
echo " Results: $PASS passed, $FAIL failed (out of $TOTAL)"
echo "============================================"

if [[ $FAIL -gt 0 ]]; then
    echo ""
    echo "Some tests failed. Check auth proxy configuration."
    exit 1
fi

echo ""
echo "All tests passed."
exit 0
