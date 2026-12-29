#!/usr/bin/env bash
#
# omarchy-cachyos — bring the Omarchy desktop to CachyOS (unofficial).
#
# Adds Omarchy's package repository, trusts its signing key, installs the
# Omarchy stack (omarchy, omarchy-settings, Hyprland, Quickshell, themes,
# …) and deploys Omarchy's shipped user configs into ~/.config.
#
# UNOFFICIAL: Omarchy is officially installed from its own ISO. This script
# layers the same packages and configuration on top of an existing CachyOS
# (or other Arch-based) system. It is idempotent: safe to re-run.
#
# It does NOT touch:
#   - the kernel (your linux-cachyos / linux kernel stays)
#   - the bootloader (Limine is installed as a package but not configured)
#   - the display manager (start Hyprland yourself, see the final summary)
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/Miguel-Admin/omarchy-cachyos/main/omarchy-cachyos.sh | bash
#   or:
#   ./omarchy-cachyos.sh [options]
#
# Options:
#   --channel <stable|rc|edge>   Omarchy package channel (default: stable)
#   --language <code|none>       Desktop language (default: es = Español
#                                (España): interface es-MX — Omarchy's only
#                                Spanish translation — with the es_ES.UTF-8
#                                session locale and the es keyboard. Any other
#                                code from `omarchy-language list` works too.
#   --full                       Also install the rest of Omarchy's base
#                                package list (docker, dev tools, …)
#   --force-config               Overwrite existing ~/.config entries
#                                (existing ones are backed up first)
#   --no-config                  Do not deploy user configs
#   --yes                        Do not ask for confirmation
#   --run-migrations             Actually run Omarchy's user migrations
#                                (default: mark them applied, as a fresh
#                                Omarchy install does)
#   --dry-run                    Show what would be done, change nothing
#   -h, --help                   Show this help
#
# Source: https://github.com/omacom/omarchy (Omarchy itself is MIT licensed)

set -euo pipefail

CHANNEL="stable"
LANGUAGE_CODE="es"
FULL=0
FORCE_CONFIG=0
DEPLOY_CONFIG=1
ASSUME_YES=0
DRY_RUN=0
RUN_MIGRATIONS=0

# ---------------------------------------------------------------- logging --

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

# $@ : command to run only when not in --dry-run; in dry-run, print it.
run_mut() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s %s\n' "$C_YELLOW" "$C_OFF" "$*"
  else
    "$@"
  fi
}

# ------------------------------------------------------------- arguments --

usage() {
  local self="${BASH_SOURCE[0]:-}"
  if [[ -n $self && -r $self ]]; then
    awk 'NR > 1 && /^set -euo pipefail/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$self"
  else
    echo "omarchy-cachyos.sh — run it from a file, or read the README:"
    echo "  https://github.com/omacom/omarchy (upstream) — this script: see README.md"
  fi
}

while (( $# )); do
  case "$1" in
    --channel)      [[ $# -ge 2 ]] || die "--channel needs a value"; CHANNEL="$2"; shift 2 ;;
    --channel=*)    CHANNEL="${1#*=}"; shift ;;
    --language)     [[ $# -ge 2 ]] || die "--language needs a value"; LANGUAGE_CODE="$2"; shift 2 ;;
    --language=*)   LANGUAGE_CODE="${1#*=}"; shift ;;
    --full)         FULL=1; shift ;;
    --force-config) FORCE_CONFIG=1; shift ;;
    --no-config)    DEPLOY_CONFIG=0; shift ;;
    --yes|-y)       ASSUME_YES=1; shift ;;
    --run-migrations) RUN_MIGRATIONS=1; shift ;;
    --dry-run)      DRY_RUN=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "Unknown option: $1 (see --help)" ;;
  esac
done

case "$CHANNEL" in
  stable|rc|edge) ;;
  *) die "Invalid channel: $CHANNEL (expected stable, rc or edge)" ;;
esac

if [[ $LANGUAGE_CODE != "none" && ! $LANGUAGE_CODE =~ ^[a-z]{2,3}(-[A-Za-z]{2})?$ ]]; then
  die "Invalid language code: $LANGUAGE_CODE (use 'none' to skip, or a code from 'omarchy-language list')"
fi

# Single source of truth for the user config dir, mirroring how Omarchy's own
# tools resolve it (XDG_CONFIG_HOME when set, ~/.config otherwise).
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"

# -------------------------------------------------------------- preflight --

(( EUID != 0 )) || die "Do not run as root. Run as your normal user; the script uses sudo when needed."

command -v pacman >/dev/null 2>&1 || die "pacman not found — this script is for Arch-based systems."
command -v curl   >/dev/null 2>&1 || die "curl is required."
command -v gpg    >/dev/null 2>&1 || die "gpg is required."

ARCH="$(uname -m)"
[[ $ARCH == "x86_64" ]] || die "Only x86_64 is supported (Omarchy publishes no stable aarch64 channel)."

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  DISTRO_NAME="${PRETTY_NAME:-${ID:-unknown}}"
  case " ${ID:-} ${ID_LIKE:-} " in
    *arch*|*cachyos*) ;;
    *) warn "$DISTRO_NAME does not look Arch-based — this script is untested here." ;;
  esac
  case " ${ID:-} ${ID_LIKE:-} " in
    *cachyos*) ;;
    *) [[ $DISTRO_NAME == *CachyOS* ]] || warn "This script targets CachyOS; you are on: $DISTRO_NAME" ;;
  esac
else
  DISTRO_NAME="unknown"
  [[ -e /etc/arch-release ]] || die "Cannot verify an Arch-based system (/etc/os-release missing)."
fi

if ! id -nG | tr ' ' '\n' | grep -qx wheel; then
  warn "User '$(id -un)' is not in the 'wheel' group (sudo may not work)."
fi

if [[ -e /var/lib/pacman/db.lck ]]; then
  die "A pacman transaction is in progress (/var/lib/pacman/db.lck). Try again later."
fi

if (( DRY_RUN == 0 )); then
  SUDO=(sudo)
  info "Requesting sudo access…"
  sudo -v || die "sudo is required."
else
  SUDO=(sudo)
fi

# Channel root; the pacman.conf Server line appends /$arch, which pacman
# expands (same layout as Omarchy's own pacman templates).
REPO_URL="https://pkgs.omarchy.org/$CHANNEL"

info "Checking Omarchy package repository ($REPO_URL/x86_64)…"
if (( DRY_RUN == 0 )); then
  # Ranged GET instead of HEAD: some proxies/CDNs reject HEAD requests.
  curl -fsS --max-time 15 -r 0-0 -o /dev/null "$REPO_URL/x86_64/omarchy.db" \
    || die "Cannot reach $REPO_URL — check your network."
fi

# ------------------------------------------------------------ confirmation --

if (( ASSUME_YES == 0 && DRY_RUN == 0 )) && [[ -t 0 ]]; then
  printf '%s' "This will add Omarchy's repo and install the Omarchy desktop on $DISTRO_NAME. Continue? [y/N] "
  read -r ANSWER || ANSWER=n   # Ctrl+D must not abort silently
  [[ ${ANSWER,,} == y* || ${ANSWER,,} == si* ]] || die "Aborted."
fi

# --------------------------------------------------- embedded Omarchy key --
# Public signing keys of the Omarchy package repository, copied verbatim from
# the omarchy-keyring package (/usr/share/pacman/keyrings/omarchy.gpg).
# Public keys only — safe to redistribute. If Omarchy rotates keys, update
# this block (or re-run after installing omarchy-keyring and run
# `sudo pacman-key --populate`).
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

# Master fingerprints of every "Omarchy" key currently in pacman's keyring.
omarchy_key_fprs() {
  "${SUDO[@]}" gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys 2>/dev/null | awk -F: '
    $1 == "pub" { fpr = "" }
    $1 == "fpr" && fpr == "" { fpr = $10 }
    $1 == "uid" && $10 ~ /Omarchy/ && fpr != "" { print fpr }
  '
}

# ------------------------------------------------------- 1. pacman repo ----

info "Configuring pacman repository…"

if (( DRY_RUN == 0 )); then
  if ! grep -q '^\[omarchy\]' /etc/pacman.conf; then
    [[ -e /etc/pacman.conf.omarchy-cachyos.bak ]] || \
      run_mut "${SUDO[@]}" cp -p /etc/pacman.conf /etc/pacman.conf.omarchy-cachyos.bak
    # Make sure the file ends with a newline before appending.
    if [[ -n $(tail -c1 /etc/pacman.conf) ]]; then
      run_mut "${SUDO[@]}" sh -c 'echo >> /etc/pacman.conf'
    fi
    # $arch stays literal (pacman expands it); REPO_URL is whitelisted above.
    # shellcheck disable=SC2016
    printf '\n[omarchy]\nServer = %s/$arch\n' "$REPO_URL" | "${SUDO[@]}" tee -a /etc/pacman.conf >/dev/null
    ok "Added [omarchy] repository to /etc/pacman.conf"
  else
    ok "[omarchy] repository already present in /etc/pacman.conf"
    existing_server=$(awk '/^\[omarchy\]/{f=1;next} /^\[/{f=0} f && /^Server/{sub(/^Server *= */,""); print; exit}' /etc/pacman.conf)
    if [[ -n $existing_server && $existing_server != *"$CHANNEL"* ]]; then
      warn "Existing [omarchy] Server ($existing_server) differs from channel '$CHANNEL' — leaving it untouched."
    fi
  fi
else
  if grep -q '^\[omarchy\]' /etc/pacman.conf 2>/dev/null; then
    printf '%s[dry-run]%s [omarchy] repo already in /etc/pacman.conf — leaving it untouched\n' "$C_YELLOW" "$C_OFF"
  else
    # shellcheck disable=SC2016  # $arch must stay literal, as in pacman.conf
    printf '%s[dry-run]%s would back up /etc/pacman.conf and add:\n  [omarchy]\n  Server = %s/$arch\n' "$C_YELLOW" "$C_OFF" "$REPO_URL"
  fi
fi

# ---------------------------------------------------------- 2. keyring -----

info "Trust checking the Omarchy signing key…"

if (( DRY_RUN == 0 )); then
  if [[ -z $(omarchy_key_fprs || true) ]]; then
    key_file=$(mktemp /tmp/omarchy-keyring.XXXXXX)
    trap 'rm -f "${key_file:-}"' EXIT
    printf '%s\n' "$OMARCHY_KEYRING" > "$key_file"
    run_mut "${SUDO[@]}" pacman-key --add "$key_file" || warn "Could not add the key (already present?)."
    rm -f "$key_file"
  fi

  fprs=$(omarchy_key_fprs || true)
  [[ -n $fprs ]] || die "Omarchy signing key not found in the pacman keyring — cannot continue."
  while read -r fpr; do
    [[ -n $fpr ]] || continue
    if "${SUDO[@]}" pacman-key --lsign-key "$fpr" >/dev/null 2>&1; then
      ok "Trusted Omarchy key $fpr"
    else
      warn "Could not locally sign key $fpr — pacman may reject Omarchy packages."
    fi
  done <<< "$fprs"
else
  printf '%s[dry-run]%s would import the embedded Omarchy key (if missing) and locally sign it\n' "$C_YELLOW" "$C_OFF"
fi

# ------------------------------------------------- 3. boot protection -------

# `omarchy` hard-depends on omarchy-boot -> limine + limine-mkinitcpio-hook.
# Their pacman hooks would deploy Limine to the ESP/NVRAM (possibly changing
# what this machine boots) and take over initramfs builds. Plant same-name
# overrides in /etc/pacman.d/hooks — the man page says hooks in later HookDir
# directories take precedence — so the transaction cannot touch the boot
# stack. /etc files persist across package upgrades; re-run this script after
# big updates to re-assert them.
#
# NOTE: 90-mkinitcpio-install.hook is shipped by limine-mkinitcpio-hook as a
# conffile AT that exact /etc path, so it cannot be pre-planted (pacman would
# refuse "file exists in filesystem"); it is replaced after the transaction.

NOOP_HOOK_BODY=$(cat <<'NOOP_HOOK_EOF'
[Trigger]
Type = Package
Operation = Install
Operation = Upgrade
Target = *

[Action]
Description = Disabled by omarchy-cachyos (boot-safe CachyOS layer)
When = PostTransaction
Exec = /bin/true
NOOP_HOOK_EOF
)

plant_noop_hook() {
  local name="$1"
  local dest="/etc/pacman.d/hooks/$name"
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would plant a no-op override for %s in /etc/pacman.d/hooks\n' \
      "$C_YELLOW" "$C_OFF" "$name"
  else
    "${SUDO[@]}" mkdir -p /etc/pacman.d/hooks
    printf '%s\n' "$NOOP_HOOK_BODY" | "${SUDO[@]}" tee "$dest" >/dev/null
  fi
}

plant_boot_guards() {
  # Hooks whose /etc path is NOT owned by any package: safe to pre-plant.
  plant_noop_hook 80-limine-efi-deploy.hook      # limine-install -> ESP/NVRAM
  plant_noop_hook 90-omarchy-boot-splash.hook    # boot image rebuilds
  plant_noop_hook 91-omarchy-initcpio-rebuild.hook  # omarchy initramfs sync
  plant_noop_hook 99-omarchy-limine.hook         # BOOTX64.EFI copy on limine upgrades
}

info "Planting boot-safe pacman hook overrides…"
plant_boot_guards

# -------------------------------------------------------- 4. packages ------

info "Refreshing pacman sync databases…"
run_mut "${SUDO[@]}" pacman -Sy

# xdg-user-dirs: first-run provisioning (omarchy-provision-user) needs it to
# create ~/Documents etc.; it is not a dependency of the omarchy meta-package.
CORE_PKGS=(omarchy xdg-user-dirs)

info "Installing Omarchy core (meta-package 'omarchy': Hyprland, Quickshell, themes, settings, …)…"
run_mut "${SUDO[@]}" pacman -S --needed --noconfirm "${CORE_PKGS[@]}"

if (( FULL )); then
  info "--full: installing the rest of Omarchy's base package list…"
  pkg_list=/usr/share/omarchy/install/omarchy-base.packages
  warn "The base list is Omarchy ISO's full selection: it may REPLACE conflicting packages you have (e.g. libreoffice-still -> libreoffice-fresh) and upgrade same-named packages from Omarchy's repo."
  if [[ -r $pkg_list ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s would install the extra packages from %s that exist in the configured repositories (filtered at runtime)\n' "$C_YELLOW" "$C_OFF" "$pkg_list"
    else
      mapfile -t available < <(pacman -Sl | awk '{print $2}' | sort -u)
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
        warn "Skipping ${#missing_pkgs[@]} package(s) not found in any configured repository: ${missing_pkgs[*]}"
      fi
      if (( ${#extra[@]} )); then
        run_mut "${SUDO[@]}" pacman -S --needed --noconfirm "${extra[@]}"
      else
        warn "No extra packages to install."
      fi
    fi
  else
    warn "$pkg_list not found — skipping --full (install 'omarchy' first, then re-run with --full)."
  fi
fi

# --------------------------------------------- 5. boot cleanup (post) ------

# Run after the pacman transactions: limine-mkinitcpio-hook has now placed its
# conffile and wrapper, omarchy-settings its mkinitcpio drop-in.
restore_boot_stack() {
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would: replace /etc/pacman.d/hooks/90-mkinitcpio-install.hook with the stock Arch one, remove the /usr/local/bin/mkinitcpio wrapper, disable /etc/mkinitcpio.conf.d/00-omarchy-hooks.conf, re-plant the boot guards and check NVRAM for Limine entries\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  # 1. Stock Arch initramfs hook instead of limine's replacement.
  local std_hook=/usr/share/libalpm/hooks/90-mkinitcpio-install.hook
  if [[ -r $std_hook ]]; then
    "${SUDO[@]}" cp "$std_hook" /etc/pacman.d/hooks/90-mkinitcpio-install.hook
    ok "Restored the stock mkinitcpio pacman hook"
  else
    warn "Stock mkinitcpio hook not found — kernel updates may not rebuild initramfs."
  fi

  # 2. Remove limine's interactive mkinitcpio wrapper (shadows /usr/bin).
  if [[ -e /usr/local/bin/mkinitcpio ]]; then
    "${SUDO[@]}" rm -f /usr/local/bin/mkinitcpio
    ok "Removed the /usr/local/bin/mkinitcpio wrapper (limine-mkinitcpio-hook may restore it on upgrade — re-run this script then)"
  fi

  # 3. Keep CachyOS kernels on their own initramfs HOOKS baseline.
  local omarchy_hooks=/etc/mkinitcpio.conf.d/00-omarchy-hooks.conf
  if [[ -e $omarchy_hooks && ! -e $omarchy_hooks.omarchy-cachyos-disabled ]]; then
    "${SUDO[@]}" mv "$omarchy_hooks" "$omarchy_hooks.omarchy-cachyos-disabled"
    ok "Disabled Omarchy's mkinitcpio HOOKS override (restored by omarchy-settings upgrades — re-run this script then)"
  fi

  # 4. Re-plant the guards in case a package scriptlet overwrote any.
  plant_boot_guards

  # 5. Safety net: warn (never auto-delete) if Limine reached the NVRAM.
  if command -v efibootmgr >/dev/null 2>&1; then
    local limine_entries
    limine_entries=$(efibootmgr 2>/dev/null | grep -i "limine" || true)
    if [[ -n $limine_entries ]]; then
      warn "Limine entries found in NVRAM boot order:"
      printf '%s\n' "$limine_entries" >&2
      warn "Remove them with: sudo efibootmgr -b <Boot####> -B   (see 'sudo efibootmgr' for the numbers)"
    fi
  fi
}

restore_boot_stack

# --------------------------------------------------------- 6. services -----

info "Enabling Omarchy services (when present)…"

# Enable only — like Omarchy's own installer, which expects a reboot next.
enable_unit() {
  local unit="$1"
  if systemctl cat "$unit" >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      run_mut "${SUDO[@]}" systemctl enable "$unit"
    else
      run_mut "${SUDO[@]}" systemctl enable "$unit" >/dev/null 2>&1 || warn "Could not enable $unit"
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

# power-profiles-daemon fights TLP for power management: skip when TLP runs.
if systemctl is-active tlp >/dev/null 2>&1; then
  info "TLP is active — skipping power-profiles-daemon (they conflict)."
else
  enable_unit power-profiles-daemon.service
fi

# systemd-resolved only when the system already leans on it.
if systemctl is-enabled systemd-resolved >/dev/null 2>&1 \
  || [[ $(readlink /etc/resolv.conf 2>/dev/null) == *stub* ]]; then
  enable_unit systemd-resolved.service
else
  info "systemd-resolved not in use — leaving the DNS stack untouched."
fi

if systemctl cat NetworkManager-wait-online.service >/dev/null 2>&1; then
  if (( DRY_RUN )); then
    run_mut "${SUDO[@]}" systemctl mask NetworkManager-wait-online.service
  else
    run_mut "${SUDO[@]}" systemctl mask NetworkManager-wait-online.service >/dev/null 2>&1 || true
  fi
fi

# PAM service for Quickshell's lock screen (Super+L): without it the lock
# cannot authenticate. omarchy-apply-lock writes /etc/pam.d/omarchy-lock-password.
if command -v omarchy-apply-lock >/dev/null 2>&1; then
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would run: sudo omarchy-apply-lock (lock screen PAM)\n' "$C_YELLOW" "$C_OFF"
  else
    if "${SUDO[@]}" omarchy-apply-lock >/dev/null 2>&1; then
      ok "Lock screen PAM configured"
    else
      warn "omarchy-apply-lock failed — run it manually (Super+L may not authenticate)."
    fi
  fi
fi

# --------------------------------------------------- 7. user configs -------

deploy_user_config() {
  local src name target backup copied=0 skipped=0

  [[ -d /usr/share/omarchy/config ]] || { warn "No shipped configs found — skipping."; return; }
  mkdir -p "$CONFIG_HOME"

  for src in /usr/share/omarchy/config/*; do
    [[ -e $src ]] || continue   # empty dir: the glob stays literal
    name="${src##*/}"
    target="$CONFIG_HOME/$name"

    if [[ -e "$target" ]]; then
      if (( FORCE_CONFIG )); then
        backup="$target.bak.$(date +%s).$$"
        if (( DRY_RUN )); then
          printf '%s[dry-run]%s would replace %s (backup: %s)\n' "$C_YELLOW" "$C_OFF" "$target" "$backup"
        else
          mv "$target" "$backup"
          cp -a "$src" "$target"
          ok "Replaced $target (backup: $backup)"
        fi
        copied=$((copied + 1))
      else
        skipped=$((skipped + 1))
      fi
    else
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s would copy %s -> %s\n' "$C_YELLOW" "$C_OFF" "$src" "$target"
      else
        cp -a "$src" "$target"
      fi
      copied=$((copied + 1))
    fi
  done

  # Hyprland toggle flags — the tail of what `omarchy refresh hyprland` seeds
  # (that command also overwrites the hypr Lua configs; use --force-config for
  # those).
  local flags_src="$HOME/.local/state/omarchy/toggles/hypr/flags.lua"
  if [[ ! -e $flags_src && -r /usr/share/omarchy/default/hypr/toggles/flags.lua ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s would seed %s\n' "$C_YELLOW" "$C_OFF" "$flags_src"
    else
      mkdir -p "$(dirname "$flags_src")"
      cp /usr/share/omarchy/default/hypr/toggles/flags.lua "$flags_src"
    fi
  fi

  if (( DRY_RUN )); then
    info "User configs: would deploy $copied, $skipped already present (use --force-config to replace)."
  else
    info "User configs: $copied deployed, $skipped already present (use --force-config to replace)."
  fi

  # Shell environment: skel's .bashrc sources Omarchy's env-bootstrap + rc.
  # Append a guarded block to the existing .bashrc instead of replacing it.
  local bashrc="$HOME/.bashrc" marker="# >>> omarchy-cachyos >>>"
  if grep -qF "$marker" "$bashrc" 2>/dev/null; then
    :
  elif (( DRY_RUN )); then
    printf '%s[dry-run]%s would append the Omarchy shell block to %s\n' "$C_YELLOW" "$C_OFF" "$bashrc"
  else
    {
      printf '\n%s\n' "$marker"
      printf '[[ -r /usr/share/omarchy/default/bash/env-bootstrap ]] && source /usr/share/omarchy/default/bash/env-bootstrap\n'
      # shellcheck disable=SC2016  # the block is data: expand in the user's shell
      printf 'if [[ $- == *i* ]] && [[ -r "${OMARCHY_PATH:-/usr/share/omarchy}/default/bash/rc" ]]; then\n'
      # shellcheck disable=SC2016
      printf '  source "${OMARCHY_PATH:-/usr/share/omarchy}/default/bash/rc"\n'
      printf 'fi\n'
      printf '# <<< omarchy-cachyos <<<\n'
    } >> "$bashrc"
    ok "Omarchy shell environment added to ~/.bashrc"
  fi

  # Migrations: a fresh Omarchy user starts from the FINAL state — /etc/skel
  # ships empty markers for every migration (that is what
  # omarchy-provision-user --first-install does). Running all of them on an
  # existing system would replay years of upgrade history (sudoers edits, udev
  # rules, resolv.conf handling…), so mark them applied instead.
  # --run-migrations runs them for real.
  local skel_migrations=/etc/skel/.local/state/omarchy/migrations
  local state_dir="$HOME/.local/state/omarchy/migrations"
  if (( RUN_MIGRATIONS )); then
    if command -v omarchy-migrate >/dev/null 2>&1; then
      if (( DRY_RUN )); then
        printf '%s[dry-run]%s would run omarchy-migrate (--run-migrations)\n' "$C_YELLOW" "$C_OFF"
      else
        omarchy-migrate || warn "omarchy-migrate reported problems — run it manually later."
      fi
    fi
  elif [[ -d $skel_migrations ]]; then
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s would mark the Omarchy migrations applied (skel markers -> %s)\n' "$C_YELLOW" "$C_OFF" "$state_dir"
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
      ok "Migrations marked applied ($marked new markers; use --run-migrations to run them for real)"
    fi
  fi
}

if (( DEPLOY_CONFIG )); then
  info "Deploying Omarchy user configs…"
  deploy_user_config
fi

# ------------------------------------------------------ 8. language ---------

# Configure the desktop language and (for "es") the keyboard.
#
# Omarchy ships a single Spanish UI translation, es-MX. The default "es"
# preset therefore uses es-MX for the interface while setting Spain's session
# locale (es_ES.UTF-8, written to ~/.config/uwsm/env.d where uwsm exports it
# at login) and the Spanish console/XKB keyboard — the same arrangement as
# Omarchy's own Setup > Region > Language for a user from Spain. The system
# locale (/etc/locale.conf) stays as it is, per Omarchy's design: the desktop
# language applies per user, the console stays neutral.
configure_language() {
  local code="$LANGUAGE_CODE"

  if [[ $code == "none" ]]; then
    info "Language setup skipped (--language none)."
    return
  fi

  # A language the user already chose is kept — a preset is a default, never
  # an override (same rule as `omarchy-language seed`). CONFIG_HOME mirrors
  # how omarchy-language itself resolves the config dir.
  local lang_file="$CONFIG_HOME/omarchy/language"
  if [[ -s $lang_file ]]; then
    info "Language already configured ($(head -n1 "$lang_file")) — leaving it untouched."
    return
  fi

  local ui_code session_locale
  if [[ $code == "es" ]]; then
    ui_code="es-MX"            # Omarchy's only Spanish UI translation
    session_locale="es_ES.UTF-8"
  else
    if ! command -v jq >/dev/null 2>&1; then
      warn "jq is required to resolve language codes — skipping language setup."
      return
    fi
    local registry=/usr/share/omarchy/default/i18n/locales.json
    if [[ ! -r $registry ]] || ! jq -e --arg c "$code" 'has($c)' "$registry" >/dev/null 2>&1; then
      warn "Unknown language code '$code' — see 'omarchy-language list'. Skipping language setup."
      return
    fi
    ui_code="$code"
    session_locale="$(omarchy-language locale "$code" 2>/dev/null || true)"
    if [[ -z $session_locale ]]; then
      warn "Could not resolve the locale for '$code'. Skipping language setup."
      return
    fi
  fi

  info "Configuring language: $code (interface: $ui_code, locale: $session_locale)…"

  # 1. System locale: make sure <locale> exists in the locale archive.
  local base="${session_locale%.UTF-8}"
  if locale -a 2>/dev/null | tr '[:upper:]' '[:lower:]' | grep -qx "${base,,}.utf8"; then
    ok "Locale $session_locale already generated"
  elif (( DRY_RUN )); then
    printf '%s[dry-run]%s would generate the %s system locale (/etc/locale.gen + localedef)\n' \
      "$C_YELLOW" "$C_OFF" "$session_locale"
  else
    if [[ $code == "es" ]]; then
      # es_ES is not an Omarchy registry code, so generate it directly.
      "${SUDO[@]}" sed -i -E 's/^#(es_ES(\.UTF-8)?) UTF-8$/es_ES.UTF-8 UTF-8/' /etc/locale.gen
      if ! grep -q '^es_ES.UTF-8 UTF-8' /etc/locale.gen; then
        # Keep the file's last line intact if it lacks a trailing newline.
        if [[ -s /etc/locale.gen && -n $(tail -c1 /etc/locale.gen) ]]; then
          "${SUDO[@]}" sh -c 'echo >> /etc/locale.gen'
        fi
        printf 'es_ES.UTF-8 UTF-8\n' | "${SUDO[@]}" tee -a /etc/locale.gen >/dev/null
      fi
      # localedef exits 1 on warnings too; verify the archive instead.
      "${SUDO[@]}" localedef -i es_ES -c -f UTF-8 -A /usr/share/locale/locale.alias es_ES.UTF-8 >/dev/null 2>&1 || true
      localedef --list-archive | grep -qix 'es_es.utf8' || die "Could not generate es_ES.UTF-8."
    else
      "${SUDO[@]}" omarchy-locale-generate "$code" || die "omarchy-locale-generate failed for $code."
    fi
    ok "Locale $session_locale ready"
  fi

  # 2. Interface language for this user (files only, headless-safe).
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would run: omarchy-language seed %s\n' "$C_YELLOW" "$C_OFF" "$ui_code"
  elif omarchy-language seed "$ui_code"; then
    ok "Interface language seeded ($ui_code)"
  else
    warn "omarchy-language seed failed — set it later with: omarchy-language $ui_code"
  fi

  # 3. España: keep Spain's session locale although the UI translation is es-MX.
  if [[ $code == "es" ]]; then
    local session_env="$CONFIG_HOME/uwsm/env.d/50-omarchy-language"
    if (( DRY_RUN )); then
      printf '%s[dry-run]%s would set %s to export LANG=%s\n' "$C_YELLOW" "$C_OFF" "$session_env" "$session_locale"
    elif [[ ! -f $session_env ]] || ! grep -qx "export LANG=$session_locale" "$session_env"; then
      mkdir -p "$(dirname "$session_env")"
      {
        printf '# The session language, set by omarchy-cachyos.\n'
        printf '# Español de España: interface %s (Omarchy'\''s only Spanish), locale %s.\n' "$ui_code" "$session_locale"
        printf 'export LANG=%s\n' "$session_locale"
      } > "$session_env"
      ok "Session locale set to $session_locale (applies at next login)"
    fi
  fi

  # 4. Preset marker read by Omarchy's own install scripts.
  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would write the %s language marker to /etc/omarchy/language\n' "$C_YELLOW" "$C_OFF" "$ui_code"
  else
    "${SUDO[@]}" mkdir -p /etc/omarchy
    if [[ ! -e /etc/omarchy/language ]]; then
      printf '%s\n' "$ui_code" | "${SUDO[@]}" tee /etc/omarchy/language >/dev/null
    fi
  fi

  info "Language configured. Re-login (or start a new session) for it to apply."
}

configure_language

# Spanish keyboard (Español preset only): the console keymap plus the XKB
# lines Hyprland, the login screen and the boot splash read. Independent of
# the language guard above — a re-run after a partial failure must still
# repair /etc/vconsole.conf. All three lines are (re)paired every run.
configure_keyboard() {
  [[ $LANGUAGE_CODE == "es" ]] || return 0

  if (( DRY_RUN )); then
    printf '%s[dry-run]%s would set KEYMAP=es XKBLAYOUT=es XKBMODEL=pc105 in /etc/vconsole.conf (with backup)\n' "$C_YELLOW" "$C_OFF"
    return
  fi

  local line key all_set=1
  for line in KEYMAP=es XKBLAYOUT=es XKBMODEL=pc105; do
    grep -qx "$line" /etc/vconsole.conf 2>/dev/null || all_set=0
  done
  if (( all_set )); then
    ok "Keyboard already set to es"
    return
  fi

  if [[ -e /etc/vconsole.conf && ! -e /etc/vconsole.conf.omarchy-cachyos.bak ]]; then
    "${SUDO[@]}" cp -p /etc/vconsole.conf /etc/vconsole.conf.omarchy-cachyos.bak
  fi
  # Keep the file's last line intact if it lacks a trailing newline.
  if [[ -s /etc/vconsole.conf && -n $(tail -c1 /etc/vconsole.conf) ]]; then
    "${SUDO[@]}" sh -c 'echo >> /etc/vconsole.conf'
  fi
  for line in KEYMAP=es XKBLAYOUT=es XKBMODEL=pc105; do
    key="${line%%=*}"
    if grep -q "^${key}=" /etc/vconsole.conf 2>/dev/null; then
      "${SUDO[@]}" sed -i "s/^${key}=.*/${line}/" /etc/vconsole.conf
    else
      printf '%s\n' "$line" | "${SUDO[@]}" tee -a /etc/vconsole.conf >/dev/null
    fi
  done
  ok "Keyboard set to Spanish (es) — applies at next boot/login"
}

configure_keyboard

# ------------------------------------------------------------- summary -----

cat <<SUMMARY

${C_BOLD}Done.${C_OFF} Omarchy is layered on $DISTRO_NAME.

Next steps:
  1. Start the desktop (from a TTY, Ctrl+Alt+F3, log in, then):
       uwsm start hyprland.desktop
     or simply reboot and pick a Hyprland session if your display
     manager offers one (this script did not change it).
  2. Update everything at any time:
       omarchy update
  3. Pick a theme:
       omarchy theme list
       omarchy theme set <name>
  4. Language and keyboard follow --language (default: Español de España —
     interface es-MX, session locale es_ES.UTF-8, keyboard es). Re-login for
     them to apply. Change later with:
       omarchy language <code>          (omarchy-language list)
       sudo localectl set-keymap <keymap>

Notes:
  - Your kernel, bootloader and boot order were NOT changed: Limine's pacman
    hooks arrive as a hard dependency but are disabled by this script.
    Re-run it after major updates to re-assert the boot-safe setup.
  - Update with \`omarchy update\` — Omarchy installs a pacman guard that
    blocks direct \`sudo pacman -Syu\` (bypass: OMARCHY_ALLOW_DIRECT_PACMAN=1).
  - systemd-oomd gets enabled (Omarchy's service list): it kills runaway
    scopes under memory pressure.
  - Backups (when created): /etc/pacman.conf.omarchy-cachyos.bak,
    /etc/vconsole.conf.omarchy-cachyos.bak
  - To remove the repo later: delete the [omarchy] section from
    /etc/pacman.conf and remove the omarchy keys with
    \`sudo pacman-key --delete-key <fpr>\`.
  - Unofficial project. Omarchy upstream: https://github.com/omacom/omarchy

SUMMARY