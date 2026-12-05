#!/bin/bash
# 01-partition-setup.sh - Безопасное форматирование p2 и p3 в ext4 (без трогания p1 и таблицы разделов)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

prepare_partitions() {
  step_banner "Этап 1: Подготовка файловых систем (ext4 на p2 и p3)"

  # Снимаем остаточные монтирования под /mnt (если остались от прерванного запуска)
  safe_umount_tree "$MNT_MAIN"
  safe_umount_tree "$MNT_GAMING"
  safe_umount_tree "/mnt"

  local dev
  for dev in "$PART_MAIN" "$PART_GAMING"; do
    if findmnt -rn -S "$dev" >/dev/null 2>&1; then
      die "Не удалось размонтировать $dev перед форматированием."
    fi
  done

  if [ "${SKIP_FORMAT:-0}" -eq 1 ]; then
    warn "Флаг --skip-format активен: пропускаю mkfs.ext4 для $PART_MAIN и $PART_GAMING."
  else
    info "Форматирую $PART_MAIN в ext4 (метка ARCH_MAIN)..."
    mkfs.ext4 -F -L ARCH_MAIN "$PART_MAIN"
    ok "$PART_MAIN отформатирован в ext4."

    info "Форматирую $PART_GAMING в ext4 (метка ARCH_GAMING)..."
    mkfs.ext4 -F -L ARCH_GAMING "$PART_GAMING"
    ok "$PART_GAMING отформатирован в ext4."
  fi

  udevadm settle 2>/dev/null || sleep 1

  UUID_EFI="$(get_uuid "$PART_EFI")"
  UUID_MAIN="$(get_uuid "$PART_MAIN")"
  UUID_GAMING="$(get_uuid "$PART_GAMING")"
  export UUID_EFI UUID_MAIN UUID_GAMING

  [ -n "$UUID_MAIN" ] || die "Не удалось получить UUID для $PART_MAIN."
  [ -n "$UUID_GAMING" ] || die "Не удалось получить UUID для $PART_GAMING."
  if [ "${BOOT_MODE:-$(detect_boot_mode)}" = "uefi" ]; then
    [ -n "$UUID_EFI" ] || die "Не удалось получить UUID для EFI-раздела $PART_EFI."
  fi

  ok "UUID разделов: p1(EFI)=${UUID_EFI:-N/A}, p2(Main)=$UUID_MAIN, p3(Gaming)=$UUID_GAMING"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  prepare_partitions
fi
