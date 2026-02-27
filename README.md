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

# 2. Create a sandbox for your project
./docker-sandbox/sandbox.sh create my-project --workspace ~/scm/my-project

# 3. Run Claude with full autonomy
./docker-sandbox/sandbox.sh run my-project

# 4. (Optional) Open a debug shell
./docker-sandbox/sandbox.sh shell my-project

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

# 2. Create a VM sandbox
./lima/sandbox.sh create my-project --workspace ~/scm/my-project

# 3. Run Claude inside the VM
./lima/sandbox.sh run my-project

# 4. Stop and clean up
./lima/sandbox.sh stop my-project
./lima/sandbox.sh destroy my-project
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
```

## Command Reference

### Docker Sandbox (`docker-sandbox/sandbox.sh`)

| Command | Description |
|---------|-------------|
| `create <name> --workspace <path>` | Create a new sandbox with host directory |
| `run <name> [-- args]` | Start Claude Code in the sandbox |
| `shell <name>` | Open a bash shell for debugging |
| `exec <name> <cmd>` | Execute a command inside the sandbox |
| `stop <name>` | Stop a running sandbox |
| `destroy <name>` | Remove a sandbox completely |
| `status [<name>]` | Show sandbox status |
| `network-log` | Show network proxy logs |

### Lima VM (`lima/sandbox.sh`)

| Command | Description |
|---------|-------------|
| `create <name> --workspace <path>` | Create a new VM with host directory |
| `create <name> --mount <h>:<g>:<rw\|ro>` | Create with explicit mount mapping |
| `run <name> [-- args]` | Start Claude Code in the VM |
| `shell <name>` | Open an SSH shell into the VM |
| `stop <name>` | Stop the VM |
| `destroy <name>` | Delete the VM completely |
| `status [<name>]` | Show VM status |
| `firewall-refresh <name>` | Re-resolve DNS and update iptables |

## Architecture

```
safe-ai/
├── config/
│   ├── allowed-domains.conf    # Domain allowlist (shared by both tracks)
│   ├── default.conf            # Default resource limits
│   └── example-project.conf    # Example per-project override
├── docker-sandbox/
│   ├── sandbox.sh              # Docker sandbox lifecycle manager
│   └── network-policy.sh       # Domain-level network filtering
├── lima/
│   ├── sandbox.sh              # Lima VM lifecycle manager
│   ├── claude-sandbox.yaml.tpl # VM definition template
│   └── firewall.sh             # iptables-based firewall
└── test/
    ├── test-network-policy.sh  # Network filtering verification
    └── test-sandbox.sh         # Environment verification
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
