#!/bin/bash
# 05-setup-grub.sh - Единая настройка GRUB для Dual Arch Linux + итоговая верификация

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

setup_dual_grub() {
  step_banner "Этап 5: Настройка общего загрузчика GRUB (Arch Linux 1 + Arch Linux 2)"

  local boot_mode="${BOOT_MODE:-$(detect_boot_mode)}"
  local target_user="${TARGET_USER:-danny}"

  local uuid_main uuid_gaming uuid_efi=""
  uuid_main="${UUID_MAIN:-$(get_uuid "$PART_MAIN")}"
  uuid_gaming="${UUID_GAMING:-$(get_uuid "$PART_GAMING")}"
  [ -n "$uuid_main" ] || die "Не удалось определить UUID для $PART_MAIN."
  [ -n "$uuid_gaming" ] || die "Не удалось определить UUID для $PART_GAMING."
  if [ "$boot_mode" = "uefi" ]; then
    uuid_efi="${UUID_EFI:-$(get_uuid "$PART_EFI")}"
    [ -n "$uuid_efi" ] || die "Не удалось определить UUID для EFI-раздела $PART_EFI."
  fi

  # Подготавливаем монтирование обеих систем
  safe_umount_tree "$MNT_MAIN"
  safe_umount_tree "$MNT_GAMING"
  mkdir -p "$MNT_MAIN" "$MNT_GAMING"
  mount "$PART_MAIN" "$MNT_MAIN"
  mount "$PART_GAMING" "$MNT_GAMING"

  # ================= 1. Параметры GRUB на Arch Linux 2 (p3) =================
  info "Обновляю /etc/default/grub и локальный grub.cfg на Arch Linux 2 ($PART_GAMING)..."
  [ -f "$MNT_GAMING/etc/default/grub" ] || die "Отсутствует $MNT_GAMING/etc/default/grub."
  [ -f "$MNT_GAMING/etc/default/grub.bak" ] || cp -p "$MNT_GAMING/etc/default/grub" "$MNT_GAMING/etc/default/grub.bak"

  python3 - "$MNT_GAMING/etc/default/grub" <<'GRUB2EOF'
import re
import shlex
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    lines = f.read().splitlines()

def extract_rhs(rhs):
    try:
        return " ".join(shlex.split(rhs, comments=True))
    except ValueError:
        val = rhs.strip()
        if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
            val = val[1:-1]
        return val

def clean_tokens(raw, add_nvidia=False):
    try:
        tokens = shlex.split(raw)
    except ValueError:
        tokens = raw.split()
    out = []
    has_modeset = False
    has_fbdev = False
    for tok in tokens:
        if "=" in tok:
            k, v = tok.split("=", 1)
            kn = k.replace("-", "_")
            if kn == "nvidia_drm.modeset":
                if v == "0":
                    continue
                has_modeset = True
            elif kn == "nvidia_drm.fbdev":
                if v == "0":
                    continue
                has_fbdev = True
            elif kn in ("modprobe.blacklist", "module_blacklist", "rd.driver.blacklist"):
                mods = [m for m in v.split(",") if m and m != "nouveau" and not m.startswith("nvidia") and m != "i2c_nvidia_gpu"]
                if not mods:
                    continue
                tok = f"{k}={','.join(mods)}"
            elif kn == "nouveau.modeset":
                continue
        elif tok == "nomodeset":
            continue
        out.append(tok)
    if add_nvidia:
        if not has_modeset:
            out.append("nvidia_drm.modeset=1")
        if not has_fbdev:
            out.append("nvidia_drm.fbdev=1")
    return " ".join(shlex.quote(t) if re.search(r'[\s"$`\\]', t) else t for t in out)

out_lines = []
found_default = False
found_distrib = False
for line in lines:
    m = re.match(r'^(\s*GRUB_CMDLINE_LINUX_DEFAULT)\s*=\s*(.*)$', line)
    if m:
        found_default = True
        new_val = clean_tokens(extract_rhs(m.group(2)), add_nvidia=True)
        out_lines.append(f'GRUB_CMDLINE_LINUX_DEFAULT="{new_val}"')
        continue
    m2 = re.match(r'^(\s*GRUB_CMDLINE_LINUX)\s*=\s*(.*)$', line)
    if m2:
        new_val = clean_tokens(extract_rhs(m2.group(2)), add_nvidia=False)
        out_lines.append(f'GRUB_CMDLINE_LINUX="{new_val}"')
        continue
    if re.match(r'^\s*GRUB_DISTRIBUTOR=', line):
        found_distrib = True
        out_lines.append('GRUB_DISTRIBUTOR="Arch Linux 2"')
        continue
    out_lines.append(line)

if not found_default:
    out_lines.append('GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet nvidia_drm.modeset=1 nvidia_drm.fbdev=1"')
if not found_distrib:
    out_lines.append('GRUB_DISTRIBUTOR="Arch Linux 2"')

with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(out_lines) + "\n")
GRUB2EOF

  arch-chroot "$MNT_GAMING" bash -c 'mkdir -p /boot/grub && grub-mkconfig -o /boot/grub/grub.cfg'

  # Читаем итоговый cmdline и наличие образов на p3 для точного пункта меню в основном GRUB
  local gaming_cmdline="loglevel=3 quiet nvidia_drm.modeset=1 nvidia_drm.fbdev=1"
  local g_initrd="/boot/initramfs-linux.img"
  local g_fallback="/boot/initramfs-linux-fallback.img"
  if [ -f "$MNT_GAMING/boot/intel-ucode.img" ]; then
    g_initrd="/boot/intel-ucode.img /boot/initramfs-linux.img"
    g_fallback="/boot/intel-ucode.img /boot/initramfs-linux-fallback.img"
  fi

  # ================= 2. Основной GRUB в Arch Linux 1 (p2 -> /efi на p1) =================
  if [ "$boot_mode" = "uefi" ]; then
    mkdir -p "$MNT_MAIN$ESP_MOUNTPOINT"
    mount "$PART_EFI" "$MNT_MAIN$ESP_MOUNTPOINT"
  fi

  info "Настраиваю основной GRUB в Arch Linux 1 ($PART_MAIN)..."
  [ -f "$MNT_MAIN/etc/default/grub" ] || die "Отсутствует $MNT_MAIN/etc/default/grub."
  [ -f "$MNT_MAIN/etc/default/grub.bak" ] || cp -p "$MNT_MAIN/etc/default/grub" "$MNT_MAIN/etc/default/grub.bak"

  python3 - "$MNT_MAIN/etc/default/grub" "${uuid_gaming}@${PART_GAMING}" <<'GRUB1EOF'
import re
import shlex
import sys

path = sys.argv[1]
skip_entry = sys.argv[2]
need_bl = ["nouveau", "nvidia", "nvidia_drm", "nvidia_modeset", "nvidia_uvm", "nvidiafb", "i2c_nvidia_gpu"]
drop_prefixes = ("nvidia-drm.modeset=", "nvidia_drm.modeset=", "nvidia-drm.fbdev=", "nvidia_drm.fbdev=", "nouveau.modeset=")

with open(path, encoding="utf-8", errors="replace") as f:
    lines = f.read().splitlines()

idx = next((i for i, l in enumerate(lines) if re.match(r"^\s*GRUB_CMDLINE_LINUX_DEFAULT=", l)), None)
if idx is None:
    cidx = next((i for i, l in enumerate(lines) if re.match(r"^\s*#\s*GRUB_CMDLINE_LINUX_DEFAULT=", l)), None)
    raw_val = lines[cidx].split("=", 1)[1].strip() if cidx is not None else "loglevel=3 quiet"
else:
    raw_val = lines[idx].split("=", 1)[1].strip()

try:
    parts = []
    for item in (shlex.split(raw_val) if raw_val else []):
        parts.extend(shlex.split(item))
except ValueError:
    parts = raw_val.strip("\"'").split()

out = []
bl_items = []
for tok in parts:
    if tok.startswith(drop_prefixes):
        continue
    if tok.startswith("module_blacklist="):
        for m in tok.split("=", 1)[1].split(","):
            m = m.strip()
            if m and m not in bl_items:
                bl_items.append(m)
        continue
    if tok not in out:
        out.append(tok)

for m in need_bl:
    if m not in bl_items:
        bl_items.append(m)

out.append("nouveau.modeset=0")
out.append("module_blacklist=" + ",".join(bl_items))
new_cmdline = 'GRUB_CMDLINE_LINUX_DEFAULT="' + " ".join(out) + '"'

set_kv = {
    "GRUB_DISTRIBUTOR": 'GRUB_DISTRIBUTOR="Arch Linux 1"',
    "GRUB_TIMEOUT": "GRUB_TIMEOUT=5",
    "GRUB_CMDLINE_LINUX_DEFAULT": new_cmdline,
    "GRUB_DISABLE_OS_PROBER": "GRUB_DISABLE_OS_PROBER=false",
    "GRUB_OS_PROBER_SKIP_LIST": f'GRUB_OS_PROBER_SKIP_LIST="{skip_entry}"',
    "GRUB_DISABLE_SUBMENU": "GRUB_DISABLE_SUBMENU=n",
}
seen = set()
result = []
for line in lines:
    matched = False
    for key, repl in set_kv.items():
        if re.match(rf"^\s*#?\s*{re.escape(key)}=", line):
            if key not in seen:
                result.append(repl)
                seen.add(key)
            matched = True
            break
    if not matched:
        result.append(line)

for key, repl in set_kv.items():
    if key not in seen:
        result.append(repl)

with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(result) + "\n")
GRUB1EOF

  # Выделенный пункт меню "Arch Linux 2" в общем GRUB без дублей os-prober
  cat > "$MNT_MAIN/etc/grub.d/15_arch_linux_2" <<EOF
#!/bin/sh
cat << 'MENU'
menuentry 'Arch Linux 2 (Игровая система — Intel + NVIDIA PRIME)' --class arch --class gnu-linux --class gnu --class os \$menuentry_id_option 'arch-linux-2-${uuid_gaming}' {
	load_video
	set gfxpayload=keep
	insmod gzio
	insmod part_gpt
	insmod ext2
	search --no-floppy --fs-uuid --set=root ${uuid_gaming}
	echo	'Загрузка Arch Linux 2 (Linux)...'
	linux	/boot/vmlinuz-linux root=UUID=${uuid_gaming} rw ${gaming_cmdline}
	echo	'Загрузка начального ramdisk...'
	initrd	${g_initrd}
}
submenu 'Дополнительные параметры для Arch Linux 2' \$menuentry_id_option 'arch-linux-2-advanced-${uuid_gaming}' {
	menuentry 'Arch Linux 2 (обычная загрузка)' --class arch --class gnu-linux --class gnu --class os \$menuentry_id_option 'arch-linux-2-normal-${uuid_gaming}' {
		load_video
		set gfxpayload=keep
		insmod gzio
		insmod part_gpt
		insmod ext2
		search --no-floppy --fs-uuid --set=root ${uuid_gaming}
		linux	/boot/vmlinuz-linux root=UUID=${uuid_gaming} rw ${gaming_cmdline}
		initrd	${g_initrd}
	}
	menuentry 'Arch Linux 2 (fallback initramfs)' --class arch --class gnu-linux --class gnu --class os \$menuentry_id_option 'arch-linux-2-fallback-${uuid_gaming}' {
		load_video
		set gfxpayload=keep
		insmod gzio
		insmod part_gpt
		insmod ext2
		search --no-floppy --fs-uuid --set=root ${uuid_gaming}
		linux	/boot/vmlinuz-linux root=UUID=${uuid_gaming} rw ${gaming_cmdline}
		initrd	${g_fallback}
	}
}
MENU
EOF
  chmod 755 "$MNT_MAIN/etc/grub.d/15_arch_linux_2"

  if [ "$boot_mode" = "uefi" ]; then
    info "Устанавливаю GRUB UEFI на $PART_EFI ($ESP_MOUNTPOINT, bootloader-id=GRUB)..."
    arch-chroot "$MNT_MAIN" grub-install --target=x86_64-efi --efi-directory="$ESP_MOUNTPOINT" --bootloader-id=GRUB
  else
    info "Устанавливаю GRUB Legacy BIOS в MBR диска $DISK_DEV..."
    arch-chroot "$MNT_MAIN" grub-install --target=i386-pc "$DISK_DEV"
  fi

  info "Генерирую итоговый /boot/grub/grub.cfg..."
  arch-chroot "$MNT_MAIN" bash -c 'mkdir -p /boot/grub && grub-mkconfig -o /boot/grub/grub.cfg'

  # ================= 3. Итоговая проверка целостности обеих систем и GRUB =================
  info "Выполняю проверку установленных систем и конфигурации загрузчика..."

  local grub_cfg="$MNT_MAIN/boot/grub/grub.cfg"
  [ -s "$grub_cfg" ] || die "Отсутствует или пуст $grub_cfg."
  grep -qF "Arch Linux 1" "$grub_cfg" || die "В $grub_cfg не найдена запись для Arch Linux 1."
  grep -qF "Arch Linux 2" "$grub_cfg" || die "В $grub_cfg не найдена запись для Arch Linux 2."
  grep -qF "$uuid_main" "$grub_cfg" || die "В $grub_cfg отсутствует UUID раздела p2 ($uuid_main)."
  grep -qF "$uuid_gaming" "$grub_cfg" || die "В $grub_cfg отсутствует UUID раздела p3 ($uuid_gaming)."
  grep -qE "module_blacklist=.*nouveau" "$grub_cfg" || die "В $grub_cfg не прописана блокировка NVIDIA для Arch Linux 1."
  grep -qF "nvidia_drm.modeset=1" "$grub_cfg" || die "В $grub_cfg не прописан nvidia_drm.modeset=1 для Arch Linux 2."

  [ -f "$MNT_MAIN/boot/vmlinuz-linux" ] || die "Отсутствует ядро в Arch Linux 1 ($PART_MAIN)."
  [ -f "$MNT_MAIN/boot/initramfs-linux.img" ] || die "Отсутствует initramfs в Arch Linux 1 ($PART_MAIN)."
  [ -f "$MNT_GAMING/boot/vmlinuz-linux" ] || die "Отсутствует ядро в Arch Linux 2 ($PART_GAMING)."
  [ -f "$MNT_GAMING/boot/initramfs-linux.img" ] || die "Отсутствует initramfs в Arch Linux 2 ($PART_GAMING)."

  [ -f "$MNT_MAIN/etc/modprobe.d/disable-nvidia.conf" ] || die "Отсутствует disable-nvidia.conf в Arch Linux 1."
  [ ! -f "$MNT_MAIN/etc/modprobe.d/nvidia.conf" ] || die "Обнаружен лишний nvidia.conf в Arch Linux 1."
  [ -f "$MNT_GAMING/etc/modprobe.d/nvidia.conf" ] || die "Отсутствует nvidia.conf в Arch Linux 2."
  [ ! -f "$MNT_GAMING/etc/modprobe.d/disable-nvidia.conf" ] || die "Обнаружен лишний disable-nvidia.conf в Arch Linux 2."

  if [ "$boot_mode" = "uefi" ]; then
    [ -f "$MNT_MAIN$ESP_MOUNTPOINT/EFI/GRUB/grubx64.efi" ] || die "Бинарник GRUB EFI ($ESP_MOUNTPOINT/EFI/GRUB/grubx64.efi) не найден на $PART_EFI."
  fi

  arch-chroot "$MNT_MAIN" id "$target_user" >/dev/null 2>&1 || die "Пользователь $target_user отсутствует в Arch Linux 1."
  arch-chroot "$MNT_GAMING" id "$target_user" >/dev/null 2>&1 || die "Пользователь $target_user отсутствует в Arch Linux 2."

  safe_umount_tree "$MNT_MAIN"
  safe_umount_tree "$MNT_GAMING"

  ok "GRUB установлен и проверен: доступны 'Arch Linux 1' ($PART_MAIN) и 'Arch Linux 2' ($PART_GAMING)."
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  setup_dual_grub
fi
