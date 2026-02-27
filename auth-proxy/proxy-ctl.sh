#!/usr/bin/env bash
# =============================================================================
# proxy-ctl.sh — Start/stop/status for the auth proxy daemon
#
# Usage:
#   ./proxy-ctl.sh start [--port 8787] [--config ~/.safe-ai/credentials.conf]
#   ./proxy-ctl.sh stop
#   ./proxy-ctl.sh status
#   ./proxy-ctl.sh restart [--port 8787] [--config ~/.safe-ai/credentials.conf]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Load config
# shellcheck source=../config/default.conf
source "$PROJECT_ROOT/config/default.conf"

PID_FILE="$HOME/.safe-ai/proxy.pid"
LOG_FILE="$HOME/.safe-ai/proxy.log"

log_info()  { echo "[proxy-ctl] $*"; }
log_error() { echo "[proxy-ctl] ERROR: $*" >&2; }

usage() {
    cat <<'EOF'
Usage: proxy-ctl.sh <command> [options]

Commands:
  start     Start the auth proxy in the background
  stop      Stop the auth proxy
  status    Show whether the proxy is running
  restart   Stop and start the proxy
  logs      Show proxy logs (tail -f)

Start options:
  --port <port>       Port to listen on (default: from config, usually 8787)
  --config <path>     Path to credentials.conf (default: ~/.safe-ai/credentials.conf)

Examples:
  ./proxy-ctl.sh start
  ./proxy-ctl.sh status
  ./proxy-ctl.sh stop
  ./proxy-ctl.sh logs
EOF
}

get_pid() {
    if [[ -f "$PID_FILE" ]]; then
        local pid
        pid=$(cat "$PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            echo "$pid"
            return 0
        fi
        # Stale PID file
        rm -f "$PID_FILE"
    fi
    return 1
}

cmd_start() {
    local port="${AUTH_PROXY_PORT:-8787}"
    local config="${AUTH_PROXY_CREDENTIALS:-$HOME/.safe-ai/credentials.conf}"

    # Parse extra args
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --port)   port="$2"; shift 2 ;;
            --config) config="$2"; shift 2 ;;
            *)        shift ;;
        esac
    done

    # Check if already running
    if pid=$(get_pid); then
        log_info "Proxy is already running (PID: $pid)"
        return 0
    fi

    # Check Node.js
    if ! command -v node &>/dev/null; then
        log_error "Node.js is required but not found"
        exit 1
    fi

    # Ensure log directory exists
    mkdir -p "$(dirname "$LOG_FILE")"

    log_info "Starting auth proxy on port $port..."
    log_info "  Config: $config"
    log_info "  Log:    $LOG_FILE"

    # Start proxy in background
    nohup node "$SCRIPT_DIR/proxy.js" \
        --port "$port" \
        --config "$config" \
        >> "$LOG_FILE" 2>&1 &

    local new_pid=$!

    # Wait briefly and verify it started
    sleep 1
    if kill -0 "$new_pid" 2>/dev/null; then
        log_info "Proxy started (PID: $new_pid)"
    else
        log_error "Proxy failed to start. Check logs: $LOG_FILE"
        exit 1
    fi
}

cmd_stop() {
    local pid
    if ! pid=$(get_pid); then
        log_info "Proxy is not running"
        return 0
    fi

    log_info "Stopping proxy (PID: $pid)..."
    kill "$pid"

    # Wait for clean shutdown (up to 5s)
    local i=0
    while kill -0 "$pid" 2>/dev/null && [[ $i -lt 50 ]]; do
        sleep 0.1
        ((i++))
    done

    if kill -0 "$pid" 2>/dev/null; then
        log_info "Force killing proxy..."
        kill -9 "$pid" 2>/dev/null || true
    fi

    rm -f "$PID_FILE"
    log_info "Proxy stopped"
}

cmd_status() {
    local pid
    if pid=$(get_pid); then
        log_info "Proxy is running (PID: $pid)"

        # Show port if we can find it
        if command -v lsof &>/dev/null; then
            local port
            port=$(lsof -p "$pid" -iTCP -sTCP:LISTEN -P -n 2>/dev/null | awk 'NR>1 {print $9}' | head -1)
            if [[ -n "$port" ]]; then
                log_info "  Listening: $port"
            fi
        fi
    else
        log_info "Proxy is not running"
        return 1
    fi
}

cmd_logs() {
    if [[ ! -f "$LOG_FILE" ]]; then
        log_info "No log file found: $LOG_FILE"
        return 0
    fi

    tail -f "$LOG_FILE"
}

# --- Main ---

main() {
    if [[ $# -eq 0 ]]; then
        usage
        exit 1
    fi

    local command="$1"
    shift

    case "$command" in
        start)   cmd_start "$@" ;;
        stop)    cmd_stop ;;
        status)  cmd_status ;;
        restart) cmd_stop; cmd_start "$@" ;;
        logs)    cmd_logs ;;
        -h|--help) usage; exit 0 ;;
        *)
            log_error "Unknown command: $command"
            usage
            exit 1
            ;;
    esac
}

main "$@"
