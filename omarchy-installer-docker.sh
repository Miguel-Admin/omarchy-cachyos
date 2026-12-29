#!/usr/bin/env bash
#
# omarchy-installer-docker.sh — Instalación de Omarchy + Administrador del Sistema + OpenCode + Docker
# Script principal para instalar Omarchy en CachyOS/Arch y gestionar el sistema y OpenCode.
#
# Este script incluye todo lo de omarchy-installer.sh más la gestión de Docker
# y contenedores (Portainer, lazydocker, bases de datos).
#
# Uso:
#   ./omarchy-installer-docker.sh              # Instalación completa
#   ./omarchy-installer-docker.sh --dry-run    # Simular instalación
#   ./omarchy-installer-docker.sh --help       # Mostrar ayuda
#   ./omarchy-installer-docker.sh status       # Mostrar estado del sistema
#   ./omarchy-installer-docker.sh hardware     # Mostrar perfil de hardware
#   ./omarchy-installer-docker.sh docker-install   # Instalar Docker y herramientas
#   ./omarchy-installer-docker.sh docker-start <nombre>   # Iniciar contenedor
#   ./omarchy-installer-docker.sh docker-stop <nombre>    # Detener contenedor
#   ./omarchy-installer-docker.sh portainer-install       # Instalar Portainer
#
# Instalación completa de Omarchy:
#   - Añade el repositorio [omarchy] a /etc/pacman.conf
#   - Importa y firma la clave de firma de Omarchy
#   - Instala el meta-paquete omarchy (Hyprland, Quickshell, temas, settings…)
#   - Despliega configuraciones de usuario en ~/.config
#   - Configura idioma (es/es-MX/es_ES.UTF-8) y teclado (es)
#   - Habilita servicios de Omarchy
#   - Protege el arranque (hooks de Limine desactivados, identidad /etc)
#   - Adaptaciones de hardware (microcode, GPU, fstrim, energía)
#   - Entrada de sesión y reconstrucción de initramfs
#
# Docker:
#   - Instala Docker, docker-compose, docker-buildx
#   - Habilita docker.socket
#   - Gestión de contenedores (start, stop, restart, logs, prune)
#   - Portainer (interfaz web) y lazydocker (TUI)
#
# Ejecuta como usuario normal con sudo (nunca como root). Idempotente.
# Compatible con `curl … | bash` y con `./script.sh`.
#
# Fuente: https://github.com/omacom/omarchy (Omarchy es MIT)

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
CHANNEL="stable"
LANGUAGE_CODE="es"
FULL=0
FORCE_CONFIG=0
FORCE_REINSTALL=0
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
  --force-reinstall            Reinstalación completa: fuerza --force-config, reinstala paquetes, reconfigura SDDM/auto-inicio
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

Este script instala Omarchy, configura el administrador del sistema y OpenCode,
e incluye gestión de Docker y contenedores.

Para solo Omarchy (sin Docker), usa omarchy-installer.sh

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
    # shellcheck disable=SC1091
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

  if ! id -nG | tr ' ' '\n' | grep -qx wheel || true; then
    warn "El usuario '$(id -un)' no está en el grupo 'wheel' (sudo puede no funcionar)."
  fi

  if [[ -e /var/lib/pacman/db.lck ]]; then
    die "Hay una transacción de pacman en progreso (/var/lib/pacman/db.lck). Inténtalo más tarde."
  fi

  if (( DRY_RUN == 0 )); then
    info "Solicitando acceso sudo…"
    if ! sudo -n -v 2>/dev/null; then
      warn "sudo no está disponible sin interacción (sin tty o sin NOPASSWD)."
      warn "Algunas operaciones de sistema requerirán sudo manual."
    fi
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
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    local virt_output
    virt_output=$(systemd-detect-virt 2>/dev/null) || virt_output="none"
    if [[ -n "$virt_output" && "$virt_output" != "none" ]]; then
      hw_vm="$virt_output"
    fi
  fi
  if command -v bootctl >/dev/null 2>&1 && timeout 2 bootctl status 2>/dev/null | grep -q "Secure Boot: enabled"; then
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
  "${SUDO[@]}" mkdir -p "$(dirname "$HARDWARE_TXT")" || warn "No se pudo crear $(dirname "$HARDWARE_TXT")"

  # Write to temp file first, then copy with sudo (avoids permission errors).
  local temp_file
  temp_file=$(mktemp 2>/dev/null) || die "No se pudo crear archivo temporal para el perfil de hardware"
  {
    echo "CPU: ${hw_cpu_vendor} ${hw_cpu_model} (${hw_cpu_threads} hilos)"
    echo "CPU flags: ${hw_cpu_flags}"
    echo "RAM: ${hw_ram_gib} GiB   Swap: ${hw_swap_gib} GiB   ZRAM: ${hw_zram_gib} GiB"
    echo "GPU: ${hw_gpu} (vendor: ${hw_gpu_vendor})"
    echo "Laptop: ${hw_is_laptop}   TRIM: ${hw_trim_capable}   VM: ${hw_vm}"
    echo "Secure Boot: ${hw_secure_boot}   TLP: ${hw_tlp_active}"
    echo "Detectado: $(date -Is)"
  } > "$temp_file"

  "${SUDO[@]}" cp "$temp_file" "$HARDWARE_TXT" || warn "No se pudo copiar el perfil de hardware"
  "${SUDO[@]}" chmod 644 "$HARDWARE_TXT" || true
  rm -f "$temp_file" 2>/dev/null || true

  ok "Perfil de hardware guardado en $HARDWARE_TXT"
}

# Safe hardware adaptations: microcode, GPU drivers, fstrim, power profiles.
safe_auto_adapt() {
  # Microcode on bare-metal (never VMs).
  if [[ $hw_vm == "none" ]]; then
    local ucode=""
    [[ $hw_cpu_vendor == "GenuineIntel" ]] && ucode="intel-ucode"
    [[ $hw_cpu_vendor == "AuthenticAMD" ]] && ucode="amd-ucode"
    if [[ -n $ucode ]] && ! pacman -Qq "$ucode" >/dev/null 2>&1; then
      info "Instalando microcode de CPU ($ucode)…"
      pacman_do -S --needed --noconfirm "$ucode" || warn "No se pudo instalar $ucode"
    fi
  fi

  # Intel/AMD GPU userspace if missing (never touch NVIDIA).
  if [[ $hw_vm != "none" ]]; then
    :
  elif [[ $hw_gpu_vendor == "intel" ]]; then
    for p in mesa vulkan-intel intel-media-driver; do
      pacman -Qq "$p" >/dev/null 2>&1 || pacman_do -S --needed --noconfirm "$p" || warn "No se pudo instalar $p"
    done
  elif [[ $hw_gpu_vendor == "amd" ]]; then
    for p in mesa vulkan-radeon libva-mesa-driver; do
      pacman -Qq "$p" >/dev/null 2>&1 || pacman_do -S --needed --noconfirm "$p" || warn "No se pudo instalar $p"
    done
  fi

  # TRIM fstrim.timer if SSD.
  if (( hw_trim_capable )) && ! systemctl is-enabled fstrim.timer >/dev/null 2>&1; then
    info "Habilitando fstrim.timer (SSD detectado)…"
    run_mut "${SUDO[@]}" systemctl enable fstrim.timer || warn "No se pudo habilitar fstrim.timer"
  fi

  # Laptop power: TLP vs power-profiles-daemon mutual exclusion.
  if (( hw_is_laptop )); then
    if (( hw_tlp_active )); then
      info "TLP ya activo — dejando la gestión de energía sin cambios."
    elif systemctl cat power-profiles-daemon >/dev/null 2>&1; then
      run_mut "${SUDO[@]}" systemctl enable power-profiles-daemon || warn "No se pudo habilitar power-profiles-daemon"
    fi
  fi

  # Low RAM recommendation.
  if (( hw_low_ram )); then
    warn "Poca RAM (${hw_ram_gib} GiB < 8): paquetes opcionales pesados omitidos; systemd-oomd habilitado."
    warn "Considera zram/swap (actualmente: ${hw_swap_gib} GiB swap, ${hw_zram_gib} GiB zram)."
  fi

  if [[ $hw_vm != "none" ]]; then
    info "Ejecutando en una VM ($hw_vm): microcode/GPU/trim/adaptaciones omitidas."
  fi
}

# Detect pre-existing Limine install (its wrapper or config).
LIMINE_PREINSTALLED=0
if [[ -e /etc/default/limine || -x /usr/local/bin/mkinitcpio ]]; then
  LIMINE_PREINSTALLED=1
fi

# Save pristine /etc identity backups ONCE, before any pacman transaction.
save_identity_backups() {
  (( DRY_RUN )) && { printf '%s[dry-run]%s se guardarían copias de identidad /etc en %s\n' "$C_YELLOW" "$C_OFF" "/var/lib/omarchy-cachyos/original-etc"; return; }
  "${SUDO[@]}" mkdir -p "/var/lib/omarchy-cachyos/original-etc" "/var/lib/omarchy-cachyos/backups"
  local f
  for f in os-release security/faillock.conf nsswitch.conf plymouth/plymouthd.conf skel/.bashrc; do
    if [[ -e "/etc/$f" && ! -e "/var/lib/omarchy-cachyos/original-etc/$f" ]]; then
      "${SUDO[@]}" mkdir -p "$(dirname "/var/lib/omarchy-cachyos/original-etc/$f")"
      "${SUDO[@]}" cp -a "/etc/$f" "/var/lib/omarchy-cachyos/original-etc/$f"
    fi
  done
  for f in cups/cups-files.conf cups/cups-browsed.conf limine-snapper-sync.conf; do
    if [[ -e "/etc/$f" && ! -e "/var/lib/omarchy-cachyos/original-etc/$f" ]]; then
      "${SUDO[@]}" mkdir -p "$(dirname "/var/lib/omarchy-cachyos/original-etc/$f")"
      "${SUDO[@]}" cp -a "/etc/$f" "/var/lib/omarchy-cachyos/original-etc/$f"
    fi
  done
  ok "Copias de identidad guardadas en /var/lib/omarchy-cachyos/original-etc/"
}

restore_identity() {
  (( DRY_RUN )) && { printf '%s[dry-run]%s se restaurarían los archivos de identidad /etc desde /var/lib/omarchy-cachyos/original-etc\n' "$C_YELLOW" "$C_OFF"; return; }
  local f
  for f in os-release security/faillock.conf nsswitch.conf plymouth/plymouthd.conf skel/.bashrc; do
    if [[ -e "/var/lib/omarchy-cachyos/original-etc/$f" ]]; then
      "${SUDO[@]}" rm -f "/etc/$f"
      "${SUDO[@]}" cp -a "/var/lib/omarchy-cachyos/original-etc/$f" "/etc/$f"
    fi
  done
  for f in cups/cups-files.conf cups/cups-browsed.conf limine-snapper-sync.conf; do
    if [[ -e "/var/lib/omarchy-cachyos/original-etc/$f" && -e "/etc/$f" ]]; then
      "${SUDO[@]}" rm -f "/etc/$f"
      "${SUDO[@]}" cp -a "/var/lib/omarchy-cachyos/original-etc/$f" "/etc/$f"
    fi
  done
  ok "Identidad de CachyOS restaurada (os-release, nsswitch, faillock, plymouth, skel)"
}

snapshot_nvram() {
  (( DRY_RUN )) && return 0
  command -v efibootmgr >/dev/null 2>&1 || return 0
  NVRAM_BEFORE=$(efibootmgr 2>/dev/null | awk -F: '/^Boot[0-9A-Fa-f]{4}/{gsub(/\*/,""); print $1}' | sort || true)
}

check_new_nvram_entries() {
  (( DRY_RUN )) && return 0
  command -v efibootmgr >/dev/null 2>&1 || return 0
  local now
  now=$(efibootmgr 2>/dev/null | awk -F: '/^Boot[0-9A-Fa-f]{4}/{gsub(/\*/,""); print $1}' | sort || true)
  local id
  while read -r id; do
    [[ -n $id ]] || continue
    if ! grep -qx "$id" <<< "$NVRAM_BEFORE" 2>/dev/null; then
      warn "Nueva entrada de NVRAM: $id"
      warn "Elimina con: sudo efibootmgr -b ${id#Boot} -B"
    fi
  done <<< "$now"
}

# --------------------------------------------- private HookDir pacman calls --
# Todas las llamadas pacman -S / -Sy usan pacman_do(), que usa un HookDir
# privado (directorio temporal en /tmp) para que nuestras transacciones no
# disparen hooks de terceros (Limine, sbctl, …). En --dry-run no se crea nada.
PACMAN_HOOK_DIR=""
PACMAN_PRIVATE_CFG=""

build_pacman_private_cfg() {
  (( DRY_RUN )) && return 0
  PACMAN_HOOK_DIR=$(mktemp -d /tmp/omarchy-cachyos-hooks.XXXXXX)
  PACMAN_PRIVATE_CFG=$(mktemp /tmp/omarchy-cachyos-pacman.XXXXXX)
  trap '[[ -n "${PACMAN_HOOK_DIR:-}" ]] && rm -rf "$PACMAN_HOOK_DIR"; [[ -n "${PACMAN_PRIVATE_CFG:-}" ]] && rm -f "$PACMAN_PRIVATE_CFG"' EXIT
  {
    # Copiamos el contenido completo de /etc/pacman.conf en lugar de usar
    # Include, para que HookDir quede en su propia sección [options] al final
    # y no quede atrapado dentro de la última sección de pacman.conf (p. ej.
    # [omarchy]) cuando ese archivo no termine en newline.
    cat /etc/pacman.conf
    # Asegurar newline al final antes de agregar nuestra sección.
    echo
    echo "[options]"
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

# ------------------------------------------------------------ boot guards --
install_limine_default_guard() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se instalaría la guardia de Limine en /etc/default/limine\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  local limine_cfg="/etc/default/limine"
  local target_os_name="CachyOS"
  local enable_uki=""
  local kernel_cmdline=""
  if [[ -f $limine_cfg ]]; then
    source "$limine_cfg" 2>/dev/null || true
    target_os_name="${TARGET_OS_NAME:-$target_os_name}"
    enable_uki="${ENABLE_UKI:-$enable_uki}"
    kernel_cmdline="${KERNEL_CMDLINE[default]:-$kernel_cmdline}"
  fi
  local limine_guard="/etc/default/limine.omarchy-guard"
  local block=$'\n'"# >>> omarchy-cachyos limine guard >>>"$'\n'"TARGET_OS_NAME=\"${target_os_name}\""$'\n'"ENABLE_UKI=\"${enable_uki}\""$'\n'"KERNEL_CMDLINE[default]=\"${kernel_cmdline}\""$'\n'"# <<< omarchy-cachyos limine guard <<<"
  if ! grep -q '^# >>> omarchy-cachyos limine guard >>>' "$limine_cfg" 2>/dev/null; then
    printf '%b\n' "$block" | "${SUDO[@]}" tee -a "$limine_cfg" >/dev/null
    ok "Guardia de Limine instalada (valores previos preservados)."
  else
    ok "Guardia de Limine ya presente en /etc/default/limine."
  fi
}

install_nonlimine_boot_tool() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se crearía /usr/local/bin/omarchy-cachyos-nonlimine-boot\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  local script="/usr/local/bin/omarchy-cachyos-nonlimine-boot"
  if [[ -e $script ]]; then
    ok "Herramienta de arranque non-limine ya existe en $script"
  else
    "${SUDO[@]}" tee "$script" >/dev/null <<'BOOT_TOOL'
#!/usr/bin/env bash
set -euo pipefail
if [[ -e /usr/local/bin/mkinitcpio ]]; then
  rm -f /usr/local/bin/mkinitcpio
fi
echo "Herramienta de arranque non-limine instalada en $script"
BOOT_TOOL
    "${SUDO[@]}" chmod +x "$script"
    ok "Herramienta de arranque non-limine instalada en $script"
  fi
}

apply_snapper_guard() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se aplicaría la guardia de snapper (limine-snapper-sync)\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  if (( LIMINE_PREINSTALLED == 0 )); then
    if command -v snapper >/dev/null 2>&1; then
      local snapper_cfg="/etc/limine-snapper-sync.conf"
      if [[ -f $snapper_cfg ]]; then
        "${SUDO[@]}" sed -i 's/^SNAPPER_CONFIG_NAME=.*/SNAPPER_CONFIG_NAME="omarchy-cachyos-nonlimine-disabled"/' "$snapper_cfg" || true
        ok "Guardia de snapper aplicada (SNAPPER_CONFIG_NAME definida)."
      else
        printf 'SNAPPER_CONFIG_NAME="omarchy-cachyos-nonlimine-disabled"\n' | "${SUDO[@]}" tee "$snapper_cfg" >/dev/null
        ok "Guardia de snapper creada (el archivo de config no existía)."
      fi
      "${SUDO[@]}" systemctl mask limine-snapper-sync.service || true
      ok "limine-snapper-sync.service enmascarado."
    fi
  fi
}

NOOP_HOOK_BODY=$(cat <<'NOOP_HOOK_EOF'
[Trigger]
Type = Package
Operation = Install
Operation = Upgrade
Target = *

[Action]
Description = Deshabilitado por omarchy-cachyos (capa segura para el arranque de CachyOS)
When = PostTransaction
Exec = /bin/true
NOOP_HOOK_EOF
)

plant_noop_hook() {
  local name="$1"
  local dest="/etc/pacman.d/hooks/$name"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se plantaría un override no-op para %s en /etc/pacman.d/hooks\n' "$C_YELLOW" "$C_OFF" "$name"
  else
    "${SUDO[@]}" mkdir -p /etc/pacman.d/hooks
    printf '%s\n' "$NOOP_HOOK_BODY" | "${SUDO[@]}" tee "$dest" >/dev/null
  fi
}

plant_boot_guards() {
  # Hooks cuya ruta /etc no es propiedad de ningún paquete: seguros de pre-plantar.
  plant_noop_hook 80-limine-efi-deploy.hook      # limine-install -> ESP/NVRAM
  plant_noop_hook 90-omarchy-boot-splash.hook    # reconstrucción de imagen de arranque
  plant_noop_hook 91-omarchy-initcpio-rebuild.hook  # sincronización initramfs omarchy
  plant_noop_hook 99-omarchy-limine.hook         # copia BOOTX64.EFI en actualización de limine
}

restore_boot_stack() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se protegería la pila de arranque (limine_preinstalled=%s)\n' "$C_YELLOW" "$C_OFF" "$LIMINE_PREINSTALLED"
    return
  fi

  if (( LIMINE_PREINSTALLED == 0 )); then
    # Non-Limine path: restaurar el flujo de arranque stock de CachyOS/Arch.
    local std_hook=/usr/share/libalpm/hooks/90-mkinitcpio-install.hook
    if [[ -r $std_hook ]]; then
      "${SUDO[@]}" cp "$std_hook" /etc/pacman.d/hooks/90-mkinitcpio-install.hook
      ok "Hook de pacman mkinitcpio stock restaurado"
    fi
    if [[ -e /usr/local/bin/mkinitcpio ]]; then
      "${SUDO[@]}" rm -f /usr/local/bin/mkinitcpio
      ok "Eliminado el wrapper /usr/local/bin/mkinitcpio"
    fi
  else
    install_limine_default_guard
  fi

  # Deshabilitar TODOS los hooks de Omarchy en mkinitcpio.conf.d
  # (no solo 00-omarchy-hooks.conf, sino todos: omarchy_hooks.conf,
  # omarchy_compression.conf, omarchy_mount_events.conf, omarchy_uconsole.conf,
  # omarchy-snapshot-overlay.conf, omarchy-restore.conf, etc.)
  local disabled_any=0
  for f in /etc/mkinitcpio.conf.d/omarchy*.conf; do
    [[ -e $f ]] || continue
    if [[ ! -e $f.omarchy-cachyos-disabled ]]; then
      "${SUDO[@]}" mv "$f" "$f.omarchy-cachyos-disabled"
      ok "Hook de Omarchy deshabilitado: $(basename "$f")"
      disabled_any=1
    fi
  done
  (( disabled_any == 0 )) && ok "No hay hooks de Omarchy para deshabilitar en mkinitcpio.conf.d"

  # Asegurar hook 'systemd' en /etc/mkinitcpio.conf si usa btrfs/encrypt
  local root_fstype
  root_fstype=$(findmnt -no FSTYPE / 2>/dev/null || echo "")
  if [[ $root_fstype == "btrfs" ]] || grep -q 'encrypt' /etc/mkinitcpio.conf 2>/dev/null; then
    if ! grep -q '^HOOKS=.*\bsystemd\b' /etc/mkinitcpio.conf 2>/dev/null; then
      info "Añadiendo hook 'systemd' a /etc/mkinitcpio.conf (requerido para $root_fstype/encrypt)..."
      "${SUDO[@]}" sed -i 's/^HOOKS=(\(.*\))/HOOKS=(\1 systemd)/' /etc/mkinitcpio.conf || \
        "${SUDO[@]}" sed -i 's/^HOOKS=(\(.*\)filesystems\(.*\))/HOOKS=(\1systemd filesystems\2)/' /etc/mkinitcpio.conf || \
        warn "No se pudo añadir hook systemd automáticamente"
    fi
  fi

  plant_boot_guards

  if command -v efibootmgr >/dev/null 2>&1; then
    local limine_entries
    limine_entries=$(efibootmgr 2>/dev/null | grep -i "limine" || true)
    if [[ -n $limine_entries ]]; then
      warn "Entradas de Limine encontradas en el orden de arranque NVRAM:"
      printf '%s\n' "$limine_entries" >&2
      warn "Elimínalas con: sudo efibootmgr -b <Boot####> -B"
    fi
  fi
}

# ----------------------------------------------------------- identity hook --
install_identity_hook() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se instalarían /usr/local/bin/omarchy-cachyos-restore-identity + hook PostTransaction\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  "${SUDO[@]}" tee /usr/local/bin/omarchy-cachyos-restore-identity >/dev/null <<'IDENTITY_SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
ID=/var/lib/omarchy-cachyos/original-etc
[[ -d $ID ]] || exit 0
for f in os-release security/faillock.conf nsswitch.conf plymouth/plymouthd.conf skel/.bashrc; do
  if [[ -e "$ID/$f" ]]; then
    rm -f "/etc/$f"
    cp -a "$ID/$f" "/etc/$f"
  fi
done
for f in cups/cups-files.conf cups/cups-browsed.conf limine-snapper-sync.conf; do
  if [[ -e "$ID/$f" && -e "/etc/$f" ]]; then
    rm -f "/etc/$f"
    cp -a "$ID/$f" "/etc/$f"
  fi
done
IDENTITY_SCRIPT
  "${SUDO[@]}" chmod 0755 /usr/local/bin/omarchy-cachyos-restore-identity
  "${SUDO[@]}" tee /etc/pacman.d/hooks/zz-omarchy-cachyos-identity.hook >/dev/null <<'IDENTITY_HOOK'
[Trigger]
Type = Package
Operation = Install
Operation = Upgrade
Target = omarchy-settings

[Action]
Description = Restaurar archivos de identidad de CachyOS tras omarchy-settings
When = PostTransaction
Exec = /usr/local/bin/omarchy-cachyos-restore-identity
IDENTITY_HOOK
  ok "Hook de restauración de identidad persistente instalado"
}

# ---------------------------------------------------------------- qt fix ---
install_qt_fix() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se instalarían /usr/local/bin/omarchy-cachyos-qt-fix + hook PostTransaction\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  local qtver
  qtver=$(pacman -Q qt6-declarative 2>/dev/null | awk '{print $2}' || echo "")
  if [[ -n $qtver ]] && [[ $(vercmp "$qtver" 6.12) -lt 0 ]]; then
    ok "qt6-declarative $qtver < 6.12: el fix de Qt no es necesario todavía."
  fi
  "${SUDO[@]}" tee /usr/local/bin/omarchy-cachyos-qt-fix >/dev/null <<'QT_FIX_SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
SHELL_DIR=/usr/share/omarchy/shell
[[ -d $SHELL_DIR ]] || exit 0
grep -rl '^import QtQuick[[:space:]]*$' "$SHELL_DIR" --include='*.qml' 2>/dev/null | while IFS= read -r f; do
  sed -i 's/^import QtQuick[[:space:]]*$/import QtQuick 6.11/' "$f"
done
svc="$SHELL_DIR/plugins/lock/Service.qml"
if [[ -r $svc ]] && ! grep -q 'omarchy-cachyos: release session lock first' "$svc"; then
  if grep -q 'lockRequested = false' "$svc" && grep -q 'sessionLock.locked = false' "$svc"; then
    perl -0pi -e 's/(\{\s*\n)(\s*)(lockRequested = false)/$1$2sessionLock.locked = false \/\/ omarchy-cachyos: release session lock first\n$2$3/' "$svc"
  fi
fi
QT_FIX_SCRIPT
  "${SUDO[@]}" chmod 0755 /usr/local/bin/omarchy-cachyos-qt-fix
  "${SUDO[@]}" tee /etc/pacman.d/hooks/zz-omarchy-cachyos-qt-fix.hook >/dev/null <<'QT_FIX_HOOK'
[Trigger]
Type = Package
Operation = Install
Operation = Upgrade
Target = omarchy
Target = qt6-declarative

[Action]
Description = Volver a aplicar el fix omarchy-cachyos Qt/Quickshell
When = PostTransaction
Exec = /usr/local/bin/omarchy-cachyos-qt-fix
QT_FIX_HOOK
  "${SUDO[@]}" /usr/local/bin/omarchy-cachyos-qt-fix || warn "qt-fix reportó problemas (no fatal)"
  ok "Fix Qt 6.12 + pantalla de bloqueo instalado"
}

# ----------------------------------------------------------- hooks dropin --
# Captura los HOOKS ORIGINALES de /etc/mkinitcpio.conf ANTES de que Omarchy
# instale sus hooks, y los protege en zz-omarchy-cachyos-hooks.conf con
# el hook 'systemd' forzado (requerido para btrfs/snapper).
install_hooks_dropin() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s se capturarían los HOOKS originales y se escribiría zz-omarchy-cachyos-hooks.conf con systemd\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  local tmp_load
  tmp_load=$(mktemp /tmp/omarchy-cachyos-mkinitcpio-load.XXXXXX)
  trap 'rm -f "${tmp_load:-}"' RETURN
  # Leer SOLO /etc/mkinitcpio.conf (ignorar .conf.d que ya pueden tener hooks de Omarchy)
  cat /etc/mkinitcpio.conf 2>/dev/null > "$tmp_load" || true
  local hooks_val
  hooks_val=$(bash -c "source '$tmp_load' 2>/dev/null; printf '%q' \"\${HOOKS[@]-}\"" || true)
  rm -f "$tmp_load"

  # Asegurar que 'systemd' esté en los hooks (requerido para btrfs/snapper/encrypt)
  if [[ -n $hooks_val && $hooks_val != "()" ]]; then
    # Convertir a array, añadir systemd si no está, volver a string
    local hooks_array
    eval "hooks_array=($hooks_val)"
    local has_systemd=0
    for h in "${hooks_array[@]}"; do
      [[ $h == "systemd" ]] && has_systemd=1
    done
    if (( has_systemd == 0 )); then
      # Insertar systemd antes de 'filesystems' (posición típica)
      local new_hooks=()
      for h in "${hooks_array[@]}"; do
        if [[ $h == "filesystems" && ${#new_hooks[@]} -gt 0 ]]; then
          new_hooks+=("systemd")
        fi
        new_hooks+=("$h")
      done
      # Si no había filesystems, añadir al final
      if (( has_systemd == 0 )); then
        new_hooks+=("systemd")
      fi
      hooks_val=$(printf '%q' "${new_hooks[@]}")
    fi

    "${SUDO[@]}" tee /etc/mkinitcpio.conf.d/zz-omarchy-cachyos-hooks.conf >/dev/null <<HOOKS_DROPIN
# >>> omarchy-cachyos >>>
HOOKS=($hooks_val)
# <<< omarchy-cachyos <<<
HOOKS_DROPIN
    ok "HOOKS de mkinitcpio protegidos (con systemd) en zz-omarchy-cachyos-hooks.conf"
  else
    warn "No se pudieron capturar los HOOKS originales; no se escribió el drop-in zz-."
  fi
}

# ------------------------------------------------------- omarchy keyring ---
# Claves públicas de firma del repositorio de paquetes de Omarchy, copiadas
# textualmente del paquete omarchy-keyring (/usr/share/pacman/keyrings/omarchy.gpg).
# Solo claves públicas — seguras de redistribuir. Si Omarchy rota claves,
# actualiza este bloque (o vuelve a ejecutar tras instalar omarchy-keyring y
# ejecutar `sudo pacman-key --populate`).
OMARCHY_KEYRING=$(cat <<'OMARCHY_KEYRING_EOF'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEaLAsIhYJKwYBBAHaRw8BAQdAYmKmrWMlfpdIPh3QzvEMzzxdNd/kqDl/Bj8H
mCavKji0Gk9tYXJjaHkgPHBrZ3NAb21hcmNoeS5vcmc+iJAEExYKADgWIQRA37Yw
/0K8/7BHBGzwE07mgMrFcQUCaLAsIgIbAwULCQgHAgYVCgkICwIEFgIDAQIeAQIX
gAAKCRDwE07mgMrFcRF2AQCjjvjgju/kowkN69nenqqRnE+v2MrHmWh2wU0ugIt9
3gD/bXGugWc5J1vqoT+5aCnJAtfRRmHEfsrAiFgjduB+VA24OARosCwiEgorBgEE
AZdVAQUBAQdAJoU73WdgxE/pEYK5ofyRvQDs1IFRdfJHV9j4Jm+tuDUDAQgHiHgE
GBYKACAWIQRA37Yw/0K8/7BHBGzwE07mgMrFcQUCaLAsIgIbDAAKCRDwE07mgMrF
cYXsAQC5eBEGK0xKsGwtnDDVeNAapx32dpvLgJ94W4DtIpdLlwEA85cSsTiBMuGy
6kwYmHzqw7oFx3VYGXdMNl0SMKzvJA4=
=G7wU
-----END PGP PUBLIC KEY BLOCK-----

-----BEGIN PGP PUBLIC KEY BLOCK-----

xsFNBGsR7A4BEADqURYkB8Ow7G6NmbGqR25u7GHBZJLPMLtC24o0XDS4/ifYKFve
u8XUkV0jXTL8N4jftNdw1hJ8WjWz6TGuq77dtLbhgMMXAzqkvBtiogTTuDb8qIRJ
5xY0frEY2aGzX6W8szDp5qAzNt6Dag7fgeiWnO/jo+2jsYMc3VJ4QYiUKjxMTP5D
UkIJHGy3eG/8HiK+4NPPcGgsw5yrD2NuN5w6ClRIksWY9yX8j+Zhw9//z5vXWP79
+x4TUlMMQdvolprNcsHw57EawLwfm06+k+xgDXJl9XcIWHX62OIwCkNz5eU2V8Zv
48rJO58fOgnc1wFHkUmwjAQgPB2Ot6rwBTLsD7Qx1ogksNGSpHCS9KH3SREJezLx
/ByQ+TU/OUBKhHNZiw5iggav8qIZ3xdCqu6vU3r8QlEX/eq9cgy5t/G18I70hU3f
FX6SBaCXuYap4lRl/rKOfFkb78v4T8yeKd7Uihogra3pT7DRqzYcte86JiesHieg
yJS/hqv6cLijvv4gfBYy3zvkQNA2kqovzdqPsSYzs/pWTRPhOeiOLTAz9Hsnkwg1
aIdR3rz4nChqujXtpFtTvqv+eDVMjV+yLTvjA37IpzGTmWWIeOPz5b7MY8Ztr2pB
N0lFqVz9KyVLS0rAaYFNvmGMoeW21uBWaXUgWQvAxthddbrjE5vAZDUOJwARAQAB
zTVPbWFyY2h5IFBhY2thZ2UgU2lnbmluZyBLZXkgKDIwMjYpIDxwa2dzQG9tYXJj
aHkub3JnPsLBeQQTAQoALQWCaxHsDgkQhCH2vHmLYTICGQECmwMWIQQMNw9uhCyV
znJKZR+EIfa8eYthMgAA3QEP/jxeAArTwu05uqfq2D93GcSry8MqUlpdvA6w7fpj
yyj+w6w2dfe0o7n7dnn1s9BugKZHV6c2sWO9esc30gwFdaS2tuPAWMJBnq5mKsYf
gUuFu1ApBHAtEqOd1PWpVuH6W/EbaFbAmNtSHl/+AaM9QnwgXmKGq/Bl2vEVNi88
zmSWLvJwBWis1dhp1yrYhZu5A5LZkriaScQ3Nksy6J59q+NPpATZ6lYEcKCuiNty
xJByNIzJd4aN7gGzGPrGyNeD5onLNUTMnWh9oLjiJnxX70KoQjpydYR1ez0eHZej
6guazwJ6IlGD46i56GKI0xfQMEtn679NfHafhsIYfPEh7pNwq4H1MXzU7UDi9CwX
kjZF5cKsj6pnv1JPQCymaAZmeILxgryh2d0UE+SsPwmOTlKihZkNXWRlzi7ohpVu
HQYQ6g+2WxixqZ3+4KKcotY9jDlXyU1DQt7bVcPurq3PpisgBNp0dRN/zNvSQyQN
vzBqup85s8Js8fo30sbJCA/M0qCtLnuIfw9EOZl/s74jp1fSjzzsgC+OigzGte60
5EmW1EljidHbfQMNmoegBAqFA2oGecaDTuF6y10R4OyiXD4gL/BCAFekPr4QKFnR
vCcHL0dNddPasyDu36Ry1iCUzH4K9shoXI+xM7IRDhSoOoMulOIhBTyLRL6QQJwl
SA7O
=eLzf
-----END PGP PUBLIC KEY BLOCK-----
OMARCHY_KEYRING_EOF
)

# Huellas maestras de cada clave "Omarchy" en el keyring de pacman.
omarchy_key_fprs() {
  "${SUDO[@]}" gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys 2>/dev/null | awk -F: '
    $1 == "pub" { fpr = "" }
    $1 == "fpr" && fpr == "" { fpr = $10 }
    $1 == "uid" && $10 ~ /Omarchy/ && fpr != "" { print fpr }
  '
}

# ------------------------------------------------------- CLI mode --
cli_mode() {
  # --dry-run puede pasarse a cualquier comando CLI
  for _arg in "$@"; do
    [[ $_arg == "--dry-run" ]] && DRY_RUN=1
  done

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
    docker-install)
      docker_install "$@"
      ;;
    docker-start)
      docker_start "$2"
      ;;
    docker-stop)
      docker_stop "$2"
      ;;
    docker-restart)
      docker_restart "$2"
      ;;
    docker-logs)
      docker_logs "$2"
      ;;
    docker-prune)
      docker_prune "${2:-}"
      ;;
    docker-tui)
      docker_tui
      ;;
    portainer-install)
      portainer_install
      ;;
    portainer-remove)
      portainer_remove
      ;;
    opencode-install)
      info "Instalando OpenCode…"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s instalaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      if ! command -v omarchy >/dev/null 2>&1; then
        warn "Omarchy no está instalado. Instalando omarchy primero…"
        pacman_do -S --needed --noconfirm omarchy
      fi
      pacman_do -S --needed --noconfirm omarchy/opencode || warn "La instalación de OpenCode falló"
      ok "OpenCode instalado"
      ;;
    opencode-update)
      info "Actualizando OpenCode…"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s actualizaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      pacman_do -S --needed --noconfirm omarchy/opencode || warn "La actualización de OpenCode falló"
      ok "OpenCode actualizado"
      ;;
    opencode-remove)
      info "Eliminando OpenCode…"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s eliminaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      pacman_do -Rns omarchy/opencode || warn "La eliminación de OpenCode falló"
      ok "OpenCode eliminado"
      ;;
    opencode-auth)
      info "Autenticando con OpenCode…"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s ejecutaría opencode auth login\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      opencode auth login || warn "La autenticación de OpenCode falló"
      ok "OpenCode autenticado"
      ;;
    opencode-list)
      info "Listando instalaciones de OpenCode…"
      if command -v opencode >/dev/null 2>&1; then
        type -a opencode 2>/dev/null | grep -v '^/usr/bin/omarchy-install-ai-cli$' | head -5
      else
        warn "El comando opencode no se encontró"
      fi
      ;;
    opencode-set-default)
      info "Estableciendo OpenCode como agente por defecto…"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s establecería OpenCode como agente por defecto\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      if omarchy-default-agent --select opencode; then
        ok "OpenCode establecido como agente por defecto"
      else
        warn "Fallo al establecer OpenCode como agente por defecto. Revisa la salida de omarchy-default-agent."
      fi
      ;;
    opencode-launch)
      info "Iniciando OpenCode…"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s iniciaría opencode\n' "$C_YELLOW" "$C_OFF"
        return
      fi
      opencode launch || warn "Fallo al iniciar OpenCode"
      ok "OpenCode iniciado"
      ;;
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
  info "Iniciando instalación de Omarchy…"

  # Preflight checks
  preflight

  # Hardware detection (automatic resource manager)
  detect_hardware
  print_hardware_summary
  save_hardware_profile
  save_identity_backups
  snapshot_nvram

  # ----------------------------------------------------- 1. pacman repo -----
  REPO_URL="https://pkgs.omarchy.org/$CHANNEL"

  info "Comprobando repositorio de paquetes de Omarchy ($REPO_URL/x86_64)…"
  if (( DRY_RUN == 0 )); then
    # GET con rango en lugar de HEAD: algunos proxies/CDN rechazan HEAD.
    curl -fsS --max-time 15 -r 0-0 -o /dev/null "$REPO_URL/x86_64/omarchy.db" \
      || die "No se puede alcanzar $REPO_URL — revisa tu red."
  fi

  # Confirmation
  if (( ASSUME_YES == 0 && DRY_RUN == 0 )); then
    if [[ -t 0 ]]; then
      printf '%s' "Esto añadirá el repositorio de Omarchy e instalará el escritorio Omarchy en $DISTRO_NAME. ¿Continuar? [y/N] "
      read -r ANSWER || ANSWER=n
      [[ ${ANSWER,,} == y* || ${ANSWER,,} == si* ]] || die "Abortado."
    else
      die "Ejecución sin tty requiere --yes o --dry-run"
    fi
  fi

  info "Configurando repositorio de pacman…"

  if (( DRY_RUN == 0 )); then
    if ! grep -q '^\[omarchy\]' /etc/pacman.conf; then
      [[ -e /etc/pacman.conf.omarchy-cachyos.bak ]] || \
        run_mut "${SUDO[@]}" cp -p /etc/pacman.conf /etc/pacman.conf.omarchy-cachyos.bak || warn "No se pudo hacer copia de seguridad de /etc/pacman.conf"
      if [[ -n $(tail -c1 /etc/pacman.conf) ]]; then
        run_mut "${SUDO[@]}" sh -c 'echo >> /etc/pacman.conf' || warn "No se pudo añadir newline a /etc/pacman.conf"
      fi
      # $arch se mantiene literal (pacman lo expande); REPO_URL está en lista blanca.
      # shellcheck disable=SC2016
      printf '\n[omarchy]\nServer = %s/$arch\n' "$REPO_URL" | "${SUDO[@]}" tee -a /etc/pacman.conf >/dev/null || warn "No se pudo añadir [omarchy] a /etc/pacman.conf"
      ok "Repositorio [omarchy] añadido a /etc/pacman.conf"
    else
      ok "El repositorio [omarchy] ya está presente en /etc/pacman.conf"
      existing_server=$(awk '/^\[omarchy\]/{f=1;next} /^\[/{f=0} f && /^Server/{sub(/^Server *= */,""); print; exit}' /etc/pacman.conf)
      if [[ -n $existing_server && $existing_server != *"$CHANNEL"* ]]; then
        warn "El servidor [omarchy] existente ($existing_server) difiere del canal '$CHANNEL' — se deja sin cambios."
      fi
    fi
  else
    if grep -q '^\[omarchy\]' /etc/pacman.conf 2>/dev/null; then
      printf '%s[dry-run]%s el repo [omarchy] ya está en /etc/pacman.conf — se deja sin cambios\n' "$C_YELLOW" "$C_OFF"
    else
      # shellcheck disable=SC2016  # $arch debe permanecer literal, como en pacman.conf
      printf '%s[dry-run]%s se haría copia de seguridad de /etc/pacman.conf y se añadiría:\n  [omarchy]\n  Server = %s/$arch\n' "$C_YELLOW" "$C_OFF" "$REPO_URL"
    fi
  fi

  # ------------------------------------------------------ 2. keyring -------
  info "Verificando la clave de firma de Omarchy…"

  if (( DRY_RUN == 0 )); then
    if [[ -z $(omarchy_key_fprs || true) ]]; then
      key_file=$(mktemp /tmp/omarchy-keyring.XXXXXX)
      trap 'rm -f "${key_file:-}"' EXIT
      printf '%s\n' "$OMARCHY_KEYRING" > "$key_file"
      run_mut "${SUDO[@]}" pacman-key --add "$key_file" || warn "No se pudo añadir la clave (¿ya presente?)."
      rm -f "$key_file"
    fi

    fprs=$(omarchy_key_fprs || true)
    [[ -n $fprs ]] || die "La clave de firma de Omarchy no se encontró en el keyring de pacman — no se puede continuar."
    while read -r fpr; do
      [[ -n $fpr ]] || continue
      if "${SUDO[@]}" pacman-key --lsign-key "$fpr" >/dev/null 2>&1; then
        ok "Clave de Omarchy de confianza $fpr"
      else
        warn "No se pudo firmar localmente la clave $fpr — pacman podría rechazar paquetes de Omarchy."
      fi
    done <<< "$fprs"
  else
    printf '%s[dry-run]%s se importaría la clave embebida de Omarchy (si falta) y se firmaría localmente\n' "$C_YELLOW" "$C_OFF"
  fi

  # ------------------------------------------------- 3. protección de arranque ---
  # `omarchy` depende estrictamente de omarchy-boot -> limine + limine-mkinitcpio-hook.
  # Sus hooks de pacman desplegarían Limine en el ESP/NVRAM (posiblemente cambiando
  # lo que arranca esta máquina) y tomarían el control de las compilaciones de initramfs.
  # Se plantan overrides del mismo nombre en /etc/pacman.d/hooks — el man page dice
  # que los hooks en HookDirs posteriores tienen prioridad — así que la transacción
  # no puede tocar la pila de arranque. Los archivos /etc persisten tras las
  # actualizaciones de paquetes; vuelve a ejecutar este script tras grandes
  # actualizaciones para reafirmarlos.
  #
  # Nota: 90-mkinitcpio-install.hook es enviado por limine-mkinitcpio-hook como
  # archivo de configuración EN esa ruta /etc exacta, así que no se puede
  # pre-plantar (pacman rechazaría "file exists in filesystem"); se reemplaza
  # después de la transacción.

  info "Plantando overrides de pacman seguros para el arranque…"
  plant_boot_guards

  # ---------------------------------------------------------- 4. paquetes --
  info "Actualizando bases de datos sincronizadas de pacman…"
  pacman_do -Sy

  # xdg-user-dirs: el aprovisionamiento de primera ejecución (omarchy-provision-user)
  # lo necesita para crear ~/Documentos etc.; no es dependencia del meta-paquete omarchy.
  CORE_PKGS=(omarchy xdg-user-dirs)

  info "Instalando el núcleo de Omarchy (meta-paquete 'omarchy': Hyprland, Quickshell, temas, settings, …)…"
  local pkg_args=(-S --noconfirm)
  (( FORCE_REINSTALL )) && pkg_args+=(--overwrite='*') || pkg_args+=(--needed)
  pacman_do "${pkg_args[@]}" "${CORE_PKGS[@]}"

  if (( FULL )); then
    info "--full: instalando el resto de la lista base de paquetes de Omarchy…"
    pkg_list=/usr/share/omarchy/install/omarchy-base.packages
    warn "La lista base es la selección completa del ISO de Omarchy: puede REEMPLAZAR paquetes conflictivos que tengas (p. ej. libreoffice-still -> libreoffice-fresh) y actualizar paquetes del mismo nombre desde el repositorio de Omarchy."
    if [[ -r $pkg_list ]]; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s se instalarían los paquetes extra de %s que existan en los repositorios configurados (filtrados en tiempo de ejecución)\n' "$C_YELLOW" "$C_OFF" "$pkg_list"
      else
        mapfile -t available < <(pacman -Sl 2>/dev/null | awk '{print $2}' | sort -u) || true
        declare -A available_set=()
        for p in "${available[@]}"; do available_set[$p]=1; done

        extra=()
        missing_pkgs=()
        while IFS= read -r line; do
          line="${line%%#*}"
          line="${line//[[:space:]]/}"
          [[ -n $line ]] || continue
          if [[ -n ${available_set[$line]:-} ]]; then
            extra+=("$line")
          else
            missing_pkgs+=("$line")
          fi
        done < "$pkg_list"

        if (( ${#missing_pkgs[@]} )); then
          warn "Omitiendo ${#missing_pkgs[@]} paquete(s) no encontrados en ningún repositorio configurado: ${missing_pkgs[*]}"
        fi
        if (( ${#extra[@]} )); then
          pacman_do -S --needed --noconfirm "${extra[@]}"
        else
          warn "No hay paquetes extra que instalar."
        fi
      fi
    else
      warn "$pkg_list no encontrado — se omite --full (instala 'omarchy' primero, luego vuelve a ejecutar con --full)."
    fi
  fi

  # --------------------------------------------- 5. limpieza de arranque (post) --
  # Se ejecuta después de las transacciones de pacman: limine-mkinitcpio-hook ya
  # ha colocado su archivo de configuración y omarchy-settings su drop-in de mkinitcpio.
  restore_boot_stack

  # Post-instalación: identidad y correcciones: restaurar identidad /etc de CachyOS,
  # instalar fix Qt, verificar NVRAM, adaptaciones de hardware.
  restore_identity
  install_identity_hook
  install_qt_fix
  install_hooks_dropin

  # Adaptaciones de hardware (microcode, drivers GPU, fstrim, perfiles de energía).
  safe_auto_adapt

  # Guardia de Limine en sistemas preinstalados; herramienta non-limine + guardia snapper en otros.
  if (( LIMINE_PREINSTALLED == 1 )); then
    install_limine_default_guard
  else
    install_nonlimine_boot_tool
    apply_snapper_guard
  fi

  check_new_nvram_entries

  # Copiar entrada de sesión para gestores de pantalla.
  if [[ -r /usr/share/omarchy/default/wayland-sessions/omarchy.desktop ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s se copiaría la entrada de sesión Omarchy a /usr/share/wayland-sessions\n' "$C_YELLOW" "$C_OFF"
    else
      run_mut "${SUDO[@]}" cp -p /usr/share/omarchy/default/wayland-sessions/omarchy.desktop \
        /usr/share/wayland-sessions/omarchy.desktop && ok "Entrada de sesión instalada: Omarchy (Hyprland uwsm)"
    fi
  fi

  # Reconstruir initramfs limpiamente (solo non-Limine).
  if [[ ! -x /usr/local/bin/mkinitcpio ]] && command -v mkinitcpio >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s se reconstruiría initramfs con mkinitcpio -P\n' "$C_YELLOW" "$C_OFF"
    else
      run_mut "${SUDO[@]}" /usr/bin/mkinitcpio -P || warn "mkinitcpio -P reportó problemas"
    fi
  fi

  # ---------------------------------------------------------- 6. servicios --
  info "Habilitando servicios de Omarchy (cuando estén presentes)…"

  # Habilitar solo — como el instalador de Omarchy, que espera un reinicio.
  enable_unit() {
    local unit="$1"
    if systemctl cat "$unit" >/dev/null 2>&1; then
      if (( DRY_RUN )); then
        run_mut "${SUDO[@]}" systemctl enable "$unit"
      else
        run_mut "${SUDO[@]}" systemctl enable "$unit" >/dev/null 2>&1 || warn "No se pudo habilitar $unit"
      fi
    fi
  }

  enable_unit NetworkManager.service
  enable_unit avahi-daemon.service
  enable_unit cups.socket
  enable_unit cups.path
  enable_unit systemd-oomd.service
  enable_unit docker.socket
  enable_unit linux-modules-cleanup.service

  # power-profiles-daemon pelea con TLP por la gestión de energía: saltar cuando TLP corre.
  if systemctl is-active tlp >/dev/null 2>&1; then
    info "TLP está activo — saltando power-profiles-daemon (conflictan)."
  else
    enable_unit power-profiles-daemon.service
  fi

  # systemd-resolved solo cuando el sistema ya depende de él.
  if systemctl is-enabled systemd-resolved >/dev/null 2>&1 \
    || [[ $(readlink /etc/resolv.conf 2>/dev/null) == *stub* ]]; then
    enable_unit systemd-resolved.service
  else
    info "systemd-resolved no está en uso — dejando la pila DNS sin cambios."
  fi

  if systemctl cat NetworkManager-wait-online.service >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      run_mut "${SUDO[@]}" systemctl mask NetworkManager-wait-online.service
    else
      run_mut "${SUDO[@]}" systemctl mask NetworkManager-wait-online.service >/dev/null 2>&1 || true
    fi
  fi

  # Servicio PAM para la pantalla de bloqueo de Quickshell (Super+L): sin él la
  # pantalla de bloqueo no puede autenticar. omarchy-apply-lock escribe /etc/pam.d/omarchy-lock-password.
  if command -v omarchy-apply-lock >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s se ejecutaría: sudo omarchy-apply-lock (PAM de pantalla de bloqueo)\n' "$C_YELLOW" "$C_OFF"
    else
      if "${SUDO[@]}" omarchy-apply-lock >/dev/null 2>&1; then
        ok "PAM de pantalla de bloqueo configurado"
      else
        warn "omarchy-apply-lock falló — ejecútalo manualmente (Super+L podría no autenticar)."
      fi
    fi
  fi

  # --------------------------------------------------- 7. configs de usuario --
  deploy_user_config() {
    local src name target backup copied=0 skipped=0

    [[ -d /usr/share/omarchy/config ]] || { warn "No se encontraron configuraciones enviadas — se omite."; return; }
    mkdir -p "$CONFIG_HOME"

    for src in /usr/share/omarchy/config/*; do
      [[ -e $src ]] || continue   # dir vacío: el glob se queda literal
      name="${src##*/}"
      target="$CONFIG_HOME/$name"

      if [[ -e "$target" ]]; then
        if (( FORCE_CONFIG )); then
          backup="$target.bak.$(date +%s).$$"
          if (( DRY_RUN )); then
            printf '%s[dry-run]%s se reemplazaría %s (copia de seguridad: %s)\n' "$C_YELLOW" "$C_OFF" "$target" "$backup"
          else
            mv "$target" "$backup"
            cp -a "$src" "$target"
            ok "Reemplazado $target (copia de seguridad: $backup)"
          fi
          copied=$((copied + 1))
        else
          skipped=$((skipped + 1))
        fi
      else
        if (( DRY_RUN )); then
          printf '%s[dry-run]%s se copiaría %s -> %s\n' "$C_YELLOW" "$C_OFF" "$src" "$target"
        else
          cp -a "$src" "$target"
        fi
        copied=$((copied + 1))
      fi
    done

    # Hyprland toggle flags — el final de lo que siembra `omarchy refresh hyprland`
    # (ese comando también sobrescribe los configs Lua de hypr; usa --force-config para esos).
    local flags_src="$HOME/.local/state/omarchy/toggles/hypr/flags.lua"
    if [[ ! -e $flags_src && -r /usr/share/omarchy/default/hypr/toggles/flags.lua ]]; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s se sembraría %s\n' "$C_YELLOW" "$C_OFF" "$flags_src"
      else
        mkdir -p "$(dirname "$flags_src")"
        cp /usr/share/omarchy/default/hypr/toggles/flags.lua "$flags_src"
      fi
    fi

    if (( DRY_RUN )); then
      info "Configs de usuario: se desplegarían $copied, $skipped ya presentes (usa --force-config para reemplazar)."
    else
      info "Configs de usuario: $copied desplegados, $skipped ya presentes (usa --force-config para reemplazar)."
    fi

    # Entorno de shell: el .bashrc de skel fuentes el env-bootstrap y rc de Omarchy.
    # Añadir un bloque protegido al .bashrc existente en lugar de reemplazarlo.
    local bashrc="$HOME/.bashrc" marker="# >>> omarchy-cachyos >>>"
    if grep -qF "$marker" "$bashrc" 2>/dev/null; then
      :
    elif (( DRY_RUN )); then
      printf '%s[dry-run]%s se añadiría el bloque de entorno de Omarchy a %s\n' "$C_YELLOW" "$C_OFF" "$bashrc"
    else
      run_mut bash -c "cat >> '$bashrc' <<'EOF'
$marker
[[ -r /usr/share/omarchy/default/bash/env-bootstrap ]] && source /usr/share/omarchy/default/bash/env-bootstrap
if [[ \$- == *i* ]] && [[ -r "\${OMARCHY_PATH:-/usr/share/omarchy}/default/bash/rc" ]]; then
  source "\${OMARCHY_PATH:-/usr/share/omarchy}/default/bash/rc"
fi
# <<< omarchy-cachyos <<<
EOF"
      ok "Entorno de shell de Omarchy añadido a ~/.bashrc"
    fi

    # Migraciones: un usuario nuevo de Omarchy comienza desde el ESTADO FINAL —
    # /etc/skel envía marcadores vacíos para cada migración (eso es lo que
    # omarchy-provision-user --first-install hace). Ejecutar todas en un
    # sistema existente replayearía años de historial de actualización (ediciones
    # de sudoers, reglas udev, manejo de resolv.conf…), así que se marcan como
    # aplicadas. --run-migrations las ejecuta de verdad.
    local skel_migrations=/etc/skel/.local/state/omarchy/migrations
    local state_dir="$HOME/.local/state/omarchy/migrations"
    if (( RUN_MIGRATIONS )); then
      if command -v omarchy-migrate >/dev/null 2>&1; then
        if (( DRY_RUN )); then
          printf '%s[dry-run]%s se ejecutaría omarchy-migrate (--run-migrations)\n' "$C_YELLOW" "$C_OFF"
        else
          omarchy-migrate || warn "omarchy-migrate reportó problemas — ejecútalo manualmente más tarde."
        fi
      fi
    elif [[ -d $skel_migrations ]]; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s se marcarían las migraciones de Omarchy como aplicadas (marcadores de skel -> %s)\n' "$C_YELLOW" "$C_OFF" "$state_dir"
      else
        mkdir -p "$state_dir"
        local f name marked=0
        for f in "$skel_migrations"/*; do
          [[ -e $f ]] || continue
          name="${f##*/}"
          if [[ ! -e "$state_dir/$name" ]]; then
            touch "$state_dir/$name"
            marked=$((marked + 1))
          fi
        done
        ok "Migraciones marcadas como aplicadas ($marked marcadores nuevos; usa --run-migrations para ejecutarlas de verdad)"
      fi
    fi
  }

  if (( DEPLOY_CONFIG )); then
    info "Desplegando configuraciones de usuario de Omarchy…"
    deploy_user_config
    # Pre-seed tema headless si falta (antes de provision-user).
    if [[ ! -f ~/.local/state/omarchy/current/theme.name ]]; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s se pre-seedearía el tema headless\n' "$C_YELLOW" "$C_OFF"
      else
        OMARCHY_PATH=/usr/share/omarchy OMARCHY_THEME_HEADLESS=1 omarchy-theme-set "$(OMARCHY_PATH=/usr/share/omarchy omarchy-theme-default)" 2>/dev/null || warn "El pre-seed de tema headless falló (no fatal)"
      fi
    fi
    # Forzar provision-user para ejecutar migraciones y establecer valores por defecto.
    if command -v omarchy-provision-user >/dev/null 2>&1; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s se ejecutaría omarchy-provision-user --force\n' "$C_YELLOW" "$C_OFF"
      elif omarchy-provision-user --force; then
        ok "omarchy-provision-user --force completado"
      else
        warn "omarchy-provision-user --force reportó problemas (no fatal)"
      fi
    else
      warn "omarchy-provision-user no encontrado — saltando aprovisionamiento de usuario."
    fi
  fi

  # ------------------------------------------------------ 8. idioma -----------
  # Configurar el idioma del escritorio y (para "es") el teclado.
  #
  # Omarchy envía una sola traducción al español, es-MX. El preset "es" por
  # defecto usa es-MX para la interfaz mientras configura el locale de sesión
  # de España (es_ES.UTF-8, escrito en ~/.config/uwsm/env.d donde uwsm lo
  # exporta al iniciar sesión) y el teclado español de consola/XKB — el mismo
  # arreglo que Omarchy Setup > Región > Idioma para un usuario de España.
  # El locale del sistema (/etc/locale.conf) se deja como está, por el diseño
  # de Omarchy: el idioma del escritorio se aplica por usuario, la consola se
  # mantiene neutra.
  configure_language() {
    local code="$LANGUAGE_CODE"

    if [[ $code == "none" ]]; then
      info "Configuración de idioma omitida (--language none)."
      return
    fi

    # Un idioma que el usuario ya eligió se conserva — un preset es un
    # predeterminado, nunca una sobreescritura (misma regla que `omarchy-language seed`).
    local lang_file="$CONFIG_HOME/omarchy/language"
    if [[ -s $lang_file ]]; then
      info "Idioma ya configurado ($(head -n1 "$lang_file")) — se deja sin cambios."
      return
    fi

    local ui_code session_locale
    if [[ $code == "es" ]]; then
      ui_code="es-MX"            # La única traducción de UI al español de Omarchy
      session_locale="es_ES.UTF-8"
    else
      if ! command -v jq >/dev/null 2>&1; then
        warn "jq es requerido para resolver códigos de idioma — se omite la configuración de idioma."
        return
      fi
      local registry=/usr/share/omarchy/default/i18n/locales.json
      if [[ ! -r $registry ]] || ! jq -e --arg c "$code" 'has($c)' "$registry" >/dev/null 2>&1; then
        warn "Código de idioma desconocido '$code' — consulta 'omarchy-language list'. Se omite la configuración de idioma."
        return
      fi
      ui_code="$code"
      session_locale="$(omarchy-language locale "$code" 2>/dev/null || true)"
      if [[ -z $session_locale ]]; then
        warn "No se pudo resolver el locale para '$code'. Se omite la configuración de idioma."
        return
      fi
    fi

    info "Configurando idioma: $code (interfaz: $ui_code, locale: $session_locale)…"

    # 1. Locale del sistema: asegurar que <locale> existe en el archivo de locales.
    local base="${session_locale%.UTF-8}"
    if locale -a 2>/dev/null | tr '[:upper:]' '[:lower:]' | grep -qx "${base,,}.utf8"; then
      ok "Locale $session_locale ya generado"
    elif (( DRY_RUN )); then
      printf '%s[dry-run]%s se generaría el locale del sistema %s (/etc/locale.gen + localedef)\n' \
        "$C_YELLOW" "$C_OFF" "$session_locale"
    else
      if [[ $code == "es" ]]; then
        # es_ES no es un código del registro de Omarchy, así que se genera directamente.
        "${SUDO[@]}" sed -i -E 's/^#(es_ES(\.UTF-8)?) UTF-8$/es_ES.UTF-8 UTF-8/' /etc/locale.gen || warn "No se pudo editar /etc/locale.gen"
        if ! grep -q '^es_ES.UTF-8 UTF-8' /etc/locale.gen; then
          # Mantener la última línea del archivo intacta si no tiene salto de línea final.
          if [[ -s /etc/locale.gen && -n $(tail -c1 /etc/locale.gen) ]]; then
            "${SUDO[@]}" sh -c 'echo >> /etc/locale.gen' || warn "No se pudo añadir newline a /etc/locale.gen"
          fi
          printf 'es_ES.UTF-8 UTF-8\n' | "${SUDO[@]}" tee -a /etc/locale.gen >/dev/null || true
        fi
        # localedef sale con 1 en advertencias también; verificar el archivo en su lugar.
        "${SUDO[@]}" localedef -i es_ES -c -f UTF-8 -A /usr/share/locale/locale.alias es_ES.UTF-8 >/dev/null 2>&1 || true
        localedef --list-archive | grep -qix 'es_es.utf8' || warn "No se pudo generar es_ES.UTF-8 (verifique /etc/locale.gen y ejecute locale-gen manualmente)"
      else
        "${SUDO[@]}" omarchy-locale-generate "$code" || die "omarchy-locale-generate falló para $code."
      fi
      ok "Locale $session_locale listo"
    fi

    # 2. Idioma de la interfaz para este usuario (solo archivos, seguro sin cabeza).
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s se ejecutaría: omarchy-language seed %s\n' "$C_YELLOW" "$C_OFF" "$ui_code"
    elif omarchy-language seed "$ui_code"; then
      ok "Idioma de interfaz sembrado ($ui_code)"
    else
      warn "omarchy-language seed falló — configúralo más tarde con: omarchy-language $ui_code"
    fi

    # 3. España: mantener el locale de sesión de España aunque la traducción UI sea es-MX.
    if [[ $code == "es" ]]; then
      local session_env="$CONFIG_HOME/uwsm/env.d/50-omarchy-language"
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s se establecería %s a export LANG=%s\n' "$C_YELLOW" "$C_OFF" "$session_env" "$session_locale"
      elif [[ ! -f $session_env ]] || ! grep -qx "export LANG=$session_locale" "$session_env"; then
        mkdir -p "$(dirname "$session_env")"
        {
          printf '# El idioma de la sesión, establecido por omarchy-cachyos.\n'
          printf '# Español de España: interfaz %s (la única traducción al español de Omarchy), locale %s.\n' "$ui_code" "$session_locale"
          printf 'export LANG=%s\n' "$session_locale"
        } > "$session_env"
        ok "Locale de sesión establecido a $session_locale (se aplica en el siguiente inicio de sesión)"
      fi
    fi

    # 4. Marcador de preset leído por los scripts de instalación de Omarchy.
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s se escribiría el marcador de idioma %s en /etc/omarchy/language\n' "$C_YELLOW" "$C_OFF" "$ui_code"
    else
      "${SUDO[@]}" mkdir -p /etc/omarchy
      if [[ ! -e /etc/omarchy/language ]]; then
        printf '%s\n' "$ui_code" | "${SUDO[@]}" tee /etc/omarchy/language >/dev/null || true
      fi
    fi

    info "Idioma configurado. Vuelve a iniciar sesión (o inicia una nueva sesión) para que se aplique."
  }

  configure_language

  # Teclado español (solo preset Español): el keymap de consola más las líneas
  # XKB que leen Hyprland, la pantalla de acceso y la pantalla de arranque.
  # Independiente de la guardia de idioma: una reejecución tras una falla parcial
  # debe seguir reparando /etc/vconsole.conf. Las tres líneas se reparan en cada ejecución.
  configure_keyboard() {
    [[ $LANGUAGE_CODE == "es" ]] || return 0

    if (( DRY_RUN )); then
      printf '%s[dry-run]%s se establecería KEYMAP=es XKBLAYOUT=es XKBMODEL=pc105 en /etc/vconsole.conf (con copia de seguridad)\n' "$C_YELLOW" "$C_OFF"
      return
    fi

    local line key all_set=1
    for line in KEYMAP=es XKBLAYOUT=es XKBMODEL=pc105; do
      grep -qx "$line" /etc/vconsole.conf 2>/dev/null || all_set=0
    done
    if (( all_set )); then
      ok "Teclado ya configurado a es"
      return
    fi

    if [[ -e /etc/vconsole.conf && ! -e /etc/vconsole.conf.omarchy-cachyos.bak ]]; then
      "${SUDO[@]}" cp -p /etc/vconsole.conf /etc/vconsole.conf.omarchy-cachyos.bak || warn "No se pudo hacer copia de seguridad de /etc/vconsole.conf"
    fi
    # Mantener la última línea del archivo intacta si no tiene salto de línea final.
    if [[ -s /etc/vconsole.conf && -n $(tail -c1 /etc/vconsole.conf) ]]; then
      "${SUDO[@]}" sh -c 'echo >> /etc/vconsole.conf' || warn "No se pudo añadir newline a /etc/vconsole.conf"
    fi
    for line in KEYMAP=es XKBLAYOUT=es XKBMODEL=pc105; do
      key="${line%%=*}"
      if grep -q "^${key}=" /etc/vconsole.conf 2>/dev/null; then
        "${SUDO[@]}" sed -i "s/^${key}=.*/${line}/" /etc/vconsole.conf || warn "No se pudo editar /etc/vconsole.conf"
      else
        printf '%s\n' "$line" | "${SUDO[@]}" tee -a /etc/vconsole.conf >/dev/null || true
      fi
    done
    ok "Teclado configurado a español (es) — se aplica en el siguiente arranque/inicio de sesión"
  }

  configure_keyboard

  # --------------------------------------------------- auto-start Hyprland -----
  # Verificar instalación y configurar inicio automático de Omarchy (Hyprland uwsm)
  setup_omarchy_autostart() {
    info "Verificando instalación de Omarchy y configurando auto-inicio…"

    # 1. Verificar que omarchy está instalado (salvo --force-reinstall)
    if (( FORCE_REINSTALL == 0 )) && ! pacman -Qq omarchy >/dev/null 2>&1; then
      warn "Omarchy no está instalado — saltando configuración de auto-inicio"
      return 1
    fi

    # 2. Verificar que la sesión existe (la copia si falta en force-reinstall)
    if [[ ! -f /usr/share/wayland-sessions/omarchy.desktop ]]; then
      if (( FORCE_REINSTALL )); then
        warn "Sesión Omarchy no encontrada — intentando copiar desde paquete…"
        run_mut "${SUDO[@]}" cp -p /usr/share/omarchy/default/wayland-sessions/omarchy.desktop \
          /usr/share/wayland-sessions/omarchy.desktop 2>/dev/null || true
      fi
      if [[ ! -f /usr/share/wayland-sessions/omarchy.desktop ]]; then
        warn "Sesión Omarchy no encontrada en /usr/share/wayland-sessions — saltando"
        return 1
      fi
    fi

    # 3. Instalar y configurar SDDM (display manager) para inicio gráfico automático
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s instalaría y configuraría SDDM para auto-login en Omarchy\n' "$C_YELLOW" "$C_OFF"
      return 0
    fi

    # En force-reinstall, reinstalar SDDM para asegurar configuración limpia
    local sddm_args=(-S --noconfirm)
    (( FORCE_REINSTALL )) && sddm_args+=(--overwrite='*') || sddm_args+=(--needed)
    if ! pacman -Qq sddm >/dev/null 2>&1 || (( FORCE_REINSTALL )); then
      info "Instalando SDDM (display manager)…"
      pacman_do "${sddm_args[@]}" sddm || { warn "No se pudo instalar SDDM"; return 1; }
    fi

    # Configurar SDDM para auto-login con el usuario actual y sesión Omarchy
    local sddm_conf="/etc/sddm.conf.d/omarchy-autologin.conf"
    "${SUDO[@]}" mkdir -p "$(dirname "$sddm_conf")"
    {
      printf '[Autologin]\n'
      printf 'User=%s\n' "$(id -un)"
      printf 'Session=omarchy.desktop\n'
      printf '\n[General]\n'
      printf 'InputMethod=qtvirtualkeyboard\n'
    } | "${SUDO[@]}" tee "$sddm_conf" >/dev/null || warn "No se pudo escribir configuración SDDM"

    # Habilitar SDDM
    run_mut "${SUDO[@]}" systemctl enable sddm || warn "No se pudo habilitar SDDM"

    # 4. Fallback: auto-inicio desde TTY1 si no hay display manager o falla
    # Esto permite que al arrancar en TTY1 se inicie Hyprland directamente
    local profile_d="/etc/profile.d/omarchy-autostart.sh"
    {
      printf '# Auto-inicio de Omarchy Hyprland en TTY1\n'
      printf '# Solo se ejecuta si: no hay display manager activo, es TTY1, y no hay DISPLAY/WAYLAND_DISPLAY\n'
      printf 'if [[ -z $DISPLAY && -z $WAYLAND_DISPLAY && $XDG_VTNR -eq 1 ]]; then\n'
      printf '  if ! systemctl is-active --quiet sddm 2>/dev/null; then\n'
      printf '    uwsm start hyprland.desktop || exec bash\n'
      printf '  fi\n'
      printf 'fi\n'
    } | "${SUDO[@]}" tee "$profile_d" >/dev/null || warn "No se pudo escribir fallback TTY"

    ok "Auto-inicio de Omarchy configurado:"
    printf '  - SDDM: auto-login en sesión Omarchy (gráfico al encender)\n'
    printf '  - Fallback TTY1: uwsm start hyprland.desktop si no hay SDDM\n'

    return 0
  }

  setup_omarchy_autostart

  # ------------------------------------------------------------- summary -----
  cat <<SUMMARY

${C_BOLD}Hecho.${C_OFF} Omarchy se ha instalado sobre $DISTRO_NAME (con soporte para Docker).

Próximos pasos:
  1. Al reiniciar, SDDM iniciará automáticamente con auto-login en Omarchy (Hyprland uwsm).
     Si SDDM falla, desde TTY1 (Ctrl+Alt+F1) se iniciará Hyprland automáticamente.
  2. Para iniciar manualmente ahora (sin reiniciar):
        uwsm start hyprland.desktop
  3. Actualiza todo en cualquier momento:
        omarchy update
  4. Elige un tema:
        omarchy theme list
        omarchy theme set <nombre>
  5. El idioma y el teclado siguen --language (por defecto: Español de España —
     interfaz es-MX, locale de sesión es_ES.UTF-8, teclado es). Vuelve a iniciar
     sesión para que se apliquen. Cambia después con:
        omarchy language <código>          (omarchy-language list)
        sudo localectl set-keymap <keymap>

Docker:
  ./omarchy-installer-docker.sh docker-install
  ./omarchy-installer-docker.sh portainer-install
  ./omarchy-installer-docker.sh docker-start <contenedor>
  ./omarchy-installer-docker.sh docker-tui

Notas:
  - Tu kernel, gestor de arranque y orden de arranque NO fueron cambiados: los
    hooks de Limine llegan como dependencia dura pero quedan desactivados por
    este script. Vuelve a ejecutarlo tras grandes actualizaciones para reafirmar
    la configuración segura para el arranque.
  - Actualiza con \`omarchy update\` — Omarchy instala un guardián de pacman que
    bloquea \`sudo pacman -Syu\` directo (evade: OMARCHY_ALLOW_DIRECT_PACMAN=1).
  - systemd-oomd se habilita (lista de servicios de Omarchy): mata ámbitos
    desbocados bajo presión de memoria.
  - Copias de seguridad (cuando se crean): /etc/pacman.conf.omarchy-cachyos.bak,
    /etc/vconsole.conf.omarchy-cachyos.bak
  - Para eliminar el repositorio después: borra la sección [omarchy] de
    /etc/pacman.conf y elimina las claves de omarchy con
    \`sudo pacman-key --delete-key <fpr>\`.
  - Proyecto no oficial. Omarchy upstream: https://github.com/omacom/omarchy

SUMMARY
}

# ------------------------------------------------------- Docker management --

docker_install() {
  info "Instalando Docker y herramientas relacionadas…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s instalaría docker, docker-compose, docker-buildx\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  pacman_do -S --needed --noconfirm docker docker-compose docker-buildx || warn "La instalación de Docker falló"
  ok "Docker instalado"

  run_mut "${SUDO[@]}" systemctl enable --now docker.socket || warn "No se pudo habilitar docker.socket"

  if [[ -w /var/run/docker.sock ]]; then
    ok "Socket de Docker accesible para el usuario actual"
  else
    warn "Socket de Docker no accesible para el usuario actual. Usa 'sudo docker' para comandos privilegiados o añade tu usuario al grupo 'docker'."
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
  info "Iniciando contenedor $container…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s iniciaría el contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  docker start "$container" || warn "Fallo al iniciar $container"
  ok "Contenedor $container iniciado"
}

docker_stop() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Se requiere el nombre del contenedor para docker-stop"
  fi
  info "Deteniendo contenedor $container…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s detendría el contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  docker stop "$container" || warn "Fallo al detener $container"
  ok "Contenedor $container detenido"
}

docker_restart() {
  local container="$1"
  if [[ -z $container ]]; then
    die "Se requiere el nombre del contenedor para docker-restart"
  fi
  info "Reiniciando contenedor $container…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s reiniciaría el contenedor %s\n' "$C_YELLOW" "$C_OFF" "$container"
    return
  fi
  docker restart "$container" || warn "Fallo al reiniciar $container"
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
  docker logs -f "$container" || warn "No se pudieron obtener los logs de $container"
}

docker_prune() {
  local confirm="$1"
  if [[ -z $confirm || $confirm != "--yes" ]]; then
    die "Usa --yes para confirmar: docker-prune --yes"
  fi
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s purgaría contenedores detenidos e imágenes colgantes\n' "$C_YELLOW" "$C_OFF"
    return
  fi
  info "Purgando recursos de Docker…"
  docker system prune --all --volumes --yes || warn "No se pudieron purgar los recursos de Docker"
  ok "Docker purgado"
}

docker_tui() {
  info "Iniciando TUI de Docker…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s iniciaría lazydocker\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  if ! command -v lazydocker >/dev/null 2>&1; then
    warn "lazydocker no está instalado. Instálalo con 'pacman -S lazydocker' o usa los comandos 'docker' directamente."
    return
  fi

  lazydocker || warn "Fallo al iniciar lazydocker"
  ok "TUI de Docker iniciada"
}

portainer_install() {
  info "Instalando Portainer…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s instalaría Portainer\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  pacman_do -S --needed --noconfirm portainer-ce || warn "La instalación de Portainer falló"
  ok "Portainer instalado"

  local port=9443
  info "Ejecutando Portainer en el puerto $port"
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx portainer; then
    ok "El contenedor de Portainer ya existe"
  else
    docker run -d --name portainer \
      --restart=always \
      -p "$port:9443" \
      -v /var/run/docker.sock:/var/run/docker.sock \
      -v portainer_data:/data \
      portainer/portainer-ce || warn "No se pudo desplegar el contenedor de Portainer (¿ya existe o falta permiso sobre el socket de Docker?)"
  fi

  ok "Portainer ejecutándose en https://localhost:$port"
}

portainer_remove() {
  info "Deteniendo y eliminando Portainer…"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s detendría y eliminaría el contenedor de Portainer\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  docker stop portainer || true
  docker rm portainer || true
  docker volume rm portainer_data || true
  ok "Portainer eliminado"
}

# ------------------------------------------------------- Entry point --
# Si el primer argumento es un comando CLI o una opción de instalación
if [[ $# -eq 0 ]]; then
  # Sin argumentos - ejecutar instalación
  main_install
elif [[ "$1" =~ ^(status|hardware|docker-install|docker-start|docker-stop|docker-restart|docker-logs|docker-prune|docker-tui|portainer-install|portainer-remove|opencode-install|opencode-update|opencode-remove|opencode-auth|opencode-list|opencode-set-default|opencode-launch|help)$ ]]; then
  # Comando CLI
  cli_mode "$@"
else
  # Opciones de instalación
  while (( $# )); do
    case "$1" in
      --channel)      [[ $# -ge 2 ]] || die "--channel necesita un valor"; CHANNEL="$2"; shift 2 ;;
      --channel=*)    CHANNEL="${1#*=}"; shift ;;
      --language)     [[ $# -ge 2 ]] || die "--language necesita un valor"; LANGUAGE_CODE="$2"; shift 2 ;;
      --language=*)   LANGUAGE_CODE="${1#*=}"; shift ;;
      --full)         FULL=1; shift ;;
      --force-config) FORCE_CONFIG=1; shift ;;
      --force-reinstall) FORCE_REINSTALL=1; FORCE_CONFIG=1; shift ;;
      --no-config)    DEPLOY_CONFIG=0; shift ;;
      --yes|-y)       ASSUME_YES=1; shift ;;
      --run-migrations) RUN_MIGRATIONS=1; shift ;;
      --dry-run)      DRY_RUN=1; shift ;;
      -h|--help)      usage; exit 0 ;;
      *)              die "Opción desconocida: $1 (ver --help)" ;;
    esac
  done

  # --force-reinstall implica --force-config y fuerza reinstalación completa
  if (( FORCE_REINSTALL )); then
    FORCE_CONFIG=1
    info "Modo --force-reinstall: se forzarán sobrescritura de configs, reinstalación de paquetes y reconfiguración completa"
  fi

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

# End of omarchy-installer-docker.sh
