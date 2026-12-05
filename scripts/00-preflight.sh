#!/bin/bash
# 00-preflight.sh - Обязательные проверки среды, сети, UEFI/BIOS, диска и разделов

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

run_preflight() {
  step_banner "Этап 0: Предварительные проверки системы и разметки диска"

  # 1. Проверка прав root и Arch ISO
  [ "$(id -u)" -eq 0 ] || die "Установщик должен запускаться от root."
  [ -f /etc/arch-release ] || die "Запуск возможен только из Arch Linux / официального Arch ISO."

  local req_cmds=(pacstrap arch-chroot genfstab pacman lsblk blkid findmnt mkfs.ext4 grub-install grub-mkconfig curl python3 chpasswd)
  local missing=()
  local c
  for c in "${req_cmds[@]}"; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    die "Отсутствуют обязательные системные утилиты: ${missing[*]}"
  fi
  ok "Все штатные утилиты Arch Linux найдены (pacstrap, arch-chroot, genfstab, grub-install и др.)."

  # 2. Режим загрузки (UEFI / Legacy BIOS)
  BOOT_MODE="$(detect_boot_mode)"
  export BOOT_MODE
  if [ "$BOOT_MODE" = "uefi" ]; then
    ok "Режим загрузки: UEFI (/sys/firmware/efi обнаружен)."
  else
    warn "Режим загрузки: Legacy BIOS (/sys/firmware/efi отсутствует). UEFI-установка GRUB применяться не будет."
  fi

  # 3. Проверка интернета и доступности зеркал pacman
  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    info "DRY-RUN: проверяю интернет и доступность репозиториев Arch Linux..."
  else
    info "Проверяю подключение к интернету и доступность зеркал Arch Linux..."
  fi
  if ! curl -fsI --max-time 8 https://archlinux.org >/dev/null 2>&1; then
    die "Нет доступа к интернету (не удалось связаться с https://archlinux.org). Настройте сеть (iwctl / nmcli / кабель) и повторите запуск."
  fi
  if [ "${DRY_RUN:-0}" -eq 0 ]; then
    pacman -Sy --noconfirm >/dev/null || die "Не удалось обновить базу пакетов pacman. Проверьте /etc/pacman.d/mirrorlist и DNS."
  fi
  ok "Интернет и репозитории pacman доступны."

  # 4. Проверка диска /dev/nvme0n1 и разделов
  [ -b "$DISK_DEV" ] || die "Не найден целевой накопитель $DISK_DEV."

  echo
  info "Текущая таблица разделов (lsblk -f):"
  lsblk -f "$DISK_DEV"
  echo
  info "Подробная структура разделов (lsblk -o NAME,SIZE,FSTYPE,PARTTYPE,PARTLABEL,MOUNTPOINTS):"
  lsblk -o NAME,SIZE,FSTYPE,PARTTYPE,PARTLABEL,MOUNTPOINTS "$DISK_DEV"
  echo

  # Проверка таблицы разделов диска
  local pttype
  pttype="$(lsblk -no PTTYPE "$DISK_DEV" 2>/dev/null | head -n1 | tr -d '[:space:]')"
  if [ "$BOOT_MODE" = "uefi" ] && [ "$pttype" != "gpt" ]; then
    die "На $DISK_DEV обнаружена таблица разделов '$pttype', а для UEFI ожидается GPT."
  fi

  # Проверка разделов p1, p2, p3
  [ -b "$PART_EFI" ] || die "Не найден раздел $PART_EFI (ожидается EFI System Partition)."
  [ -b "$PART_MAIN" ] || die "Не найден раздел $PART_MAIN (ожидается ~150 GB для Arch Linux 1)."
  [ -b "$PART_GAMING" ] || die "Не найден раздел $PART_GAMING (ожидается ~300 GB для Arch Linux 2)."

  # Проверка p1 (EFI System Partition)
  local p1_fs p1_pt p1_bytes
  p1_fs="$(get_fstype "$PART_EFI")"
  p1_pt="$(get_parttype "$PART_EFI")"
  p1_bytes="$(get_part_bytes "$PART_EFI")"

  if [ "$BOOT_MODE" = "uefi" ]; then
    if [ "$p1_pt" != "$EFI_GPT_GUID" ]; then
      die "$PART_EFI не является EFI System Partition (PARTTYPE='$p1_pt', ожидается '$EFI_GPT_GUID'). Установка остановлена."
    fi
    if [ "$p1_fs" != "vfat" ]; then
      die "$PART_EFI имеет файловую систему '$p1_fs' вместо 'vfat' (FAT32). Установка остановлена, чтобы не повредить загрузчик."
    fi
    if [ "${p1_bytes:-0}" -lt "$EFI_MIN_BYTES" ]; then
      die "$PART_EFI слишком мал ($(bytes_to_human "$p1_bytes"))."
    fi
    ok "ESP $PART_EFI проверен: vfat, GPT EFI System Partition, размер $(bytes_to_human "$p1_bytes"). Форматироваться НЕ будет."
  else
    # Для Legacy BIOS проверяем либо MBR, либо наличие bios_grub на GPT
    if [ "$pttype" = "gpt" ]; then
      local has_bios_grub
      has_bios_grub="$(lsblk -no PARTTYPE "$DISK_DEV" 2>/dev/null | grep -iF '21686148-6449-6e6f-744e-656564454649' || true)"
      if [ -z "$has_bios_grub" ]; then
        die "Компьютер загружен в Legacy BIOS, а $DISK_DEV использует GPT без раздела bios_grub (ef02). Загрузите Arch ISO в режиме UEFI или создайте bios_grub вручную."
      fi
    fi
    ok "Схема диска совместима с Legacy BIOS ($pttype)."
  fi

  # Проверка размеров p2 (~150 GB) и p3 (~300 GB)
  local p2_bytes p3_bytes
  p2_bytes="$(get_part_bytes "$PART_MAIN")"
  p3_bytes="$(get_part_bytes "$PART_GAMING")"

  if [ "${p2_bytes:-0}" -lt "$MAIN_MIN_BYTES" ] || [ "${p2_bytes:-0}" -gt "$MAIN_MAX_BYTES" ]; then
    die "Размер $PART_MAIN равен $(bytes_to_human "${p2_bytes:-0}"), что не соответствует ожидаемым ~150 GB. Проверьте разметку."
  fi
  ok "$PART_MAIN: размер $(bytes_to_human "$p2_bytes") (подходит для Arch Linux 1)."

  if [ "${p3_bytes:-0}" -lt "$GAMING_MIN_BYTES" ] || [ "${p3_bytes:-0}" -gt "$GAMING_MAX_BYTES" ]; then
    die "Размер $PART_GAMING равен $(bytes_to_human "${p3_bytes:-0}"), что не соответствует ожидаемым ~300 GB. Проверьте разметку."
  fi
  ok "$PART_GAMING: размер $(bytes_to_human "$p3_bytes") (подходит для Arch Linux 2)."

  # Проверка: не используются ли разделы прямо сейчас (swap, LVM/LUKS, посторонние монтирования)
  local dev
  for dev in "$PART_EFI" "$PART_MAIN" "$PART_GAMING"; do
    if grep -qE "^${dev}[[:space:]]" /proc/swaps 2>/dev/null; then
      die "Раздел $dev сейчас используется как swap! Выполните swapoff $dev перед установкой."
    fi
    local children_types
    children_types="$(lsblk -no TYPE "$dev" 2>/dev/null | tail -n +2 | tr -d '[:space:]')"
    if [ -n "$children_types" ]; then
      die "На разделе $dev активны вложенные тома ($children_types: LUKS/LVM/RAID). Отключите их вручную перед установкой."
    fi
  done

  # Проверка текущих точек монтирования
  for dev in "$PART_MAIN" "$PART_GAMING" "$PART_EFI"; do
    local mps
    mps="$(findmnt -rn -S "$dev" -o TARGET 2>/dev/null || true)"
    if [ -n "$mps" ]; then
      while IFS= read -r mp; do
        case "$mp" in
          /mnt|/mnt/*)
            warn "$dev смонтирован в $mp (вероятно от предыдущего запуска установщика). Будет безопасно размонтирован перед началом."
            ;;
          *)
            die "Раздел $dev уже смонтирован в системный путь '$mp'! Остановка для предотвращения потери данных."
            ;;
        esac
      done <<< "$mps"
    fi
  done

  # Предупреждение при повторном запуске, если на p2 или p3 уже есть ОС
  local p2_fs p3_fs
  p2_fs="$(get_fstype "$PART_MAIN")"
  p3_fs="$(get_fstype "$PART_GAMING")"
  if [ -n "$p2_fs" ] || [ -n "$p3_fs" ]; then
    warn "Обнаружены существующие файловые системы: $PART_MAIN (${p2_fs:-пусто}), $PART_GAMING (${p3_fs:-пусто})."
  fi

  if [ "${SKIP_FORMAT:-0}" -eq 1 ]; then
    if [ "$p2_fs" != "ext4" ] || [ "$p3_fs" != "ext4" ]; then
      die "Указан флаг --skip-format, но $PART_MAIN ('$p2_fs') или $PART_GAMING ('$p3_fs') не отформатированы в ext4."
    fi
  fi

  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    ok "DRY-RUN проверки успешно пройдены. Никакие изменения на диск не вносились."
    return 0
  fi

  # 5. Настройка пользователя, часового пояса и безопасный локальный ввод паролей
  echo
  info "Настройка учётных записей для ОБЕИХ систем (секреты не хранятся в репозитории):"

  local secrets_file="$REPO_DIR/.install.secrets.env"
  if [ -f "$secrets_file" ]; then
    info "Обнаружен локальный файл конфигурации $secrets_file (игнорируется git)."
    # shellcheck disable=SC1090
    source "$secrets_file"
  fi

  if [ -z "${TARGET_USER:-}" ]; then
    printf 'Имя обычного пользователя [по умолчанию: danny]: ' > /dev/tty
    IFS= read -r TARGET_USER < /dev/tty
    TARGET_USER="${TARGET_USER:-danny}"
  fi
  [[ "$TARGET_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Некорректное имя пользователя: '$TARGET_USER'."
  [ "$TARGET_USER" != "root" ] || die "Обычный пользователь не может называться root."
  export TARGET_USER

  if [ -z "${TIMEZONE:-}" ]; then
    printf 'Часовой пояс [по умолчанию: Europe/Moscow]: ' > /dev/tty
    IFS= read -r TIMEZONE < /dev/tty
    TIMEZONE="${TIMEZONE:-Europe/Moscow}"
  fi
  [ -f "/usr/share/zoneinfo/$TIMEZONE" ] || die "Часовой пояс не найден: /usr/share/zoneinfo/$TIMEZONE"
  export TIMEZONE

  if [ -z "${ROOT_PASSWORD:-}" ]; then
    prompt_password_confirmed "пароль для root (будет одинаковым на обеих системах)" ROOT_PASSWORD
  fi
  if [ -z "${USER_PASSWORD:-}" ]; then
    local same_pw
    printf 'Использовать тот же пароль для пользователя %s? [Y/n]: ' "$TARGET_USER" > /dev/tty
    IFS= read -r same_pw < /dev/tty
    if [[ "${same_pw:-Y}" =~ ^[NnНн]$ ]]; then
      prompt_password_confirmed "пароль для $TARGET_USER" USER_PASSWORD
    else
      USER_PASSWORD="$ROOT_PASSWORD"
    fi
  fi
  export ROOT_PASSWORD USER_PASSWORD

  # 6. Итоговая сводка и явное подтверждение перед разрушительными операциями
  echo
  printf '%s==================== ПЛАН УСТАНОВКИ ====================%s\n' "$C_BOLD" "$C_RESET"
  printf '  Режим загрузки     : %s\n' "$BOOT_MODE"
  printf '  EFI-раздел (общий) : %s -> %s (НЕ форматируется, файлы сохраняются)\n' "$PART_EFI" "$ESP_MOUNTPOINT"
  printf '  Arch Linux 1 (Осн.): %s (%s) -> ext4, Intel UHD, NVIDIA откл.\n' "$PART_MAIN" "$(bytes_to_human "$p2_bytes")"
  printf '  Arch Linux 2 (Игр.): %s (%s) -> ext4, Intel + NVIDIA PRIME\n' "$PART_GAMING" "$(bytes_to_human "$p3_bytes")"
  printf '  Пользователи       : root и %s (группы: wheel, video; sudo настроен)\n' "$TARGET_USER"
  printf '  Часовой пояс       : %s\n' "$TIMEZONE"
  if [ "${SKIP_FORMAT:-0}" -eq 1 ]; then
    printf '  Форматирование     : ПРОПУЩЕНО (--skip-format)\n'
  else
    printf '  Форматирование     : %sВСЕ ДАННЫЕ на %s и %s БУДУТ УДАЛЕНЫ%s\n' "$C_RED" "$PART_MAIN" "$PART_GAMING" "$C_RESET"
  fi
  printf '%s========================================================%s\n' "$C_BOLD" "$C_RESET"
  echo

  local confirm
  if [ "${SKIP_FORMAT:-0}" -eq 1 ]; then
    printf 'Для продолжения установки введите YES: ' > /dev/tty
    IFS= read -r confirm < /dev/tty
    [ "$confirm" = "YES" ] || die "Установка отменена пользователем."
  else
    printf 'ВНИМАНИЕ! Для подтверждения форматирования %s и %s введите EXACTLY "YES": ' "$PART_MAIN" "$PART_GAMING" > /dev/tty
    IFS= read -r confirm < /dev/tty
    [ "$confirm" = "YES" ] || die "Форматирование не подтверждено. Установка отменена без изменений на диске."
  fi

  ok "Предварительные проверки завершены и подтверждены."
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  run_preflight
fi
