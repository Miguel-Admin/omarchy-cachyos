# omarchy-cachyos

Scripts no oficiales para instalar y gestionar Omarchy en CachyOS/Arch.

## Scripts incluidos

### 1. `omarchy-installer.sh`
Instalación de Omarchy + Administrador del Sistema + OpenCode

- Instalación completa de Omarchy (Hyprland, Quickshell, temas, configs)
- Administrador de recursos de hardware automático
- Gestión de OpenCode (instalar, actualizar, autenticar, configurar)
- Detección y adaptación automática al hardware
- Protección del arranque (no modifica bootloader ni orden de arranque)
- Interfaz en español por defecto

**Sin Docker** - Para Docker usa `omarchy-installer-docker.sh`

### 2. `omarchy-installer-docker.sh`
Instalación de Omarchy + Administrador del Sistema + OpenCode + Docker

- Todo lo incluido en `omarchy-installer.sh`
- Gestión completa de Docker y contenedores
- Instalación de Portainer (interfaz web para Docker)
- Comandos CLI para gestionar contenedores
- Soporte para lazydocker (TUI de Docker)

## Instalación rápida

### Opción 1: Instalador básico (sin Docker)
```bash
curl -fsSL https://raw.githubusercontent.com/Miguel-Admin/omarchy-cachyos/main/omarchy-installer.sh | bash
```

### Opción 2: Instalador con Docker
```bash
curl -fsSL https://raw.githubusercontent.com/Miguel-Admin/omarchy-cachyos/main/omarchy-installer-docker.sh | bash
```

### Opción 3: Clonar y ejecutar
```bash
git clone https://github.com/Miguel-Admin/omarchy-cachyos.git
cd omarchy-cachyos
./omarchy-installer.sh          # o ./omarchy-installer-docker.sh
```

## Uso

### Instalación interactiva
```bash
./omarchy-installer.sh
```

### Comandos CLI
```bash
# Estado del sistema
./omarchy-installer.sh status

# Perfil de hardware
./omarchy-installer.sh hardware

# OpenCode
./omarchy-installer.sh opencode-install
./omarchy-installer.sh opencode-auth
./omarchy-installer.sh opencode-launch

# Docker (solo en omarchy-installer-docker.sh)
./omarchy-installer-docker.sh docker-install
./omarchy-installer-docker.sh docker-start mi-contenedor
./omarchy-installer-docker.sh docker-logs mi-contenedor
./omarchy-installer-docker.sh docker-tui
```

### Opciones de instalación
```bash
./omarchy-installer.sh --dry-run          # Simular instalación
./omarchy-installer.sh --language es      # Español (por defecto)
./omarchy-installer.sh --language en      # Inglés
./omarchy-installer.sh --full             # Lista completa de paquetes
./omarchy-installer.sh --help             # Mostrar ayuda
```

## Características

### Administrador de recursos de hardware
- Detección automática de CPU, RAM, GPU, almacenamiento, batería
- Adaptaciones seguras automáticas:
  - Microcódigo de CPU (Intel/AMD)
  - Drivers de GPU (Intel/AMD)
  - fstrim.timer para SSDs
  - Perfiles de energía (TLP vs power-profiles-daemon)
- Perfil de hardware guardado en `/var/lib/omarchy-cachyos/hardware-profile.txt`

### Protección del arranque
- No modifica el kernel ni el gestor de arranque
- Desactiva hooks de Limine que podrían cambiar el arranque
- Protege la identidad del sistema (/etc/os-release, etc.)
- Restauración automática después de actualizaciones

### OpenCode
- Instalación desde repositorio de Omarchy
- Autenticación y configuración
- Establecer como agente por defecto
- Listed de instalaciones múltiples

### Docker (solo en omarchy-installer-docker.sh)
- Instalación de Docker, docker-compose, docker-buildx
- Gestión de contenedores (start, stop, restart, logs)
- Portainer (interfaz web)
- lazydocker (TUI)
- Detección de conflictos con Podman
- Soporte para GPUs NVIDIA

## Requisitos

- Sistema basado en Arch Linux (CachyOS, Omarchy, etc.)
- Usuario con sudo
- Arquitectura x86_64
- Acceso a internet

## Notas importantes

- **Omarchy oficial** se instala solo desde su ISO: https://omarchy.org
- Estos scripts son **no oficiales** y son una capa sobre CachyOS
- **Idempotentes**: seguros para ejecutar múltiples veces
- **No tocan** el kernel, bootloader ni orden de arranque
- El idioma por defecto es español (España)

## Solución de problemas

### El script no se ejecuta
```bash
chmod +x omarchy-installer.sh
./omarchy-installer.sh
```

### Error de permisos
```bash
# El script usa sudo internamente, asegúrate de que tu usuario esté en el grupo wheel
sudo usermod -aG wheel $USER
# Reinicia sesión después
```

### OpenCode no se encuentra
```bash
# Verifica que Omarchy esté instalado
pacman -Q omarchy

# Reinstala OpenCode
./omarchy-installer.sh opencode-install
```

## Enlaces

- **Omarchy oficial**: https://omarchy.org
- **Repositorio upstream**: https://github.com/omacom/omarchy
- **CachyOS**: https://cachyos.org

## Licencia

MIT License - Ver LICENSE para más detalles

## Autor

Miguel-Admin

---

**Nota**: Estos scripts son proyectos de la comunidad y no están oficialmente respaldados por Omarchy. Úsalos bajo tu propio riesgo.
