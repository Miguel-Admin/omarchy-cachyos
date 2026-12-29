# omarchy-cachyos

**Unofficial** script to bring the [Omarchy](https://omarchy.org) desktop
(Hyprland + Quickshell + Omarchy's packages and configs) to
[CachyOS](https://cachyos.org) — or any other Arch-based system.

Omarchy is officially installed from its own ISO only. This script *layers*
the same Omarchy experience on top of an existing installation:

1. Adds Omarchy's package repository (`pkgs.omarchy.org`) to `/etc/pacman.conf`
   (backing the file up first).
2. Imports and locally trusts Omarchy's package signing keys (embedded in the
   script, public keys only).
3. Plants no-op overrides for the pacman hooks that would deploy Limine to the
   ESP/NVRAM or take over initramfs builds (see below), so installing Omarchy
   **cannot change what your machine boots**.
4. Installs the `omarchy` meta-package (Hyprland, Quickshell, uwsm, themes,
   `omarchy-settings`, the `omarchy` CLI, …) plus `xdg-user-dirs` (needed by
   first-run provisioning). With `--full`, also the rest of Omarchy's base
   package list (docker, dev tools, etc.).
5. Restores the stock Arch mkinitcpio pacman hook, removes Limine's
   interactive `mkinitcpio` wrapper and disables Omarchy's mkinitcpio `HOOKS`
   override, so your kernels keep building their own initramfs.
6. Enables the Omarchy system services it ships (NetworkManager, Avahi, CUPS,
   systemd-oomd, …) when present, and configures the lock-screen PAM service
   (`omarchy-apply-lock`, needed for Super+L to authenticate).
7. Deploys Omarchy's shipped user configs into `~/.config` (existing files are
   kept, unless `--force-config`), appends a guarded Omarchy block to
   `~/.bashrc`, and marks Omarchy's migrations applied (a fresh Omarchy user
   starts from the final state; `--run-migrations` runs them for real).

It is **idempotent**: safe to run again after a failure or to update later.

## What it does NOT touch

- **Kernel** — your CachyOS kernel stays. (`linux-omarchy` is not installed,
  and Omarchy's initramfs `HOOKS` override is disabled.)
- **Bootloader & boot order** — `omarchy` hard-depends on `omarchy-boot` →
  `limine` + `limine-mkinitcpio-hook`, whose pacman hooks *would* deploy
  Limine to the ESP and register it in NVRAM. This script disables those hooks
  (same-name overrides in `/etc/pacman.d/hooks`, which take precedence),
  removes Limine's `mkinitcpio` wrapper, and checks NVRAM afterwards —
  warning (never auto-deleting) if a Limine entry ever shows up. Your
  GRUB/systemd-boot/CachyOS boot setup stays in charge.
- **Display manager** — nothing is enabled or replaced. Start the desktop
  yourself (see below).

Because of that, this is a best-effort community layer, not the supported
Omarchy install. Omarchy upstream is at <https://github.com/omacom/omarchy>.

## Companion Manager Script

The repository also includes `omarchy-cachyos-manager.sh`, a companion script
that provides an interactive TUI menu and CLI subcommands for managing Docker,
containers, and OpenCode. It also includes an automatic hardware resource
manager that inspects your PC at startup and adapts settings safely.

### Features

- **Hardware resource manager**: Automatically detects CPU, RAM, GPU, storage,
  battery, and system type (VM, laptop, Secure Boot) at startup. Saves a
  hardware profile to `/var/lib/omarchy-cachyos/hardware-profile.txt` (and
  `.json` if `jq` is available).
- **Safe automatic adaptations**: Installs CPU microcode (Intel/AMD), GPU
  userspace drivers (Intel/AMD), enables `fstrim.timer` for SSDs, and manages
  power profiles (TLP vs power-profiles-daemon) based on detected hardware.
- **Docker management**: Install Docker and related tools, manage containers
  (start/stop/restart/logs), prune unused resources, install Portainer web UI,
  and quick-install database containers (MySQL, PostgreSQL, Redis, MongoDB).
- **OpenCode management**: Install, update, remove, authenticate, and configure
  OpenCode. Set OpenCode as the default Omarchy agent.
- **Interactive TUI menu**: Uses `gum` for a beautiful terminal UI when
  available, with numbered bash menu fallback.
- **CLI subcommands**: All features available as non-interactive CLI commands
  for automation and scripting.

### Usage

```bash
# Interactive menu
./omarchy-cachyos-manager.sh

# CLI commands
./omarchy-cachyos-manager.sh status          # Show system status
./omarchy-cachyos-manager.sh hardware        # Show hardware profile
./omarchy-cachyos-manager.sh docker-install  # Install Docker
./omarchy-cachyos-manager.sh docker-start mycontainer
./omarchy-cachyos-manager.sh opencode-install
./omarchy-cachyos-manager.sh --dry-run status
```

### Requirements

- Works on Arch-based systems (CachyOS, Omarchy, etc.)
- Requires `sudo` for privileged operations
- Optional: `gum` for TUI, `jq` for JSON profiles, `docker` for container management

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/Miguel-Admin/omarchy-cachyos/main/omarchy-cachyos.sh | bash
```

…or clone and run:

```bash
git clone https://github.com/Miguel-Admin/omarchy-cachyos.git
cd omarchy-cachyos
./omarchy-cachyos.sh            # add --dry-run first if you like
```

### Options

| Flag | Effect |
| --- | --- |
| `--channel <stable\|rc\|edge>` | Omarchy package channel (default: `stable`) |
| `--language <code\|none>` | Desktop language (default: `es`, Español de España) |
| `--full` | Also install Omarchy's full base package list |
| `--force-config` | Replace existing `~/.config` entries (backing them up) |
| `--no-config` | Skip deploying user configs |
| `--run-migrations` | Run Omarchy's user migrations for real (default: mark them applied) |
| `--yes` | Skip the confirmation prompt |
| `--dry-run` | Print what would happen, change nothing |

> `--full` installs the ISO's *replacement* selection: it can swap conflicting
> packages you already have (e.g. `libreoffice-still` → `libreoffice-fresh`)
> and upgrade same-named packages from Omarchy's repo.

## Language & keyboard (default: Español de España)

By default the script configures Spanish (Spain) the same way Omarchy's own
Setup does:

- **Interface**: `es-MX` — Omarchy ships a single Spanish UI translation;
  there is no separate `es-ES` string set.
- **Session locale**: `es_ES.UTF-8` (Spain's number/date formats), generated
  into the locale archive and exported to the session via
  `~/.config/uwsm/env.d/50-omarchy-language`.
- **Keyboard**: `KEYMAP=es`, `XKBLAYOUT=es`, `XKBMODEL=pc105` in
  `/etc/vconsole.conf` (backed up first) — the lines Hyprland and the login
  screen read.

The system locale (`/etc/locale.conf`) is left untouched, per Omarchy's
design: the desktop language applies per user. If you already picked a
language, the script never overrides it (the keyboard is still (re)paired on
every run, so partial failures get repaired). Any other Omarchy language works
via `--language <code>` (see `omarchy-language list`); `--language none` skips
this entirely. Re-login after installing for it to apply.

## After installing

Start the desktop from a TTY (Ctrl+Alt+F3, log in):

```bash
uwsm start hyprland.desktop
```

Then, at any time:

```bash
omarchy update            # update Omarchy + system packages
omarchy theme list        # browse themes
omarchy theme set <name>  # apply one
```

If Hyprland refuses to start because of a version mismatch between CachyOS's
Hyprland and the one Omarchy's configs expect, force Omarchy's build:

```bash
sudo pacman -S hyprland   # picks the newer of the two repos automatically
```

If the first-login provisioning didn't complete (minimal CachyOS installs
lack some optional tools), recover with:

```bash
omarchy-provision-user --force
```

## Keeping it updated

- Update with **`omarchy update`**. Omarchy installs a pacman guard hook that
  blocks direct `sudo pacman -Syu` (bypass: `OMARCHY_ALLOW_DIRECT_PACMAN=1`).
- The boot-safe hook overrides live in `/etc/pacman.d/hooks` and survive
  package upgrades, but package updates can also drop `.pacnew` files or
  restore Limine's wrapper. **Re-run this script after major updates** — it is
  idempotent and re-asserts the boot-safe setup.
- Services enabled by the script: NetworkManager, Avahi, CUPS (socket),
  systemd-oomd (kills runaway scopes under memory pressure), Docker socket
  (if installed), `linux-modules-cleanup`. `power-profiles-daemon` is skipped
  when TLP is active; `systemd-resolved` is only enabled when already in use.

## Removing the layer

```bash
# packages (add the ones this install actually pulled in)
sudo pacman -Rns omarchy omarchy-settings omarchy-keyring \
    omarchy-boot limine limine-mkinitcpio-hook limine-snapper-sync snapper

# boot-safe overrides and leftovers
sudo rm -f /etc/pacman.d/hooks/80-limine-efi-deploy.hook \
           /etc/pacman.d/hooks/90-omarchy-boot-splash.hook \
           /etc/pacman.d/hooks/91-omarchy-initcpio-rebuild.hook \
           /etc/pacman.d/hooks/99-omarchy-limine.hook \
           /usr/local/bin/mkinitcpio
sudo mv /etc/mkinitcpio.conf.d/00-omarchy-hooks.conf.omarchy-cachyos-disabled \
        /etc/mkinitcpio.conf.d/00-omarchy-hooks.conf   # if it was disabled
sudo rm -f /etc/pacman.d/hooks/90-mkinitcpio-install.hook  # restore stock hook

# repo + keys
sudo nano /etc/pacman.conf        # delete the [omarchy] section
sudo pacman-key --delete-key 40DFB630FF42BCFFB047046CF0134EE680CAC571
sudo pacman-key --delete-key 0C370F6E842C95CE724A651F8421F6BC798B6132

# if a Limine NVRAM entry ever appeared (the script warns about it):
sudo efibootmgr                   # find the Limine Boot#### number
sudo efibootmgr -b XXXX -B
```

Backups kept by the script: `/etc/pacman.conf.omarchy-cachyos.bak`,
`/etc/vconsole.conf.omarchy-cachyos.bak`.

## Requirements

- CachyOS (or another Arch-based distro), x86_64
- A user with `sudo`
- Network access to `pkgs.omarchy.org`

---

## Resumen en español

Script **no oficial** para tener el escritorio Omarchy (Hyprland + Quickshell
+ paquetes y configs de Omarchy) sobre CachyOS u otra distro basada en Arch.

Añade el repositorio de paquetes de Omarchy, confía sus claves firmadas
(incluidas en el script), instala el meta-paquete `omarchy`, copia las configs
de usuario a `~/.config` y **configura todo en español de España**: interfaz
`es-MX` (la única traducción al español que trae Omarchy), locale de sesión
`es_ES.UTF-8` (formatos de España) y teclado `es`. Si ya elegiste otro
idioma, no se pisa.

Lo importante: Omarchy depende de Limine, cuyos hooks de pacman pueden
**reescribir el arranque (ESP/NVRAM)**. Este script desactiva esos hooks,
restaura el hook estándar de mkinitcpio y desactiva el override de initramfs
de Omarchy: tu kernel, tu gestor de arranque y tu orden de arranque de CachyOS
se quedan como estaban. Tampoco toca el display manager. Es idempotente:
vuélvelo a ejecutar tras actualizaciones mayores para re-afirmar la
configuración segura.

```bash
curl -fsSL https://raw.githubusercontent.com/Miguel-Admin/omarchy-cachyos/main/omarchy-cachyos.sh | bash
```

Después, arranca el escritorio desde una TTY con `uwsm start hyprland.desktop`
y actualiza con `omarchy update` (el guard de Omarchy bloquea el
`sudo pacman -Syu` directo). Omarchy oficial se instala solo desde su
ISO: <https://omarchy.org>. Proyecto upstream: <https://github.com/omacom/omarchy>.