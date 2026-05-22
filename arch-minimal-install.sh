#!/usr/bin/env bash

set -Eeuo pipefail

IFS=$'\n\t'

readonly PACKAGES=(
  base
  linux
  linux-firmware
  sof-firmware
  base-devel
  vim
  amd-ucode
  linux-headers
  grub
  efibootmgr
  networkmanager
  sudo
)

readonly TIMEZONE="Asia/Kolkata"
readonly LOCALE="en_US.UTF-8"
readonly USER_GROUPS="wheel,video,audio,input"

RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
BLUE="\033[0;34m"
BOLD="\033[1m"
RESET="\033[0m"

SELECTED_DISK=""
EFI_PARTITION=""
ROOT_PARTITION=""
HOSTNAME=""
USERNAME=""
ROOT_PASSWORD=""
USER_PASSWORD=""

trap 'on_error ${LINENO} "$BASH_COMMAND"' ERR

on_error() {
  local line="$1"
  local command="$2"
  printf "\n${RED}${BOLD}Error:${RESET} command failed on line %s:\n%s\n" "$line" "$command" >&2
  printf "${YELLOW}The install did not complete. Review the output above before retrying.${RESET}\n" >&2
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

ask_password() {
  local prompt="$1"
  local first=""
  local second=""

  while true; do
    read -r -s -p "$prompt: " first
    printf "\n"
    read -r -s -p "Confirm $prompt: " second
    printf "\n"

    if [[ -z "$first" ]]; then
      warn "Password cannot be empty."
    elif [[ "$first" != "$second" ]]; then
      warn "Passwords do not match."
    else
      printf "%s" "$first"
      return 0
    fi
  done
}

validate_hostname() {
  local value="$1"
  [[ "$value" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]] || return 1
  [[ ! "$value" =~ -$ ]] || return 1
}

validate_username() {
  local value="$1"
  [[ "$value" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || return 1
}

ask_hostname() {
  local value=""
  while true; do
    value="$(ask_required "Hostname")"
    if validate_hostname "$value"; then
      HOSTNAME="$value"
      return 0
    fi
    warn "Use 1-63 letters, numbers, or hyphens. Do not end with a hyphen."
  done
}

ask_username() {
  local value=""
  while true; do
    value="$(ask_required "Username")"
    if validate_username "$value"; then
      USERNAME="$value"
      return 0
    fi
    warn "Use lowercase letters, numbers, underscores, or hyphens. Start with a letter or underscore. Max 32 characters."
  done
}

confirm_continue() {
  local prompt="$1"
  local answer=""
  read -r -p "$prompt [y/N]: " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]]
}

check_environment() {
  section "Environment Checks"

  [[ "${EUID}" -eq 0 ]] || die "Run this script as root."
  [[ -d /sys/firmware/efi ]] || die "This installer supports UEFI boot only. Boot the Arch ISO in UEFI mode."

  local commands=(
    arch-chroot
    efibootmgr
    genfstab
    grep
    lsblk
    mkfs.ext4
    mkfs.fat
    mount
    pacstrap
    partprobe
    parted
    reflector
    sed
    sgdisk
    sfdisk
    systemctl
    umount
    wipefs
  )

  for command_name in "${commands[@]}"; do
    require_command "$command_name"
  done

  ping -c 1 -W 3 archlinux.org >/dev/null 2>&1 || die "Internet check failed. Connect to the internet manually, then rerun this script."

  info "Running as root, UEFI detected, required tools available, internet reachable."
}

update_mirrors() {
  section "Mirrorlist"
  run reflector -c IN -p https -n 10 --sort rate --download-timeout 2500 --save /etc/pacman.d/mirrorlist
}

select_disk() {
  section "Disk Selection"
  warn "This script supports full-disk installs only. The selected disk will be fully wiped."
  printf "\nAvailable disks:\n"
  lsblk -dpno NAME,SIZE,MODEL,TYPE | grep ' disk$' || true
  printf "\n"

  while true; do
    SELECTED_DISK="$(ask_required "Install disk, for example /dev/nvme0n1 or /dev/sda")"

    if [[ ! -b "$SELECTED_DISK" ]]; then
      warn "Block device not found: $SELECTED_DISK"
      continue
    fi

    local device_type=""
    device_type="$(lsblk -dnpo TYPE "$SELECTED_DISK")"
    if [[ "$device_type" != "disk" ]]; then
      warn "Select a whole disk, not a partition. Existing partition mode is intentionally not supported in v1."
      continue
    fi

    break
  done

  if [[ "$SELECTED_DISK" =~ (nvme|mmcblk|loop) ]]; then
    EFI_PARTITION="${SELECTED_DISK}p1"
    ROOT_PARTITION="${SELECTED_DISK}p2"
  else
    EFI_PARTITION="${SELECTED_DISK}1"
    ROOT_PARTITION="${SELECTED_DISK}2"
  fi
}

collect_inputs() {
  section "System Details"
  ask_hostname
  ask_username
  ROOT_PASSWORD="$(ask_password "Root password")"
  USER_PASSWORD="$(ask_password "Password for $USERNAME")"
}

show_summary() {
  section "Final Confirmation"
  printf "Disk:        %s\n" "$SELECTED_DISK"
  printf "EFI:         %s, 1GiB, FAT32, mounted at /mnt/boot/efi\n" "$EFI_PARTITION"
  printf "Root:        %s, remaining space, ext4, mounted at /mnt\n" "$ROOT_PARTITION"
  printf "Swap:        none\n"
  printf "Hostname:    %s\n" "$HOSTNAME"
  printf "Username:    %s\n" "$USERNAME"
  printf "User groups: %s\n" "$USER_GROUPS"
  printf "Timezone:    %s\n" "$TIMEZONE"
  printf "Locale:      %s\n" "$LOCALE"
  printf "Packages:    %s\n" "${PACKAGES[*]}"
  printf "\n${RED}${BOLD}This will permanently erase all data on %s.${RESET}\n" "$SELECTED_DISK"
  printf "Type ${BOLD}INSTALL${RESET} to continue: "

  local confirmation=""
  read -r confirmation
  [[ "$confirmation" == "INSTALL" ]] || die "Install cancelled."
}

partition_disk() {
  section "Partitioning Disk"

  if mountpoint -q /mnt; then
    die "/mnt is already mounted. Unmount it before running this installer."
  fi

  run wipefs -af "$SELECTED_DISK"
  run sgdisk --zap-all "$SELECTED_DISK"
  run parted -s "$SELECTED_DISK" mklabel gpt
  run parted -s "$SELECTED_DISK" mkpart ESP fat32 1MiB 1025MiB
  run parted -s "$SELECTED_DISK" set 1 esp on
  run parted -s "$SELECTED_DISK" mkpart primary ext4 1025MiB 100%
  run partprobe "$SELECTED_DISK"
  sleep 2

  [[ -b "$EFI_PARTITION" ]] || die "EFI partition was not created: $EFI_PARTITION"
  [[ -b "$ROOT_PARTITION" ]] || die "Root partition was not created: $ROOT_PARTITION"
}

format_and_mount() {
  section "Formatting and Mounting"
  run mkfs.fat -F 32 "$EFI_PARTITION"
  run mkfs.ext4 -F "$ROOT_PARTITION"
  run mount "$ROOT_PARTITION" /mnt
  run mkdir -p /mnt/boot/efi
  run mount "$EFI_PARTITION" /mnt/boot/efi
}

install_base_system() {
  section "Installing Base System"
  run pacstrap /mnt "${PACKAGES[@]}"

  section "Generating fstab"
  genfstab -U /mnt >> /mnt/etc/fstab
}

write_chroot_script() {
  section "Preparing Chroot Configuration"

  local root_password_escaped=""
  local user_password_escaped=""
  printf -v root_password_escaped '%q' "$ROOT_PASSWORD"
  printf -v user_password_escaped '%q' "$USER_PASSWORD"

  cat > /mnt/root/arch-chroot-config.sh <<EOF
#!/usr/bin/env bash

set -Eeuo pipefail

ln -sf /usr/share/zoneinfo/${TIMEZONE} /etc/localtime
hwclock --systohc

sed -i 's/^#${LOCALE} UTF-8/${LOCALE} UTF-8/' /etc/locale.gen
locale-gen

cat > /etc/locale.conf <<LOCALE_EOF
LANG=${LOCALE}
LC_CTYPE=${LOCALE}
LOCALE_EOF

cat > /etc/hostname <<HOSTNAME_EOF
${HOSTNAME}
HOSTNAME_EOF

printf '127.0.0.1\tlocalhost\n::1\t\tlocalhost\n127.0.1.1\t${HOSTNAME}.localdomain\t${HOSTNAME}\n' > /etc/hosts

printf '%s\n%s\n' ${root_password_escaped} ${root_password_escaped} | passwd root
useradd -m -G ${USER_GROUPS} -s /bin/bash '${USERNAME}'
printf '%s\n%s\n' ${user_password_escaped} ${user_password_escaped} | passwd '${USERNAME}'

sed -i 's/^# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers

grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=Arch
grub-mkconfig -o /boot/grub/grub.cfg

systemctl enable NetworkManager
EOF

  chmod 700 /mnt/root/arch-chroot-config.sh
}

configure_system() {
  section "Configuring Installed System"
  run arch-chroot /mnt /root/arch-chroot-config.sh
  run rm -f /mnt/root/arch-chroot-config.sh
}

finish_install() {
  section "Install Complete"
  info "Minimal Arch system installed successfully."
  printf "\nReview fstab if desired:\n"
  printf "  vim /mnt/etc/fstab\n"
  printf "\nThen unmount and reboot:\n"
  printf "  umount -R /mnt\n"
  printf "  reboot\n"
}

main() {
  printf "${BOLD}Arch Minimal UEFI Installer${RESET}\n"
  printf "Full-disk install, ext4 root, 1GiB EFI, no swap, no separate home.\n"

  check_environment
  update_mirrors
  select_disk
  collect_inputs
  show_summary
  partition_disk
  format_and_mount
  install_base_system
  write_chroot_script
  configure_system
  finish_install
}

main "$@"
