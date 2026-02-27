#!/usr/bin/env bash
# =============================================================================
# sandbox.sh — Lima VM lifecycle manager for Claude Code sandbox
#
# Creates and manages Lima VMs with iptables-based network filtering
# for running Claude Code autonomously.
#
# Usage:
#   ./sandbox.sh create <name> --mount <host>:<guest>:<mode> [options]
#   ./sandbox.sh run <name> [-- claude-args...]
#   ./sandbox.sh shell <name>
#   ./sandbox.sh stop <name>
#   ./sandbox.sh destroy <name>
#   ./sandbox.sh status [<name>]
#   ./sandbox.sh firewall-refresh <name>
#   ./sandbox.sh review <name> [options]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# --- Helpers ---

log_info()  { echo "[lima-sandbox] $*"; }
log_warn()  { echo "[lima-sandbox] WARN: $*" >&2; }
log_error() { echo "[lima-sandbox] ERROR: $*" >&2; }

usage() {
    cat <<'EOF'
Usage: sandbox.sh <command> [options]

Commands:
  create <name>            Create a new Lima VM sandbox
  run <name>               Start Claude Code inside the VM
  shell <name>             Open an SSH shell into the VM
  stop <name>              Stop the VM
  destroy <name>           Delete the VM completely
  status [<name>]          Show VM status
  firewall-refresh <name>  Re-resolve DNS and update firewall rules

Create options:
  --mount <host>:<guest>:<rw|ro>  Mount a host directory (repeatable)
  --config <path>                  Per-project config file
  --extra-domains "d1,d2"          Additional allowed domains
  --workspace <path>               Shorthand: mounts <path> to ~/project:rw
  --prepare                        Run prepare-workspace.sh before creating VM
  --skip-prepare                   Skip auto-prepare even if AUTO_PREPARE=true
  --auth-proxy                     Start host-side auth proxy and configure VM to use it

Run options:
  -- <args>                        Arguments passed to Claude Code

Review options:
  --diff                           Show full diff
  --stat                           Show diffstat summary
  --push                           Push after review
  --create-pr                      Create a PR via gh CLI
  --pr-title <title>               PR title (with --create-pr)

Examples:
  # Create with a workspace (most common)
  ./sandbox.sh create my-project --workspace ~/scm/my-project

  # Create with workspace preparation
  ./sandbox.sh create my-project --workspace ~/scm/my-project --prepare

  # Create with explicit mounts
  ./sandbox.sh create my-project \
    --mount ~/scm/my-project:/home/user.linux/project:rw \
    --mount ~/shared-libs:/home/user.linux/shared-libs:ro

  # Run Claude in the VM
  ./sandbox.sh run my-project

  # Review Claude's work
  ./sandbox.sh review my-project --stat --diff

  # Refresh firewall after DNS changes
  ./sandbox.sh firewall-refresh my-project
EOF
}

check_lima() {
    if ! command -v limactl &>/dev/null; then
        log_error "Lima is not installed."
        log_error "Install with: brew install lima"
        exit 1
    fi
}

check_api_key() {
    if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
        log_error "ANTHROPIC_API_KEY environment variable is not set"
        exit 1
    fi
}

resolve_path() {
    local path="$1"
    if [[ "$path" = /* ]]; then
        echo "$path"
    elif [[ "$path" = ~* ]]; then
        eval echo "$path"
    else
        echo "$(cd "$path" 2>/dev/null && pwd)" || echo "$PWD/$path"
    fi
}

# Generate YAML mount block from mount specs
# Input: array of "host:guest:mode" strings
# Output: YAML fragment for the mounts section
generate_mounts_yaml() {
    local mounts=("$@")
    local yaml=""

    if [[ ${#mounts[@]} -eq 0 ]]; then
        yaml="  []"
        echo "$yaml"
        return
    fi

    for mount in "${mounts[@]}"; do
        IFS=':' read -r host_path guest_path mode <<< "$mount"
        host_path="$(resolve_path "$host_path")"
        local writable="true"
        if [[ "$mode" == "ro" ]]; then
            writable="false"
        fi
        yaml+="  - location: \"$host_path\""$'\n'
        yaml+="    mountPoint: \"$guest_path\""$'\n'
        yaml+="    writable: $writable"$'\n'
    done

    echo "$yaml"
}

# Generate concrete YAML from template
generate_yaml() {
    local name="$1"
    shift
    local mounts=("$@")

    # Load config
    # shellcheck source=../config/default.conf
    source "$PROJECT_ROOT/config/default.conf"

    local mounts_yaml
    mounts_yaml="$(generate_mounts_yaml "${mounts[@]}")"

    local template="$SCRIPT_DIR/claude-sandbox.yaml.tpl"
    if [[ ! -f "$template" ]]; then
        log_error "Template not found: $template"
        exit 1
    fi

    local output_dir="$PROJECT_ROOT/.generated"
    mkdir -p "$output_dir"
    local output="$output_dir/$name.yaml"

    sed \
        -e "s|__CPUS__|$CPUS|g" \
        -e "s|__MEMORY__|$MEMORY|g" \
        -e "s|__DISK__|$DISK|g" \
        -e "s|__VM_TYPE__|$LIMA_VM_TYPE|g" \
        -e "s|__NAME__|$name|g" \
        "$template" | \
    awk -v mounts="$mounts_yaml" '{
        if ($0 ~ /^__MOUNTS__$/) {
            print mounts
        } else {
            print
        }
    }' > "$output"

    echo "$output"
}

# Copy files into a running Lima VM
copy_config_to_vm() {
    local name="$1"
    local extra_domains="$2"

    # Copy allowed-domains.conf
    local domains_file="$PROJECT_ROOT/config/allowed-domains.conf"
    if [[ -f "$domains_file" ]]; then
        # Append extra domains if provided
        local tmp_domains
        tmp_domains="$(mktemp)"
        cp "$domains_file" "$tmp_domains"

        if [[ -n "$extra_domains" ]]; then
            echo "" >> "$tmp_domains"
            echo "# Extra domains (added at create time)" >> "$tmp_domains"
            for domain in ${extra_domains//,/ }; do
                echo "$domain" >> "$tmp_domains"
            done
        fi

        limactl copy "$tmp_domains" "$name:/tmp/allowed-domains.conf"
        limactl shell "$name" sudo mkdir -p /etc/claude-sandbox
        limactl shell "$name" sudo cp /tmp/allowed-domains.conf /etc/claude-sandbox/allowed-domains.conf
        rm -f "$tmp_domains"
    fi

    # Copy firewall script
    limactl copy "$SCRIPT_DIR/firewall.sh" "$name:/tmp/lima-firewall.sh"
    limactl shell "$name" sudo cp /tmp/lima-firewall.sh /usr/local/bin/claude-firewall.sh
    limactl shell "$name" sudo chmod +x /usr/local/bin/claude-firewall.sh
    limactl shell "$name" sudo ln -sf /usr/local/bin/claude-firewall.sh /usr/local/bin/refresh-firewall.sh
}

# --- Commands ---

cmd_create() {
    local name=""
    local config_file=""
    local extra_domains=""
    local workspace=""
    local mounts=()
    local prepare=false
    local skip_prepare=false
    local auth_proxy=false

    # Load config for AUTO_PREPARE default
    # shellcheck source=../config/default.conf
    source "$PROJECT_ROOT/config/default.conf"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --mount)
                mounts+=("$2")
                shift 2
                ;;
            --workspace)
                workspace="$2"
                shift 2
                ;;
            --config)
                config_file="$2"
                shift 2
                ;;
            --extra-domains)
                extra_domains="$2"
                shift 2
                ;;
            --prepare)
                prepare=true
                shift
                ;;
            --skip-prepare)
                skip_prepare=true
                shift
                ;;
            --auth-proxy)
                auth_proxy=true
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            -*)
                log_error "Unknown option: $1"
                usage
                exit 1
                ;;
            *)
                if [[ -z "$name" ]]; then
                    name="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        usage
        exit 1
    fi

    # Workspace shorthand → mount
    if [[ -n "$workspace" ]]; then
        workspace="$(resolve_path "$workspace")"
        mounts+=("$workspace:/home/${USER}.linux/project:rw")
    fi

    if [[ ${#mounts[@]} -eq 0 ]]; then
        log_error "At least one mount is required (use --workspace or --mount)"
        exit 1
    fi

    # Load per-project config if provided
    if [[ -n "$config_file" && -f "$config_file" ]]; then
        log_info "Loading project config: $config_file"
        # shellcheck disable=SC1090
        source "$config_file"
    fi

    # Workspace preparation
    if [[ -n "$workspace" ]]; then
        local should_prepare=false
        if $prepare; then
            should_prepare=true
        elif [[ "${AUTO_PREPARE:-false}" == "true" ]] && ! $skip_prepare; then
            should_prepare=true
        fi

        if $should_prepare; then
            log_info "Preparing workspace..."
            "$PROJECT_ROOT/prepare-workspace.sh" "$workspace"
            log_info ""
        fi
    fi

    check_lima

    log_info "Creating Lima VM '$name'..."

    # Generate YAML
    local yaml_file
    yaml_file="$(generate_yaml "$name" "${mounts[@]}")"
    log_info "  Generated config: $yaml_file"

    # Create and start the VM
    limactl create --name "$name" "$yaml_file"
    limactl start "$name"

    # Wait for probes to pass
    log_info "Waiting for VM to be ready..."

    # Copy config files and set up firewall
    log_info "Configuring firewall..."
    copy_config_to_vm "$name" "$extra_domains"
    limactl shell "$name" sudo /usr/local/bin/claude-firewall.sh

    # Configure auth proxy if requested
    if $auth_proxy; then
        log_info "Configuring auth proxy..."
        local proxy_port="${AUTH_PROXY_PORT:-8787}"
        # Lima vzNAT exposes host at gateway IP 192.168.5.2
        local proxy_host="192.168.5.2:$proxy_port"

        # Start the proxy on the host if not already running
        "$PROJECT_ROOT/auth-proxy/proxy-ctl.sh" start --port "$proxy_port"

        # Write auth proxy config so firewall.sh preserves the rule on refresh
        limactl shell "$name" sudo bash -c \
            "cat > /etc/claude-sandbox/auth-proxy.conf <<PROXYEOF
AUTH_PROXY_HOST=192.168.5.2
AUTH_PROXY_PORT=$proxy_port
PROXYEOF"

        # Allow traffic to host gateway in the firewall
        limactl shell "$name" sudo iptables -I OUTPUT 3 \
            -d 192.168.5.2 -p tcp --dport "$proxy_port" -j ACCEPT

        # Configure git insteadOf inside the VM to route through proxy
        limactl shell "$name" \
            git config --global url."http://$proxy_host/github/".insteadOf "https://github.com/"

        # Configure npm to use proxy registry
        limactl shell "$name" \
            npm config set registry "http://$proxy_host/npm/"

        # Configure pip to use proxy index
        limactl shell "$name" bash -c \
            "mkdir -p ~/.config/pip && cat > ~/.config/pip/pip.conf <<PIPEOF
[global]
index-url = http://$proxy_host/pypi/simple/
trusted-host = ${proxy_host%%:*}
PIPEOF"

        log_info "  Auth proxy configured (host: $proxy_host)"
        log_info "  git: https://github.com/ → http://$proxy_host/github/"
        log_info "  npm: registry → http://$proxy_host/npm/"
        log_info "  pip: index → http://$proxy_host/pypi/simple/"
    fi

    log_info ""
    log_info "Lima VM '$name' is ready. Run Claude with:"
    log_info "  $SCRIPT_DIR/sandbox.sh run $name"
}

cmd_run() {
    local name=""
    local claude_args=()
    local passthrough=false

    while [[ $# -gt 0 ]]; do
        if $passthrough; then
            claude_args+=("$1")
            shift
            continue
        fi
        case "$1" in
            --)          passthrough=true; shift ;;
            -h|--help)   usage; exit 0 ;;
            -*)          log_error "Unknown option: $1"; usage; exit 1 ;;
            *)
                if [[ -z "$name" ]]; then
                    name="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        usage
        exit 1
    fi

    check_lima
    check_api_key

    log_info "Starting Claude Code in Lima VM '$name'..."
    log_info "  Mode: --dangerously-skip-permissions (full autonomy)"
    log_info ""

    # Pass API key and run Claude
    limactl shell "$name" \
        --workdir "/home/${USER}.linux/project" \
        env "ANTHROPIC_API_KEY=$ANTHROPIC_API_KEY" \
        claude --dangerously-skip-permissions "${claude_args[@]}"
}

cmd_shell() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_lima
    log_info "Opening shell in Lima VM '$name'..."
    limactl shell "$name"
}

cmd_stop() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_lima
    log_info "Stopping Lima VM '$name'..."
    limactl stop "$name"
    log_info "VM '$name' stopped"
}

cmd_destroy() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_lima
    log_info "Deleting Lima VM '$name'..."
    limactl delete --force "$name"

    # Clean up generated YAML
    rm -f "$PROJECT_ROOT/.generated/$name.yaml"
    log_info "VM '$name' deleted"
}

cmd_status() {
    check_lima
    if [[ -n "${1:-}" ]]; then
        limactl list "$1" 2>/dev/null || log_info "No VM found: '$1'"
    else
        limactl list
    fi
}

cmd_firewall_refresh() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_lima
    log_info "Refreshing firewall in VM '$name'..."
    limactl shell "$name" sudo /usr/local/bin/refresh-firewall.sh
    log_info "Firewall refreshed"
}

cmd_review() {
    local name=""
    local review_args=()
    local workspace=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --workspace)
                workspace="$2"
                shift 2
                ;;
            -h|--help) usage; exit 0 ;;
            -*)
                review_args+=("$1")
                # Options that take a value
                if [[ "$1" == "--pr-title" || "$1" == "--pr-base" || "$1" == "--log-count" || "$1" == "--since" ]]; then
                    review_args+=("$2")
                    shift
                fi
                shift
                ;;
            *)
                if [[ -z "$name" ]]; then
                    name="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done

    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        usage
        exit 1
    fi

    # Try to find workspace from generated YAML if not explicitly provided
    if [[ -z "$workspace" ]]; then
        local yaml_file="$PROJECT_ROOT/.generated/$name.yaml"
        if [[ -f "$yaml_file" ]]; then
            # Extract first writable mount location from YAML
            workspace=$(grep -A2 'writable: true' "$yaml_file" | grep 'location:' | head -1 | sed 's/.*location: *"\(.*\)"/\1/' | sed 's/"//g') || true
        fi
    fi

    if [[ -z "$workspace" ]]; then
        log_error "Could not determine workspace path for VM '$name'."
        log_error "Use --workspace or run post-review.sh directly: ./post-review.sh <workspace-path>"
        exit 1
    fi

    "$PROJECT_ROOT/post-review.sh" "$workspace" "${review_args[@]}"
}

# --- Main dispatch ---

main() {
    if [[ $# -eq 0 ]]; then
        usage
        exit 1
    fi

    local command="$1"
    shift

    case "$command" in
        create)           cmd_create "$@" ;;
        run)              cmd_run "$@" ;;
        shell)            cmd_shell "${1:-}" ;;
        stop)             cmd_stop "${1:-}" ;;
        destroy)          cmd_destroy "${1:-}" ;;
        status)           cmd_status "${1:-}" ;;
        firewall-refresh) cmd_firewall_refresh "${1:-}" ;;
        review)           cmd_review "$@" ;;
        -h|--help)        usage; exit 0 ;;
        *)
            log_error "Unknown command: $command"
            usage
            exit 1
            ;;
    esac
}

main "$@"
