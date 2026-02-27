# Safe AI — Sandboxed Claude Code on macOS

Run Claude Code with `--dangerously-skip-permissions` (full autonomy) inside a secure sandbox that provides:

- **Dedicated filesystem** with selective host directory sharing
- **Restricted network egress** — whitelist-only domain filtering
- **No host kernel access** — actual VM-level isolation
- **Docker support** — run containers and build commands inside the sandbox

## Two-Track System

### Track A: Docker Desktop Sandboxes (Primary)

Uses Docker Desktop's built-in sandbox feature which runs each agent in a **microVM** (Apple Virtualization.framework). Despite the Docker CLI wrapper, this is actual VM-level isolation.

**Advantages:** Zero new software to install, domain-level HTTPS proxy for network filtering (no IP-rotation headaches), private Docker daemon per sandbox, one-command launch (~5-10s startup).

### Track B: Lima VM (Secondary)

Full Linux VM via Apple Virtualization.framework (VZ backend). Network restriction via iptables/ipset inside the guest.

**Advantages:** Stronger customizability, no proprietary dependency, full SSH access, open source (Apache 2.0). Requires Lima installation (`brew install lima`) and more maintenance.

## Quick Start — Docker Sandbox (Track A)

```bash
# 1. Set your API key
export ANTHROPIC_API_KEY="sk-ant-..."

# 2. Create a sandbox for your project (with dependency preparation)
./docker-sandbox/sandbox.sh create my-project --workspace ~/scm/my-project --prepare

# 3. Run Claude with full autonomy
./docker-sandbox/sandbox.sh run my-project

# 4. Review Claude's work (commits, diff summary)
./docker-sandbox/sandbox.sh review my-project

# 5. When done, stop and clean up
./docker-sandbox/sandbox.sh stop my-project
./docker-sandbox/sandbox.sh destroy my-project
```

## Quick Start — Lima VM (Track B)

```bash
# 0. Install Lima (one-time)
brew install lima

# 1. Set your API key
export ANTHROPIC_API_KEY="sk-ant-..."

# 2. Create a VM sandbox (with dependency preparation)
./lima/sandbox.sh create my-project --workspace ~/scm/my-project --prepare

# 3. Run Claude inside the VM
./lima/sandbox.sh run my-project

# 4. Review Claude's work
./lima/sandbox.sh review my-project

# 5. Stop and clean up
./lima/sandbox.sh stop my-project
./lima/sandbox.sh destroy my-project
```

## Credential Handling

Claude Code in the sandbox has **no access to host credentials** — no tokens in env vars, no SSH keys, no `.npmrc` auth. Two mechanisms handle authenticated operations:

### Workspace Preparation (Default)

Before sandbox creation, `prepare-workspace.sh` runs dependency installs using **host credentials**. This handles the common case where dependencies need authentication at install time but not during development.

```bash
# Explicit preparation
./docker-sandbox/sandbox.sh create my-project --workspace ~/scm/my-project --prepare

# Or set AUTO_PREPARE=true in config/default.conf (default)
./docker-sandbox/sandbox.sh create my-project --workspace ~/scm/my-project
```

The script auto-detects package managers: npm/yarn/pnpm, pip/poetry/uv, Go modules, Cargo, Maven, Gradle.

### Auth Proxy (Opt-in)

For projects that need private repository access **during** the session (e.g., `git clone` of private repos), enable the host-side reverse auth proxy:

```bash
# 1. Configure credentials (one-time)
cp auth-proxy/credentials.conf.example ~/.safe-ai/credentials.conf
# Edit with your tokens (fine-grained, read-only, scoped to specific repos)

# 2. Create sandbox with proxy
./docker-sandbox/sandbox.sh create my-project --workspace ~/scm/my-project --auth-proxy
```

The proxy intercepts requests from the sandbox and injects auth headers:

```
Sandbox                          Host Proxy              Internet
───────                          ──────────              ────────
git clone https://github.com/org/repo
  ↓ (rewritten by insteadOf)
GET http://HOST:8787/github/org/repo    → adds auth header
                                        → GET https://github.com/org/repo ──→
```

**Read-only enforcement** — the proxy blocks write operations by default:
- `git push` (git-receive-pack) is blocked
- `npm publish` (PUT) is blocked
- `pip upload` (POST) is blocked

Manage the proxy independently:
```bash
./auth-proxy/proxy-ctl.sh start    # Start proxy daemon
./auth-proxy/proxy-ctl.sh status   # Check if running
./auth-proxy/proxy-ctl.sh logs     # Tail proxy log
./auth-proxy/proxy-ctl.sh stop     # Stop proxy
```

### Post-Session Review

After Claude finishes, review the work and push using **host credentials**:

```bash
# Show commits and diff summary
./post-review.sh ~/scm/my-project --log --stat

# Full diff review then push
./post-review.sh ~/scm/my-project --log --diff --push

# Or via the sandbox command
./docker-sandbox/sandbox.sh review my-project --diff --push

# Create a PR
./post-review.sh ~/scm/my-project --create-pr --pr-title "Add feature X"
```

## Configuration

### Network Allowlist

Edit `config/allowed-domains.conf` to control which domains are accessible from inside the sandbox. One domain per line, supports wildcards (`*.github.com`). Comes pre-configured with:

- Claude API (`api.anthropic.com`, `statsig.anthropic.com`, `sentry.io`)
- npm (`registry.npmjs.org`, `*.npmjs.org`)
- PyPI (`pypi.org`, `files.pythonhosted.org`)
- GitHub (`github.com`, `*.github.com`, `*.githubusercontent.com`)
- Docker Hub (`registry-1.docker.io`, `auth.docker.io`, etc.)

### Resource Limits

Edit `config/default.conf` to change CPU, memory, and disk defaults:

```bash
CPUS=6
MEMORY="12GiB"
DISK="60GiB"
```

### Per-Project Configuration

Create a project-specific config file (see `config/example-project.conf`):

```bash
# config/my-java-app.conf
CPUS=4
MEMORY="8GiB"
EXTRA_DOMAINS="repo.maven.apache.org plugins.gradle.org"
```

Use it with `--config`:

```bash
./docker-sandbox/sandbox.sh create my-java-app \
  --workspace ~/scm/my-java-app \
  --config config/my-java-app.conf
```

Or pass extra domains inline:

```bash
./docker-sandbox/sandbox.sh create my-java-app \
  --workspace ~/scm/my-java-app \
  --extra-domains "repo.maven.apache.org,plugins.gradle.org"
```

## Testing

Run inside a sandbox to verify the environment:

```bash
# Test network policy (allowed vs blocked domains)
./docker-sandbox/sandbox.sh exec my-project bash /path/to/test/test-network-policy.sh

# Test sandbox environment (Docker, Node, Claude, git, filesystem)
./docker-sandbox/sandbox.sh exec my-project bash /path/to/test/test-sandbox.sh

# Test credential isolation (verify no tokens leaked into sandbox)
./docker-sandbox/sandbox.sh exec my-project bash /path/to/test/test-credential-isolation.sh
```

Run on the host to verify the auth proxy:

```bash
# Start the proxy first
./auth-proxy/proxy-ctl.sh start

# Run proxy tests (verifies routing, auth injection, write blocking)
./test/test-auth-proxy.sh
```

## Command Reference

### Docker Sandbox (`docker-sandbox/sandbox.sh`)

| Command | Description |
|---------|-------------|
| `create <name> --workspace <path>` | Create a new sandbox with host directory |
| `create ... --prepare` | Run dependency install before creation |
| `create ... --auth-proxy` | Enable host-side auth proxy for private repos |
| `run <name> [-- args]` | Start Claude Code in the sandbox |
| `shell <name>` | Open a bash shell for debugging |
| `exec <name> <cmd>` | Execute a command inside the sandbox |
| `stop <name>` | Stop a running sandbox |
| `destroy <name>` | Remove a sandbox completely |
| `status [<name>]` | Show sandbox status |
| `review <name> [--diff] [--push]` | Review Claude's commits and optionally push |
| `network-log` | Show network proxy logs |

### Lima VM (`lima/sandbox.sh`)

| Command | Description |
|---------|-------------|
| `create <name> --workspace <path>` | Create a new VM with host directory |
| `create ... --prepare` | Run dependency install before creation |
| `create ... --auth-proxy` | Enable host-side auth proxy for private repos |
| `create <name> --mount <h>:<g>:<rw\|ro>` | Create with explicit mount mapping |
| `run <name> [-- args]` | Start Claude Code in the VM |
| `shell <name>` | Open an SSH shell into the VM |
| `stop <name>` | Stop the VM |
| `destroy <name>` | Delete the VM completely |
| `status [<name>]` | Show VM status |
| `review <name> [--diff] [--push]` | Review Claude's commits and optionally push |
| `firewall-refresh <name>` | Re-resolve DNS and update iptables |

### Auth Proxy (`auth-proxy/proxy-ctl.sh`)

| Command | Description |
|---------|-------------|
| `start [--port N] [--config path]` | Start the proxy daemon |
| `stop` | Stop the proxy |
| `status` | Show if proxy is running |
| `restart` | Stop and start the proxy |
| `logs` | Tail proxy log output |

## Architecture

```
safe-ai/
├── config/
│   ├── allowed-domains.conf    # Domain allowlist (shared by both tracks)
│   ├── default.conf            # Default resource limits + auth proxy config
│   └── example-project.conf    # Example per-project override
├── docker-sandbox/
│   ├── sandbox.sh              # Docker sandbox lifecycle manager
│   └── network-policy.sh       # Domain-level network filtering
├── lima/
│   ├── sandbox.sh              # Lima VM lifecycle manager
│   ├── claude-sandbox.yaml.tpl # VM definition template
│   └── firewall.sh             # iptables-based firewall
├── auth-proxy/
│   ├── proxy.js                # Reverse auth proxy (injects credentials)
│   ├── proxy-ctl.sh            # Proxy daemon management (start/stop/status)
│   └── credentials.conf.example # Example credential configuration
├── prepare-workspace.sh        # Pre-session dependency install (host-side)
├── post-review.sh              # Post-session review & push (host-side)
└── test/
    ├── test-network-policy.sh  # Network filtering verification
    ├── test-sandbox.sh         # Environment verification
    ├── test-credential-isolation.sh # Credential leak detection (runs in sandbox)
    └── test-auth-proxy.sh      # Proxy behavior verification (runs on host)
```

## Trade-offs

| Concern | Docker Sandbox (Track A) | Lima VM (Track B) |
|---------|--------------------------|-------------------|
| Isolation | microVM (Virtualization.framework) | Full VM (Virtualization.framework) |
| Network filtering | Domain-level HTTPS proxy (robust) | iptables/ipset with resolved IPs (can go stale) |
| Docker inside | Private daemon, automatic | Installed via provisioning |
| Startup | ~5-10s | ~15-30s |
| Transparency | Proprietary microVM internals | Full Linux, SSH access |
| Maintenance | Docker Inc. maintains | You maintain firewall scripts |

## Prerequisites

- **macOS** with Apple Silicon or Intel
- **Docker Desktop 4.40+** (for Track A) — [already installed check: `docker sandbox version`]
- **Lima** (for Track B) — install with `brew install lima`
- **Anthropic API key** — set `ANTHROPIC_API_KEY` env var
