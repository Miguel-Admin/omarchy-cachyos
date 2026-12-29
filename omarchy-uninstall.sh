#!/usr/bin/env bash
#
# omarchy-uninstall.sh — Desinstalación completa de Omarchy + Docker + configuraciones
# Revierte todos los cambios hechos por omarchy-installer.sh y omarchy-installer-docker.sh
#
# Uso:
#   ./omarchy-uninstall.sh              # Desinstalación interactiva
#   ./omarchy-uninstall.sh --yes        # Sin confirmaciones
#   ./omarchy-uninstall.sh --dry-run    # Simular (no cambia nada)
#   ./omarchy-uninstall.sh --help       # Mostrar ayuda
#
# Qué elimina:
#   - Paquetes: omarchy, omarchy-*, sddm, docker, docker-compose, docker-buildx,
#     portainer-ce, lazydocker, opencode, xdg-user-dirs
#   - Repositorio [omarchy] de /etc/pacman.conf
#   - Claves de firma de Omarchy del keyring de pacman
#   - Hooks de mkinitcpio y pacman (boot guards, identity, qt-fix, hooks dropin)
#   - Configs de usuario: ~/.config/* (omarchy, hypr, quicshell, etc.)
#   - Auto-inicio: SDDM, /etc/profile.d/omarchy-autostart.sh
#   - Configs sistema: /etc/vconsole.conf, /etc/locale.gen, /etc/sddm.conf.d/omarchy-autologin.conf
#   - Docker: contenedores, imágenes, volúmenes, redes, socket
#   - Portainer: contenedor y volumen
#   - Entrada de sesión: /usr/share/wayland-sessions/omarchy.desktop
#   - Backups: /var/lib/omarchy-cachyos/
#   - mkinitcpio: reconstruye sin hooks de Omarchy

set -euo pipefail

# Colores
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

# Configuración
DRY_RUN=0
ASSUME_YES=0
REMOVE_DOCKER=1
REMOVE_HOME_CONFIG=1
REMOVE_SYSTEM_CONFIG=1
REMOVE_REPO=1
REMOVE_KEYS=1
REBUILD_INITRAMFS=1
SUDO=(sudo)

usage() {
  cat <<USAGE
omarchy-uninstall.sh — Desinstalación completa de Omarchy + Docker + configs

Uso: $0 [opciones]

Opciones:
  --yes                 No pedir confirmación
  --dry-run             Mostrar lo que se haría, sin cambiar nada
  --keep-docker         No desinstalar Docker / Portainer / contenedores
  --keep-home-config    No borrar ~/.config (configs de usuario)
  --keep-system-config  No tocar /etc (vconsole, locale, sddm, mkinitcpio, etc.)
  --keep-repo           No eliminar repositorio [omarchy] ni claves
  --no-rebuild-initramfs No reconstruir initramfs al final
  -h, --help            Mostrar esta ayuda

ADVERTENCIA: Este script revierte TODOS los cambios de omarchy-installer.sh
y omarchy-installer-docker.sh. Úsalo con cuidado.
USAGE
}

# Parseo de argumentos
while (( $# )); do
  case "$1" in
    --yes|-y)           ASSUME_YES=1; shift ;;
    --dry-run)          DRY_RUN=1; shift ;;
    --keep-docker)      REMOVE_DOCKER=0; shift ;;
    --keep-home-config) REMOVE_HOME_CONFIG=0; shift ;;
    --keep-system-config) REMOVE_SYSTEM_CONFIG=0; shift ;;
    --keep-repo)        REMOVE_REPO=0; REMOVE_KEYS=0; shift ;;
    --no-rebuild-initramfs) REBUILD_INITRAMFS=0; shift ;;
    -h|--help)          usage; exit 0 ;;
    *)                  die "Opción desconocida: $1 (ver --help)" ;;
  esac
done

# Preflight
(( EUID != 0 )) || die "No ejecutes como root. Usa sudo internamente."

if (( DRY_RUN == 0 )); then
  info "Solicitando acceso sudo…"
  sudo -v || die "sudo requerido."
fi

# Confirmación
if (( ASSUME_YES == 0 && DRY_RUN == 0 )); then
  printf '%s' "Esto DESINSTALARÁ Omarchy, Docker, configs de usuario y sistema. ¿Continuar? [y/N] "
  read -r ANSWER || ANSWER=n
  [[ ${ANSWER,,} == y* || ${ANSWER,,} == si* ]] || die "Abortado."
fi

info "Iniciando desinstalación completa de Omarchy…"

# ============================================================
# 1. DOCKER / PORTAINER / CONTAINERS
# ============================================================
if (( REMOVE_DOCKER )); then
  info "=== Deteniendo y eliminando Docker / Portainer ==="

  # Parar y eliminar contenedor Portainer
  if command -v docker >/dev/null 2>&1; then
    run_mut docker stop portainer 2>/dev/null || true
    run_mut docker rm portainer 2>/dev/null || true
    run_mut docker volume rm portainer_data 2>/dev/null || true
    ok "Portainer detenido y eliminado"
  fi

  # Parar todos los contenedores
  if command -v docker >/dev/null 2>&1; then
    run_mut docker stop $(docker ps -aq) 2>/dev/null || true
    run_mut docker rm $(docker ps -aq) 2>/dev/null || true
    ok "Todos los contenedores detenidos y eliminados"
  fi

  # Eliminar imágenes, volúmenes, redes
  if command -v docker >/dev/null 2>&1; then
    run_mut docker system prune --all --volumes --force 2>/dev/null || true
    ok "Docker purgado (imágenes, volúmenes, redes)"
  fi

  # Deshabilitar socket
  run_mut "${SUDO[@]}" systemctl disable --now docker.socket 2>/dev/null || true
  run_mut "${SUDO[@]}" systemctl disable --now docker 2>/dev/null || true

  # Desinstalar paquetes Docker
  if pacman -Qq docker docker-compose docker-buildx portainer-ce lazydocker 2>/dev/null | grep -q .; then
    run_mut "${SUDO[@]}" pacman -Rns --noconfirm docker docker-compose docker-buildx portainer-ce lazydocker 2>/dev/null || warn "Algunos paquetes Docker no se pudieron eliminar"
    ok "Paquetes Docker desinstalados"
  fi
fi

# ============================================================
# 2. OPENCODE
# ============================================================
info "=== Eliminando OpenCode ==="
if pacman -Qq omarchy/opencode 2>/dev/null; then
  run_mut "${SUDO[@]}" pacman -Rns --noconfirm omarchy/opencode 2>/dev/null || warn "OpenCode no se pudo eliminar"
  ok "OpenCode eliminado"
fi

# ============================================================
# 3. PAQUETES OMARCHY
# ============================================================
info "=== Desinstalando paquetes Omarchy ==="

# Lista de paquetes a eliminar (omarchy meta + dependencias típicas)
OMARCHY_PKGS=(
  omarchy
  omarchy-settings
  omarchy-boot
  omarchy-theme-*
  omarchy-wallpapers
  omarchy-cursors
  omarchy-sounds
  omarchy-browser
  omarchy-editor
  omarchy-terminal
  omarchy-launcher
  omarchy-bar
  omarchy-notifications
  omarchy-lock
  omarchy-idle
  omarchy-polkit
  omarchy-screenshooter
  omarchy-clipboard
  omarchy-audio
  omarchy-bluetooth
  omarchy-power
  omarchy-network
  xdg-user-dirs
  sddm
  qt6-declarative
  qt6-wayland
  hyprland
  hyprland-protocols
  hyprcursor
  hyprgraphics
  hyprland-qtutils
  hyprland-qt-support
  hyprpicker
  hyprsunset
  hyprlock
  hypridle
  waybar
  wofi
  rofi-wayland
  swaybg
  swaylock
  swayidle
  mako
  grim
  slurp
  swappy
  wl-clipboard
  wtype
  wf-recorder
  kanshi
  wdisplays
  nwg-look
  nwg-displays
  nwg-dock
  nwg-panel
  nwg-shell
  nwg-wrapper
  qt5-wayland
  qt5ct
  qt6ct
  kvantum
  adw-gtk3
  adw-gtk-theme
  papirus-icon-theme
  ttf-jetbrains-mono
  ttf-firacode-nerd
  noto-fonts
  noto-fonts-emoji
  noto-fonts-cjk
)

# Filtrar solo los instalados
INSTALLED_OMARCHY=()
for pkg in "${OMARCHY_PKGS[@]}"; do
  if pacman -Qq "$pkg" 2>/dev/null; then
    INSTALLED_OMARCHY+=("$pkg")
  fi
done

if (( ${#INSTALLED_OMARCHY[@]} > 0 )); then
  info "Eliminando ${#INSTALLED_OMARCHY[@]} paquetes de Omarchy…"
  run_mut "${SUDO[@]}" pacman -Rns --noconfirm "${INSTALLED_OMARCHY[@]}" 2>/dev/null || warn "Algunos paquetes no se pudieron eliminar (pueden ser dependencias de otros)"
  ok "Paquetes Omarchy eliminados"
else
  info "No hay paquetes de Omarchy instalados"
fi

# ============================================================
# 4. REPOSITORIO Y CLAVES
# ============================================================
if (( REMOVE_REPO )); then
  info "=== Eliminando repositorio [omarchy] y claves ==="

  # Eliminar sección [omarchy] de pacman.conf
  if grep -q '^\[omarchy\]' /etc/pacman.conf 2>/dev/null; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría sección [omarchy] de /etc/pacman.conf\n' "$C_YELLOW" "$C_OFF"
    else
      # Backup y eliminar líneas desde [omarchy] hasta siguiente sección o EOF
      "${SUDO[@]}" cp -p /etc/pacman.conf /etc/pacman.conf.omarchy-uninstall.bak
      "${SUDO[@]}" awk '/^\[omarchy\]/{skip=1} skip && /^\[/{skip=0} !skip' /etc/pacman.conf > /tmp/pacman.conf.new
      "${SUDO[@]}" mv /tmp/pacman.conf.new /etc/pacman.conf
      ok "Sección [omarchy] eliminada de /etc/pacman.conf (backup en .omarchy-uninstall.bak)"
    fi
  fi

  # Eliminar claves de Omarchy
  if (( REMOVE_KEYS )); then
    fprs=$("${SUDO[@]}" gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys 2>/dev/null | awk -F: '
      $1 == "pub" { fpr = "" }
      $1 == "fpr" && fpr == "" { fpr = $10 }
      $1 == "uid" && $10 ~ /Omarchy/ && fpr != "" { print fpr }
    ')
    if [[ -n $fprs ]]; then
      while read -r fpr; do
        [[ -n $fpr ]] || continue
        if (( DRY_RUN )); then
          printf '%s[dry-run]%s eliminaría clave de Omarchy: %s\n' "$C_YELLOW" "$C_OFF" "$fpr"
        else
          "${SUDO[@]}" pacman-key --delete-key "$fpr" 2>/dev/null || warn "No se pudo eliminar clave $fpr"
        fi
      done <<< "$fprs"
      ok "Claves de Omarchy eliminadas del keyring"
    fi
  fi
fi

# ============================================================
# 5. HOOKS DE PACMAN / MKINITCPIO (boot guards, identity, qt-fix)
# ============================================================
info "=== Eliminando hooks de pacman y mkinitcpio ==="

HOOKS_TO_REMOVE=(
  # Boot guards (no-op overrides)
  80-limine-efi-deploy.hook
  90-omarchy-boot-splash.hook
  91-omarchy-initcpio-rebuild.hook
  99-omarchy-limine.hook
  # Identity restore
  zz-omarchy-cachyos-identity.hook
  # Qt fix
  zz-omarchy-cachyos-qt-fix.hook
  # mkinitcpio hooks dropin
  zz-omarchy-cachyos-hooks.conf
)

for hook in "${HOOKS_TO_REMOVE[@]}"; do
  if [[ -f /etc/pacman.d/hooks/$hook ]] || [[ -f /etc/mkinitcpio.conf.d/$hook ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría %s\n' "$C_YELLOW" "$C_OFF" "$hook"
    else
      "${SUDO[@]}" rm -f "/etc/pacman.d/hooks/$hook" "/etc/mkinitcpio.conf.d/$hook"
    fi
  fi
done

# Scripts de identidad y qt-fix
for script in omarchy-cachyos-restore-identity omarchy-cachyos-qt-fix omarchy-cachyos-nonlimine-boot; do
  if [[ -f /usr/local/bin/$script ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría /usr/local/bin/%s\n' "$C_YELLOW" "$C_OFF" "$script"
    else
      "${SUDO[@]}" rm -f "/usr/local/bin/$script"
    fi
  fi
done

# Restaurar hooks mkinitcpio deshabilitados
for f in /etc/mkinitcpio.conf.d/omarchy*.conf.omarchy-cachyos-disabled; do
  [[ -e $f ]] || continue
  orig="${f%.omarchy-cachyos-disabled}"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s restauraría %s\n' "$C_YELLOW" "$C_OFF" "$(basename "$orig")"
  else
    "${SUDO[@]}" mv "$f" "$orig"
    ok "Hook restaurado: $(basename "$orig")"
  fi
done

# Eliminar drop-in zz-omarchy-cachyos-hooks.conf
if [[ -f /etc/mkinitcpio.conf.d/zz-omarchy-cachyos-hooks.conf ]]; then
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s eliminaría zz-omarchy-cachyos-hooks.conf\n' "$C_YELLOW" "$C_OFF"
  else
    "${SUDO[@]}" rm -f /etc/mkinitcpio.conf.d/zz-omarchy-cachyos-hooks.conf
  fi
fi

# Limpiar guardia de Limine en /etc/default/limine
if grep -q 'omarchy-cachyos limine guard' /etc/default/limine 2>/dev/null; then
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s eliminaría guardia de Limine\n' "$C_YELLOW" "$C_OFF"
  else
    "${SUDO[@]}" sed -i '/^# >>> omarchy-cachyos limine guard >>>/,/^# <<< omarchy-cachyos limine guard <<</d' /etc/default/limine
  fi
fi

# Eliminar snapper guard
if [[ -f /etc/limine-snapper-sync.conf ]]; then
  if grep -q 'omarchy-cachyos-nonlimine-disabled' /etc/limine-snapper-sync.conf 2>/dev/null; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría snapper guard\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" rm -f /etc/limine-snapper-sync.conf
      "${SUDO[@]}" systemctl unmask limine-snapper-sync.service 2>/dev/null || true
    fi
  fi
fi

ok "Hooks de pacman/mkinitcpio eliminados"

# ============================================================
# 6. CONFIGS DE USUARIO (~/.config)
# ============================================================
if (( REMOVE_HOME_CONFIG )); then
  info "=== Eliminando configs de usuario (~/.config) ==="

  USER_CONFIG_DIRS=(
    hypr
    hyprland
    waybar
    wofi
    rofi
    mako
    swaync
    swaylock
    swayidle
    kanshi
    nwg-look
    nwg-displays
    nwg-dock
    nwg-panel
    nwg-shell
    nwg-wrapper
    qt5ct
    qt6ct
    kvantum
    gtk-3.0
    gtk-4.0
    xsettingsd
    xdg-desktop-portal
    xdg-desktop-portal-hyprland
    xdg-desktop-portal-gtk
    xdg-desktop-portal-wlr
    environment.d
    systemd
    omarchy
    opencode
    lazydocker
    chrome-flags.conf
    chromium-flags.conf
    cliamp
    alacritty
    kitty
    foot
    ghostty
    wezterm
    starship.toml
    zellij
    yazi
    btop
    htop
    fastfetch
    neofetch
  )

  for dir in "${USER_CONFIG_DIRS[@]}"; do
    if [[ -e "$HOME/.config/$dir" ]]; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s eliminaría ~/.config/%s\n' "$C_YELLOW" "$C_OFF" "$dir"
      else
        rm -rf "$HOME/.config/$dir"
        ok "Eliminado ~/.config/$dir"
      fi
    fi
  done

  # .bashrc: eliminar bloque omarchy-cachyos
  if [[ -f "$HOME/.bashrc" ]] && grep -q 'omarchy-cachyos' "$HOME/.bashrc"; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría bloque omarchy-cachyos de ~/.bashrc\n' "$C_YELLOW" "$C_OFF"
    else
      sed -i '/^# >>> omarchy-cachyos >>>/,/^# <<< omarchy-cachyos <<</d' "$HOME/.bashrc"
      ok "Bloque omarchy-cachyos eliminado de ~/.bashrc"
    fi
  fi

  # .local/state/omarchy
  if [[ -d "$HOME/.local/state/omarchy" ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría ~/.local/state/omarchy\n' "$C_YELLOW" "$C_OFF"
    else
      rm -rf "$HOME/.local/state/omarchy"
      ok "Eliminado ~/.local/state/omarchy"
    fi
  fi
fi

# ============================================================
# 7. CONFIGS DE SISTEMA (/etc)
# ============================================================
if (( REMOVE_SYSTEM_CONFIG )); then
  info "=== Restaurando configs de sistema (/etc) ==="

  # vconsole.conf - restaurar backup si existe
  if [[ -f /etc/vconsole.conf.omarchy-cachyos.bak ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s restauraría /etc/vconsole.conf desde backup\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" mv /etc/vconsole.conf.omarchy-cachyos.bak /etc/vconsole.conf
      ok "Restaurado /etc/vconsole.conf"
    fi
  elif grep -q 'KEYMAP=es' /etc/vconsole.conf 2>/dev/null; then
    # Eliminar líneas añadidas por el instalador
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s limpiaría teclado español de /etc/vconsole.conf\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" sed -i '/^KEYMAP=es$/d; /^XKBLAYOUT=es$/d; /^XKBMODEL=pc105$/d' /etc/vconsole.conf
      ok "Teclado español eliminado de /etc/vconsole.conf"
    fi
  fi

  # locale.gen - comentar es_ES.UTF-8 si lo añadimos
  if grep -q '^es_ES.UTF-8 UTF-8$' /etc/locale.gen 2>/dev/null; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s comentaría es_ES.UTF-8 en /etc/locale.gen\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" sed -i 's/^es_ES.UTF-8 UTF-8$/#es_ES.UTF-8 UTF-8/' /etc/locale.gen
      "${SUDO[@]}" locale-gen 2>/dev/null || true
      ok "Locale es_ES.UTF-8 comentado en /etc/locale.gen"
    fi
  fi

  # /etc/omarchy/language
  if [[ -f /etc/omarchy/language ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría /etc/omarchy/language\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" rm -f /etc/omarchy/language
      ok "Eliminado /etc/omarchy/language"
    fi
  fi

  # SDDM autologin
  if [[ -f /etc/sddm.conf.d/omarchy-autologin.conf ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría /etc/sddm.conf.d/omarchy-autologin.conf\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" rm -f /etc/sddm.conf.d/omarchy-autologin.conf
      ok "Eliminada config SDDM autologin"
    fi
  fi

  # Deshabilitar SDDM
  run_mut "${SUDO[@]}" systemctl disable sddm 2>/dev/null || true

  # pacman.conf backup
  if [[ -f /etc/pacman.conf.omarchy-cachyos.bak ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s restauraría /etc/pacman.conf desde backup\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" mv /etc/pacman.conf.omarchy-cachyos.bak /etc/pacman.conf
      ok "Restaurado /etc/pacman.conf"
    fi
  fi

  # /etc/profile.d/omarchy-autostart.sh
  if [[ -f /etc/profile.d/omarchy-autostart.sh ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría /etc/profile.d/omarchy-autostart.sh\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" rm -f /etc/profile.d/omarchy-autostart.sh
      ok "Eliminado auto-inicio TTY1"
    fi
  fi

  # Entrada de sesión Wayland
  if [[ -f /usr/share/wayland-sessions/omarchy.desktop ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s eliminaría /usr/share/wayland-sessions/omarchy.desktop\n' "$C_YELLOW" "$C_OFF"
    else
      "${SUDO[@]}" rm -f /usr/share/wayland-sessions/omarchy.desktop
      ok "Eliminada entrada de sesión Omarchy"
    fi
  fi
fi

# ============================================================
# 8. BACKUPS Y ESTADO
# ============================================================
info "=== Eliminando backups y estado ==="

if [[ -d /var/lib/omarchy-cachyos ]]; then
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s eliminaría /var/lib/omarchy-cachyos\n' "$C_YELLOW" "$C_OFF"
  else
    "${SUDO[@]}" rm -rf /var/lib/omarchy-cachyos
    ok "Eliminado /var/lib/omarchy-cachyos"
  fi
fi

# ============================================================
# 9. RECONSTRUIR INITRAMFS
# ============================================================
if (( REBUILD_INITRAMFS )); then
  info "=== Reconstruyendo initramfs (sin hooks de Omarchy) ==="
  if command -v mkinitcpio >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s ejecutaría: mkinitcpio -P\n' "$C_YELLOW" "$C_OFF"
    else
      run_mut "${SUDO[@]}" /usr/bin/mkinitcpio -P || warn "mkinitcpio -P reportó problemas"
      ok "Initramfs reconstruido"
    fi
  fi
fi

# ============================================================
# RESUMEN FINAL
# ============================================================
cat <<SUMMARY

${C_BOLD}Desinstalación completada.${C_OFF}

Se han eliminado/revertido:
  ✓ Paquetes Omarchy (meta-paquete + dependencias)
  ✓ Paquetes Docker / Portainer / Lazydocker
  ✓ OpenCode
  ✓ Repositorio [omarchy] y claves de firma
  ✓ Hooks de pacman (boot guards, identity, qt-fix)
  ✓ Hooks de mkinitcpio (omarchy*.conf, zz-omarchy-cachyos-hooks.conf)
  ✓ Scripts: omarchy-cachyos-restore-identity, omarchy-cachyos-qt-fix, etc.
  ✓ Guardia de Limine, snapper guard
  ✓ Configs de usuario: ~/.config/{hypr,waybar,wofi,mako,...}
  ✓ Bloque omarchy-cachyos en ~/.bashrc
  ✓ ~/.local/state/omarchy
  ✓ Configs sistema: vconsole.conf, locale.gen, sddm, omarchy/
  ✓ SDDM deshabilitado
  ✓ Entrada de sesión Wayland
  ✓ Backups: /var/lib/omarchy-cachyos
  ✓ Initramfs reconstruido

${C_YELLOW}NOTA:${C_OFF} Algunos paquetes base (hyprland, waybar, mako, etc.) pueden haber
quedado instalados si los tenías antes de Omarchy o son dependencias
de otros paquetes. Revisa con: pacman -Qqe | grep -E 'hypr|waybar|mako|sway|wofi'

Para limpiar paquetes huérfanos:
  sudo pacman -Rns \$(pacman -Qqdt)

SUMMARY

ok "Desinstalación completa finalizada."
