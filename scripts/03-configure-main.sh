#!/bin/bash
# 03-configure-main.sh - Настройка Arch Linux 1 (основная система, Intel UHD, NVIDIA отключена)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

configure_main_system() {
  step_banner "Этап 3: Настройка Arch Linux 1 (Основная система / Intel UHD, без NVIDIA)"

  local target_user="${TARGET_USER:-danny}"
  local mnt="$MNT_MAIN"
  local stage_rel="/root/arch-dual-stage"
  local stage_host="$mnt$stage_rel"

  if ! mountpoint -q "$mnt" 2>/dev/null; then
    mkdir -p "$mnt"
    mount "$PART_MAIN" "$mnt"
  fi

  rm -rf "$stage_host"
  mkdir -p "$stage_host"
  cp -a "$REPO_DIR/configs/common" "$stage_host/common"
  cp -a "$REPO_DIR/configs/main" "$stage_host/main"

  info "Передаю управление в arch-chroot ($mnt) для настройки Arch Linux 1..."

  arch-chroot "$mnt" env \
    CHROOT_USER="$target_user" \
    STAGE_DIR="$stage_rel" \
    bash -s <<'CHROOT_MAIN'
set -euo pipefail

U="$CHROOT_USER"
H="/home/$U"
G="$(id -gn "$U")"
STAGE="$STAGE_DIR"

cleanup_chroot() {
  rm -f /etc/sudoers.d/99-yay-tmp
  rm -rf "$STAGE"
}
trap cleanup_chroot EXIT

# ================= 1. Пакеты основной системы (без NVIDIA) =================
if ! grep -q '^\[multilib\]' /etc/pacman.conf; then
  sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
  grep -q '^\[multilib\]' /etc/pacman.conf \
    || printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' >> /etc/pacman.conf
fi

pacman -Syu --noconfirm --needed sudo

# На основной системе любые пакеты NVIDIA должны отсутствовать
nv="$(pacman -Qq 2>/dev/null | grep -E '^(nvidia|lib32-nvidia|opencl-nvidia|lib32-opencl-nvidia)' || true)"
[ -z "$nv" ] || pacman -Rns --noconfirm $nv || true

boot_pkgs=(grub os-prober)
[ ! -d /sys/firmware/efi ] || boot_pkgs+=(efibootmgr)
grep -qi 'GenuineIntel' /proc/cpuinfo 2>/dev/null && boot_pkgs+=(intel-ucode) || true

pacman -S --noconfirm --needed \
  "${boot_pkgs[@]}" \
  hyprland hyprland-guiutils xdg-desktop-portal-hyprland xdg-desktop-portal-gtk xorg-xwayland qt6-wayland \
  alacritty waybar wofi swaybg zed \
  pipewire pipewire-pulse pipewire-alsa wireplumber alsa-lib playerctl \
  brightnessctl grim slurp wl-clipboard \
  ttf-dejavu ttf-font-awesome noto-fonts-emoji papirus-icon-theme adwaita-icon-theme lxqt-policykit ttf-jetbrains-mono-nerd ttf-nerd-fonts-symbols \
  python-gobject gtk3 mesa vulkan-intel power-profiles-daemon libpulse networkmanager gtk-layer-shell udisks2 xdg-utils xdg-user-dirs desktop-file-utils \
  fastfetch chafa cava nano curl dosfstools exfatprogs ntfs-3g mat2 bubblewrap perl-image-exiftool \
  firefox firefox-i18n-ru telegram-desktop \
  flatpak webkit2gtk-4.1

echo "=== Steam (Intel Vulkan) ==="
pacman -S --noconfirm --needed steam lib32-mesa lib32-vulkan-intel \
  || echo "!! Steam не установился (скрипт продолжает работу)"

# ================= 2. Sudo и службы =================
usermod -aG wheel,video "$U"
printf '%%wheel ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/10-wheel
chmod 440 /etc/sudoers.d/10-wheel
visudo -cf /etc/sudoers.d/10-wheel >/dev/null || rm -f /etc/sudoers.d/10-wheel

systemctl enable power-profiles-daemon.service >/dev/null 2>&1 || echo "!! не удалось включить power-profiles-daemon"
systemctl enable NetworkManager.service >/dev/null 2>&1 || echo "!! не удалось включить NetworkManager"

# ================= 3. Полное отключение NVIDIA =================
mkdir -p /etc/modprobe.d /etc/udev/rules.d
install -m 644 "$STAGE/main/modprobe.d/disable-nvidia.conf" /etc/modprobe.d/disable-nvidia.conf
install -m 644 "$STAGE/main/udev/rules.d/00-remove-nvidia.rules" /etc/udev/rules.d/00-remove-nvidia.rules
rm -f /etc/modprobe.d/nvidia.conf /etc/udev/rules.d/80-nvidia-pm.rules

# Пересобираем initramfs, чтобы nouveau/nvidia гарантированно не попали в образ
if command -v mkinitcpio >/dev/null 2>&1; then
  mkinitcpio -P || echo "!! mkinitcpio вернул ошибку (проверь вручную)"
fi

# ================= 4. Системные утилиты (/usr/local/bin) =================
mkdir -p /usr/local/bin /usr/local/share/applications
for f in "$STAGE/common/bin/"*; do
  [ -f "$f" ] || continue
  install -m 755 "$f" "/usr/local/bin/$(basename "$f")"
done
install -m 755 "$STAGE/main/bin/launcher.sh" /usr/local/bin/launcher.sh
install -m 644 "$STAGE/common/applications/meta-clean.desktop" /usr/local/share/applications/meta-clean.desktop

# ================= 5. Конфиги пользователя =================
deploy_user_file() {
  local src="$1"
  local dst="$2"
  local mode="${3:-644}"
  mkdir -p "$(dirname "$dst")"
  if [ -f "$dst" ] && [ ! -f "$dst.bak" ]; then
    cp -p "$dst" "$dst.bak"
  fi
  install -m "$mode" "$src" "$dst"
}

rm -f "$H/.config/hypr/quick-kill.sh"

deploy_user_file "$STAGE/main/hypr/hyprland.lua"                     "$H/.config/hypr/hyprland.lua" 644
deploy_user_file "$STAGE/common/user/alacritty/alacritty.toml"       "$H/.config/alacritty/alacritty.toml" 644
deploy_user_file "$STAGE/common/user/cava/config"                    "$H/.config/cava/config" 644
deploy_user_file "$STAGE/main/waybar/config.jsonc"                   "$H/.config/waybar/config.jsonc" 644
deploy_user_file "$STAGE/common/user/waybar/style.css"               "$H/.config/waybar/style.css" 644
deploy_user_file "$STAGE/common/user/wofi/config"                    "$H/.config/wofi/config" 644
deploy_user_file "$STAGE/common/user/wofi/style.css"                 "$H/.config/wofi/style.css" 644
deploy_user_file "$STAGE/common/user/gtk-3.0/settings.ini"           "$H/.config/gtk-3.0/settings.ini" 644
deploy_user_file "$STAGE/common/user/fastfetch/show.sh"              "$H/.config/fastfetch/show.sh" 755
deploy_user_file "$STAGE/common/user/hypr/wallpaper.sh"              "$H/.config/hypr/wallpaper.sh" 755
deploy_user_file "$STAGE/common/user/local/share/applications/cava.desktop"        "$H/.local/share/applications/cava.desktop" 644
deploy_user_file "$STAGE/common/user/local/share/applications/files.desktop"       "$H/.local/share/applications/files.desktop" 644
deploy_user_file "$STAGE/common/user/local/share/applications/pkg-install.desktop" "$H/.local/share/applications/pkg-install.desktop" 644
deploy_user_file "$STAGE/common/user/mimeapps.list"                  "$H/.config/mimeapps.list" 644

if [ ! -f "$H/.config/wofi-allow.txt" ]; then
  install -m 644 "$STAGE/main/wofi-allow.txt" "$H/.config/wofi-allow.txt"
fi

# .bashrc: функция fastfetch-logo, оливковый PS1 и PATH
touch "$H/.bashrc"
if [ ! -f "$H/.bashrc.bak" ]; then cp -p "$H/.bashrc" "$H/.bashrc.bak"; fi
grep -qF 'fastfetch-logo' "$H/.bashrc" 2>/dev/null || cat >> "$H/.bashrc" <<'EOF'
# fastfetch-logo
fastfetch() {
  local d="$HOME/.config/fastfetch" e f=""
  for e in png jpg jpeg webp PNG JPG JPEG WEBP; do
    [ -f "$d/logo.$e" ] && { f="$d/logo.$e"; break; }
  done
  if [ -n "$f" ]; then
    command fastfetch --logo "$f" --logo-type chafa --logo-width 30 --logo-height 15 "$@"
  else
    command fastfetch "$@"
  fi
}
EOF
grep -qF '38;5;150m' "$H/.bashrc" 2>/dev/null || cat >> "$H/.bashrc" <<'EOF'
PS1='\[\e[38;5;150m\]\u \[\e[38;5;107m\]\w \[\e[0m\]\$ '
EOF
grep -qF '.local/bin' "$H/.bashrc" 2>/dev/null || cat >> "$H/.bashrc" <<'EOF'
[ -d "$HOME/.local/bin" ] && case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac
EOF

# .bash_profile: автозапуск Hyprland на TTY1
[ -f "$H/.bash_profile" ] || echo '[ -f ~/.bashrc ] && . ~/.bashrc' > "$H/.bash_profile"
if ! grep -qsi 'hyprland' "$H/.bash_profile"; then
  cat >> "$H/.bash_profile" <<'EOF'
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "${XDG_VTNR:-}" = 1 ]; then
  start-hyprland || exec bash
fi
EOF
fi
mkdir -p "$H/Pictures/wall"

# Реальное имя Font Awesome (иконки в waybar и меню)
FA="$(fc-list : family 2>/dev/null | grep -o 'Font Awesome [0-9]* Free' | head -n1 || true)"
FA="${FA:-Font Awesome 7 Free} Solid"
sed -i "s/FontAwesome/$FA/g" /usr/local/bin/power-menu /usr/local/bin/performance-menu \
  /usr/local/bin/audio-menu /usr/local/bin/network-menu /usr/local/bin/year-calendar \
  "$H/.config/waybar/style.css"

chown -R "$U:$G" "$H/.config" "$H/.local" "$H/Pictures" "$H/.bashrc" "$H/.bash_profile" 2>/dev/null || true
runuser -u "$U" -- env HOME="$H" xdg-user-dirs-update 2>/dev/null || true

# ================= 6. Сторонние приложения (AUR, GitHub, Flatpak) =================
as_user() { ( cd /tmp && runuser -u "$U" -- env HOME="$H" "$@" ); }

echo "=== yay ==="
pacman -S --needed --noconfirm git base-devel || echo "!! не поставились git/base-devel"
printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$U" > /etc/sudoers.d/99-yay-tmp
chmod 440 /etc/sudoers.d/99-yay-tmp
visudo -cf /etc/sudoers.d/99-yay-tmp >/dev/null || rm -f /etc/sudoers.d/99-yay-tmp

if ! command -v yay >/dev/null 2>&1; then
  as_user bash -c 'set -e; d="$(mktemp -d)"; git clone --depth 1 https://aur.archlinux.org/yay-bin.git "$d/yay-bin"; cd "$d/yay-bin"; makepkg -si --noconfirm; cd /tmp; rm -rf "$d"' \
    || echo "!! yay не установился (проверь доступ к aur.archlinux.org)"
fi

AUR_OK=""
aur_install() {
  local title="$1" p; shift
  command -v yay >/dev/null 2>&1 || { echo "!! $title: yay не установлен"; return 1; }
  for p in "$@"; do
    if as_user yay -Si "$p" >/dev/null 2>&1; then
      if as_user yay -S --needed --noconfirm "$p"; then
        AUR_OK="$AUR_OK $p"; echo "ok: $title ($p)"; return 0
      fi
      echo "!! $title: $p не собрался"; return 1
    fi
  done
  echo "!! $title: не найден в AUR: $*"
  return 1
}

fetch() {
  curl -fL --retry 3 -o "$2" "$1" || { rm -f "$2"; return 1; }
  [ "${3:-}" = sums ] || return 0
  local want have
  want="$(curl -fsSL "${1%/*}/SHA256SUMS.txt" 2>/dev/null | grep -F "${1##*/}" | awk '{print $1}' | head -n1 || true)"
  have="$(sha256sum "$2" | awk '{print $1}')"
  [ -n "$want" ] && [ "$want" = "$have" ] || { echo "!! контрольная сумма не подтверждена: ${1##*/}"; rm -f "$2"; return 1; }
}

gh_asset() {
  curl -fsSL "https://api.github.com/repos/$1/releases${3:-/latest}" 2>/dev/null \
    | grep -o 'https://[^"]*' | grep -iE "$2" | head -n1 || true
}

install_pkg() {
  local f="/tmp/$2.pkg.tar.zst" rc=0
  if ! fetch "$1" "$f" "${3:-}"; then
    echo "!! $2 не скачался ($1)."
    return 1
  fi
  pacman -U --noconfirm "$f" || { echo "!! $2 не установился (скрипт продолжает работу)"; rc=1; }
  rm -f "$f"
  return "$rc"
}

set_mime() {
  local app="$1" t; shift
  [ -f "$H/.config/mimeapps.list" ] || return 0
  for t in "$@"; do
    sed -i "\|^$t=|d" "$H/.config/mimeapps.list"
    sed -i "/^\[Default Applications\]/a $t=$app" "$H/.config/mimeapps.list"
  done
}

install_photocraft() {
  local u
  u="$(gh_asset storytold/photocraft 'x86_64.*\.pkg\.tar\.zst$')"
  if [ -n "$u" ] && install_pkg "$u" photocraft sums; then return 0; fi
  aur_install PhotoCraft photocraft-bin photocraft && return 0
  echo "!! PhotoCraft не установился"
  return 0
}

install_ytm_rs() {
  echo "=== ytm-rs ==="
  local u
  u="$(gh_asset grapedjuice/ytm-rs 'x86_64.*\.pkg\.tar\.zst$')"
  if [ -n "$u" ] && install_pkg "$u" ytm-rs; then
    return 0
  fi
  aur_install ytm-rs ytm-rs-bin ytm-rs && return 0
  echo "=== ytm-rs (официальный установщик) ==="
  if as_user sh -c 'curl -fsSL https://raw.githubusercontent.com/grapedjuice/ytm-rs/main/linux/install.sh | sh'; then
    if [ -x "$H/.local/bin/ytm-rs" ] && [ ! -e /usr/local/bin/ytm-rs ]; then
      ln -sf "$H/.local/bin/ytm-rs" /usr/local/bin/ytm-rs
    fi
    return 0
  fi
  echo "!! ytm-rs не установился (скрипт продолжает работу)"
  return 0
}

install_sober() {
  echo "=== Sober (Roblox) ==="
  if ! command -v flatpak >/dev/null 2>&1; then
    echo "!! Sober: flatpak не установлен"
    return 0
  fi
  flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo \
    || { echo "!! Sober: не удалось добавить репозиторий Flathub"; return 0; }
  flatpak install -y --noninteractive flathub org.vinegarhq.Sober \
    || { echo "!! Sober не установился (скрипт продолжает работу)"; return 0; }
  if [ -f /var/lib/flatpak/exports/share/applications/org.vinegarhq.Sober.desktop ]; then
    set_mime org.vinegarhq.Sober.desktop x-scheme-handler/roblox x-scheme-handler/roblox-player
    as_user xdg-mime default org.vinegarhq.Sober.desktop x-scheme-handler/roblox 2>/dev/null || true
    as_user xdg-mime default org.vinegarhq.Sober.desktop x-scheme-handler/roblox-player 2>/dev/null || true
  fi
}

# Happ VPN + генерация иконок waybar
install_pkg https://github.com/Happ-proxy/happ-desktop/releases/latest/download/Happ.linux.x64.pkg.tar.zst happ || true
happ_pkgs=""
for hp in happ happ-desktop; do
  if pacman -Q "$hp" >/dev/null 2>&1; then happ_pkgs="$happ_pkgs $hp"; fi
done
for unit in $([ -n "$happ_pkgs" ] && pacman -Ql $happ_pkgs 2>/dev/null | awk '{print $2}' | grep -E '/systemd/system/[^/]+\.service$' | xargs -r -n1 basename || true); do
  systemctl enable "$unit" >/dev/null 2>&1 || echo "!! не удалось включить $unit"
done

happ_icons=""
if [ -n "$happ_pkgs" ]; then
  happ_icons="$(pacman -Ql $happ_pkgs 2>/dev/null | awk '{print $2}' | grep -iE '(icons|pixmaps)/.*\.(png|svg)$|happ[^/]*\.(png|svg)$' || true)"
fi
if [ -z "$happ_icons" ]; then
  happ_icons="$(find /opt /usr/share/icons /usr/share/pixmaps -maxdepth 4 -iname '*happ*' \( -iname '*.png' -o -iname '*.svg' \) 2>/dev/null || true)"
fi
mkdir -p "$H/.config/waybar"
python3 - "$H/.config/waybar" $happ_icons <<'GENEOF' || echo "!! не смог сделать иконку Happ для waybar"
import sys
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf, GLib
out, best, area = sys.argv[1], None, 0
for p in sys.argv[2:]:
    info = GdkPixbuf.Pixbuf.get_file_info(p)
    if info and info[0] and info[1] * info[2] >= area:
        best, area = p, info[1] * info[2]
if not best:
    sys.exit("в пакете Happ не нашлось иконки")
pb = GdkPixbuf.Pixbuf.new_from_file_at_size(best, 64, 64)
if not pb.get_has_alpha():
    pb = pb.add_alpha(False, 0, 0, 0)
pb.savev(out + "/happ-on.png", "png", [], [])
gray = pb.copy()
pb.saturate_and_pixelate(gray, 0.0, False)
w, h, rs = gray.get_width(), gray.get_height(), gray.get_rowstride()
data = bytearray(gray.get_pixels())
for y in range(h):
    for x in range(w):
        i = y * rs + x * 4 + 3
        data[i] = data[i] * 45 // 100
GdkPixbuf.Pixbuf.new_from_bytes(GLib.Bytes.new(bytes(data)), GdkPixbuf.Colorspace.RGB, True, 8, w, h, rs).savev(out + "/happ-off.png", "png", [], [])
GENEOF
chown "$U:$G" "$H/.config/waybar/happ-on.png" "$H/.config/waybar/happ-off.png" 2>/dev/null || true

install_photocraft
aur_install ONLYOFFICE onlyoffice-bin || true
install_ytm_rs
install_sober

echo "=== VLC и qView ==="
pacman -S --noconfirm --needed vlc || echo "!! VLC не установился (скрипт продолжает работу)"
if pacman -Si vlc-plugins-all >/dev/null 2>&1; then pacman -S --noconfirm --needed vlc-plugins-all || true; fi
pacman -S --noconfirm --needed qt5-imageformats qt5-svg >/dev/null 2>&1 || true
aur_install qView qview || true
AUR_OK="${AUR_OK// qview/}"

qv="$(pacman -Ql qview 2>/dev/null | awk '{print $2}' | grep '/usr/share/applications/.*\.desktop$' | head -n1 | xargs -r basename || true)"
if [ -n "$qv" ]; then
  set_mime "$qv" image/png image/jpeg image/gif image/webp image/bmp image/tiff image/avif image/x-icon image/heif
fi
if [ -f /usr/share/applications/vlc.desktop ]; then
  set_mime vlc.desktop video/mp4 video/webm video/x-matroska video/quicktime video/x-msvideo video/mpeg video/ogg video/x-flv video/3gpp video/x-ms-wmv \
    audio/mpeg audio/ogg audio/flac audio/x-flac audio/x-wav audio/mp4 audio/aac audio/opus audio/x-opus+ogg audio/x-vorbis+ogg audio/x-ms-wma
fi
chown "$U:$G" "$H/.config/mimeapps.list" 2>/dev/null || true

gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
update-desktop-database -q /usr/share/applications "$H/.local/share/applications" 2>/dev/null || true

# ================= 7. Фильтрация wofi (wofi-allow.txt) =================
extra_pkgs="$(grep -vE '^[[:space:]]*(#|$)' "$H/.config/wofi-allow.txt" | grep -v '\.desktop$' || true)"
extra_desk="$(grep -E '\.desktop$' "$H/.config/wofi-allow.txt" || true)"
allow="$( { for p in steam telegram-desktop happ happ-desktop firefox photocraft ytm-rs ytm-rs-bin zed zed-editor zed-preview $AUR_OK $extra_pkgs; do pacman -Ql "$p" 2>/dev/null; done \
  | awk '{print $2}' | grep '^/usr/share/applications/.*\.desktop$' | while read -r f; do basename "$f"; done
  printf '%s\n' meta-clean.desktop ytm-rs.desktop org.vinegarhq.Sober.desktop $extra_desk; } )"

mkdir -p "$H/.local/share/applications"
for f in /usr/share/applications/*.desktop; do
  [ -e "$f" ] || continue
  b="${f##*/}"; t="$H/.local/share/applications/$b"
  if printf '%s\n' "$allow" | grep -qxF "$b"; then
    { [ ! -f "$t" ] || ! grep -q '^# hidden-by-install' "$t"; } || rm -f "$t"
    continue
  fi
  { [ ! -e "$t" ] || grep -q '^# hidden-by-install' "$t"; } || continue
  { echo '# hidden-by-install'
    awk '/^NoDisplay=/{next} {print} !d && /^\[Desktop Entry\]/{print "NoDisplay=true"; d=1}' "$f"; } > "$t"
done

chown -R "$U:$G" "$H/.local" 2>/dev/null || true
rm -f "$H/.cache/wofi-drun"

# ================= 8. Чистка кэша =================
orph="$(pacman -Qdtq 2>/dev/null || true)"
[ -z "$orph" ] || pacman -Rns --noconfirm $orph || true
pacman -Sc --noconfirm >/dev/null 2>&1 || true
rm -f /tmp/*.pkg.tar.zst
rm -rf "$H/.cache/thumbnails"
CHROOT_MAIN

  safe_umount_tree "$mnt"
  ok "Arch Linux 1 (Основная система) полностью настроена и размонтирована."
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  configure_main_system
fi
