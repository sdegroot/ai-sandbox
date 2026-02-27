# Changelog

All notable changes to this project will be documented in this file.

## [0.2.0] - 2026-02-27

### Added
- **Workspace preparation** — `prepare-workspace.sh` auto-detects package managers (npm/yarn/pnpm, pip/poetry/uv, Go, Cargo, Maven, Gradle) and installs dependencies using host credentials before sandbox creation
- **Post-session review** — `post-review.sh` shows Claude's commits and diffs, optionally pushes or creates PRs via `gh` CLI using host credentials
- **Auth proxy** — `auth-proxy/proxy.js` is a host-side reverse proxy that injects authentication headers for GitHub, npm, and PyPI. Read-only enforcement blocks git push, npm publish, and pip upload by default
- **Proxy management** — `auth-proxy/proxy-ctl.sh` provides start/stop/status/restart/logs commands for the proxy daemon
- **`--prepare` flag** — both `docker-sandbox/sandbox.sh` and `lima/sandbox.sh` support `--prepare` to run workspace preparation before sandbox creation. Controlled by `AUTO_PREPARE` config setting
- **`--auth-proxy` flag** — both sandbox managers support `--auth-proxy` to start the host-side proxy and configure git/npm/pip inside the sandbox to route through it
- **`review` subcommand** — both sandbox managers support `review` for post-session review of Claude's work
- **Credential isolation tests** — `test/test-credential-isolation.sh` verifies no tokens, SSH keys, or auth material leaked into the sandbox
- **Auth proxy tests** — `test/test-auth-proxy.sh` verifies proxy routing, credential injection, and write-operation blocking
- **Auth proxy config** — `config/default.conf` now includes `AUTH_PROXY_PORT`, `AUTH_PROXY_CREDENTIALS`, and `AUTO_PREPARE` settings

### Changed
- **Lima firewall** — `lima/firewall.sh` now reads `/etc/claude-sandbox/auth-proxy.conf` to preserve auth proxy firewall rules across refreshes

## [0.1.0] - 2026-02-27

### Added
- **Track A: Docker Desktop Sandbox** — lifecycle manager (`docker-sandbox/sandbox.sh`) with create/run/shell/exec/stop/destroy/status/network-log subcommands
- **Track A: Network policy** — domain-level HTTPS proxy filtering (`docker-sandbox/network-policy.sh`) with default-deny + allowlist
- **Track B: Lima VM Sandbox** — lifecycle manager (`lima/sandbox.sh`) with create/run/shell/stop/destroy/status/firewall-refresh subcommands
- **Track B: VM template** — Lima YAML template (`lima/claude-sandbox.yaml.tpl`) with Ubuntu 24.04, Docker Engine, Node.js 20 LTS, Claude Code provisioning
- **Track B: Firewall** — iptables/ipset-based egress filtering (`lima/firewall.sh`) with DNS re-resolution via cron
- **Shared config** — domain allowlist (`config/allowed-domains.conf`), resource limits (`config/default.conf`), per-project overrides (`config/example-project.conf`)
- **Test scripts** — network policy verification (`test/test-network-policy.sh`) and sandbox environment verification (`test/test-sandbox.sh`)
- **Documentation** — README with quick start guides, command reference, and architecture overview
