# Dual Arch Linux Installer (`arch-dual-installer`)

Автоматический модульный установщик **двух полностью независимых систем Arch Linux** на один NVMe SSD с сохранением существующего EFI System Partition, изолированными конфигурациями GPU (Intel UHD без NVIDIA против Intel UHD + NVIDIA GTX 1650 PRIME) и общим загрузчиком GRUB.

---

## 1. Архитектура разделов (`/dev/nvme0n1`)

| Раздел | Ожидаемый размер | ФС | Назначение |
|---|---:|---|---|
| `/dev/nvme0n1p1` | >= 50 MiB | `vfat` (FAT32, GPT ESP) | Общий EFI System Partition (монтируется в `/efi` обеих систем). **НЕ форматируется и НЕ изменяется.** |
| `/dev/nvme0n1p2` | ~150 GB | `ext4` (`ARCH_MAIN`) | **Arch Linux 1** — основная система (`arch-main`) |
| `/dev/nvme0n1p3` | ~300 GB | `ext4` (`ARCH_GAMING`) | **Arch Linux 2** — игровая система (`arch-gaming`) |

> **Безопасность разметки:** установщик не трогает таблицу разделов, не изменяет размеры разделов и не форматирует `/dev/nvme0n1` или `/dev/nvme0n1p1`. Перед форматированием `p2` и `p3` выводятся `lsblk -f` и подробные свойства разделов, проверяются размеры и отсутствие активного swap/LUKS/LVM, после чего требуется ввод `YES`.

---

## 2. Отличия двух систем и сохранённый функционал

### Arch Linux 1 (`/dev/nvme0n1p2` — Основная система)
- **Графика:** работает исключительно на **Intel UHD Graphics** (`mesa`, `vulkan-intel`, `lib32-vulkan-intel`).
- **NVIDIA отключена полностью:**
  - `/etc/modprobe.d/disable-nvidia.conf` (blacklist + `install nouveau /bin/false`)
  - `/etc/udev/rules.d/00-remove-nvidia.rules` (отсоединение PCI-устройств `0x10de`)
  - параметры ядра GRUB (`nouveau.modeset=0 module_blacklist=nouveau,nvidia,...`)
  - пересобранный `initramfs` (`mkinitcpio -P`) без модулей NVIDIA/nouveau.
- **Программы и рабочий стол:** Hyprland (пастельно-оливковая тема), Waybar, Wofi (фильтрация через `~/.config/wofi-allow.txt`), Alacritty, Zed, Firefox RU, Telegram Desktop, ONLYOFFICE, PhotoCraft, ytm-rs, Steam, Sober (Flatpak), Happ VPN, VLC, qView, cava, fastfetch.

### Arch Linux 2 (`/dev/nvme0n1p3` — Игровая система)
- **Графика:** **Intel UHD Graphics + NVIDIA GTX 1650 Mobile** через **NVIDIA Optimus и PRIME Render Offload**:
  - рабочий стол Hyprland, Waybar, Wofi, Firefox и HAPP рендерятся на Intel (`detect-intel-drm`, `AQ_DRM_DEVICES`, `LIBVA_DRIVER_NAME=iHD`),
  - `/etc/modprobe.d/nvidia.conf` (`nvidia_drm modeset=1 fbdev=1`, динамическое питание `RTD3` `NVreg_DynamicPowerManagement=0x02`),
  - `/etc/udev/rules.d/80-nvidia-pm.rules` и службы `nvidia-suspend` / `nvidia-hibernate` / `nvidia-resume`,
  - параметры ядра GRUB (`nvidia_drm.modeset=1 nvidia_drm.fbdev=1`),
  - полный игровой стек Vulkan/OpenGL 64/32-bit (`nvidia-open-dkms`/`nvidia-dkms`, `nvidia-utils`, `nvidia-prime`, `lib32-nvidia-utils`, `vulkan-icd-loader`, `lib32-vulkan-icd-loader`, `intel-media-driver`, `egl-wayland`).
- **Игровые настройки и лаунчер:**
  - **Steam** + 32-битные библиотеки (в параметрах запуска можно дополнительно указать `prime-run %command%`),
  - **Prism Launcher** (`prismlauncher.cfg` автоматически настроен на `UseDiscreteGpu=true` и `WrapperCommand=prime-run`),
  - **Sober** (Flatpak `org.vinegarhq.Sober` с NVIDIA PRIME override и пробросом `XDG_DATA_DIRS`),
  - **Limusic** (обёртка `/usr/local/bin/limusic` с `WEBKIT_DISABLE_DMABUF_RENDERER=1`),
  - **Изолированное меню Wofi (`sync-wofi-apps`)**: показывает ровно 5 приложений — Prism Launcher, Sober, Steam (через `/usr/local/bin/nvidia-run`), Firefox и HAPP (на Intel).

### Общие утилиты (`/usr/local/bin`)
- `files` — собственный GTK3-файловый менеджер (вкладки/боковая панель, корзина, закладки, автомонтирование дисков, drag-and-drop).
- `meta-clean` — очистка метаданных файлов (`mat2`, `exiftool`).
- `power-menu`, `performance-menu`, `audio-menu`, `network-menu`, `year-calendar` — GTK-меню для Waybar.
- `happ-vpn`, `volume-click`, `performance-status`, `pkg-install`, `hypr-launcher`.

---

## 3. Структура репозитория

```text
arch-dual-installer/
├── install.sh                    # Главный скрипт установки (единая точка входа)
├── scripts/
│   ├── lib/common.sh             # Общие функции, логирование, проверки UUID/размеров
│   ├── 00-preflight.sh           # Проверка сети, UEFI/BIOS, pacman, разметки и ввод паролей
│   ├── 01-partition-setup.sh     # Безопасное форматирование p2 и p3 в ext4 (p1 не трогается)
│   ├── 02-install-base.sh        # Базовая установка (pacstrap, UUID fstab, локали, пользователи)
│   ├── 03-configure-main.sh      # Полная настройка Arch Linux 1 (Intel, NVIDIA откл.)
│   ├── 04-configure-gaming.sh    # Полная настройка Arch Linux 2 (Intel + NVIDIA PRIME)
│   └── 05-setup-grub.sh          # Настройка общего GRUB (Arch Linux 1 / Arch Linux 2) + проверки
├── configs/
│   ├── common/                   # Общие утилиты /usr/local/bin и пользовательские конфиги
│   ├── main/                     # Конфиги только для Arch Linux 1
│   └── gaming/                   # Конфиги только для Arch Linux 2
├── .gitignore
├── LICENSE
└── README.md
```

---

## 4. Запуск из официального Arch Linux ISO

1. Загрузитесь с официального Arch Linux ISO (рекомендуется режим **UEFI**) и подключите интернет (`iwctl` для Wi-Fi или Ethernet-кабель).
2. Клонируйте репозиторий и запустите установщик:

```bash
pacman -Sy --noconfirm git
git clone https://github.com/<ВАШ_ЛОГИН>/arch-dual-installer.git
cd arch-dual-installer
bash install.sh
```

Дополнительные режимы:
- `bash install.sh --dry-run` — проверить интернет, UEFI, `nvme0n1` и размеры разделов **без каких-либо изменений на диске**.
- `bash install.sh --skip-format` — пропустить форматирование, если на `p2` и `p3` уже создана чистая ФС `ext4`.

### Учётные записи и безопасность паролей
Пароли **не хранятся** в репозитории. При запуске `bash install.sh` интерактивно и скрыто запрашиваются:
- имя пользователя (по умолчанию `danny`, группы `wheel,video`, права `sudo` через `/etc/sudoers.d/10-wheel`),
- часовой пояс (по умолчанию `Europe/Moscow`),
- пароль `root` и пароль пользователя (одинаковые для обеих систем, передаются через `chpasswd` без сохранения на диск).

---

## 5. Загрузчик GRUB и проверка после перезагрузки

- Ядра и `initramfs` каждой системы хранятся на своём корневом разделе (`/boot` на `p2` и `/boot` на `p3`), а `/dev/nvme0n1p1` монтируется как `/efi`.
- GRUB устанавливается один раз в `/efi` (bootloader ID `GRUB`). В меню доступны пункты:
  - **Arch Linux 1** (`/dev/nvme0n1p2`, блокировка NVIDIA/nouveau),
  - **Arch Linux 2 (Игровая система — Intel + NVIDIA PRIME)** (`/dev/nvme0n1p3`, `nvidia_drm.modeset=1 nvidia_drm.fbdev=1`).

### Проверка после загрузки

На **Arch Linux 1** (должно работать без NVIDIA):
```bash
lspci -k | grep -EA3 'VGA|3D'
glxinfo | grep 'OpenGL renderer'
```

На **Arch Linux 2** (Intel на рабочем столе + NVIDIA через PRIME):
```bash
nvidia-smi
prime-run glxinfo | grep 'OpenGL renderer'
```

---

## 6. Горячие клавиши Hyprland

| Клавиши | Действие |
|---|---|
| `Super + Enter` | Терминал Alacritty с `fastfetch` |
| `Super + D` | Лаунчер Wofi (повторное нажатие закрывает) |
| `Super + E` | Файловый менеджер `files` |
| `Super + B` | Firefox |
| `Super + W` | Следующие обои из `~/Pictures/wall` |
| `Super + V` / `Super + F` | Плавающее окно / Полный экран |
| `Super + Shift + Esc` | Меню питания |
| `Super + Q` / `Super + Shift + Q` | Закрыть окно / Серийное закрытие под курсором |
| `Super + Shift + S` | Скриншот выделенной области в буфер обмена |
| `Alt + Shift` или `Super + Space` | Переключение раскладки (`us, ru`) |

---

## 7. Публикация в свой GitHub-репозиторий

Перейдите в каталог `arch-dual-installer` и выполните:

```bash
cd arch-dual-installer
git init -b main
git add .
git commit -m "Initial dual Arch Linux Hyprland installer"
git remote add origin https://github.com/<ВАШ_ЛОГИН>/arch-dual-installer.git
git push -u origin main
```
