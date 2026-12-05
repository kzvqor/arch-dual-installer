#!/bin/bash
# install.sh - Главный оркестратор установки двух независимых Arch Linux
#   /dev/nvme0n1p1 -> общий EFI (/efi, не форматируется)
#   /dev/nvme0n1p2 -> Arch Linux 1 (Основная система: Intel UHD, NVIDIA отключена)
#   /dev/nvme0n1p3 -> Arch Linux 2 (Игровая система: Intel UHD + NVIDIA GTX 1650 PRIME)

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$REPO_DIR/scripts"

# shellcheck source=scripts/lib/common.sh
source "$SCRIPTS_DIR/lib/common.sh"
# shellcheck source=scripts/00-preflight.sh
source "$SCRIPTS_DIR/00-preflight.sh"
# shellcheck source=scripts/01-partition-setup.sh
source "$SCRIPTS_DIR/01-partition-setup.sh"
# shellcheck source=scripts/02-install-base.sh
source "$SCRIPTS_DIR/02-install-base.sh"
# shellcheck source=scripts/03-configure-main.sh
source "$SCRIPTS_DIR/03-configure-main.sh"
# shellcheck source=scripts/04-configure-gaming.sh
source "$SCRIPTS_DIR/04-configure-gaming.sh"
# shellcheck source=scripts/05-setup-grub.sh
source "$SCRIPTS_DIR/05-setup-grub.sh"

DRY_RUN=0
SKIP_FORMAT=0
export DRY_RUN SKIP_FORMAT

usage() {
  cat <<'EOF'
Использование: bash install.sh [ПАРАМЕТРЫ]

Параметры:
  --dry-run       Выполнить проверки диска, UEFI, сети и разделов без изменений и форматирования.
  --skip-format   Пропустить mkfs.ext4 для p2/p3 (разделы уже должны иметь ext4).
  -h, --help      Показать эту справку.

Переменные окружения (опционально, также можно задать в .install.secrets.env):
  TARGET_USER     Имя обычного пользователя (по умолчанию: danny)
  TIMEZONE        Часовой пояс IANA (по умолчанию: Europe/Moscow)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      ;;
    --skip-format)
      SKIP_FORMAT=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Неизвестный аргумент: $1. Используйте --help."
      ;;
  esac
  shift
done

cleanup_on_exit() {
  local rc=$?
  unset ROOT_PASSWORD USER_PASSWORD || true
  if [ "$rc" -ne 0 ]; then
    err "Установка прервана с кодом $rc. Безопасно размонтирую временные точки..."
    safe_umount_tree "$MNT_MAIN" 2>/dev/null || true
    safe_umount_tree "$MNT_GAMING" 2>/dev/null || true
    err "Подробный лог: $LOG_FILE"
  fi
}
trap cleanup_on_exit EXIT

main() {
  : > "$LOG_FILE" 2>/dev/null || true

  # 1-5. Проверка интернета, UEFI/BIOS, pacman, диска и явное подтверждение
  run_preflight
  if [ "$DRY_RUN" -eq 1 ]; then
    exit 0
  fi

  # 6. Форматирование /dev/nvme0n1p2 и /dev/nvme0n1p3 в ext4 (без трогания p1)
  prepare_partitions

  # 7-8. Установка и настройка Arch Linux 1 (Основная система)
  install_base_system "$PART_MAIN" "$MNT_MAIN" "arch-main" "Arch Linux 1 (Основная)"
  configure_main_system

  # 9-10. Установка и настройка Arch Linux 2 (Игровая система)
  install_base_system "$PART_GAMING" "$MNT_GAMING" "arch-gaming" "Arch Linux 2 (Игровая)"
  configure_gaming_system

  # 11-12. Установка общего GRUB и проверка конфигурации
  setup_dual_grub

  # 13. Итоговый отчёт и предложение перезагрузки
  step_banner "Установка обеих систем Arch Linux успешно завершена!"
  printf '  Arch Linux 1 (Осн.) : %s | hostname: arch-main   | Intel UHD (NVIDIA отключена)\n' "$PART_MAIN"
  printf '  Arch Linux 2 (Игр.) : %s | hostname: arch-gaming | Intel + NVIDIA GTX 1650 PRIME\n' "$PART_GAMING"
  printf '  Общий EFI (/efi)    : %s (не форматировался, GRUB установлен)\n' "$PART_EFI"
  printf '  Пользователь        : %s (sudo настроен; пароль совпадает в обеих системах)\n' "${TARGET_USER:-danny}"
  printf '  Лог установки       : %s\n\n' "$LOG_FILE"
  printf 'Горячие клавиши Hyprland (обе системы):\n'
  printf '  Super+Enter     терминал с fastfetch   | Super+D        лаунчер Wofi\n'
  printf '  Super+E         файловый менеджер      | Super+B        Firefox\n'
  printf '  Super+W         сменить обои           | Super+Shift+S  скриншот области\n'
  printf '  Super+Shift+Esc меню питания           | Super+Q        закрыть окно\n\n'

  if [ -e /dev/tty ]; then
    local ans
    printf 'Перезагрузить компьютер сейчас? [y/N]: ' > /dev/tty
    IFS= read -r ans < /dev/tty || ans="N"
    if [[ "${ans:-N}" =~ ^[YyДд]$ ]]; then
      info "Выполняю reboot..."
      reboot
    else
      info "Перезагрузите систему вручную командой: reboot"
    fi
  fi
}

main
