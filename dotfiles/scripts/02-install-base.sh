#!/bin/bash
# 02-install-base.sh - Базовая установка Arch Linux (pacstrap, fstab, локали, пользователи, сеть)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

install_base_system() {
  local root_part="$1"
  local mnt="$2"
  local hostname="$3"
  local label="$4"

  step_banner "Базовая установка: $label ($root_part -> $mnt, hostname=$hostname)"

  local boot_mode="${BOOT_MODE:-$(detect_boot_mode)}"
  local target_user="${TARGET_USER:-danny}"
  local timezone="${TIMEZONE:-Europe/Moscow}"
  local root_pw="${ROOT_PASSWORD:-}"
  local user_pw="${USER_PASSWORD:-}"

  [ -n "$root_pw" ] || die "Не задан ROOT_PASSWORD для $label."
  [ -n "$user_pw" ] || die "Не задан USER_PASSWORD для $label."

  # Освобождаем возможные прежние точки монтирования
  safe_umount_tree "$mnt"
  mkdir -p "$mnt"

  info "Монтирую $root_part в $mnt..."
  mount "$root_part" "$mnt"

  if [ "$boot_mode" = "uefi" ]; then
    # На всякий случай отключаем EFI от другой точки монтирования перед подключением сюда
    if findmnt -rn -S "$PART_EFI" >/dev/null 2>&1; then
      local existing_efi_mp
      existing_efi_mp="$(findmnt -rn -S "$PART_EFI" -o TARGET | head -n1 || true)"
      case "$existing_efi_mp" in
        /mnt/*)
          info "Размонтирую временную точку EFI ($existing_efi_mp)..."
          umount "$existing_efi_mp"
          ;;
        *)
          die "EFI-раздел $PART_EFI занят системным путём '$existing_efi_mp'."
          ;;
      esac
    fi
    mkdir -p "$mnt$ESP_MOUNTPOINT"
    info "Монтирую общий EFI-раздел $PART_EFI в $mnt$ESP_MOUNTPOINT..."
    mount "$PART_EFI" "$mnt$ESP_MOUNTPOINT"
  fi

  local base_pkgs=(
    base base-devel linux linux-firmware
    sudo networkmanager nano curl git python python-gobject
    grub dosfstools exfatprogs ntfs-3g
  )
  if [ "$boot_mode" = "uefi" ]; then
    base_pkgs+=(efibootmgr)
  fi
  if grep -qi 'GenuineIntel' /proc/cpuinfo 2>/dev/null; then
    base_pkgs+=(intel-ucode)
  fi

  info "Запускаю pacstrap для $label..."
  pacstrap -K "$mnt" "${base_pkgs[@]}"

  info "Генерирую /etc/fstab (строго по UUID)..."
  genfstab -U "$mnt" | awk '
    !/^[[:space:]]*#/ && NF >= 2 {
      if ($1 ~ /zram/ || $1 ~ /loop/ || $2 ~ /^\/run\/archiso/) next
    }
    { print }
  ' > "$mnt/etc/fstab"

  local root_uuid
  root_uuid="$(get_uuid "$root_part")"
  grep -qF "UUID=$root_uuid" "$mnt/etc/fstab" || die "В $mnt/etc/fstab отсутствует UUID корневого раздела ($root_uuid)."
  if [ "$boot_mode" = "uefi" ]; then
    local efi_uuid
    efi_uuid="$(get_uuid "$PART_EFI")"
    grep -qF "UUID=$efi_uuid" "$mnt/etc/fstab" || die "В $mnt/etc/fstab отсутствует UUID EFI-раздела ($efi_uuid)."
  fi

  info "Настраиваю часовой пояс, локали, hostname, [multilib], пользователей и NetworkManager в chroot..."
  arch-chroot "$mnt" env \
    CHROOT_HOSTNAME="$hostname" \
    CHROOT_USER="$target_user" \
    CHROOT_TZ="$timezone" \
    bash -s <<'CHROOT_BASE'
set -euo pipefail

ln -sf "/usr/share/zoneinfo/$CHROOT_TZ" /etc/localtime
hwclock --systohc 2>/dev/null || true

sed -i 's/^#\(en_US\.UTF-8 UTF-8\)/\1/' /etc/locale.gen
sed -i 's/^#\(ru_RU\.UTF-8 UTF-8\)/\1/' /etc/locale.gen
grep -q '^en_US\.UTF-8 UTF-8' /etc/locale.gen || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
grep -q '^ru_RU\.UTF-8 UTF-8' /etc/locale.gen || echo 'ru_RU.UTF-8 UTF-8' >> /etc/locale.gen
locale-gen

cat > /etc/locale.conf <<'EOF'
LANG=ru_RU.UTF-8
LC_MESSAGES=ru_RU.UTF-8
EOF

cat > /etc/vconsole.conf <<'EOF'
KEYMAP=us
EOF

printf '%s\n' "$CHROOT_HOSTNAME" > /etc/hostname
cat > /etc/hosts <<EOF
127.0.0.1   localhost
::1         localhost
127.0.1.1   ${CHROOT_HOSTNAME}.localdomain ${CHROOT_HOSTNAME}
EOF

if ! grep -q '^\[multilib\]' /etc/pacman.conf; then
  [ -f /etc/pacman.conf.bak ] || cp -p /etc/pacman.conf /etc/pacman.conf.bak
  sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
  grep -q '^\[multilib\]' /etc/pacman.conf \
    || printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' >> /etc/pacman.conf
fi

if ! id "$CHROOT_USER" >/dev/null 2>&1; then
  useradd -m -G wheel,video -s /bin/bash "$CHROOT_USER"
else
  usermod -aG wheel,video "$CHROOT_USER"
fi

printf '%%wheel ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/10-wheel
chmod 440 /etc/sudoers.d/10-wheel
visudo -cf /etc/sudoers.d/10-wheel >/dev/null

systemctl enable NetworkManager.service >/dev/null 2>&1 || true
CHROOT_BASE

  # Установка паролей root и обычного пользователя по stdin (без записи на диск)
  printf '%s:%s\n%s:%s\n' "root" "$root_pw" "$target_user" "$user_pw" | arch-chroot "$mnt" chpasswd
  ok "Пароли root и $target_user применены в $label."

  # Размонтируем /efi после генерации fstab, чтобы не мешать второй системе монтировать /efi
  if [ "$boot_mode" = "uefi" ] && mountpoint -q "$mnt$ESP_MOUNTPOINT" 2>/dev/null; then
    umount "$mnt$ESP_MOUNTPOINT"
  fi

  ok "Базовая установка $label завершена."
}
