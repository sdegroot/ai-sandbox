#!/usr/bin/env bash
# =============================================================================
# post-review.sh — Host-side review of Claude's work after a sandbox session
#
# Shows what Claude did (commits, diff) and optionally pushes or creates a PR,
# all using host credentials (never sandbox credentials).
#
# Usage:
#   ./post-review.sh <workspace-path> [options]
#
# Options:
#   --diff                Show full diff of all changes
#   --stat                Show diffstat summary
#   --log                 Show commit log (default: last 20 commits)
#   --log-count <n>       Number of commits to show
#   --push                Push to remote after review
#   --create-pr           Create a PR via gh CLI
#   --pr-title <title>    PR title (required with --create-pr)
#   --pr-base <branch>    PR base branch (default: main)
#   -h, --help            Show this help
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Helpers ---

log_info()  { echo "[review] $*"; }
log_warn()  { echo "[review] WARN: $*" >&2; }
log_error() { echo "[review] ERROR: $*" >&2; }

# Colors (if terminal supports them)
if [[ -t 1 ]] && command -v tput &>/dev/null; then
    BOLD=$(tput bold)
    DIM=$(tput dim)
    RESET=$(tput sgr0)
    GREEN=$(tput setaf 2)
    YELLOW=$(tput setaf 3)
    CYAN=$(tput setaf 6)
else
    BOLD="" DIM="" RESET="" GREEN="" YELLOW="" CYAN=""
fi

usage() {
    cat <<'EOF'
Usage: post-review.sh <workspace-path> [options]

Review Claude's work after a sandbox session. Shows commits, diffs, and
optionally pushes or creates PRs using host credentials.

Options:
  --diff                Show full diff of all changes since branch diverged
  --stat                Show diffstat summary
  --log                 Show commit log (default: last 20)
  --log-count <n>       Number of commits to show
  --since <ref>         Compare against this ref (default: auto-detect merge-base with main)
  --push                Push current branch to remote
  --create-pr           Create a pull request via gh CLI
  --pr-title <title>    PR title (with --create-pr)
  --pr-base <branch>    PR base branch (default: main)
  -h, --help            Show this help

Examples:
  # Show what Claude did
  ./post-review.sh ~/scm/my-project --log --stat

  # Full review then push
  ./post-review.sh ~/scm/my-project --log --diff --push

  # Create a PR
  ./post-review.sh ~/scm/my-project --create-pr --pr-title "Add feature X"
EOF
}

# Detect the default branch (main or master)
detect_default_branch() {
    local workspace="$1"
    cd "$workspace"

    for branch in main master; do
        if git rev-parse --verify "$branch" &>/dev/null; then
            echo "$branch"
            return
        fi
    done

    # Fallback: use the remote HEAD
    local remote_head
    remote_head=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/origin/||') || true
    if [[ -n "$remote_head" ]]; then
        echo "$remote_head"
        return
    fi

    echo "main"
}

# Find the merge base (where the current branch diverged from default)
find_merge_base() {
    local workspace="$1"
    local base_branch="$2"
    cd "$workspace"

    git merge-base HEAD "$base_branch" 2>/dev/null || git rev-parse HEAD
}

show_log() {
    local workspace="$1"
    local count="$2"
    local since="$3"
    cd "$workspace"

    echo ""
    echo "${BOLD}${CYAN}=== Commit Log ===${RESET}"
    echo ""

    if [[ -n "$since" ]]; then
        git log --oneline --no-decorate "$since..HEAD" | head -n "$count"
    else
        git log --oneline --no-decorate -n "$count"
    fi

    local total
    if [[ -n "$since" ]]; then
        total=$(git rev-list --count "$since..HEAD" 2>/dev/null || echo "?")
    else
        total=$(git rev-list --count HEAD 2>/dev/null || echo "?")
    fi
    echo ""
    echo "${DIM}($total commits since base)${RESET}"
}

show_stat() {
    local workspace="$1"
    local since="$2"
    cd "$workspace"

    echo ""
    echo "${BOLD}${CYAN}=== Diff Summary ===${RESET}"
    echo ""

    if [[ -n "$since" ]]; then
        git diff --stat "$since..HEAD"
    else
        git diff --stat HEAD~1..HEAD 2>/dev/null || git diff --stat
    fi
}

show_diff() {
    local workspace="$1"
    local since="$2"
    cd "$workspace"

    echo ""
    echo "${BOLD}${CYAN}=== Full Diff ===${RESET}"
    echo ""

    if [[ -n "$since" ]]; then
        git diff "$since..HEAD"
    else
        git diff HEAD~1..HEAD 2>/dev/null || git diff
    fi
}

do_push() {
    local workspace="$1"
    cd "$workspace"

    local branch
    branch=$(git rev-parse --abbrev-ref HEAD)

    echo ""
    echo "${BOLD}${YELLOW}=== Pushing ===${RESET}"
    echo ""

    # Check if remote tracking branch exists
    if git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' &>/dev/null; then
        log_info "Pushing $branch to origin..."
        git push
    else
        log_info "Setting upstream and pushing $branch to origin..."
        git push -u origin "$branch"
    fi

    log_info "Push completed"
}

do_create_pr() {
    local workspace="$1"
    local title="$2"
    local base="$3"
    cd "$workspace"

    if ! command -v gh &>/dev/null; then
        log_error "gh CLI is not installed. Install with: brew install gh"
        exit 1
    fi

    # Ensure we're pushed first
    local branch
    branch=$(git rev-parse --abbrev-ref HEAD)
    if ! git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' &>/dev/null; then
        log_info "Pushing branch before creating PR..."
        git push -u origin "$branch"
    fi

    echo ""
    echo "${BOLD}${GREEN}=== Creating Pull Request ===${RESET}"
    echo ""

    local pr_args=("gh" "pr" "create" "--title" "$title" "--base" "$base")

    # Generate PR body from commit log
    local body
    local merge_base
    merge_base=$(find_merge_base "$workspace" "$base")
    body=$(git log --format="- %s" "$merge_base..HEAD" 2>/dev/null || echo "- Changes from Claude Code session")

    "${pr_args[@]}" --body "$body"
}

show_overview() {
    local workspace="$1"
    local since="$2"
    cd "$workspace"

    local branch
    branch=$(git rev-parse --abbrev-ref HEAD)
    local commit_count="?"
    if [[ -n "$since" ]]; then
        commit_count=$(git rev-list --count "$since..HEAD" 2>/dev/null || echo "?")
    fi

    echo "${BOLD}${CYAN}=== Post-Session Review ===${RESET}"
    echo ""
    echo "  Workspace: $workspace"
    echo "  Branch:    $branch"
    if [[ -n "$since" ]]; then
        echo "  Base:      $(git log --oneline -1 "$since" 2>/dev/null || echo "$since")"
        echo "  Commits:   $commit_count"
    fi

    # Show file change summary
    if [[ -n "$since" ]]; then
        local files_changed insertions deletions
        local stat_line
        stat_line=$(git diff --shortstat "$since..HEAD" 2>/dev/null || echo "")
        if [[ -n "$stat_line" ]]; then
            echo "  Changes:   $stat_line"
        fi
    fi

    # Check for uncommitted changes
    if ! git diff-index --quiet HEAD -- 2>/dev/null; then
        echo ""
        echo "  ${YELLOW}WARNING: There are uncommitted changes in the workspace${RESET}"
    fi
}

# --- Main ---

main() {
    local workspace=""
    local do_log=false
    local do_stat=false
    local do_diff=false
    local do_push=false
    local do_create_pr=false
    local log_count=20
    local since_ref=""
    local pr_title=""
    local pr_base=""
    local any_action=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --diff)        do_diff=true; any_action=true; shift ;;
            --stat)        do_stat=true; any_action=true; shift ;;
            --log)         do_log=true; any_action=true; shift ;;
            --log-count)   log_count="$2"; shift 2 ;;
            --since)       since_ref="$2"; shift 2 ;;
            --push)        do_push=true; any_action=true; shift ;;
            --create-pr)   do_create_pr=true; any_action=true; shift ;;
            --pr-title)    pr_title="$2"; shift 2 ;;
            --pr-base)     pr_base="$2"; shift 2 ;;
            -h|--help)     usage; exit 0 ;;
            -*)            log_error "Unknown option: $1"; usage; exit 1 ;;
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

    if [[ ! -d "$workspace/.git" ]]; then
        log_error "Not a git repository: $workspace"
        exit 1
    fi

    # Determine base ref
    if [[ -z "$pr_base" ]]; then
        pr_base=$(detect_default_branch "$workspace")
    fi

    if [[ -z "$since_ref" ]]; then
        since_ref=$(find_merge_base "$workspace" "$pr_base")
    fi

    # Default: show overview + log + stat if no specific actions requested
    if ! $any_action; then
        do_log=true
        do_stat=true
    fi

    # Always show overview
    show_overview "$workspace" "$since_ref"

    # Show requested views
    if $do_log; then
        show_log "$workspace" "$log_count" "$since_ref"
    fi

    if $do_stat; then
        show_stat "$workspace" "$since_ref"
    fi

    if $do_diff; then
        show_diff "$workspace" "$since_ref"
    fi

    # Actions
    if $do_push; then
        do_push "$workspace"
    fi

    if $do_create_pr; then
        if [[ -z "$pr_title" ]]; then
            log_error "--pr-title is required with --create-pr"
            exit 1
        fi
        do_create_pr "$workspace" "$pr_title" "$pr_base"
    fi

    echo ""
}

main "$@"
