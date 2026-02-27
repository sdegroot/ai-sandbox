#!/usr/bin/env bash
# =============================================================================
# firewall.sh — iptables-based domain firewall for Lima VM sandbox
#
# Reads /etc/claude-sandbox/allowed-domains.conf and creates:
#   - Default-deny egress policy
#   - ipset whitelist of resolved domain IPs
#   - Exceptions for DNS (port 53) and loopback
#
# Can be re-run to refresh DNS resolutions (e.g., via cron).
#
# Usage:
#   /usr/local/bin/claude-firewall.sh
#   /usr/local/bin/refresh-firewall.sh  (symlink to same script)
# =============================================================================
set -euo pipefail

DOMAINS_FILE="/etc/claude-sandbox/allowed-domains.conf"
AUTH_PROXY_CONF="/etc/claude-sandbox/auth-proxy.conf"
IPSET_NAME="allowed_hosts"
LOG_PREFIX="[claude-fw]"

log_info()  { echo "$LOG_PREFIX $*"; }
log_error() { echo "$LOG_PREFIX ERROR: $*" >&2; }

# Parse domains file, stripping comments and empty lines
parse_domains() {
    if [[ ! -f "$DOMAINS_FILE" ]]; then
        log_error "Domains file not found: $DOMAINS_FILE"
        return 1
    fi
    grep -v '^\s*#' "$DOMAINS_FILE" | grep -v '^\s*$' | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

# Resolve a domain to all its IP addresses (IPv4 only for simplicity)
resolve_domain() {
    local domain="$1"
    # Skip wildcard domains for direct resolution — we handle them separately
    if [[ "$domain" == \** ]]; then
        return
    fi
    dig +short A "$domain" 2>/dev/null | grep -E '^[0-9]+\.' || true
}

# Resolve wildcard domains by resolving the base domain
resolve_wildcard() {
    local pattern="$1"
    local base="${pattern#\*.}"
    dig +short A "$base" 2>/dev/null | grep -E '^[0-9]+\.' || true
}

# Fetch GitHub IP ranges from their meta endpoint (if reachable)
fetch_github_ranges() {
    local ranges
    ranges=$(curl -sf --connect-timeout 5 "https://api.github.com/meta" 2>/dev/null | \
        jq -r '.web[],.api[],.git[],.packages[]' 2>/dev/null | \
        sort -u) || true
    echo "$ranges"
}

main() {
    log_info "Configuring firewall..."

    # Create or flush the ipset
    if ipset list "$IPSET_NAME" &>/dev/null; then
        log_info "Flushing existing ipset '$IPSET_NAME'"
        ipset flush "$IPSET_NAME"
    else
        log_info "Creating ipset '$IPSET_NAME'"
        ipset create "$IPSET_NAME" hash:net
    fi

    # Resolve all domains and add to ipset
    local domain_count=0
    local ip_count=0

    while IFS= read -r domain; do
        [[ -z "$domain" ]] && continue
        ((domain_count++))

        local ips=()
        if [[ "$domain" == \** ]]; then
            mapfile -t ips < <(resolve_wildcard "$domain")
        else
            mapfile -t ips < <(resolve_domain "$domain")
        fi

        for ip in "${ips[@]}"; do
            [[ -z "$ip" ]] && continue
            # Add as /32 if not already a CIDR
            if [[ "$ip" != */* ]]; then
                ip="$ip/32"
            fi
            ipset add "$IPSET_NAME" "$ip" 2>/dev/null || true
            ((ip_count++))
        done
    done < <(parse_domains)

    # Add GitHub IP ranges (CIDR blocks)
    log_info "Fetching GitHub IP ranges..."
    while IFS= read -r cidr; do
        [[ -z "$cidr" ]] && continue
        ipset add "$IPSET_NAME" "$cidr" 2>/dev/null || true
        ((ip_count++))
    done < <(fetch_github_ranges)

    log_info "Resolved $domain_count domains into $ip_count IP entries"

    # Configure iptables
    log_info "Applying iptables rules..."

    # Flush existing OUTPUT rules (only our custom chain)
    iptables -F OUTPUT 2>/dev/null || true

    # Allow loopback
    iptables -A OUTPUT -o lo -j ACCEPT

    # Allow established/related connections
    iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT

    # Allow DNS (needed for resolution)
    iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
    iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT

    # Allow DHCP
    iptables -A OUTPUT -p udp --dport 67:68 -j ACCEPT

    # Allow NTP
    iptables -A OUTPUT -p udp --dport 123 -j ACCEPT

    # Allow auth proxy on host gateway (if configured)
    if [[ -f "$AUTH_PROXY_CONF" ]]; then
        # shellcheck disable=SC1090
        source "$AUTH_PROXY_CONF"
        if [[ -n "${AUTH_PROXY_HOST:-}" && -n "${AUTH_PROXY_PORT:-}" ]]; then
            log_info "Allowing auth proxy: $AUTH_PROXY_HOST:$AUTH_PROXY_PORT"
            iptables -A OUTPUT -d "$AUTH_PROXY_HOST" -p tcp --dport "$AUTH_PROXY_PORT" -j ACCEPT
        fi
    fi

    # Allow whitelisted IPs (HTTP/HTTPS)
    iptables -A OUTPUT -m set --match-set "$IPSET_NAME" dst -p tcp --dport 80 -j ACCEPT
    iptables -A OUTPUT -m set --match-set "$IPSET_NAME" dst -p tcp --dport 443 -j ACCEPT

    # Default deny all other outbound traffic
    iptables -A OUTPUT -p tcp -j DROP
    iptables -A OUTPUT -p udp -j DROP

    log_info "Firewall configured: default-deny + $ip_count whitelisted IPs"

    # Save rules for persistence
    if command -v iptables-save &>/dev/null; then
        iptables-save > /etc/iptables.rules 2>/dev/null || true
    fi

    log_info "Done"
}

main "$@"
