#!/bin/bash
# Общие функции, константы и безопасное логирование для arch-dual-installer

set -euo pipefail

DISK_DEV="${DISK_DEV:-/dev/nvme0n1}"
PART_EFI="${PART_EFI:-/dev/nvme0n1p1}"
PART_MAIN="${PART_MAIN:-/dev/nvme0n1p2}"
PART_GAMING="${PART_GAMING:-/dev/nvme0n1p3}"

MNT_MAIN="${MNT_MAIN:-/mnt/arch1}"
MNT_GAMING="${MNT_GAMING:-/mnt/arch2}"
ESP_MOUNTPOINT="/efi"

# Ожидаемые границы размеров целевых разделов (в байтах)
# p2 ~ 150 GB (допуск 110 GiB .. 200 GB)
MAIN_MIN_BYTES=$((110 * 1024 * 1024 * 1024))
MAIN_MAX_BYTES=$((200 * 1000 * 1000 * 1000))
# p3 ~ 300 GB (допуск 230 GiB .. 380 GB)
GAMING_MIN_BYTES=$((230 * 1024 * 1024 * 1024))
GAMING_MAX_BYTES=$((380 * 1000 * 1000 * 1000))
# p1 >= 50 MiB
EFI_MIN_BYTES=$((50 * 1024 * 1024))
EFI_GPT_GUID="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"

# Цвета (отключаются, если вывод не в терминал)
if [ -t 1 ]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_RED=$'\033[1;31m'
  C_GREEN=$'\033[1;32m'
  C_YELLOW=$'\033[1;33m'
  C_BLUE=$'\033[1;34m'
else
  C_RESET=""
  C_BOLD=""
  C_RED=""
  C_GREEN=""
  C_YELLOW=""
  C_BLUE=""
fi

LOG_FILE="${LOG_FILE:-/tmp/arch-dual-install.log}"

log_raw() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null || true
}

info() {
  printf '%s[INFO]%s %s\n' "$C_BLUE" "$C_RESET" "$*"
  log_raw "INFO: $*"
}

ok() {
  printf '%s[OK]%s   %s\n' "$C_GREEN" "$C_RESET" "$*"
  log_raw "OK: $*"
}

warn() {
  printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2
  log_raw "WARN: $*"
}

err() {
  printf '%s[ERR]%s  %s\n' "$C_RED" "$C_RESET" "$*" >&2
  log_raw "ERR: $*"
}

die() {
  err "$*"
  exit 1
}

step_banner() {
  printf '\n%s=====================================================================%s\n' "$C_BOLD" "$C_RESET"
  printf '%s  %s%s\n' "$C_BOLD" "$*" "$C_RESET"
  printf '%s=====================================================================%s\n' "$C_BOLD" "$C_RESET"
  log_raw "=== $* ==="
}

bytes_to_human() {
  local b="${1:-0}"
  awk -v bytes="$b" 'BEGIN {
    gib = bytes / (1024*1024*1024);
    gb  = bytes / (1000*1000*1000);
    printf "%.1f GiB (%.1f GB)", gib, gb;
  }'
}

detect_boot_mode() {
  if [ -d /sys/firmware/efi ]; then
    echo "uefi"
  else
    echo "bios"
  fi
}

get_uuid() {
  blkid -s UUID -o value "$1" 2>/dev/null || true
}

get_fstype() {
  lsblk -no FSTYPE "$1" 2>/dev/null | head -n1 | tr -d '[:space:]'
}

get_parttype() {
  lsblk -no PARTTYPE "$1" 2>/dev/null | head -n1 | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]'
}

get_part_bytes() {
  lsblk -bno SIZE "$1" 2>/dev/null | head -n1 | tr -d '[:space:]'
}

safe_umount_tree() {
  local target="$1"
  if mountpoint -q "$target" 2>/dev/null || findmnt -rn -R "$target" >/dev/null 2>&1; then
    info "Размонтирую $target..."
    umount -R "$target"
  fi
}

prompt_password_confirmed() {
  local prompt_label="$1"
  local var_name="$2"
  local p1 p2
  while true; do
    printf '%s: ' "$prompt_label" > /dev/tty
    IFS= read -rsp "" p1 < /dev/tty
    printf '\n' > /dev/tty
    if [ -z "$p1" ]; then
      warn "Пароль не может быть пустым."
      continue
    fi
    printf 'Повторите %s: ' "$prompt_label" > /dev/tty
    IFS= read -rsp "" p2 < /dev/tty
    printf '\n' > /dev/tty
    if [ "$p1" != "$p2" ]; then
      warn "Пароли не совпадают, попробуйте снова."
      continue
    fi
    printf -v "$var_name" '%s' "$p1"
    unset p1 p2
    return 0
  done
}
