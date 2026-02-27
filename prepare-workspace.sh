#!/usr/bin/env bash
# =============================================================================
# prepare-workspace.sh — Host-side workspace preparation for sandbox sessions
#
# Prepares a project workspace BEFORE sandbox creation by running package
# installs and dependency fetches using host credentials. This ensures
# dependencies are resolved without needing credentials inside the sandbox.
#
# Usage:
#   ./prepare-workspace.sh <workspace-path> [options]
#
# Options:
#   --skip-pull           Skip git pull
#   --skip-install        Skip dependency installation
#   --force               Force reinstall even if lockfiles haven't changed
#   -h, --help            Show this help
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Helpers ---

log_info()  { echo "[prepare] $*"; }
log_warn()  { echo "[prepare] WARN: $*" >&2; }
log_error() { echo "[prepare] ERROR: $*" >&2; }

usage() {
    cat <<'EOF'
Usage: prepare-workspace.sh <workspace-path> [options]

Prepares a project workspace for sandbox use by running dependency installs
using host credentials. Run this BEFORE creating a sandbox.

Options:
  --skip-pull           Skip git pull (useful for local-only branches)
  --skip-install        Skip dependency installation
  --force               Force reinstall even if lockfiles haven't changed
  -h, --help            Show this help

Detected package managers:
  - npm/yarn/pnpm    (from package-lock.json, yarn.lock, pnpm-lock.yaml)
  - pip/poetry/uv    (from requirements.txt, Pipfile, pyproject.toml)
  - Go modules       (from go.mod)
  - Cargo            (from Cargo.toml)
  - Maven/Gradle     (from pom.xml, build.gradle)

Examples:
  # Prepare a project (auto-detects everything)
  ./prepare-workspace.sh ~/scm/my-project

  # Prepare without pulling (local branch)
  ./prepare-workspace.sh ~/scm/my-project --skip-pull
EOF
}

# --- Detection & Install ---

detect_and_install() {
    local workspace="$1"
    local force="$2"
    local installed=0

    cd "$workspace"

    # --- Node.js ---
    if [[ -f "package-lock.json" ]]; then
        log_info "Detected: npm (package-lock.json)"
        if $force || needs_install "node_modules" "package-lock.json"; then
            npm ci
            ((installed++))
        else
            log_info "  node_modules up-to-date, skipping (use --force to reinstall)"
        fi
    elif [[ -f "yarn.lock" ]]; then
        log_info "Detected: yarn (yarn.lock)"
        if $force || needs_install "node_modules" "yarn.lock"; then
            yarn install --frozen-lockfile
            ((installed++))
        else
            log_info "  node_modules up-to-date, skipping"
        fi
    elif [[ -f "pnpm-lock.yaml" ]]; then
        log_info "Detected: pnpm (pnpm-lock.yaml)"
        if $force || needs_install "node_modules" "pnpm-lock.yaml"; then
            pnpm install --frozen-lockfile
            ((installed++))
        else
            log_info "  node_modules up-to-date, skipping"
        fi
    elif [[ -f "package.json" ]]; then
        log_info "Detected: npm (package.json, no lockfile)"
        log_warn "No lockfile found — running npm install (consider committing a lockfile)"
        npm install
        ((installed++))
    fi

    # --- Python ---
    if [[ -f "requirements.txt" ]]; then
        log_info "Detected: pip (requirements.txt)"
        if command -v pip &>/dev/null; then
            pip install -r requirements.txt
            ((installed++))
        else
            log_warn "pip not found on host, skipping"
        fi
    fi

    if [[ -f "Pipfile.lock" ]]; then
        log_info "Detected: pipenv (Pipfile.lock)"
        if command -v pipenv &>/dev/null; then
            pipenv install
            ((installed++))
        else
            log_warn "pipenv not found on host, skipping"
        fi
    elif [[ -f "Pipfile" ]]; then
        log_info "Detected: pipenv (Pipfile, no lockfile)"
        if command -v pipenv &>/dev/null; then
            pipenv install
            ((installed++))
        else
            log_warn "pipenv not found on host, skipping"
        fi
    fi

    if [[ -f "pyproject.toml" ]]; then
        if grep -q '\[tool\.poetry\]' pyproject.toml 2>/dev/null; then
            log_info "Detected: poetry (pyproject.toml)"
            if command -v poetry &>/dev/null; then
                poetry install
                ((installed++))
            else
                log_warn "poetry not found on host, skipping"
            fi
        elif grep -q '\[project\]' pyproject.toml 2>/dev/null; then
            if command -v uv &>/dev/null; then
                log_info "Detected: uv (pyproject.toml)"
                uv sync
                ((installed++))
            elif command -v pip &>/dev/null; then
                log_info "Detected: pip (pyproject.toml)"
                pip install -e .
                ((installed++))
            fi
        fi
    fi

    # --- Go ---
    if [[ -f "go.mod" ]]; then
        log_info "Detected: Go modules (go.mod)"
        if command -v go &>/dev/null; then
            go mod download
            ((installed++))
        else
            log_warn "go not found on host, skipping"
        fi
    fi

    # --- Rust ---
    if [[ -f "Cargo.toml" ]]; then
        log_info "Detected: Cargo (Cargo.toml)"
        if command -v cargo &>/dev/null; then
            cargo fetch
            ((installed++))
        else
            log_warn "cargo not found on host, skipping"
        fi
    fi

    # --- Java/Kotlin ---
    if [[ -f "pom.xml" ]]; then
        log_info "Detected: Maven (pom.xml)"
        if command -v mvn &>/dev/null; then
            mvn dependency:resolve -q
            ((installed++))
        else
            log_warn "mvn not found on host, skipping"
        fi
    fi

    if [[ -f "build.gradle" ]] || [[ -f "build.gradle.kts" ]]; then
        log_info "Detected: Gradle (build.gradle)"
        if [[ -x "./gradlew" ]]; then
            ./gradlew dependencies --quiet 2>/dev/null || true
            ((installed++))
        elif command -v gradle &>/dev/null; then
            gradle dependencies --quiet 2>/dev/null || true
            ((installed++))
        else
            log_warn "gradle/gradlew not found on host, skipping"
        fi
    fi

    if [[ $installed -eq 0 ]]; then
        log_info "No package managers detected or all dependencies up-to-date"
    else
        log_info "Installed dependencies for $installed package manager(s)"
    fi
}

# Check if install is needed by comparing lockfile modification time to install dir
needs_install() {
    local install_dir="$1"
    local lockfile="$2"

    # If install dir doesn't exist, definitely need to install
    [[ ! -d "$install_dir" ]] && return 0

    # If lockfile is newer than install dir, need to install
    [[ "$lockfile" -nt "$install_dir" ]] && return 0

    # Otherwise, skip
    return 1
}

git_pull() {
    local workspace="$1"
    cd "$workspace"

    if [[ ! -d ".git" ]]; then
        log_info "Not a git repository, skipping pull"
        return 0
    fi

    # Check if we're on a branch that tracks a remote
    local upstream
    upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || true

    if [[ -z "$upstream" ]]; then
        log_info "No upstream branch configured, skipping pull"
        return 0
    fi

    # Check for uncommitted changes
    if ! git diff-index --quiet HEAD -- 2>/dev/null; then
        log_warn "Uncommitted changes detected — pulling with rebase"
        git pull --rebase --autostash
    else
        git pull --ff-only || {
            log_warn "Fast-forward pull failed — trying rebase"
            git pull --rebase
        }
    fi

    log_info "Git pull completed"
}

# --- Main ---

main() {
    local workspace=""
    local skip_pull=false
    local skip_install=false
    local force=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --skip-pull)     skip_pull=true; shift ;;
            --skip-install)  skip_install=true; shift ;;
            --force)         force=true; shift ;;
            -h|--help)       usage; exit 0 ;;
            -*)              log_error "Unknown option: $1"; usage; exit 1 ;;
            *)
                if [[ -z "$workspace" ]]; then
                    workspace="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done

    if [[ -z "$workspace" ]]; then
        log_error "Workspace path is required"
        usage
        exit 1
    fi

    # Resolve path
    if [[ "$workspace" = ~* ]]; then
        workspace=$(eval echo "$workspace")
    elif [[ "$workspace" != /* ]]; then
        workspace="$PWD/$workspace"
    fi

    if [[ ! -d "$workspace" ]]; then
        log_error "Workspace directory does not exist: $workspace"
        exit 1
    fi

    log_info "Preparing workspace: $workspace"
    log_info ""

    # Step 1: Git pull
    if $skip_pull; then
        log_info "Skipping git pull (--skip-pull)"
    else
        log_info "--- Git pull ---"
        git_pull "$workspace"
    fi

    log_info ""

    # Step 2: Dependency install
    if $skip_install; then
        log_info "Skipping dependency install (--skip-install)"
    else
        log_info "--- Installing dependencies ---"
        detect_and_install "$workspace" "$force"
    fi

    log_info ""
    log_info "Workspace preparation complete"
}

main "$@"
