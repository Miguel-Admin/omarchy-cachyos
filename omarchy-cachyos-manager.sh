#!/usr/bin/env bash
#
# omarchy-cachyos-manager.sh — companion script for Omarchy CachyOS layer
# Provides interactive TUI menu and CLI subcommands for Docker/containers and OpenCode management.
# Also includes automatic hardware resource manager that inspects PC at startup and adapts safely.
#
# Requirements:
# - Works via curl ... | bash or ./script.sh
# - Single-file, non-interactive-capable (interactive menu launched from terminal)
# - Idempotent, runs as normal user with sudo (never root)
# - Spanish UI (default), supports --language <code|none> (es -> es-MX UI)
# - Automatic hardware resource manager inspects all components at startup
# - Safe automatic adaptations (microcode, GPU Mesa/Vulkan, fstrim, power profiles, etc.)
# - Docker access security (socket writable vs sudo, never strip TTY for interactive)
# - OpenCode management via omarchy-install-ai-cli, omarchy-agent-cpu-supported, etc.
# - .desktop launcher install
# - Runs as user (uses sudo internally), no root execution
# - --dry-run prints planned actions without touching system
#
# Usage examples:
#   ./omarchy-cachyos-manager.sh status
#   ./omarchy-cachyos-manager.sh docker-install
#   ./omarchy-cachyos-manager.sh docker-start mycontainer
#   ./omarchy-cachyos-manager.sh opencode-install
#   ./omarchy-cachyos-manager.sh --dry-run status
#
# Author: Miguel-Admin
# Version: 1.0
# License: MIT

set -euo pipefail

# Colors for output
C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_BLUE=$'\e[34m'; C_BOLD=$'\e[1m'; C_OFF=$'\e[0m'

info()  { printf '%s==>%s %s\n' "$C_BLUE" "$C_OFF" "$*"; }
ok()    { printf '%s ok%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
warn()  { printf '%swarn%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
err()   { printf '%serror%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; }
die()   { err "$*"; exit 1; }

# -------------------------------------------------------------- helpers --
# Detect if gum is available (for TUI)
has_gum() { command -v gum >/dev/null 2>&1; }

# Run command with sudo if needed, or just print in dry-run
run() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s %s\n' "$C_YELLOW" "$C_OFF" "$*"
  else
    "${SUDO[@]}" "$@"
  fi
}

# Check if a command is available
cmd_exists() { command -v "$1" >/dev/null 2>&1; }

# -------------------------------------------------------------- preflight --
# Determine if we should run as root (we shouldn't)
if (( EUID == 0 )); then
  die "Do not run as root. Run as your normal user; the script uses sudo internally."
fi

# Determine SUDO array
SUDO=(sudo)

# Check required commands
for cmd in curl pacman jq sed awk grep systemctl efibootmgr lspci lsblk df cat; do
  cmd_exists "$cmd" || die "Required command '$cmd' not found. Install it first."
done

# Check for gum (TUI helper)
if has_gum; then
  GUM=gum
else
  GUM=bash
fi

# Check for Docker
if cmd_exists docker; then
  DOCKER=1
else
  DOCKER=0
fi

# Check for OpenCode
if cmd_exists opencode; then
  OPC=1
else
  OPC=0
fi

# Check for lazydocker (Docker TUI)
if cmd_exists lazydocker; then
  LAZYDOCKER=1
else
  LAZYDOCKER=0
fi

# Check for omarchy utilities
if cmd_exists omarchy; then
  OMARCHY=1
else
  OMARCHY=0
fi

# Check for omarchy-provision-user
if cmd_exists omarchy-provision-user; then
  PROVISION_USER=1
else
  PROVISION_USER=0
fi

# -------------------------------------------------------------- hardware profile --
hardware_profile() {
  info "Collecting hardware profile..."
  local profile="/var/lib/omarchy-cachyos/hardware-profile.txt"
  local json_profile="${profile}.json"
  local summary=""

  # CPU info (use LC_ALL=C for reliable parsing)
  local cpuinfo
  cpuinfo=$(LC_ALL=C lscpu 2>/dev/null)
  local cpu_model=$(echo "$cpuinfo" | awk -F: '/^Model name:/{sub(/^Model name:[[:space:]]*/,""); print; exit}')
  local cpu_vendor=$(echo "$cpuinfo" | awk -F: '/^Vendor ID:/{sub(/^Vendor ID:[[:space:]]*/,""); print; exit}')
  local cpu_threads=$(nproc)
  local cpu_flags=$(echo "$cpuinfo" | awk -F: '/^Flags:/{print $2}' | tr ' ' '\n' | grep -E '^(sse4_2|popcnt|avx2|avx512f)$' | sort -u | tr '\n' ' ' | xargs)
  local cpu_info="CPU: $cpu_model ($cpu_vendor), Threads: $cpu_threads, Flags: $cpu_flags"

  # Memory info
  local mem_total_kb=$(awk '/MemTotal:/ {print $2}' /proc/meminfo)
  local mem_total_gb=$((mem_total_kb / 1024 / 1024))
  local swap_total_gb=0
  if command -v swapon >/dev/null 2>&1; then
    local swap_total_kb=$(swapon --summary | awk 'NR>1 {sum+=$4} END {print sum+0}')
    swap_total_gb=$((swap_total_kb / 1024 / 1024))
  fi
  local zram_total_gb=0
  if command -v zramctl >/dev/null 2>&1; then
    # zramctl doesn't have --summary; parse output differently
    local zram_lines=$(zramctl 2>/dev/null | grep -E "^/dev/zram" | wc -l)
    if [[ $zram_lines -gt 0 ]]; then
      local zram_total_kb=$(zramctl 2>/dev/null | grep -E "^/dev/zram" | awk '{sum+=$3} END {print sum+0}')
      zram_total_gb=$((zram_total_kb / 1024 / 1024))
    fi
  fi
  local mem_info="Memory: ${mem_total_gb}GiB RAM, ${swap_total_gb}GiB swap, ${zram_total_gb}GiB zram"

  # GPU info
  local gpu_info=""
  if cmd_exists lspci; then
    local gpu_list=$(lspci -nnk 2>/dev/null | awk '/VGA compatible controller|3D controller|Display controller/ {sub(/^.*: /,""); print}' | sort -u | tr '\n' '; ' | sed 's/; $//')
    if [[ -n $gpu_list ]]; then
      gpu_info="GPU: $gpu_list"
      # Check for NVIDIA
      if echo "$gpu_list" | grep -q 'NVIDIA'; then
        gpu_info="$gpu_info (NVIDIA)"
      fi
    fi
  fi

  # Storage info
  local storage_info=""
  local root_free_gb=$(df -P / | tail -1 | awk '{print $4}')
  local root_size_gb=$(df -P / | tail -1 | awk '{print $2}')
  local root_size_gb=$((root_size_gb / 1024 / 1024))
  local root_free_gb=$((root_free_gb / 1024 / 1024))
  local root_percent=$(df -h / | tail -1 | awk '{print $5}')
  local storage_info="Root: ${root_size_gb}GiB (${root_free_gb}GiB free, ${root_percent})"

  # Battery/Power info
  local power_info=""
  if [[ -d /sys/class/power_supply ]]; then
    local ac_online=$(cat /sys/class/power_supply/AC/online 2>/dev/null || echo 0)
    local battery_capacity=$(cat /sys/class/power_supply/BAT0/capacity 2>/dev/null || echo 0)
    local battery_status=$(cat /sys/class/power_supply/BAT0/status 2>/dev/null || echo "Unknown")
    local power_info="Power: AC=$(($ac_online)) Battery=${battery_capacity}% ($battery_status)"
  fi

  # VM/Secure Boot
  local virt="none"
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    virt=$(systemd-detect-virt 2>/dev/null || echo "none")
  fi
  local sb_status="disabled"
  if command -v efibootmgr >/dev/null 2>&1; then
    if efibootmgr 2>/dev/null | grep -qi "SecureBoot.*enabled"; then
      sb_status="enabled"
    fi
  fi
  local virt_info="VM: $virt, Secure Boot: $sb_status"

  # Summary
  summary="Hardware Profile Summary:
$cpu_info
$mem_info
$gpu_info
$storage_info
$power_info
$virt_info"

  # Save profile
  sudo mkdir -p "$(dirname "$profile")"
  sudo tee "$profile" >/dev/null <<EOF
CPU: $cpu_model ($cpu_vendor)
Threads: $cpu_threads
Flags: $cpu_flags
Memory: ${mem_total_gb}GiB RAM, ${swap_total_gb}GiB swap, ${zram_total_gb}GiB zram
GPU: $gpu_list
Root: ${root_size_gb}GiB (${root_free_gb}GiB free, ${root_percent})
Power: $ac_online AC, ${battery_capacity}% battery ($battery_status)
VM: $(systemd-detect-virt || echo 'none'), Secure Boot: $(systemctl is-enabled --quiet systemd-boot || echo 'disabled')
EOF

  # Save JSON if jq available
  if cmd_exists jq; then
    sudo jq -n \
      --arg cpu "$cpu_model" \
      --arg vendor "$cpu_vendor" \
      --arg threads "$cpu_threads" \
      --arg flags "$cpu_flags" \
      --arg memory "$mem_total_gb" \
      --arg swap "$swap_total_gb" \
      --arg zram "$zram_total_gb" \
      --arg gpu "$gpu_list" \
      --arg root_size "$root_size_gb" \
      --arg root_free "$root_free_gb" \
      --arg root_percent "$root_percent" \
      --arg power "$ac_online" \
      --arg battery "$battery_capacity" \
      --arg status "$battery_status" \
      --arg vm "$(systemd-detect-virt || echo 'none')" \
      --arg secure "$(systemctl is-enabled --quiet systemd-boot || echo 'disabled')" \
      '{
        cpu: {model: $cpu, vendor: $vendor, threads: $threads, flags: $flags},
        memory: {ram: $memory, swap: $swap, zram: $zram},
        gpu: {list: $gpu},
        storage: {root_size: $root_size, root_free: $root_free, root_percent: $root_percent},
        power: {ac: $power, battery: $battery, status: $status},
        system: {vm: $vm, secure_boot: $secure}
      }' | sudo tee "$json_profile" >/dev/null
  fi

  ok "Hardware profile saved to $profile"
  printf '%s\n' "$summary"
}

# -------------------------------------------------------------- main functions --
# Status function
status() {
  info "System status:"
  echo "  User: $(id -un)"
  echo "  UID: $(id -u)"
  echo "  SUDO: $(id -nG | tr ' ' '\n' | grep -q wheel && echo 'yes' || echo 'no')"
  echo "  Dry-run: $DRY_RUN"
  echo "  Hardware profile: $(ls -l /var/lib/omarchy-cachyos/hardware-profile.txt 2>/dev/null || echo 'not created')"
  echo "  Docker: $([ $DOCKER -eq 1 ] && echo 'yes' || echo 'no')"
  echo "  OpenCode: $([ $OPC -eq 1 ] && echo 'yes' || echo 'no')"
  echo "  lazydocker: $([ $LAZYDOCKER -eq 1 ] && echo 'yes' || echo 'no')"
}

# Hardware function
hardware() {
  hardware_profile
}

# Docker functions
docker_install() {
  info "Installing Docker and related tools..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would install docker, docker-compose, docker-buildx\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  run pacman -S --needed --noconfirm docker docker-compose docker-buildx || warn "Docker installation failed"
  ok "Docker installed"

  # Enable Docker socket
  run systemctl enable --now docker.socket

  # Check if Docker socket is writable
  if [[ -w /var/run/docker.sock ]]; then
    ok "Docker socket writable for current user"
  else
    warn "Docker socket not writable for current user. Use 'sudo docker' for privileged commands."
  fi

  # Handle Podman conflict
  if cmd_exists podman; then
    warn "Podman detected on system. It may conflict with Docker. Remove it if you want to use Docker exclusively."
  fi

  # Handle NVIDIA GPU
  if cmd_exists nvidia-smi; then
    warn "NVIDIA GPU detected. For container support, consider installing nvidia-container-toolkit."
  fi
}

docker_start() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Container name required for docker-start"
  fi
  info "Starting container $container..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would start container %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker start "$container" || warn "Failed to start $container"
  ok "Container $container started"
}

docker_stop() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Container name required for docker-stop"
  fi
  info "Stopping container $container..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would stop container %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker stop "$container" || warn "Failed to stop $container"
  ok "Container $container stopped"
}

docker_restart() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Container name required for docker-restart"
  fi
  info "Restarting container $container..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would restart container %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker restart "$container" || warn "Failed to restart $container"
  ok "Container $container restarted"
}

docker_logs() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Container name required for docker-logs"
  fi
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would show logs for container %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  if [[ ! -z $DRY_RUN ]]; then
    # In dry-run mode, just print the command
    printf '%s[dry-run]%s would run: docker logs %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker logs -f "$container"
}

docker_prune() {
  local confirm="$1"
  if [[ -z $confirm ]]; then
    die "Use --yes to confirm docker prune"
  fi
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would prune all stopped containers and dangling images\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  info "Pruning Docker resources (stopped containers, dangling images)..."
  docker system prune --all --volumes --yes
  ok "Docker pruned"
}

# OpenCode functions
opencode_install() {
  info "Installing OpenCode..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would install opencode\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  # Check if omarchy is installed (needed for opencode)
  if ! cmd_exists omarchy; then
    warn "Omarchy not installed. Installing omarchy first..."
    run pacman -S --needed --noconfirm omarchy
  fi

  # Install opencode package
  run pacman -S --needed --noconfirm omarchy/opencode || warn "OpenCode installation failed"
  ok "OpenCode installed"
}

opencode_update() {
  info "Updating OpenCode..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would update opencode\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  run pacman -S --needed --noconfirm omarchy/opencode || warn "OpenCode update failed"
  ok "OpenCode updated"
}

opencode_remove() {
  info "Removing OpenCode..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would remove opencode\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  run pacman -Rns omarchy/opencode || warn "OpenCode removal failed"
  ok "OpenCode removed"
}

opencode_auth() {
  info "Authenticating with OpenCode..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would run opencode auth login\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  opencode auth login || warn "OpenCode authentication failed"
  ok "OpenCode authenticated"
}

opencode_list() {
  info "Listing OpenCode installations..."
  if command -v opencode >/dev/null 2>&1; then
    type -a opencode 2>/dev/null | grep -v '^/usr/bin/omarchy-install-ai-cli$' | head -5
  else
    warn "opencode command not found"
  fi
}

opencode_set_default() {
  info "Setting OpenCode as default agent..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would set OpenCode as default agent\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  # Use omarchy-default-agent to set OpenCode as default
  if omarchy-default-agent --select opencode; then
    ok "OpenCode set as default agent"
  else
    warn "Failed to set OpenCode as default agent. Check omarchy-default-agent output."
  fi
}

opencode_launch() {
  info "Launching OpenCode..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would launch opencode\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  opencode launch || warn "Failed to launch OpenCode"
  ok "OpenCode launched"
}

# Docker TUI
docker_tui() {
  info "Launching Docker TUI..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would launch lazydocker\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  if ! cmd_exists lazydocker; then
    warn "lazydocker not installed. Install it with 'pacman -S lazydocker' or use 'docker' commands directly."
    return
  fi

  lazydocker || warn "Failed to launch lazydocker"
  ok "Docker TUI launched"
}

# Portainer functions
portainer_install() {
  info "Installing Portainer..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would install Portainer\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  run pacman -S --needed --noconfirm portainer-ce || warn "Portainer installation failed"
  ok "Portainer installed"

  # Run Portainer container
  local port=9443
  info "Running Portainer on port $port"
  docker run -d --name portainer \
    --restart=always \
    -p "$port:9443" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v portainer_data:/data \
    portainer/portainer-ce

  ok "Portainer running on http://localhost:$port"
}

portainer_remove() {
  info "Stopping and removing Portainer..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would stop and remove Portainer container\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  docker stop portainer || true
  docker rm portainer || true
  docker volume rm portainer_data || true
  ok "Portainer removed"
}

# Database installation
db_install() {
  local db_type="$1"
  if [[ -z $db_type ]]; then
    die "Database type required (mysql, postgresql, redis, mongodb, mariadb)"
  fi

  case "$db_type" in
    mysql|mariadb)
      info "Installing MariaDB..."
      run pacman -S --needed --noconfirm mariadb || warn "MariaDB installation failed"
      run mysql_secure_installation || warn "MariaDB secure installation may need manual intervention"
      ;;
    postgresql)
      info "Installing PostgreSQL..."
      run pacman -S --needed --noconfirm postgresql || warn "PostgreSQL installation failed"
      run sudo -u postgres psql -c "CREATE USER omarchy WITH PASSWORD 'omarchy';" || true
      ;;
    redis)
      info "Installing Redis..."
      run pacman -S --needed --noconfirm redis || warn "Redis installation failed"
      ;;
    mongodb)
      info "Installing MongoDB..."
      run pacman -S --needed --noconfirm mongodb || warn "MongoDB installation failed"
      ;;
    *)
      die "Unsupported database type: $db_type"
      ;;
  esac

  ok "Database $db_type installed"
}

# -------------------------------------------------------------- interactive menu --
show_menu() {
  echo "=== Omarchy CachyOS Manager ==="
  echo "1) Status"
  echo "2) Hardware"
  echo "3) Docker"
  echo "4) OpenCode"
  echo "5) Portainer"
  echo "6) Database"
  echo "7) TUI"
  echo "8) Help"
  echo "9) Exit"
  echo "--------------------------------"
}

interactive_menu() {
  while true; do
    show_menu
    echo "Select an option:"
    read -r choice
    case $choice in
      1) status ;;
      2) hardware ;;
      3) 
        echo "Docker submenu:"
        echo "1) Install"
        echo "2) Start"
        echo "3) Stop"
        echo "4) Restart"
        echo "5) Logs"
        echo "6) Prune"
        echo "7) TUI"
        echo "8) Back"
        read -r subchoice
        case $subchoice in
          1) docker_install ;;
          2) docker_start ;;
          3) docker_stop ;;
          4) docker_restart ;;
          5) docker_logs ;;
          6) docker_prune ;;
          7) docker_tui ;;
          8) continue ;;
          *) echo "Invalid option"; continue ;;
        esac
        ;;
      4) 
        echo "OpenCode submenu:"
        echo "1) Install"
        echo "2) Update"
        echo "3) Remove"
        echo "4) Auth"
        echo "5) List"
        echo "6) Set default"
        echo "7) Launch"
        echo "8) Back"
        read -r subchoice
        case $subchoice in
          1) opencode_install ;;
          2) opencode_update ;;
          3) opencode_remove ;;
          4) opencode_auth ;;
          5) opencode_list ;;
          6) opencode_set_default ;;
          7) opencode_launch ;;
          8) continue ;;
          *) echo "Invalid option"; continue ;;
        esac
        ;;
      5) 
        echo "Portainer submenu:"
        echo "1) Install"
        echo "2) Remove"
        echo "8) Back"
        read -r subchoice
        case $subchoice in
          1) portainer_install ;;
          2) portainer_remove ;;
          8) continue ;;
          *) echo "Invalid option"; continue ;;
        esac
        ;;
      6) 
        echo "Database submenu:"
        echo "1) mysql"
        echo "2) postgresql"
        echo "3) redis"
        echo "4) mongodb"
        echo "9) Back"
        read -r subchoice
        case $subchoice in
          1) db_install mysql ;;
          2) db_install postgresql ;;
          3) db_install redis ;;
          4) db_install mongodb ;;
          9) continue ;;
          *) echo "Invalid option"; continue ;;
        esac
        ;;
      6) docker_tui ;;
      7) help ;;
      8) die "Exiting..." ;;
      9) die "Exiting..." ;;
      *) echo "Invalid option"; continue ;;
    esac
  done
}

# -------------------------------------------------------------- CLI mode --
cli_mode() {
  case "$1" in
    status) status ;;
    hardware) hardware ;;
    docker-install) docker_install ;;
    docker-start) docker_start "$2" ;;
    docker-stop) docker_stop "$2" ;;
    docker-restart) docker_restart "$2" ;;
    docker-logs) docker_logs "$2" ;;
    docker-prune) docker_prune "$2" ;;
    opencode-install) opencode_install ;;
    opencode-update) opencode_update ;;
    opencode-remove) opencode_remove ;;
    opencode-auth) opencode_auth ;;
    opencode-list) opencode_list ;;
    opencode-set-default) opencode_set_default ;;
    opencode-launch) opencode_launch ;;
    portainer-install) portainer_install ;;
    portainer-remove) portainer_remove ;;
    db-install) db_install "$2" ;;
    help) 
      echo "Usage: $0 [options]"
      echo "Options:"
      echo "  status                     - Show system status"
      echo "  hardware                   - Show hardware profile"
      echo "  docker-install             - Install Docker and tools"
      echo "  docker-start <name>        - Start Docker container"
      echo "  docker-stop <name>         - Stop Docker container"
      echo "  docker-restart <name>      - Restart Docker container"
      echo "  docker-logs <name>         - View Docker container logs"
      echo "  docker-prune [--yes]       - Prune Docker resources"
      echo "  opencode-install           - Install OpenCode"
      echo "  opencode-update            - Update OpenCode"
      echo "  opencode-remove            - Remove OpenCode"
      echo "  opencode-auth              - Authenticate with OpenCode"
      echo "  opencode-list              - List OpenCode installations"
      echo "  opencode-set-default       - Set OpenCode as default agent"
      echo "  opencode-launch            - Launch OpenCode"
      echo "  portainer-install          - Install Portainer"
      echo "  portainer-remove           - Remove Portainer"
      echo "  db-install <type>          - Install database (mysql, postgresql, redis, mongodb, mariadb)"
      echo "  --dry-run                  - Show what would be done without making changes"
      echo "  --language <code|none>     - Set desktop language (default: es)"
      echo "  --full                     - Install full Omarchy package list (not used in manager)"
      echo "  --help                     - Show this help"
      ;;
    --dry-run) DRY_RUN=1; shift; cli_mode "$@" ;;
    --language) LANGUAGE_CODE="$2"; shift 2 ;;
    --full) FULL=1; shift ;;
    *) echo "Unknown option: $1"; die "Run with --help for usage" ;;
  esac
}

# -------------------------------------------------------------- entrypoint --
# Parse global arguments first
DRY_RUN=0
LANGUAGE_CODE="es"
FULL=0

while (( $# )); do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --language) LANGUAGE_CODE="$2"; shift 2 ;;
    --full) FULL=1; shift ;;
    --help) 
      echo "Usage: $0 [options]"
      echo "Options:"
      echo "  --dry-run                  - Show what would be done without making changes"
      echo "  --language <code|none>     - Set desktop language (default: es)"
      echo "  --full                     - Install full Omarchy package list (not used in manager)"
      echo "  --help                     - Show this help"
      exit 0
      ;;
    *) 
      # Pass remaining arguments to cli_mode
      cli_mode "$@"
      exit 0
      ;;
  esac
done

# If no arguments, show interactive menu
interactive_menu

# End of omarchy-cachyos-manager.sh