# =============================================================================
# Lima VM template for Claude Code sandbox
#
# This is a TEMPLATE — do not use directly. The lima/sandbox.sh script
# generates a concrete YAML from this file, injecting mounts and config.
#
# Placeholder tokens (replaced by sandbox.sh create):
#   __CPUS__           CPU count
#   __MEMORY__         Memory (e.g., 12GiB)
#   __DISK__           Disk size (e.g., 60GiB)
#   __MOUNTS__         YAML block of mount definitions
#   __VM_TYPE__        VM type (vz or qemu)
#   __NAME__           Sandbox name
# =============================================================================

vmType: "__VM_TYPE__"

# --- Resources ---
cpus: __CPUS__
memory: "__MEMORY__"
disk: "__DISK__"

# --- OS image ---
images:
  - location: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img"
    arch: "aarch64"
  - location: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"
    arch: "x86_64"

# --- Mounts ---
# Injected by sandbox.sh create based on --mount flags
mounts:
__MOUNTS__

# --- Networking ---
networks:
  - vzNAT: true

# Port forwarding — none by default (sandbox is isolated)
portForwards: []

# --- Provisioning ---
provision:
  # 1. Base packages
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq \
        build-essential \
        git \
        curl \
        wget \
        jq \
        iptables \
        ipset \
        dnsutils \
        ca-certificates \
        gnupg \
        lsb-release \
        unzip

  # 2. Docker Engine
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      # Add Docker GPG key
      install -m 0755 -d /etc/apt/keyrings
      curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
      chmod a+r /etc/apt/keyrings/docker.asc

      # Add Docker repository
      echo \
        "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
        https://download.docker.com/linux/ubuntu \
        $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
        tee /etc/apt/sources.list.d/docker.list > /dev/null

      apt-get update -qq
      apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

      # Add default user to docker group
      usermod -aG docker "${LIMA_CIDATA_USER}"
      systemctl enable docker
      systemctl start docker

  # 3. Node.js 20 LTS + Claude Code
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      # Install Node.js 20 LTS via NodeSource
      curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
      apt-get install -y -qq nodejs

      # Install Claude Code globally
      npm install -g @anthropic-ai/claude-code

  # 4. Copy allowed domains config
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      mkdir -p /etc/claude-sandbox
      # The allowed-domains.conf is mounted or copied by the sandbox.sh wrapper
      # If not mounted, this is a no-op placeholder
      if [[ ! -f /etc/claude-sandbox/allowed-domains.conf ]]; then
        echo "# No allowed-domains.conf found — firewall will block all egress" \
          > /etc/claude-sandbox/allowed-domains.conf
      fi

  # 5. Install firewall script
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      # The firewall.sh script is copied into the VM by sandbox.sh
      if [[ -f /tmp/lima-firewall.sh ]]; then
        cp /tmp/lima-firewall.sh /usr/local/bin/claude-firewall.sh
        chmod +x /usr/local/bin/claude-firewall.sh
        ln -sf /usr/local/bin/claude-firewall.sh /usr/local/bin/refresh-firewall.sh
        /usr/local/bin/claude-firewall.sh
      fi

      # Set up cron to refresh firewall DNS resolution every 15 minutes
      echo "*/15 * * * * root /usr/local/bin/refresh-firewall.sh 2>&1 | logger -t claude-firewall" \
        > /etc/cron.d/claude-firewall
      chmod 644 /etc/cron.d/claude-firewall

# --- Probes ---
probes:
  - description: "Docker is installed and running"
    script: |
      #!/bin/bash
      set -eux
      if ! systemctl is-active --quiet docker; then exit 1; fi
      if ! docker info >/dev/null 2>&1; then exit 1; fi
    hint: "Waiting for Docker to be ready..."

  - description: "Node.js and Claude Code are installed"
    script: |
      #!/bin/bash
      set -eux
      if ! command -v node >/dev/null; then exit 1; fi
      if ! command -v claude >/dev/null; then exit 1; fi
    hint: "Waiting for Node.js and Claude Code installation..."

  - description: "Firewall is active"
    script: |
      #!/bin/bash
      set -eux
      if ! iptables -L OUTPUT -n 2>/dev/null | grep -q DROP; then exit 1; fi
    hint: "Waiting for firewall to be configured..."
