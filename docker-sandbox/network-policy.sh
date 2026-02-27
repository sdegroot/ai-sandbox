#!/usr/bin/env bash
# =============================================================================
# network-policy.sh — Apply domain-level network filtering to a Docker sandbox
#
# Reads allowed-domains.conf and applies default-deny + domain allowlist
# via the Docker sandbox HTTPS proxy.
#
# Usage:
#   ./network-policy.sh <sandbox-name> [--extra-domains "dom1,dom2"]
#   ./network-policy.sh <sandbox-name> --show
#   ./network-policy.sh <sandbox-name> --reset
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# --- Helpers ---

log_info()  { echo "[network-policy] $*"; }
log_error() { echo "[network-policy] ERROR: $*" >&2; }

usage() {
    cat <<'EOF'
Usage: network-policy.sh <sandbox-name> [OPTIONS]

Apply domain-level network restrictions to a Docker sandbox.

Options:
  --extra-domains "d1,d2"   Additional domains to allow (comma-separated)
  --config <path>           Path to project config file (overrides default.conf)
  --domains-file <path>     Path to allowed-domains.conf (overrides default)
  --show                    Show current network logs instead of applying
  --reset                   Reset to default-allow policy
  -h, --help                Show this help
EOF
}

# Parse the allowed-domains.conf file and return a list of domains
# Strips comments and empty lines
parse_domains_file() {
    local file="$1"
    if [[ ! -f "$file" ]]; then
        log_error "Domains file not found: $file"
        return 1
    fi
    grep -v '^\s*#' "$file" | grep -v '^\s*$' | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

# --- Main ---

main() {
    local sandbox_name=""
    local extra_domains=""
    local config_file=""
    local domains_file=""
    local show_mode=false
    local reset_mode=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --extra-domains) extra_domains="$2"; shift 2 ;;
            --config)        config_file="$2"; shift 2 ;;
            --domains-file)  domains_file="$2"; shift 2 ;;
            --show)          show_mode=true; shift ;;
            --reset)         reset_mode=true; shift ;;
            -h|--help)       usage; exit 0 ;;
            -*)              log_error "Unknown option: $1"; usage; exit 1 ;;
            *)
                if [[ -z "$sandbox_name" ]]; then
                    sandbox_name="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done

    if [[ -z "$sandbox_name" ]]; then
        log_error "Sandbox name is required"
        usage
        exit 1
    fi

    # Show network logs
    if $show_mode; then
        log_info "Network logs for sandbox '$sandbox_name':"
        docker sandbox network log --quiet 2>&1 || true
        exit 0
    fi

    # Reset to default-allow
    if $reset_mode; then
        log_info "Resetting network policy to default-allow for '$sandbox_name'"
        docker sandbox network proxy "$sandbox_name" --policy allow
        log_info "Policy reset to allow-all"
        exit 0
    fi

    # Load config
    # shellcheck source=../config/default.conf
    source "$PROJECT_ROOT/config/default.conf"
    if [[ -n "$config_file" && -f "$config_file" ]]; then
        log_info "Loading project config: $config_file"
        # shellcheck disable=SC1090
        source "$config_file"
    fi

    # Resolve domains file
    if [[ -z "$domains_file" ]]; then
        domains_file="$PROJECT_ROOT/$ALLOWED_DOMAINS_FILE"
    fi

    # Merge extra domains from config and CLI
    local all_extra=""
    if [[ -n "$EXTRA_DOMAINS" ]]; then
        all_extra="$EXTRA_DOMAINS"
    fi
    if [[ -n "$extra_domains" ]]; then
        # Convert commas to spaces and append
        all_extra="$all_extra ${extra_domains//,/ }"
    fi

    # Step 1: Set default-deny
    log_info "Setting default-deny policy on '$sandbox_name'..."
    docker sandbox network proxy "$sandbox_name" --policy deny

    # Step 2: Allow each domain from the domains file
    local domain_count=0
    while IFS= read -r domain; do
        [[ -z "$domain" ]] && continue
        log_info "  Allowing: $domain"
        docker sandbox network proxy "$sandbox_name" --allow-host "$domain"
        ((domain_count++))
    done < <(parse_domains_file "$domains_file")

    # Step 3: Allow extra domains
    for domain in $all_extra; do
        domain="$(echo "$domain" | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//')"
        [[ -z "$domain" ]] && continue
        log_info "  Allowing (extra): $domain"
        docker sandbox network proxy "$sandbox_name" --allow-host "$domain"
        ((domain_count++))
    done

    log_info "Network policy applied: default-deny + $domain_count allowed domains"
}

main "$@"
