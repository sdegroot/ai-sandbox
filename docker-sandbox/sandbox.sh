#!/usr/bin/env bash
# =============================================================================
# sandbox.sh — Docker Sandbox lifecycle manager for Claude Code
#
# Creates and manages Docker Desktop Sandboxes (microVM-based) with
# domain-level network filtering for running Claude Code autonomously.
#
# Usage:
#   ./sandbox.sh create <name> --workspace <path> [options]
#   ./sandbox.sh run <name> [-- claude-args...]
#   ./sandbox.sh shell <name>
#   ./sandbox.sh stop <name>
#   ./sandbox.sh destroy <name>
#   ./sandbox.sh status [<name>]
#   ./sandbox.sh network-log [<name>]
#   ./sandbox.sh review <name> [options]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# --- Helpers ---

log_info()  { echo "[docker-sandbox] $*"; }
log_warn()  { echo "[docker-sandbox] WARN: $*" >&2; }
log_error() { echo "[docker-sandbox] ERROR: $*" >&2; }

usage() {
    cat <<'EOF'
Usage: sandbox.sh <command> [options]

Commands:
  create <name>       Create a new sandbox
  run <name>          Start Claude Code inside the sandbox
  shell <name>        Open a bash shell inside the sandbox
  exec <name> <cmd>   Execute a command inside the sandbox
  stop <name>         Stop a running sandbox
  destroy <name>      Remove a sandbox completely
  status [<name>]     Show sandbox status (all or specific)
  network-log         Show network proxy logs
  review <name>       Review Claude's work (commits, diff) and optionally push

Create options:
  --workspace <path>        Host directory to mount (required)
  --config <path>           Per-project config file
  --extra-domains "d1,d2"   Additional allowed domains (comma-separated)
  --template <image>        Custom Docker sandbox template image
  --skip-network            Skip network policy (allow all traffic)
  --prepare                 Run prepare-workspace.sh before creating sandbox
  --skip-prepare            Skip auto-prepare even if AUTO_PREPARE=true
  --auth-proxy              Start host-side auth proxy and configure sandbox to use it

Run options:
  -- <args>                 Arguments passed to Claude Code

Review options:
  --diff                    Show full diff
  --stat                    Show diffstat summary
  --push                    Push after review
  --create-pr               Create a PR via gh CLI
  --pr-title <title>        PR title (with --create-pr)

General options:
  -h, --help                Show this help

Examples:
  # Create a sandbox for a project (with workspace preparation)
  ./sandbox.sh create my-project --workspace ~/scm/my-project --prepare

  # Run Claude in the sandbox
  ./sandbox.sh run my-project

  # Review Claude's work and push
  ./sandbox.sh review my-project --diff --push

  # Run Claude with extra args
  ./sandbox.sh run my-project -- --continue

  # Open a debug shell
  ./sandbox.sh shell my-project

  # Custom domains for a Java project
  ./sandbox.sh create my-java-app \
    --workspace ~/scm/my-java-app \
    --extra-domains "repo.maven.apache.org,plugins.gradle.org"
EOF
}

# Verify Docker is available and sandbox feature works
check_docker() {
    if ! command -v docker &>/dev/null; then
        log_error "Docker is not installed or not in PATH"
        exit 1
    fi
    if ! docker sandbox version &>/dev/null; then
        log_error "Docker sandbox feature is not available. Requires Docker Desktop 4.40+."
        exit 1
    fi
}

# Check that the ANTHROPIC_API_KEY is set
check_api_key() {
    if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
        log_error "ANTHROPIC_API_KEY environment variable is not set"
        log_error "Export it before running: export ANTHROPIC_API_KEY=sk-ant-..."
        exit 1
    fi
}

# Resolve workspace to absolute path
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

# --- Commands ---

cmd_create() {
    local name=""
    local workspace=""
    local config_file=""
    local extra_domains=""
    local template=""
    local skip_network=false
    local prepare=false
    local skip_prepare=false
    local auth_proxy=false

    # Load config for AUTO_PREPARE default
    # shellcheck source=../config/default.conf
    source "$PROJECT_ROOT/config/default.conf"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --workspace)      workspace="$2"; shift 2 ;;
            --config)         config_file="$2"; shift 2 ;;
            --extra-domains)  extra_domains="$2"; shift 2 ;;
            --template)       template="$2"; shift 2 ;;
            --skip-network)   skip_network=true; shift ;;
            --prepare)        prepare=true; shift ;;
            --skip-prepare)   skip_prepare=true; shift ;;
            --auth-proxy)     auth_proxy=true; shift ;;
            -h|--help)        usage; exit 0 ;;
            -*)               log_error "Unknown option: $1"; usage; exit 1 ;;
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

    if [[ -z "$workspace" ]]; then
        log_error "--workspace is required"
        log_error "Specify the host directory to mount, e.g.: --workspace ~/scm/my-project"
        exit 1
    fi

    workspace="$(resolve_path "$workspace")"
    if [[ ! -d "$workspace" ]]; then
        log_error "Workspace directory does not exist: $workspace"
        exit 1
    fi

    # Workspace preparation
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

    check_docker

    log_info "Creating sandbox '$name'..."
    log_info "  Workspace: $workspace"

    # Build create command
    local create_args=("docker" "sandbox" "create")
    if [[ -n "$template" ]]; then
        create_args+=("--template" "$template")
    fi
    create_args+=("--name" "$name" "claude" "$workspace")

    "${create_args[@]}"

    log_info "Sandbox '$name' created"

    # Apply network policy
    if $skip_network; then
        log_warn "Skipping network policy — all traffic is allowed"
    else
        log_info "Applying network policy..."
        local policy_args=("$SCRIPT_DIR/network-policy.sh" "$name")
        if [[ -n "$extra_domains" ]]; then
            policy_args+=("--extra-domains" "$extra_domains")
        fi
        if [[ -n "$config_file" ]]; then
            policy_args+=("--config" "$config_file")
        fi
        "${policy_args[@]}"
    fi

    # Configure auth proxy if requested
    if $auth_proxy; then
        log_info "Configuring auth proxy..."
        local proxy_port="${AUTH_PROXY_PORT:-8787}"
        local proxy_host="host.docker.internal:$proxy_port"

        # Start the proxy if not already running
        "$PROJECT_ROOT/auth-proxy/proxy-ctl.sh" start --port "$proxy_port"

        # Configure git insteadOf inside the sandbox to route through proxy
        docker sandbox exec "$name" git config --global \
            url."http://$proxy_host/github/".insteadOf "https://github.com/"

        # Configure npm to use proxy registry
        docker sandbox exec "$name" npm config set \
            registry "http://$proxy_host/npm/"

        # Configure pip to use proxy index (if pypi credentials are configured)
        docker sandbox exec "$name" bash -c \
            "mkdir -p ~/.config/pip && cat > ~/.config/pip/pip.conf <<PIPEOF
[global]
index-url = http://$proxy_host/pypi/simple/
trusted-host = $proxy_host
PIPEOF"

        log_info "  Auth proxy configured (host: $proxy_host)"
        log_info "  git: https://github.com/ → http://$proxy_host/github/"
        log_info "  npm: registry → http://$proxy_host/npm/"
        log_info "  pip: index → http://$proxy_host/pypi/simple/"
    fi

    log_info ""
    log_info "Sandbox '$name' is ready. Run it with:"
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

    check_docker
    check_api_key

    log_info "Starting Claude Code in sandbox '$name'..."
    log_info "  Mode: --dangerously-skip-permissions (full autonomy)"
    log_info ""

    # Run Claude inside the sandbox with full autonomy
    local run_args=("docker" "sandbox" "run" "$name")
    run_args+=("--" "--dangerously-skip-permissions")
    run_args+=("${claude_args[@]}")

    "${run_args[@]}"
}

cmd_shell() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_docker
    log_info "Opening shell in sandbox '$name'..."

    docker sandbox exec -it "$name" bash
}

cmd_exec() {
    local name="$1"
    shift
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi
    if [[ $# -eq 0 ]]; then
        log_error "Command is required"
        exit 1
    fi

    check_docker
    docker sandbox exec "$name" "$@"
}

cmd_stop() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_docker
    log_info "Stopping sandbox '$name'..."
    docker sandbox stop "$name"
    log_info "Sandbox '$name' stopped"
}

cmd_destroy() {
    local name="$1"
    if [[ -z "$name" ]]; then
        log_error "Sandbox name is required"
        exit 1
    fi

    check_docker
    log_info "Removing sandbox '$name'..."
    docker sandbox rm "$name"
    log_info "Sandbox '$name' removed"
}

cmd_status() {
    check_docker
    if [[ -n "${1:-}" ]]; then
        docker sandbox ls 2>&1 | head -1
        docker sandbox ls 2>&1 | grep -i "$1" || log_info "No sandbox found matching '$1'"
    else
        docker sandbox ls
    fi
}

cmd_network_log() {
    check_docker
    local args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json)  args+=("--json"); shift ;;
            --limit) args+=("--limit" "$2"); shift 2 ;;
            *)       shift ;;
        esac
    done
    docker sandbox network log "${args[@]}"
}

cmd_review() {
    local name=""
    local review_args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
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

    # Resolve workspace from sandbox inspect (Docker sandbox stores the workspace path)
    # For now, we try to extract it from the sandbox metadata
    # Fallback: user must have passed the workspace path when creating
    check_docker

    # Docker sandbox inspect to find the workspace path
    local workspace=""
    workspace=$(docker sandbox inspect "$name" 2>/dev/null | grep -o '"Source":"[^"]*"' | head -1 | cut -d'"' -f4) || true

    if [[ -z "$workspace" ]]; then
        log_error "Could not determine workspace path for sandbox '$name'."
        log_error "Use post-review.sh directly: ./post-review.sh <workspace-path>"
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
        create)      cmd_create "$@" ;;
        run)         cmd_run "$@" ;;
        shell)       cmd_shell "${1:-}" ;;
        exec)        cmd_exec "$@" ;;
        stop)        cmd_stop "${1:-}" ;;
        destroy)     cmd_destroy "${1:-}" ;;
        status)      cmd_status "${1:-}" ;;
        network-log) cmd_network_log "$@" ;;
        review)      cmd_review "$@" ;;
        -h|--help)   usage; exit 0 ;;
        *)
            log_error "Unknown command: $command"
            usage
            exit 1
            ;;
    esac
}

main "$@"
