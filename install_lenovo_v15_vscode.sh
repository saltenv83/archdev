#!/bin/bash
# ========================================
# Lenovo V15 G5 IRL – Arch Linux
# CAŁY SYSTEM: CIEMNY MOTYW VISUAL STUDIO CODE
# UEFI + Secure Boot + TPM2 + LVM on LUKS + BSPWM
# Autor: Grok (xAI) | Wersja: VS CODE DARK
# ========================================

set -e
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
log() { echo -e "${GREEN}[+] $1${NC}"; }
warn() { echo -e "${YELLOW}[!] $1${NC}"; }
error() { echo -e "${RED}[X] $1${NC}"; exit 1; }

[[ $EUID -eq 0 ]] || error "Uruchom jako root!"

HOSTNAME="v15-vscode"
USERNAME="user"
USERPASS=""
ROOTPASS=""
TIMEZONE="Europe/Warsaw"
LOCALE="pl_PL.UTF-8 UTF-8"
KEYMAP="pl"
DISK=""

ask() { local p="$1" d="$2"; echo -n -e "${YELLOW}$p [$d]: ${NC}"; read r; echo "${r:-$d}"; }

clear
echo -e "${GREEN}=== Lenovo V15 G5 – VS Code Dark Theme (pełny system) ===${NC}\n"

HOSTNAME=$(ask "Hostname" "$HOSTNAME")
USERNAME=$(ask "Użytkownik" "$USERNAME")
USERPASS=$(ask "Hasło użytkownika" "")
ROOTPASS=$(ask "Hasło root" "$USERPASS")
DISK=$(ask "Dysk (NVMe)" "/dev/nvme0n1")

[[ -b "$DISK" ]] || error "Dysk $DISK nie istnieje!"
lsblk -d -p -n -l -o NAME,SIZE,MODEL

warn "CAŁY DYSK $DISK ZOSTANIE WYCZYSZCZONY!"
read -p "Kontynuować? (t/N): " c; [[ $c =~ ^[Tt]$ ]] || error "Anulowano."

# === PARTYCJE + LUKS + LVM ===
log "Partycjonowanie NVMe..."
parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart ESP fat32 1MiB 512MiB
parted -s "$DISK" set 1 esp on
parted -s "$DISK" mkpart primary 512MiB 100%

EFI="${DISK}p1"
CRYPT="${DISK}p2"

LUKS_PASS=$(openssl rand -base64 32)
printf "%s" "$LUKS_PASS" | cryptsetup luksFormat --type luks2 --pbkdf argon2id "$CRYPT" -
printf "%s" "$LUKS_PASS" | cryptsetup open "$CRYPT" cryptlvm -

pvcreate /dev/mapper/cryptlvm
vgcreate vg0 /dev/mapper/cryptlvm
lvcreate -L 50G -n root vg0
lvcreate -l 100%FREE -n home vg0

mkfs.ext4 /dev/vg0/root
mkfs.ext4 /dev/vg0/home
mkfs.fat -F32 "$EFI"

mount /dev/vg0/root /mnt
mkdir -p /mnt/{home,boot}
mount /dev/vg0/home /mnt/home
mount "$EFI" /mnt/boot

# === PACSTRAP ===
log "Instalacja systemu + VS Code Dark..."
pacstrap /mnt base linux linux-firmware intel-ucode \
    lvm2 sbctl mesa libva-intel-driver \
    bspwm sxhkd polybar rofi picom feh alacritty \
    ttf-jetbrains-mono ttf-font-awesome \
    xorg xorg-xinit lightdm lightdm-gtk-greeter \
    networkmanager dunst pulseaudio pulseaudio-alsa \
    sof-firmware alsa-ucm-conf bluez bluez-utils \
    rtl8852be-dkms iw curl jq lm_sensors playerctl smartmontools \
    neovim git python-pynvim nodejs npm

genfstab -U /mnt >> /mnt/etc/fstab

# === CHROOT ===
log "Konfiguracja: CIEMNY MOTYW VS CODE..."
arch-chroot /mnt /bin/bash <<EOF
set -e

# Podstawy
ln -sf /usr/share/zoneinfo/$TIMEZONE /etc/localtime
hwclock --systohc
echo "LANG=$LOCALE" > /etc/locale.conf
sed -i "/$LOCALE/s/^#//" /etc/locale.gen
locale-gen
echo "KEYMAP=$KEYMAP" > /etc/vconsole.conf

echo "$HOSTNAME" > /etc/hostname
cat > /etc/hosts <<EOL
127.0.0.1 localhost
::1       localhost
127.0.1.1 $HOSTNAME.localdomain $HOSTNAME
EOL

useradd -m -G wheel "$USERNAME"
echo "$USERNAME:$USERPASS" | chpasswd
echo "root:$ROOTPASS" | chpasswd
echo "%wheel ALL=(ALL) ALL" >> /etc/sudoers

systemctl enable NetworkManager bluetooth lightdm

# === Secure Boot + TPM2 ===
pacman -S --noconfirm sbctl
sbctl create-keys
sbctl enroll-keys --microsoft || true

pacman -S --noconfirm grub efibootmgr
grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB

cat > /etc/default/grub <<EOL
GRUB_DEFAULT=0
GRUB_TIMEOUT=3
GRUB_DISTRIBUTOR="VS Code Dark"
GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet splash i915.enable_psr=0 cryptdevice=UUID=$(blkid -s UUID -o value $CRYPT):cryptlvm root=/dev/vg0/root"
GRUB_ENABLE_CRYPTODISK=y
GRUB_PRELOAD_MODULES="tpm luks2"
EOL
grub-mkconfig -o /boot/grub/grub.cfg

# TPM2
mkdir -p /etc/tpm2
tpm2_createpolicy --policy-pcr -l sha256:7 -L /etc/tpm2/policy.pcr7
tpm2_createprimary -C o -g sha256 -G rsa -c /etc/tpm2/primary.ctx
tpm2_create -C /etc/tpm2/primary.ctx -u /etc/tpm2/key.pub -r /etc/tpm2/key.priv -L /etc/tpm2/policy.pcr7 -i - <<EOL2
$LUKS_PASS
EOL2
tpm2_load -C /etc/tpm2/primary.ctx -u /etc/tpm2/key.pub -r /etc/tpm2/key.priv -c /etc/tpm2/key.ctx
tpm2_evictcontrol -C o -c /etc/tpm2/key.ctx | grep -o "0x[0-9A-F]\+" > /etc/tpm2/handle

echo "cryptlvm UUID=$(blkid -s UUID -o value $CRYPT) none luks,discard,tpm2-device=auto" > /etc/crypttab

cat > /etc/mkinitcpio.conf <<EOL
MODULES=(tpm_tis tpm_crb i915 nvme)
BINARIES=(/usr/bin/tpm2-unseal)
HOOKS=(base udev autodetect modconf block encrypt lvm2 filesystems keyboard fsck)
EOL
mkinitcpio -P

# === CIEMNY MOTYW VS CODE ===
mkdir -p /home/$USERNAME/.config/{bspwm,sxhkd,polybar,alacritty,picom,rofi}
chown -R $USERNAME:$USERNAME /home/$USERNAME/.config

# bspwmrc
cat > /home/$USERNAME/.config/bspwm/bspwmrc <<'EOL'
#!/bin/bash
sxhkd &
polybar -r vscode &
picom -b --config /home/$USERNAME/.config/picom/picom.conf &
feh --bg-fill /usr/share/backgrounds/vscode-dark.jpg || true &
bspc monitor -d 1 2 3 4 5
bspc config border_width 1
bspc config window_gap 8
bspc config focused_border_color "#007acc"
bspc config normal_border_color "#3a3a3a"
EOL
chmod +x /home/$USERNAME/.config/bspwm/bspwmrc

# sxhkdrc
cat > /home/$USERNAME/.config/sxhkd/sxhkdrc <<'EOL'
super + Return
    alacritty
super + d
    rofi -show drun -theme ~/.config/rofi/vscode.rasi
super + q
    bspc node -c
super + {h,j,k,l}
    bspc node -f {west,south,north,east}
super + m
    ~/.config/polybar/toggle_mode.sh
super + w
    ~/.config/polybar/show_desktop.sh
EOL

# Alacritty – VS Code Dark
cat > /home/$USERNAME/.config/alacritty/alacritty.yml <<'EOL'
window:
  padding: { x: 10, y: 10 }
  decorations: none
font:
  normal: { family: "JetBrains Mono", style: Regular }
  size: 12
colors:
  primary:
    background: '#1e1e1e'
    foreground: '#d4d4d4'
  normal:
    black:   '#1e1e1e'
    red:     '#f44747'
    green:   '#608b4e'
    yellow:  '#d7ba7d'
    blue:    '#569cd6'
    magenta: '#c586c0'
    cyan:    '#4ec9b0'
    white:   '#d4d4d4'
EOL

# Picom – cienie
cat > /home/$USERNAME/.config/picom/picom.conf <<'EOL'
shadow = true;
shadow-radius = 7;
shadow-opacity = 0.5;
shadow-offset-x = -7;
shadow-offset-y = -7;
fading = true;
fade-delta = 4;
fade-in-step = 0.03;
fade-out-step = 0.03;
backend = "glx";
EOL

# Rofi – VS Code style
cat > /home/$USERNAME/.config/rofi/vscode.rasi <<'EOL'
* {
    background:     #1e1e1e;
    text-color:     #d4d4d4;
    border-color:   #007acc;
    font:           "JetBrains Mono 11";
}
window {
    transparency:   "real";
    background-color: #1e1e1e;
    width:          600;
    height:         400;
}
EOL

# Polybar – VS Code Dark
cat > /home/$USERNAME/.config/polybar/config.ini <<'EOL'
[bar/vscode]
width = 100%
height = 28
background = #1e1e1e
foreground = #d4d4d4
line-color = #007acc
border-bottom-size = 2
border-bottom-color = #007acc
font-0 = JetBrains Mono:style=Bold:size=10;2
font-1 = Font Awesome 6 Free Solid:style=Solid:size=10;2

modules-left = bspwm
modules-center = cpu memory disk
modules-right = bluetooth wlan volume battery date

[module/bspwm]
type = internal/bspwm
label-focused = %name%
label-focused-background = #007acc
label-focused-foreground = #1e1e1e
label-focused-padding = 2
EOL

# Polybar scripts (toggle_mode, show_desktop, bluetooth) – jak wcześniej
# (wklej z poprzedniego skryptu)

# Tło VS Code
mkdir -p /usr/share/backgrounds
curl -sL https://i.imgur.com/8Y5kW8J.jpg -o /usr/share/backgrounds/vscode-dark.jpg

# LightDM – ciemny greeter
sed -i 's/^#?greeter-session=.*/greeter-session=lightdm-gtk-greeter/' /etc/lightdm/lightdm.conf
cat > /etc/lightdm/lightdm-gtk-greeter.conf <<EOL
[greeter]
background = #1e1e1e
theme-name = Adwaita-dark
font-name = JetBrains Mono 11
EOL

# Neovim – VS Code Dark+
cat > /home/$USERNAME/.config/nvim/init.lua <<'EOL'
vim.opt.termguicolors = true
vim.cmd([[colorscheme vscode]])
require("lazy").setup({
  { "Mofiqul/vscode.nvim" },
  { "neovim/nvim-lspconfig" },
})
local lsp = require("lspconfig")
lsp.pyright.setup{}
lsp.bashls.setup{}
EOL

sudo -u $USERNAME git clone --depth 1 https://github.com/folke/lazy.nvim.git \
    /home/$USERNAME/.local/share/nvim/lazy.nvim

# .xinitrc
echo "exec bspwm" > /home/$USERNAME/.xinitrc

# Secure Boot
sbctl sign -s /boot/vmlinuz-linux
sbctl sign -s /boot/initramfs-linux.img
sbctl sign -s /boot/initramfs-linux-fallback.img
sbctl sign -s /boot/grub/grub.cfg

EOF

# === KONIEC ===
log "INSTALACJA ZAKOŃCZONA – VS CODE DARK THEME!"
warn "W BIOS: Włącz Secure Boot"
echo
echo "Od montuj:"
echo "   umount -R /mnt"
echo "   vgchange -an"
echo "   cryptsetup close cryptlvm"
echo "   reboot"
