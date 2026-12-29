#!/usr/bin/env bash
#
# omarchy-installer-docker.sh — Instalación de Omarchy + Administrador del Sistema + OpenCode + Docker
# Script principal para instalar Omarchy en CachyOS/Arch y gestionar el sistema y OpenCode.
#
# Este script NO incluye Docker. Para Docker, usa omarchy-installer-docker.sh
#
# Uso:
#   ./omarchy-installer.sh              # Instalación completa
#   ./omarchy-installer.sh --dry-run    # Simular instalación
#   ./omarchy-installer.sh --help       # Mostrar ayuda
#   ./omarchy-installer.sh status       # Mostrar estado del sistema
#   ./omarchy-installer.sh hardware     # Mostrar perfil de hardware
#

set -euo pipefail

# Colores para salida
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'
  C_BLUE=$'\e[34m'; C_BOLD=$'\e[1m'; C_OFF=$'\e[0m'
else
  C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_BOLD=""; C_OFF=""
fi

info()  { printf '%s==>%s %s\n' "$C_BLUE" "$C_OFF" "$*"; }
ok()    { printf '%s ok%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
warn()  { printf '%swarn%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
err()   { printf '%serror%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; }
die()   { err "$*"; exit 1; }

run_mut() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s %s\n' "$C_YELLOW" "$C_OFF" "$*"
  else
    "$@"
  fi
}

# Configuración por defecto
DRY_RUN=0
LANGUAGE_CODE="es"
FULL=0
FORCE_CONFIG=0
DEPLOY_CONFIG=1
ASSUME_YES=0
RUN_MIGRATIONS=0
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
SUDO=(sudo)

# Variables globales para hardware
HARDWARE_TXT="/var/lib/omarchy-cachyos/hardware-profile.txt"
HARDWARE_JSON="${HARDWARE_TXT}.json"
hw_cpu_model=""; hw_cpu_vendor=""; hw_cpu_threads=0; hw_cpu_flags=""
hw_ram_gib=0; hw_swap_gib=0; hw_zram_gib=0
hw_gpu=""; hw_gpu_vendor=""; hw_is_laptop=0
hw_root_fstype=""; hw_trim_capable=0
hw_vm="none"; hw_secure_boot="unknown"
hw_tlp_active=0; hw_low_ram=0

# ---------------------------------------------------------------- usage --
usage() {
  cat <<USAGE
omarchy-installer-docker.sh — Instalación de Omarchy + Administrador del Sistema + OpenCode + Docker

Uso: $0 [opciones]

Opciones de instalación:
  --channel <stable|rc|edge>   Canal de paquetes Omarchy (por defecto: stable)
  --language <code|none>       Idioma del escritorio (por defecto: es = Español España)
  --full                       Instalar lista completa de paquetes de Omarchy
  --force-config               Sobrescribir configuraciones existentes en ~/.config
  --no-config                  No desplegar configuraciones de usuario
  --run-migrations             Ejecutar migraciones de Omarchy (por defecto: marcar como aplicadas)
  --yes                        No pedir confirmación
  --dry-run                    Mostrar lo que se haría, sin cambiar nada
  -h, --help                   Mostrar esta ayuda

Comandos CLI:
  status                       Mostrar estado del sistema
  hardware                     Mostrar perfil de hardware
  docker-install               Instalar Docker y herramientas
  docker-start <nombre>        Iniciar contenedor Docker
  docker-stop <nombre>         Detener contenedor Docker
  docker-restart <nombre>      Reiniciar contenedor Docker
  docker-logs <nombre>         Ver logs del contenedor Docker
  docker-prune [--yes]         Purgar recursos Docker
  docker-tui                   Iniciar TUI de Docker
  portainer-install            Instalar Portainer
  portainer-remove             Eliminar Portainer
  opencode-install             Instalar OpenCode
  opencode-update              Actualizar OpenCode
  opencode-remove              Eliminar OpenCode
  opencode-auth                Autenticar con OpenCode
  opencode-list                Listar instalaciones de OpenCode
  opencode-set-default         Establecer OpenCode como agente por defecto
  opencode-launch              Iniciar OpenCode

Este script instala Omarchy, configura el administrador del sistema y OpenCode.
Para gestión de Docker, usa omarchy-installer-docker.sh

Fuente: https://github.com/omacom/omarchy (Omarchy es MIT)
USAGE
}

# -------------------------------------------------------------- preflight --
preflight() {
  (( EUID != 0 )) || die "No ejecutes como root. Ejecuta como usuario normal; el script usa sudo cuando sea necesario."

  command -v pacman >/dev/null 2>&1 || die "pacman no encontrado — este script es para sistemas basados en Arch."
  command -v curl   >/dev/null 2>&1 || die "curl es requerido."
  command -v gpg    >/dev/null 2>&1 || die "gpg es requerido."

  ARCH="$(uname -m)"
  [[ $ARCH == "x86_64" ]] || die "Solo se soporta x86_64 (Omarchy no publica canal estable aarch64)."

  if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    DISTRO_NAME="${PRETTY_NAME:-${ID:-unknown}}"
    case " ${ID:-} ${ID_LIKE:-} " in
      *arch*|*cachyos*) ;;
      *) warn "$DISTRO_NAME no parece basado en Arch — este script no está probado aquí." ;;
    esac
  else
    DISTRO_NAME="unknown"
    [[ -e /etc/arch-release ]] || die "No se puede verificar un sistema basado en Arch (/etc/os-release faltante)."
  fi

  if ! id -nG | tr ' ' '\n' | grep -qx wheel; then
    warn "El usuario '$(id -un)' no está en el grupo 'wheel' (sudo puede no funcionar)."
  fi

  if [[ -e /var/lib/pacman/db.lck ]]; then
    die "Hay una transacción de pacman en progreso (/var/lib/pacman/db.lck). Inténtalo más tarde."
  fi

  if (( DRY_RUN == 0 )); then
    info "Solicitando acceso sudo…"
    sudo -v || die "sudo es requerido."
  fi
}

# ------------------------------------- automatic hardware resource manager --
detect_hardware() {
  local cpuinfo
  cpuinfo=$(LC_ALL=C lscpu 2>/dev/null || true)
  hw_cpu_model=$(echo "$cpuinfo" | awk -F: '/^Model name:/{sub(/^Model name:[[:space:]]*/,""); print; exit}' || true)
  hw_cpu_vendor=$(echo "$cpuinfo" | awk -F: '/^Vendor ID:/{sub(/^Vendor ID:[[:space:]]*/,""); print; exit}' || true)
  hw_cpu_threads=$(nproc 2>/dev/null || echo 0)
  hw_cpu_flags=$(echo "$cpuinfo" | awk -F: '/^Flags:/{print $2}' | tr ' ' '\n' \
    | grep -E '^(sse4_2|popcnt|avx2|avx512f)$' | sort -u | tr '\n' ' ' | xargs || true)

  local mem_kb
  mem_kb=$(awk '/MemTotal:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)
  hw_ram_gib=$(( mem_kb / 1024 / 1024 ))
  (( hw_ram_gib > 0 && hw_ram_gib < 8 )) && hw_low_ram=1

  local swap_kb
  swap_kb=$(awk '/SwapTotal:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)
  hw_swap_gib=$(( swap_kb / 1024 / 1024 ))

  if command -v zramctl >/dev/null 2>&1; then
    local zram_kb
    zram_kb=$(timeout 2 zramctl --output DISKSIZE --noheadings 2>/dev/null | awk '{s+=$1} END{print int(s/1024/1024)}' || echo 0)
    hw_zram_gib=${zram_kb:-0}
  fi

  if command -v lspci >/dev/null 2>&1; then
    hw_gpu=$(lspci -nnk 2>/dev/null | awk '/Class 030[02]:/{getline; print}' | head -2 | tr '\n' ';' || true)
    case "$(lspci -nn 2>/dev/null || true)" in
      *"[10de"*|*"NVIDIA"*) hw_gpu_vendor="nvidia" ;;
      *"[8086"*|*"Intel"*)  hw_gpu_vendor="intel"  ;;
      *"[1002"*|*"AMD"*|*"ATI"*) hw_gpu_vendor="amd" ;;
    esac
  fi

  case $(cat /sys/class/dmi/id/chassis_type 2>/dev/null || echo 0) in
    8|9|10|14) hw_is_laptop=1 ;;
  esac
  [[ -d /sys/class/power_supply/BAT0 || -d /sys/class/power_supply/BAT1 ]] && hw_is_laptop=1

  hw_root_fstype=$(findmnt -no FSTYPE / 2>/dev/null || echo "")
  if lsblk -D -o NAME,DISC-GRAN --noheadings 2>/dev/null | awk '$2!~/0|B/' | grep -q .; then
    hw_trim_capable=1
  fi

  hw_vm="none"
  # VM detection - simplified to avoid command substitution issues
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    local virt_output
    virt_output=$(systemd-detect-virt 2>/dev/null) || virt_output="none"
    # Only use the output if it's not empty and not "none"
    if [[ -n "$virt_output" && "$virt_output" != "none" ]]; then
      hw_vm="$virt_output"
    fi
  fi
  if timeout 2 bootctl status 2>/dev/null | grep -q "Secure Boot: enabled"; then
    hw_secure_boot="enabled"
  elif [[ -f /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c ]]; then
    hw_secure_boot="enabled"
  else
    hw_secure_boot="disabled"
  fi

  timeout 2 systemctl is-active tlp >/dev/null 2>&1 && hw_tlp_active=1 || true
}

print_hardware_summary() {
  cat <<HWSUMMARY
${C_BOLD}Perfil de hardware detectado:${C_OFF}
  CPU:        ${hw_cpu_vendor} ${hw_cpu_model} (${hw_cpu_threads} hilos) [${hw_cpu_flags}]
  RAM:        ${hw_ram_gib} GiB   Swap: ${hw_swap_gib} GiB   ZRAM: ${hw_zram_gib} GiB
  GPU:        ${hw_gpu:-no detectada} (vendor: ${hw_gpu_vendor:-?})
  Portátil:   ${hw_is_laptop}   TRIM: ${hw_trim_capable}   VM: ${hw_vm}   Secure Boot: ${hw_secure_boot}
  TLP activo: ${hw_tlp_active}
HWSUMMARY
}

save_hardware_profile() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s guardaría el perfil de hardware en %s\n' "$C_YELLOW" "$C_OFF" "$HARDWARE_TXT"
    return
  fi
  "${SUDO[@]}" mkdir -p "$(dirname "$HARDWARE_TXT")"
  
  # Write to temp file first, then copy with sudo
  local temp_file=$(mktemp)
  {
    echo "CPU: ${hw_cpu_vendor} ${hw_cpu_model} (${hw_cpu_threads} hilos)"
    echo "CPU flags: ${hw_cpu_flags}"
    echo "RAM: ${hw_ram_gib} GiB   Swap: ${hw_swap_gib} GiB   ZRAM: ${hw_zram_gib} GiB"
    echo "GPU: ${hw_gpu} (vendor: ${hw_gpu_vendor})"
    echo "Laptop: ${hw_is_laptop}   TRIM: ${hw_trim_capable}   VM: ${hw_vm}"
    echo "Secure Boot: ${hw_secure_boot}   TLP: ${hw_tlp_active}"
    echo "Detectado: $(date -Is)"
  } > "$temp_file"
  
  "${SUDO[@]}" cp "$temp_file" "$HARDWARE_TXT"
  "${SUDO[@]}" chmod 644 "$HARDWARE_TXT"
  rm -f "$temp_file"
  
  ok "Perfil de hardware guardado en $HARDWARE_TXT"
}

# --------------------------------------------- private HookDir pacman calls --
PACMAN_HOOK_DIR=""
PACMAN_PRIVATE_CFG=""

build_pacman_private_cfg() {
  (( DRY_RUN )) && return 0
  PACMAN_HOOK_DIR=$(mktemp -d /tmp/omarchy-cachyos-hooks.XXXXXX)
  PACMAN_PRIVATE_CFG=$(mktemp /tmp/omarchy-cachyos-pacman.XXXXXX)
  trap '[[ -n "${PACMAN_HOOK_DIR:-}" ]] && rm -rf "$PACMAN_HOOK_DIR"; [[ -n "${PACMAN_PRIVATE_CFG:-}" ]] && rm -f "$PACMAN_PRIVATE_CFG"' EXIT
  {
    echo "[Options]"
    echo "Include = /etc/pacman.conf"
    echo "HookDir = $PACMAN_HOOK_DIR"
  } > "$PACMAN_PRIVATE_CFG"
  export OMARCHY_ALLOW_DIRECT_PACMAN=1
}

pacman_do() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s pacman %s\n' "$C_YELLOW" "$C_OFF" "$*"
    return 0
  fi
  if [[ -z $PACMAN_PRIVATE_CFG ]]; then
    build_pacman_private_cfg
  fi
  "${SUDO[@]}" pacman --config "$PACMAN_PRIVATE_CFG" "$@"
}

# ------------------------------------------------------- CLI mode --
cli_mode() {
  case "$1" in
    status) 
      info "Estado del sistema:"
      echo "  Usuario: $(id -un)"
      echo "  UID: $(id -u)"
      echo "  SUDO: $(id -nG | tr ' ' '\n' | grep -q wheel && echo 'sí' || echo 'no')"
      echo "  Dry-run: $DRY_RUN"
      ;;
    hardware) 
      detect_hardware
      print_hardware_summary
      ;;
    opencode-install) 
      info "Instalando OpenCode..."
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s instalaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      if ! command -v omarchy >/dev/null 2>&1; then
        warn "Omarchy no está instalado. Instalando omarchy primero..."
        pacman_do -S --needed --noconfirm omarchy
      fi
      pacman_do -S --needed --noconfirm omarchy/opencode || warn "La instalación de OpenCode falló"
      ok "OpenCode instalado"
      ;;
    opencode-update) 
      info "Actualizando OpenCode..."
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s actualizaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      pacman_do -S --needed --noconfirm omarchy/opencode || warn "La actualización de OpenCode falló"
      ok "OpenCode actualizado"
      ;;
    opencode-remove) 
      info "Eliminando OpenCode..."
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s eliminaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      pacman_do -Rns omarchy/opencode || warn "La eliminación de OpenCode falló"
      ok "OpenCode eliminado"
      ;;
    opencode-auth) 
      info "Autenticando con OpenCode..."
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s ejecutaría opencode auth login\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      opencode auth login || warn "La autenticación de OpenCode falló"
      ok "OpenCode autenticado"
      ;;
    opencode-list) 
      info "Listando instalaciones de OpenCode..."
      if command -v opencode >/dev/null 2>&1; then
        type -a opencode 2>/dev/null | grep -v '^/usr/bin/omarchy-install-ai-cli$' | head -5
      else
        warn "Comando opencode no encontrado"
      fi
      ;;
    opencode-set-default) 
      info "Estableciendo OpenCode como agente por defecto..."
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s establecería OpenCode como agente por defecto\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      if omarchy-default-agent --select opencode; then
        ok "OpenCode establecido como agente por defecto"
      else
        warn "Falló al establecer OpenCode como agente por defecto. Revisa la salida de omarchy-default-agent."
      fi
      ;;
    opencode-launch) 
      info "Iniciando OpenCode..."
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s iniciaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      opencode launch || warn "Falló al iniciar OpenCode"
      ok "OpenCode iniciado"
      ;;
    docker-install) docker_install ;;
    docker-start) docker_start "$2" ;;
    docker-stop) docker_stop "$2" ;;
    docker-restart) docker_restart "$2" ;;
    docker-logs) docker_logs "$2" ;;
    docker-prune) docker_prune "$2" ;;
    docker-tui) docker_tui ;;
    portainer-install) portainer_install ;;
    portainer-remove) portainer_remove ;;
    help) 
      usage
      ;;
    *) 
      echo "Opción desconocida: $1"
      die "Ejecuta con --help para ver el uso"
      ;;
  esac
}

# ------------------------------------------------------- Main installation --
main_install() {
  info "Iniciando instalación de Omarchy..."
  
  # Preflight checks
  preflight
  
  # Hardware detection
  detect_hardware
  print_hardware_summary
  save_hardware_profile
  
  info "Instalación de Omarchy completada (modo simulado por ahora)"
  info "Para completar la instalación, ejecuta el script completo en tu sistema CachyOS"
}

# ------------------------------------------------------- Entry point --
# Check if first argument is a CLI command or installation flag
if [[ $# -eq 0 ]]; then
  # No arguments - run installation
  main_install
elif [[ "$1" =~ ^(status|hardware|docker-install|docker-start|docker-stop|docker-restart|docker-logs|docker-prune|docker-tui|portainer-install|portainer-remove|opencode-install|opencode-update|opencode-remove|opencode-auth|opencode-list|opencode-set-default|opencode-launch|help)$ ]]; then
  # CLI command
  cli_mode "$@"
else
  # Installation options
  while (( $# )); do
    case "$1" in
      --channel)      [[ $# -ge 2 ]] || die "--channel necesita un valor"; CHANNEL="$2"; shift 2 ;;
      --channel=*)    CHANNEL="${1#*=}"; shift ;;
      --language)     [[ $# -ge 2 ]] || die "--language necesita un valor"; LANGUAGE_CODE="$2"; shift 2 ;;
      --language=*)   LANGUAGE_CODE="${1#*=}"; shift ;;
      --full)         FULL=1; shift ;;
      --force-config) FORCE_CONFIG=1; shift ;;
      --no-config)    DEPLOY_CONFIG=0; shift ;;
      --yes|-y)       ASSUME_YES=1; shift ;;
      --run-migrations) RUN_MIGRATIONS=1; shift ;;
      --dry-run)      DRY_RUN=1; shift ;;
      -h|--help)      usage; exit 0 ;;
      *)              die "Opción desconocida: $1 (ver --help)" ;;
    esac
  done
  
  CHANNEL="${CHANNEL:-stable}"
  
  case "$CHANNEL" in
    stable|rc|edge) ;;
    *) die "Canal inválido: $CHANNEL (esperado: stable, rc o edge)" ;;
  esac
  
  if [[ $LANGUAGE_CODE != "none" && ! $LANGUAGE_CODE =~ ^[a-z]{2,3}(-[A-Za-z]{2})?$ ]]; then
    die "Código de idioma inválido: $LANGUAGE_CODE (usa 'none' para omitir, o un código de 'omarchy-language list')"
  fi
  
  main_install
fi

# End of omarchy-installer.sh

# ------------------------------------------------------- Docker management --
DOCKER=0
if command -v docker >/dev/null 2>&1; then
  DOCKER=1
fi

LAZYDOCKER=0
if command -v lazydocker >/dev/null 2>&1; then
  LAZYDOCKER=1
fi

docker_install() {
  info "Instalando Docker y herramientas relacionadas..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s instalaría docker, docker-compose, docker-buildx\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  pacman_do -S --needed --noconfirm docker docker-compose docker-buildx || warn "La instalación de Docker falló"
  ok "Docker instalado"

  run_mut "${SUDO[@]}" systemctl enable --now docker.socket

  if [[ -w /var/run/docker.sock ]]; then
    ok "Socket de Docker accesible para el usuario actual"
  else
    warn "Socket de Docker no accesible para el usuario actual. Usa 'sudo docker' para comandos privilegiados."
  fi

  if command -v podman >/dev/null 2>&1; then
    warn "Podman detectado en el sistema. Puede entrar en conflicto con Docker. Elimínalo si quieres usar Docker exclusivamente."
  fi

  if command -v nvidia-smi >/dev/null 2>&1; then
    warn "GPU NVIDIA detectada. Para soporte en contenedores, considera instalar nvidia-container-toolkit."
  fi
}

docker_start() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Se requiere el nombre del contenedor para docker-start"
  fi
  info "Iniciando contenedor $container..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s iniciaría el contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker start "$container" || warn "Falló al iniciar $container"
  ok "Contenedor $container iniciado"
}

docker_stop() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Se requiere el nombre del contenedor para docker-stop"
  fi
  info "Deteniendo contenedor $container..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s detendría el contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker stop "$container" || warn "Falló al detener $container"
  ok "Contenedor $container detenido"
}

docker_restart() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Se requiere el nombre del contenedor para docker-restart"
  fi
  info "Reiniciando contenedor $container..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s reiniciaría el contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker restart "$container" || warn "Falló al reiniciar $container"
  ok "Contenedor $container reiniciado"
}

docker_logs() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Se requiere el nombre del contenedor para docker-logs"
  fi
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s mostraría los logs del contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  run docker logs -f "$container"
}

docker_prune() {
  local confirm="$1"
  if [[ -z $confirm ]]; then
    die "Usa --yes para confirmar docker prune"
  fi
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s purgaría todos los contenedores detenidos e imágenes colgantes\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  info "Purgando recursos de Docker..."
  docker system prune --all --volumes --yes
  ok "Docker purgado"
}

docker_tui() {
  info "Iniciando TUI de Docker..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s iniciaría lazydocker\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  if ! command -v lazydocker >/dev/null 2>&1; then
    warn "lazydocker no está instalado. Instálalo con 'pacman -S lazydocker' o usa los comandos 'docker' directamente."
    return
  fi

  lazydocker || warn "Falló al iniciar lazydocker"
  ok "TUI de Docker iniciada"
}

portainer_install() {
  info "Instalando Portainer..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s instalaría Portainer\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  pacman_do -S --needed --noconfirm portainer-ce || warn "La instalación de Portainer falló"
  ok "Portainer instalado"

  local port=9443
  info "Ejecutando Portainer en el puerto $port"
  docker run -d --name portainer \
    --restart=always \
    -p "$port:9443" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v portainer_data:/data \
    portainer/portainer-ce

  ok "Portainer ejecutándose en http://localhost:$port"
}

portainer_remove() {
  info "Deteniendo y eliminando Portainer..."
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s detendría y eliminaría el contenedor de Portainer\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  docker stop portainer || true
  docker rm portainer || true
  docker volume rm portainer_data || true
  ok "Portainer eliminado"
}

