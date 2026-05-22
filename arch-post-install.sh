#!/usr/bin/env bash

set -Eeuo pipefail

IFS=$'\n\t'

RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
BLUE="\033[0;34m"
BOLD="\033[1m"
RESET="\033[0m"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

PACKAGES_FILE="${SCRIPT_DIR}/PACKAGES.txt"
PARU_PACKAGES_FILE="${SCRIPT_DIR}/PARU-PACKAGES.txt"
FLATPAK_FILE="${SCRIPT_DIR}/FLATPAK.txt"
SYSTEMCTL_FILE="${SCRIPT_DIR}/SYSTEMCTL.txt"
SYSTEMCTL_USER_FILE="${SCRIPT_DIR}/SYSTEMCTL-USER.txt"
FANCONTROL_SERVICE_FILE="${SCRIPT_DIR}/fancontrol-permissions.service"

PARU_BUILD_DIR="/tmp/paru"
ZRAM_CONFIG_FILE="/etc/systemd/zram-generator.conf"
CONFIG_REPO_URL="https://github.com/aka-Kush/niri-arch-dotfiles.git"
CONFIG_REPO_DIR="/tmp/arch-user-config"
WALLPAPERS_REPO_URL="https://github.com/aka-Kush/walls.git"
WALLPAPERS_REPO_DIR="/tmp/arch-wallpapers"
WALLPAPERS_TARGET_DIR="${HOME}/Pictures/walls"
SPICETIFY_INSTALL_URL="https://raw.githubusercontent.com/spicetify/cli/main/install.sh"
SPICETIFY_SPOTIFY_PATH="/var/lib/flatpak/app/com.spotify.Client/x86_64/stable/active/files/extra/share/spotify"
SPICETIFY_SPOTIFY_APPS_PATH="${SPICETIFY_SPOTIFY_PATH}/Apps"
SPICETIFY_PREFS_PATH="${HOME}/.var/app/com.spotify.Client/config/spotify/prefs"
SPICETIFY_THEME_REPO_URL="https://github.com/Comfy-Themes/Spicetify.git"
SPICETIFY_THEMES_DIR="${HOME}/.config/spicetify/Themes"

PACMAN_PACKAGES=()
AUR_PACKAGES=()
FLATPAK_APPS=()
SYSTEM_SERVICES=()
USER_SERVICES=()

trap 'on_error ${LINENO} "$BASH_COMMAND"' ERR

on_error() {
  local line="$1"
  local command="$2"
  printf "\n${RED}${BOLD}Error:${RESET} command failed on line %s:\n%s\n" "$line" "$command" >&2
  printf "${YELLOW}Post-install did not complete. Review the output above before retrying.${RESET}\n" >&2
}

section() {
  printf "\n${BLUE}${BOLD}==> %s${RESET}\n" "$1"
}

info() {
  printf "${GREEN}-- %s${RESET}\n" "$1"
}

warn() {
  printf "${YELLOW}Warning: %s${RESET}\n" "$1"
}

die() {
  printf "${RED}${BOLD}Error:${RESET} %s\n" "$1" >&2
  exit 1
}

run() {
  printf "${BOLD}+ %s${RESET}\n" "$*"
  "$@"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

ask_yes_default() {
  local prompt="$1"
  local answer=""
  read -r -p "$prompt [Y/n]: " answer
  [[ -z "$answer" || "$answer" == "y" || "$answer" == "Y" ]]
}

ask_no_default() {
  local prompt="$1"
  local answer=""
  read -r -p "$prompt [y/N]: " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]]
}

ask_required() {
  local prompt="$1"
  local value=""

  while true; do
    read -r -p "$prompt: " value
    if [[ -n "$value" ]]; then
      printf "%s" "$value"
      return 0
    fi
    warn "This value cannot be empty."
  done
}

ask_email() {
  local value=""

  while true; do
    value="$(ask_required "Git user.email")"
    if [[ "$value" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; then
      printf "%s" "$value"
      return 0
    fi
    warn "Enter a valid email address."
  done
}

load_list_file() {
  local file_path="$1"
  local target_array_name="$2"
  local line=""
  local -n target_array="$target_array_name"

  [[ -f "$file_path" ]] || die "Required input file not found: $file_path"
  target_array=()

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] || continue
    target_array+=("$line")
  done < "$file_path"
}

confirm_start() {
  section "Install Summary"
  printf "Input folder:      %s\n" "$SCRIPT_DIR"
  printf "Pacman packages:  %s\n" "${#PACMAN_PACKAGES[@]}"
  printf "AUR packages:     %s\n" "${#AUR_PACKAGES[@]}"
  printf "Flatpak apps:     %s\n" "${#FLATPAK_APPS[@]}"
  printf "System services:  %s\n" "${#SYSTEM_SERVICES[@]}"
  printf "User services:    %s\n" "${#USER_SERVICES[@]}"
  printf "\nThis will install packages and enable listed services with --now.\n"

  local answer=""
  read -r -p "Continue? [y/N]: " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || die "Post-install cancelled."
}

check_environment() {
  section "Environment Checks"

  [[ "${EUID}" -ne 0 ]] || die "Run this script as your normal user, not root. It will use sudo when needed."
  [[ -f /etc/arch-release ]] || die "This script is intended for an installed Arch Linux system."
  [[ ! -d /run/archiso ]] || die "This looks like the Arch ISO live environment. Run this after booting into the installed system."

  require_command sudo
  require_command pacman
  require_command git
  require_command makepkg
  require_command systemctl
  require_command ping

  ping -c 1 -W 3 archlinux.org >/dev/null 2>&1 || die "Internet check failed. Connect to the internet, then rerun this script."

  sudo -v

  info "Running as user ${USER}, Arch detected, internet reachable, sudo available."
}

load_inputs() {
  section "Loading Input Files"

  load_list_file "$PACKAGES_FILE" PACMAN_PACKAGES
  load_list_file "$PARU_PACKAGES_FILE" AUR_PACKAGES
  load_list_file "$FLATPAK_FILE" FLATPAK_APPS
  load_list_file "$SYSTEMCTL_FILE" SYSTEM_SERVICES
  load_list_file "$SYSTEMCTL_USER_FILE" USER_SERVICES

  info "Loaded package and service lists."
}

install_pacman_packages() {
  section "Pacman Packages"

  if [[ "${#PACMAN_PACKAGES[@]}" -eq 0 ]]; then
    warn "No pacman packages listed. Skipping."
    return 0
  fi

  run sudo pacman -Syu --needed "${PACMAN_PACKAGES[@]}"
}

configure_pacman() {
  section "Pacman Configuration"

  local pacman_conf="/etc/pacman.conf"

  [[ -f "$pacman_conf" ]] || die "pacman.conf not found: $pacman_conf"

  if grep -Eq '^Color$' "$pacman_conf"; then
    info "pacman Color is already enabled."
  elif grep -Eq '^#Color$' "$pacman_conf"; then
    run sudo sed -i '0,/^#Color$/s//Color/' "$pacman_conf"
  else
    run sudo sed -i '/^\[options\]$/a Color' "$pacman_conf"
  fi

  if grep -Eq '^ILoveCandy$' "$pacman_conf"; then
    info "pacman ILoveCandy is already enabled."
  elif grep -Eq '^Color$' "$pacman_conf"; then
    run sudo sed -i '/^Color$/a ILoveCandy' "$pacman_conf"
  else
    run sudo sed -i '/^\[options\]$/a ILoveCandy' "$pacman_conf"
  fi

  if grep -Eq '^\[multilib\]$' "$pacman_conf"; then
    info "multilib repository is already enabled."
  elif grep -Eq '^#\[multilib\]$' "$pacman_conf"; then
    run sudo sed -i '/^#\[multilib\]$/,/^#Include = \/etc\/pacman.d\/mirrorlist$/ s/^#//' "$pacman_conf"
  else
    printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' | sudo tee -a "$pacman_conf" >/dev/null
  fi

  run sudo pacman -Syy
}

install_paru() {
  section "Paru"

  if command -v paru >/dev/null 2>&1; then
    info "paru is already installed."
    return 0
  fi

  require_command fakeroot

  if [[ -e "$PARU_BUILD_DIR" ]]; then
    run rm -rf "$PARU_BUILD_DIR"
  fi

  run git clone https://aur.archlinux.org/paru.git "$PARU_BUILD_DIR"
  run bash -c "cd '$PARU_BUILD_DIR' && makepkg -si --needed"
  run rm -rf "$PARU_BUILD_DIR"
}

install_aur_packages() {
  section "AUR Packages"

  if [[ "${#AUR_PACKAGES[@]}" -eq 0 ]]; then
    warn "No AUR packages listed. Skipping."
    return 0
  fi

  require_command paru
  run paru -S --needed "${AUR_PACKAGES[@]}"
}

install_flatpaks() {
  section "Flatpak Apps"

  if [[ "${#FLATPAK_APPS[@]}" -eq 0 ]]; then
    warn "No Flatpak apps listed. Skipping."
    return 0
  fi

  require_command flatpak
  run flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
  run flatpak install -y flathub "${FLATPAK_APPS[@]}"
}

configure_git() {
  section "Git Configuration"

  require_command git

  local existing_name=""
  local existing_email=""
  local git_name=""
  local git_email=""

  existing_name="$(git config --global --get user.name || true)"
  existing_email="$(git config --global --get user.email || true)"

  if [[ -n "$existing_name" || -n "$existing_email" ]]; then
    printf "Existing Git name:  %s\n" "${existing_name:-not set}"
    printf "Existing Git email: %s\n" "${existing_email:-not set}"
    ask_no_default "Replace existing Git global identity?" || {
      info "Keeping existing Git configuration."
      if [[ -n "$existing_email" ]]; then
        setup_git_ssh_key "$existing_email"
      else
        warn "Existing Git email is not set. Skipping SSH key generation."
      fi
      return 0
    }
  else
    ask_yes_default "Configure Git global identity?" || {
      warn "Skipping Git configuration."
      return 0
    }
  fi

  git_name="$(ask_required "Git user.name")"
  git_email="$(ask_email)"

  run git config --global user.name "$git_name"
  run git config --global user.email "$git_email"
  setup_git_ssh_key "$git_email"
}

print_ssh_public_key() {
  local ssh_pub_key="$1"

  if [[ -f "$ssh_pub_key" ]]; then
    printf "\n${BOLD}Public SSH key:${RESET}\n"
    printf -- "----------------------------------------\n"
    cat "$ssh_pub_key"
    printf -- "\n----------------------------------------\n"
    info "Add this key to GitHub/GitLab/etc."
  else
    warn "Public SSH key not found: $ssh_pub_key"
  fi
}

setup_git_ssh_key() {
  local git_email="$1"
  local ssh_key="${HOME}/.ssh/id_ed25519"
  local ssh_pub_key="${ssh_key}.pub"

  section "Git SSH Key"

  require_command ssh-keygen

  run mkdir -p "$HOME/.ssh"
  run chmod 700 "$HOME/.ssh"

  if [[ -f "$ssh_key" ]]; then
    warn "Existing SSH key found: $ssh_key"
    ask_no_default "Overwrite existing SSH key?" || {
      info "Keeping existing SSH key."
      print_ssh_public_key "$ssh_pub_key"
      return 0
    }
  else
    ask_yes_default "Generate Git SSH key using $git_email?" || {
      warn "Skipping SSH key generation."
      return 0
    }
  fi

  run ssh-keygen -t ed25519 -C "$git_email" -N "" -f "$ssh_key"
  run chmod 600 "$ssh_key"
  run chmod 644 "$ssh_pub_key"
  print_ssh_public_key "$ssh_pub_key"
}

set_fish_shell() {
  section "Default Shell"

  if ! command -v fish >/dev/null 2>&1; then
    warn "fish is not installed. Skipping default shell setup."
    return 0
  fi

  local fish_path=""
  local current_shell=""
  fish_path="$(command -v fish)"
  current_shell="$(getent passwd "$USER" | cut -d: -f7)"

  if [[ "$current_shell" == "$fish_path" ]]; then
    info "fish is already the default shell for $USER."
    return 0
  fi

  ask_yes_default "Set fish as default shell for $USER?" || {
    warn "Skipping fish default shell setup."
    return 0
  }

  if ! grep -Fxq "$fish_path" /etc/shells; then
    printf "%s\n" "$fish_path" | sudo tee -a /etc/shells >/dev/null
    info "Added $fish_path to /etc/shells."
  fi

  run chsh -s "$fish_path" "$USER"
  warn "Shell changes apply after logging out and back in."
}

setup_user_groups() {
  section "User Groups"

  local groups=(fancontrol openrazer plugdev libvirt kvm)
  local group=""

  for group in "${groups[@]}"; do
    run sudo groupadd -f "$group"
  done

  run sudo usermod -aG fancontrol,openrazer,plugdev,libvirt,kvm "$USER"
  warn "Group changes require logout or reboot to fully apply."
}

setup_virtualization() {
  section "Virtualization"

  if ! command -v virsh >/dev/null 2>&1; then
    warn "virsh is not installed. Skipping virtualization setup."
    return 0
  fi

  run sudo systemctl enable --now libvirtd.socket
  run sudo systemctl enable --now virtlogd.socket
  run sudo systemctl enable --now virtlockd.socket

  if ! sudo virsh net-info default >/dev/null 2>&1; then
    if [[ -f /usr/share/libvirt/networks/default.xml ]]; then
      run sudo virsh net-define /usr/share/libvirt/networks/default.xml
    else
      warn "Default libvirt network XML not found. Skipping default network setup."
      return 0
    fi
  fi

  run sudo virsh net-autostart default

  if sudo virsh net-info default | grep -Eq '^Active:[[:space:]]+yes$'; then
    info "Default libvirt network is already active."
  else
    run sudo virsh net-start default
  fi

  warn "Virtualization group changes require logout or reboot before virt-manager works without permission issues."
}

setup_zram() {
  section "Zram"

  if ! pacman -Q zram-generator >/dev/null 2>&1; then
    warn "zram-generator is not installed. Skipping zram setup."
    return 0
  fi

  if [[ -f "$ZRAM_CONFIG_FILE" ]]; then
    ask_yes_default "Replace existing $ZRAM_CONFIG_FILE?" || {
      warn "Keeping existing zram config."
      return 0
    }
  fi

  sudo tee "$ZRAM_CONFIG_FILE" >/dev/null <<'ZRAM_EOF'
[zram0]
zram-size = ram / 2
compression-algorithm = zstd
swap-priority = 100
ZRAM_EOF

  info "Configured zram: zstd, RAM/2, priority 100."
  run sudo systemctl daemon-reload

  if sudo systemctl restart systemd-zram-setup@zram0.service; then
    info "zram service restarted."
  else
    warn "Could not start zram immediately. It should activate on next boot."
  fi
}

ensure_grub_setting() {
  local key="$1"
  local value="$2"

  if grep -Eq "^#?${key}=" /etc/default/grub; then
    run sudo sed -i -E "s|^#?${key}=.*|${key}=${value}|" /etc/default/grub
  else
    printf "%s=%s\n" "$key" "$value" | sudo tee -a /etc/default/grub >/dev/null
  fi
}

append_grub_cmdline_param() {
  local param="$1"
  local current=""

  current="$(grep -E '^GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub | sed -E 's/^GRUB_CMDLINE_LINUX_DEFAULT="(.*)"/\1/' || true)"

  if [[ " $current " == *" $param "* ]]; then
    return 0
  fi

  current="${current:+$current }$param"

  if grep -Eq '^GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub; then
    run sudo sed -i -E "s|^GRUB_CMDLINE_LINUX_DEFAULT=.*|GRUB_CMDLINE_LINUX_DEFAULT=\"${current}\"|" /etc/default/grub
  else
    printf 'GRUB_CMDLINE_LINUX_DEFAULT="%s"\n' "$current" | sudo tee -a /etc/default/grub >/dev/null
  fi
}

setup_plymouth() {
  section "Plymouth"

  if ! command -v plymouth-set-default-theme >/dev/null 2>&1; then
    warn "plymouth is not installed. Skipping Plymouth setup."
    return 0
  fi

  if grep -Eq '^HOOKS=.*\bplymouth\b' /etc/mkinitcpio.conf; then
    info "mkinitcpio already includes plymouth hook."
  elif grep -Eq '^HOOKS=.*\budev\b' /etc/mkinitcpio.conf; then
    run sudo sed -i -E '/^HOOKS=/ s/\budev\b/udev plymouth/' /etc/mkinitcpio.conf
  else
    run sudo sed -i -E '/^HOOKS=/ s/\)/ plymouth)/' /etc/mkinitcpio.conf
  fi

  if plymouth-set-default-theme --list | grep -Fxq arch-logo; then
    run sudo plymouth-set-default-theme arch-logo
  else
    warn "Plymouth theme arch-logo is not available. Leaving current theme unchanged."
  fi

  ensure_grub_setting GRUB_TIMEOUT 0
  ensure_grub_setting GRUB_TIMEOUT_STYLE hidden
  append_grub_cmdline_param quiet
  append_grub_cmdline_param splash
  append_grub_cmdline_param loglevel=3

  run sudo mkinitcpio -P
  run sudo grub-mkconfig -o /boot/grub/grub.cfg
}

install_custom_systemd_units() {
  section "Custom Systemd Units"

  if [[ ! -f "$FANCONTROL_SERVICE_FILE" ]]; then
    warn "Custom fancontrol service file not found. Skipping: $FANCONTROL_SERVICE_FILE"
    return 0
  fi

  run sudo install -Dm644 "$FANCONTROL_SERVICE_FILE" /etc/systemd/system/fancontrol-permissions.service
  run sudo systemctl daemon-reload
  info "Installed fancontrol-permissions.service."
}

install_user_config_repo() {
  section "User Config Repo"

  ask_yes_default "Clone and install user config files to ~/.config?" || {
    warn "Skipping user config repo."
    return 0
  }

  warn "This copies repo contents into $HOME/.config."
  warn "Existing conflicting files will be backed up with .bak suffix."

  ask_no_default "Continue with ~/.config copy?" || {
    warn "Skipping user config repo."
    return 0
  }

  require_command git
  require_command rsync

  if [[ -e "$CONFIG_REPO_DIR" ]]; then
    run rm -rf "$CONFIG_REPO_DIR"
  fi

  run git clone "$CONFIG_REPO_URL" "$CONFIG_REPO_DIR"
  run mkdir -p "$HOME/.config"
  run rsync -a --backup --suffix=.bak --exclude=.git "$CONFIG_REPO_DIR"/ "$HOME/.config"/
  run rm -rf "$CONFIG_REPO_DIR"
}

install_wallpapers_repo() {
  section "Wallpapers"

  ask_yes_default "Clone and install wallpapers to ~/Pictures/walls?" || {
    warn "Skipping wallpapers."
    return 0
  }

  require_command git
  require_command rsync

  if [[ -e "$WALLPAPERS_REPO_DIR" ]]; then
    run rm -rf "$WALLPAPERS_REPO_DIR"
  fi

  run git clone "$WALLPAPERS_REPO_URL" "$WALLPAPERS_REPO_DIR"
  run mkdir -p "$WALLPAPERS_TARGET_DIR"

  if [[ -d "$WALLPAPERS_REPO_DIR/walls" ]]; then
    run rsync -a --backup --suffix=.bak --exclude=.git "$WALLPAPERS_REPO_DIR/walls"/ "$WALLPAPERS_TARGET_DIR"/
  else
    warn "Repo does not contain a walls directory. Copying repo contents instead."
    run rsync -a --backup --suffix=.bak --exclude=.git "$WALLPAPERS_REPO_DIR"/ "$WALLPAPERS_TARGET_DIR"/
  fi

  run rm -rf "$WALLPAPERS_REPO_DIR"
}

setup_spicetify() {
  section "Spicetify"

  ask_yes_default "Install and configure Spicetify for Spotify Flatpak?" || {
    warn "Skipping Spicetify setup."
    return 0
  }

  require_command curl
  require_command fish
  require_command git

  if [[ ! -d "$SPICETIFY_SPOTIFY_PATH" ]]; then
    warn "Spotify Flatpak path not found. Skipping Spicetify: $SPICETIFY_SPOTIFY_PATH"
    return 0
  fi

  if [[ ! -d "$SPICETIFY_SPOTIFY_APPS_PATH" ]]; then
    warn "Spotify Apps path not found. Skipping Spicetify: $SPICETIFY_SPOTIFY_APPS_PATH"
    return 0
  fi

  export PATH="${HOME}/.spicetify:${PATH}"

  if command -v spicetify >/dev/null 2>&1; then
    info "spicetify is already installed."
  else
    printf "${BOLD}+ curl -fsSL %s | sh${RESET}\n" "$SPICETIFY_INSTALL_URL"
    curl -fsSL "$SPICETIFY_INSTALL_URL" | sh
  fi

  require_command spicetify

  run fish -lc 'fish_add_path ~/.spicetify'
  run spicetify config spotify_path "$SPICETIFY_SPOTIFY_PATH"
  run mkdir -p "$(dirname "$SPICETIFY_PREFS_PATH")"
  run spicetify config prefs_path "$SPICETIFY_PREFS_PATH"
  run sudo chmod a+wr "$SPICETIFY_SPOTIFY_PATH"
  run sudo chmod a+wr -R "$SPICETIFY_SPOTIFY_APPS_PATH"
  run spicetify backup apply

  run spicetify config-dir
  run mkdir -p "$SPICETIFY_THEMES_DIR"

  if [[ -e "$SPICETIFY_THEMES_DIR/ComfyRepo" ]]; then
    run rm -rf "$SPICETIFY_THEMES_DIR/ComfyRepo"
  fi

  if [[ -e "$SPICETIFY_THEMES_DIR/Comfy" ]]; then
    run rm -rf "$SPICETIFY_THEMES_DIR/Comfy"
  fi

  run git clone "$SPICETIFY_THEME_REPO_URL" "$SPICETIFY_THEMES_DIR/ComfyRepo"
  run mv "$SPICETIFY_THEMES_DIR/ComfyRepo/Comfy" "$SPICETIFY_THEMES_DIR/Comfy"
  run rm -rf "$SPICETIFY_THEMES_DIR/ComfyRepo"

  run spicetify config current_theme Comfy color_scheme Comfy
  run spicetify config inject_css 1 replace_colors 1 overwrite_assets 1 inject_theme_js 1
  run spicetify apply
}

enable_system_services() {
  section "System Services"

  if [[ "${#SYSTEM_SERVICES[@]}" -eq 0 ]]; then
    warn "No system services listed. Skipping."
    return 0
  fi

  local service=""
  for service in "${SYSTEM_SERVICES[@]}"; do
    printf "${BOLD}+ sudo systemctl enable --now %s${RESET}\n" "$service"
    if sudo systemctl enable --now "$service"; then
      info "Enabled system service: $service"
    else
      warn "Could not enable system service, skipping for now: $service"
    fi
  done
}

enable_user_services() {
  section "User Services"

  if [[ "${#USER_SERVICES[@]}" -eq 0 ]]; then
    warn "No user services listed. Skipping."
    return 0
  fi

  if ! systemctl --user status >/dev/null 2>&1; then
    warn "User systemd session is unavailable. Skipping user services."
    return 0
  fi

  local service=""
  for service in "${USER_SERVICES[@]}"; do
    printf "${BOLD}+ systemctl --user enable --now %s${RESET}\n" "$service"
    if systemctl --user enable --now "$service"; then
      info "Enabled user service: $service"
    else
      warn "Could not enable user service, skipping for now: $service"
    fi
  done
}

finish() {
  section "Complete"
  info "Post-install package installation finished."
  printf "\nInstalled from lists in:\n  %s\n" "$SCRIPT_DIR"
  printf "\nSkipped missing services are safe to handle later when their unit files exist.\n"
}

main() {
  printf "${BOLD}Arch Post-Install Package Installer${RESET}\n"
  printf "Installs pacman, AUR, and Flatpak packages, then enables listed services.\n"

  check_environment
  load_inputs
  confirm_start
  configure_pacman
  install_pacman_packages
  install_paru
  install_aur_packages
  install_flatpaks
  configure_git
  set_fish_shell
  setup_user_groups
  setup_virtualization
  setup_zram
  setup_plymouth
  install_custom_systemd_units
  install_user_config_repo
  install_wallpapers_repo
  setup_spicetify
  enable_system_services
  enable_user_services
  finish
}

main "$@"
