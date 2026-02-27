# Changelog

All notable changes to this project will be documented in this file.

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
