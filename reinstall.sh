#!/usr/bin/env bash
#
# reOS - reinstall a VPS with a clean Debian or Ubuntu, straight over the network.
# https://github.com/hmjr01/reOS
#
# Usage:
#   bash reinstall.sh <Debian|Ubuntu> <version> [options]
#
# WARNING: this ERASES the entire system disk.

set -eu

REOS_VERSION="0.1.0"
REOS_DIR="/boot/reos"

# ---------------------------------------------------------------- defaults ---
OS_NAME=""
OS_VER=""
PASSWORD="${REOS_PASSWORD:-}"
PASSWORD_GENERATED=0
SSH_PORT=22
HOST_NAME="reos"
MIRROR=""
NET_MODE="static"
DISK=""
ASSUME_YES=0
DRY_RUN=0
NO_REBOOT=0

SUITE=""
ARCH=""
MIRROR_SCHEME="https"
MIRROR_HOST=""
MIRROR_DIR=""
ROOT_HASH=""
IFACE=""
IP=""
PREFIX=""
NETMASK=""
GATEWAY=""
DNS=""
BOOT_MODE="BIOS"
WORK=""

# ----------------------------------------------------------------- logging ---
if [ -t 1 ]; then
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_OFF=$'\033[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_OFF=""
fi

info() { printf '%s[reOS]%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn() { printf '%s[reOS] warning:%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }
die()  { printf '%s[reOS] error:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

cleanup() { [ -n "${WORK:-}" ] && rm -rf "$WORK" "$WORK.cpio" 2>/dev/null; return 0; }
trap cleanup EXIT

usage() {
  cat <<'EOF'
reOS - reinstall a VPS with Debian or Ubuntu over the network

Usage:
  bash reinstall.sh <Debian|Ubuntu> <version> [options]

Examples:
  bash reinstall.sh Debian 12
  bash reinstall.sh Ubuntu 22.04 -p 'MyStr0ngPass' --ssh-port 2222

Supported:
  Debian   10 (buster), 11 (bullseye), 12 (bookworm), 13 (trixie)
  Ubuntu   20.04 (focal), 22.04 (jammy), 24.04 (noble)

Options:
  -p, --password PASS   root password (or set REOS_PASSWORD). Random if omitted.
      --ssh-port N      SSH port of the new system (default: 22)
      --hostname NAME   hostname of the new system (default: reos)
      --mirror URL      package mirror, e.g. http://mirror.example.com/debian
      --disk DEV        target disk, e.g. /dev/vda (default: disk holding /)
      --dhcp            use DHCP instead of copying the current static network
  -y, --yes             do not ask for confirmation
      --no-reboot       prepare everything but do not reboot
      --dry-run         show what would happen, change nothing
  -h, --help            show this help

WARNING: the whole target disk is wiped.
EOF
}

# ------------------------------------------------------------ arg parsing ---
need_arg() { [ $# -ge 2 ] || die "option $1 needs a value"; }

parse_args() {
  [ $# -ge 1 ] || { usage; exit 1; }
  case "$1" in -h|--help) usage; exit 0 ;; esac
  [ $# -ge 2 ] || { usage; exit 1; }

  OS_NAME=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  OS_VER=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  shift 2

  while [ $# -gt 0 ]; do
    case "$1" in
      -p|--password) need_arg "$@"; PASSWORD=$2;  shift 2 ;;
      --ssh-port)    need_arg "$@"; SSH_PORT=$2;  shift 2 ;;
      --hostname)    need_arg "$@"; HOST_NAME=$2; shift 2 ;;
      --mirror)      need_arg "$@"; MIRROR=$2;    shift 2 ;;
      --disk)        need_arg "$@"; DISK=$2;      shift 2 ;;
      --dhcp)        NET_MODE=dhcp;               shift ;;
      -y|--yes)      ASSUME_YES=1;                shift ;;
      --no-reboot)   NO_REBOOT=1;                 shift ;;
      --dry-run)     DRY_RUN=1;                   shift ;;
      -h|--help)     usage; exit 0 ;;
      *) die "unknown option: $1 (see --help)" ;;
    esac
  done

  case "$SSH_PORT" in
    ''|*[!0-9]*) die "--ssh-port must be a number" ;;
  esac
  [ "$SSH_PORT" -ge 1 ] && [ "$SSH_PORT" -le 65535 ] || die "--ssh-port out of range"
  printf '%s' "$HOST_NAME" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$' \
    || die "invalid hostname: $HOST_NAME"
}

# -------------------------------------------------------- release / arch ---
resolve_release() {
  case "$OS_NAME" in
    debian)
      case "$OS_VER" in
        10|buster)   SUITE=buster ;;
        11|bullseye) SUITE=bullseye ;;
        12|bookworm) SUITE=bookworm ;;
        13|trixie)   SUITE=trixie ;;
        *) die "unsupported Debian version '$OS_VER' (use 10, 11, 12 or 13)" ;;
      esac ;;
    ubuntu)
      case "$OS_VER" in
        20.04|focal) SUITE=focal ;;
        22.04|jammy) SUITE=jammy ;;
        24.04|noble) SUITE=noble ;;
        *) die "unsupported Ubuntu version '$OS_VER' (use 20.04, 22.04 or 24.04)" ;;
      esac ;;
    *) die "unsupported system '$OS_NAME' (use Debian or Ubuntu)" ;;
  esac

  case "$(uname -m)" in
    x86_64|amd64)  ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64; warn "arm64 support is experimental" ;;
    *) die "unsupported CPU architecture: $(uname -m)" ;;
  esac
}

resolve_mirror() {
  if [ -n "$MIRROR" ]; then
    local m=$MIRROR
    case "$m" in
      http://*)  MIRROR_SCHEME=http;  m=${m#http://} ;;
      https://*) MIRROR_SCHEME=https; m=${m#https://} ;;
    esac
    MIRROR_HOST=${m%%/*}
    if [ "$m" = "$MIRROR_HOST" ]; then MIRROR_DIR=""; else MIRROR_DIR="/${m#*/}"; fi
    MIRROR_DIR=${MIRROR_DIR%/}
    return
  fi

  case "$OS_NAME" in
    debian)
      if [ "$SUITE" = buster ]; then
        MIRROR_HOST=archive.debian.org
      else
        MIRROR_HOST=deb.debian.org
      fi
      MIRROR_DIR=/debian ;;
    ubuntu)
      if [ "$ARCH" = arm64 ]; then
        MIRROR_HOST=ports.ubuntu.com; MIRROR_DIR=/ubuntu-ports
      else
        MIRROR_HOST=archive.ubuntu.com; MIRROR_DIR=/ubuntu
      fi ;;
  esac
}

# ---------------------------------------------------------------- checks ---
preflight() {
  [ "$(uname -s)" = Linux ] || die "reOS only runs on Linux"

  if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" -ne 0 ]; then
    die "must be run as root"
  fi

  local virt=""
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    virt=$(systemd-detect-virt --container 2>/dev/null || true)
  fi
  case "$virt" in
    none|"") ;;
    *) if [ "$DRY_RUN" = 1 ]; then
         warn "running in a container ($virt): a real install would be refused"
       else
         die "containers ($virt) cannot be reinstalled: no control over the kernel/disk"
       fi ;;
  esac
  if [ -d /proc/vz ] && [ ! -d /proc/bc ]; then
    die "OpenVZ containers cannot be reinstalled"
  fi

  local mem_kb
  mem_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
  [ "${mem_kb:-0}" -ge 450000 ] || warn "less than 512 MB RAM: the installer may run out of memory"

  if [ -d /sys/firmware/efi ]; then BOOT_MODE=UEFI; else BOOT_MODE=BIOS; fi
}

ensure_tools() {
  local missing="" c
  for c in ip awk gzip cpio openssl findmnt lsblk sha256sum; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || missing="$missing curl"
  [ -n "$missing" ] || return 0

  if [ "$DRY_RUN" = 1 ]; then
    warn "missing tools (would be installed):$missing"
    return 0
  fi

  info "installing missing tools:$missing"
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -y >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y iproute2 gawk gzip cpio openssl util-linux coreutils curl ca-certificates
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y iproute gawk gzip cpio openssl util-linux coreutils curl ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    yum install -y iproute gawk gzip cpio openssl util-linux coreutils curl ca-certificates
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache iproute2 gawk gzip cpio openssl util-linux coreutils curl ca-certificates
  else
    die "cannot install required tools automatically, please install:$missing"
  fi
}

# ------------------------------------------------------ detect disk / net ---
detect_disk() {
  if [ -n "$DISK" ]; then
    [ -b "$DISK" ] || [ "$DRY_RUN" = 1 ] || die "$DISK is not a block device"
    return
  fi
  local src
  src=$(findmnt -n -o SOURCE / 2>/dev/null || true)
  if [ -b "${src:-}" ]; then
    DISK=$(lsblk -nrs -o NAME,TYPE "$src" 2>/dev/null | awk '$2=="disk"{print $1; exit}')
    [ -n "$DISK" ] && DISK=/dev/$DISK
  fi
  if [ -z "$DISK" ]; then
    DISK=$(lsblk -dnr -o NAME,TYPE 2>/dev/null | awk '$2=="disk"{print $1; exit}')
    [ -n "$DISK" ] && DISK=/dev/$DISK
  fi
  if [ -z "$DISK" ]; then
    [ "$DRY_RUN" = 1 ] || die "could not detect the system disk, use --disk /dev/XXX"
    DISK=/dev/sda
  fi
}

prefix_to_mask() {
  local p=$1 i m=""
  for i in 1 2 3 4; do
    if [ "$p" -ge 8 ]; then
      m="$m.255"; p=$((p - 8))
    elif [ "$p" -gt 0 ]; then
      m="$m.$((256 - (1 << (8 - p))))"; p=0
    else
      m="$m.0"
    fi
  done
  printf '%s' "${m#.}"
}

detect_dns() {
  local f ns=""
  for f in /run/systemd/resolve/resolv.conf /etc/resolv.conf; do
    [ -r "$f" ] || continue
    ns=$(awk '$1=="nameserver" && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $2 !~ /^127\./ {print $2}' "$f" \
         | head -n 2 | tr '\n' ' ' | sed 's/ $//')
    if [ -n "$ns" ]; then break; fi
  done
  DNS=${ns:-1.1.1.1 8.8.8.8}
}

detect_network() {
  [ "$NET_MODE" = static ] || return 0

  local cidr=""
  IFACE=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
  GATEWAY=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="via"){print $(i+1); exit}}')
  [ -z "$IFACE" ] || cidr=$(ip -4 -o addr show dev "$IFACE" scope global 2>/dev/null | awk '{print $4; exit}')

  if [ -z "$IFACE" ] || [ -z "$GATEWAY" ] || [ -z "$cidr" ]; then
    warn "could not read the current IPv4 setup, falling back to DHCP"
    NET_MODE=dhcp
    return 0
  fi
  IP=${cidr%/*}
  PREFIX=${cidr#*/}
  NETMASK=$(prefix_to_mask "$PREFIX")
  detect_dns
}

# -------------------------------------------------------------- password ---
gen_password() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 20 || true; }

hash_password() {
  local h=""
  if h=$(printf '%s' "$PASSWORD" | openssl passwd -6 -stdin 2>/dev/null) && [ -n "$h" ]; then
    ROOT_HASH=$h; return
  fi
  if command -v mkpasswd >/dev/null 2>&1; then
    ROOT_HASH=$(printf '%s' "$PASSWORD" | mkpasswd -m sha-512 -s); return
  fi
  die "cannot hash the password (need openssl >= 1.1.1 or mkpasswd)"
}

prepare_password() {
  if [ -z "$PASSWORD" ]; then
    PASSWORD=$(gen_password)
    PASSWORD_GENERATED=1
  fi
  [ "${#PASSWORD}" -ge 8 ] || warn "password is shorter than 8 characters - SSH on a public IP will be attacked quickly"
  if [ "$DRY_RUN" = 1 ]; then
    ROOT_HASH='<hashed-password>'
  else
    hash_password
  fi
}

# ------------------------------------------------------------- templates ---
gen_preseed() {
  cat <<EOF
# Generated by reOS $REOS_VERSION - do not edit
d-i debian-installer/locale string en_US.UTF-8
d-i debian-installer/language string en
d-i debian-installer/country string US
d-i keyboard-configuration/xkb-keymap select us
d-i console-setup/ask_detect boolean false

# --- network ---
d-i netcfg/choose_interface select auto
d-i netcfg/get_hostname string $HOST_NAME
d-i netcfg/get_domain string
d-i netcfg/hostname string $HOST_NAME
d-i netcfg/wireless_wep string
d-i hw-detect/load_firmware boolean false
EOF

  if [ "$NET_MODE" = static ]; then
    cat <<EOF
d-i netcfg/disable_autoconfig boolean true
d-i netcfg/dhcp_failed note
d-i netcfg/dhcp_options select Configure network manually
d-i netcfg/get_ipaddress string $IP
d-i netcfg/get_netmask string $NETMASK
d-i netcfg/get_gateway string $GATEWAY
d-i netcfg/get_nameservers string $DNS
d-i netcfg/confirm_static boolean true
EOF
    # gateway outside the subnet (/32 on-link setups, common on some providers)
    if [ "$PREFIX" = 32 ]; then
      echo "d-i netcfg/get_pointopoint string $GATEWAY"
    fi
  fi

  cat <<EOF

# --- mirror ---
d-i mirror/country string manual
d-i mirror/protocol string http
d-i mirror/http/hostname string $MIRROR_HOST
d-i mirror/http/directory string $MIRROR_DIR
d-i mirror/http/proxy string
d-i mirror/suite string $SUITE

# --- accounts: root login with password, no extra user ---
d-i passwd/root-login boolean true
d-i passwd/make-user boolean false
d-i passwd/root-password-crypted password $ROOT_HASH
d-i user-setup/allow-password-weak boolean true
d-i user-setup/encrypt-home boolean false

# --- clock ---
d-i clock-setup/utc boolean true
d-i time/zone string UTC
d-i clock-setup/ntp boolean true

# --- disk: wipe $DISK, one root partition (+ swap/ESP as needed) ---
d-i partman-auto/disk string $DISK
d-i partman-auto/method string regular
d-i partman-auto/choose_recipe select atomic
d-i partman-auto/purge_lvm_from_device boolean true
d-i partman-lvm/device_remove_lvm boolean true
d-i partman-md/device_remove_md boolean true
d-i partman-lvm/confirm boolean true
d-i partman-lvm/confirm_nooverwrite boolean true
d-i partman-partitioning/confirm_write_new_label boolean true
d-i partman/choose_partition select finish
d-i partman/confirm boolean true
d-i partman/confirm_nooverwrite boolean true

# --- packages ---
d-i apt-setup/cdrom/set-first boolean false
tasksel tasksel/first multiselect ssh-server
d-i pkgsel/include string openssh-server curl wget ca-certificates
d-i pkgsel/upgrade select full-upgrade
d-i pkgsel/update-policy select none
d-i pkgsel/language-packs multiselect
popularity-contest popularity-contest/participate boolean false
EOF

  # Debian 10 is archived: its security/updates suites no longer exist.
  if [ "$SUITE" = buster ]; then
    echo "d-i apt-setup/services-select multiselect"
  fi

  cat <<EOF

# --- bootloader & finish ---
d-i grub-installer/only_debian boolean true
d-i grub-installer/with_other_os boolean false
d-i grub-installer/bootdev string $DISK
d-i preseed/late_command string cp /reos-late.sh /target/root/reos-late.sh; in-target sh /root/reos-late.sh; rm -f /target/root/reos-late.sh
d-i finish-install/reboot_in_progress note
d-i debian-installer/exit/reboot boolean true
EOF
}

# Script executed inside the freshly installed system (chroot) at the very end.
gen_late_script() {
  printf '#!/bin/sh\nSSH_PORT=%s\n' "$SSH_PORT"
  cat <<'EOS'
# reOS post-install hook: allow root login with a password over SSH.
cfg=/etc/ssh/sshd_config
mkdir -p /etc/ssh/sshd_config.d
# Drop-in wins over later files (sshd keeps the first value it sees); Debian 12+/Ubuntu 22.04+
cat > /etc/ssh/sshd_config.d/00-reos.conf <<EOF
PermitRootLogin yes
PasswordAuthentication yes
EOF
# Main config: also covers older OpenSSH without drop-in support
if [ -f "$cfg" ]; then
  tmp=$(mktemp)
  {
    printf 'Port %s\nPermitRootLogin yes\nPasswordAuthentication yes\n' "$SSH_PORT"
    grep -Ev '^[[:space:]]*#?[[:space:]]*(Port|PermitRootLogin|PasswordAuthentication)[[:space:]]' "$cfg" || true
  } > "$tmp"
  cat "$tmp" > "$cfg"
  rm -f "$tmp"
fi
systemctl enable ssh >/dev/null 2>&1 || systemctl enable sshd >/dev/null 2>&1 || true
EOS
}

# -------------------------------------------------------------- download ---
fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --connect-timeout 15 -o "$2" "$1"
  else
    wget -q -O "$2" "$1"
  fi
}

url_exists() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsIL --connect-timeout 15 -o /dev/null "$1"
  else
    wget -q --spider "$1"
  fi
}

download_installer() {
  local base="$MIRROR_SCHEME://$MIRROR_HOST$MIRROR_DIR/dists/$SUITE/main/installer-$ARCH/current"
  local dir sub name rel sums want got

  case "$OS_NAME" in
    debian) dir=images;        sub=debian-installer ;;
    ubuntu) dir=legacy-images; sub=ubuntu-installer
            url_exists "$base/$dir/netboot/$sub/$ARCH/linux" || dir=images ;;
  esac
  local url="$base/$dir/netboot/$sub/$ARCH"

  mkdir -p "$REOS_DIR"
  info "downloading installer kernel and initrd ($SUITE/$ARCH)"
  fetch "$url/linux"     "$REOS_DIR/vmlinuz"         || die "failed to download $url/linux"
  fetch "$url/initrd.gz" "$REOS_DIR/initrd.orig.gz"  || die "failed to download $url/initrd.gz"

  sums=$(mktemp)
  if fetch "$base/$dir/SHA256SUMS" "$sums" 2>/dev/null; then
    for name in linux initrd.gz; do
      rel="./netboot/$sub/$ARCH/$name"
      want=$(awk -v p="$rel" '$2==p {print $1}' "$sums")
      [ "$name" = linux ] && got=$(sha256sum "$REOS_DIR/vmlinuz" | awk '{print $1}') \
                          || got=$(sha256sum "$REOS_DIR/initrd.orig.gz" | awk '{print $1}')
      if [ -z "$want" ]; then
        warn "no checksum listed for $name, skipping verification"
      elif [ "$want" != "$got" ]; then
        rm -f "$sums"; die "checksum mismatch for $name"
      fi
    done
    info "installer checksums verified"
  else
    warn "SHA256SUMS not available, skipping verification"
  fi
  rm -f "$sums"
}

build_initrd() {
  WORK=$(mktemp -d)
  gen_preseed      > "$WORK/preseed.cfg"
  gen_late_script  > "$WORK/reos-late.sh"
  chmod 600 "$WORK/preseed.cfg"
  chmod 755 "$WORK/reos-late.sh"

  ( cd "$WORK" && printf '%s\n' preseed.cfg reos-late.sh | cpio -o -H newc --quiet ) > "$WORK.cpio"
  { gzip -dc "$REOS_DIR/initrd.orig.gz"; cat "$WORK.cpio"; } | gzip -9 > "$REOS_DIR/initrd.gz"
  rm -f "$REOS_DIR/initrd.orig.gz"
  chmod 600 "$REOS_DIR/initrd.gz"   # contains the password hash
}

# ------------------------------------------------------------------ grub ---
install_boot_entry() {
  local cfg="" c gpath kargs
  for c in /boot/grub/grub.cfg /boot/grub2/grub.cfg; do
    if [ -f "$c" ]; then cfg=$c; break; fi
  done
  [ -n "$cfg" ] || die "GRUB 2 config not found (/boot/grub/grub.cfg). Other bootloaders are not supported yet."

  gpath=/reos
  mountpoint -q /boot || gpath=/boot/reos   # /boot lives on the root filesystem

  kargs="auto=true priority=critical auto-install/enable=true DEBIAN_FRONTEND=text console=tty0 console=ttyS0,115200n8"

  [ -e "$cfg.reos-bak" ] || cp -a "$cfg" "$cfg.reos-bak"
  cat > "$cfg" <<EOF
# Written by reOS $REOS_VERSION. Original config: $(basename "$cfg").reos-bak
set default=0
set timeout=1
insmod part_gpt
insmod part_msdos
insmod ext2
insmod xfs
insmod btrfs
menuentry "reOS installer" {
    search --no-floppy --file --set=root $gpath/vmlinuz
    linux  $gpath/vmlinuz $kargs
    initrd $gpath/initrd.gz
}
EOF
  info "GRUB now boots the installer on next start ($cfg)"
}

# ------------------------------------------------------------------- ui ---
show_summary() {
  echo
  echo "  System       : $OS_NAME $OS_VER ($SUITE, $ARCH)"
  echo "  Mirror       : $MIRROR_SCHEME://$MIRROR_HOST$MIRROR_DIR"
  echo "  Boot mode    : $BOOT_MODE"
  echo "  Target disk  : $DISK   (ALL DATA WILL BE ERASED)"
  if [ "$NET_MODE" = static ]; then
    echo "  Network      : static $IP/$PREFIX gw $GATEWAY dns $DNS ($IFACE)"
  else
    echo "  Network      : DHCP"
  fi
  echo "  Hostname     : $HOST_NAME"
  echo "  SSH          : port $SSH_PORT, root login with password"
  if [ "$PASSWORD_GENERATED" = 1 ]; then
    echo "  Root password: $PASSWORD   (generated - save it now!)"
  else
    echo "  Root password: (as given)"
  fi
  echo
}

confirm() {
  [ "$ASSUME_YES" = 1 ] && return 0
  local ans=""
  printf '%sThis will ERASE %s and reinstall the server. Type "yes" to continue: %s' "$C_RED" "$DISK" "$C_OFF"
  if [ -t 0 ]; then
    read -r ans || true
  elif [ -r /dev/tty ]; then
    read -r ans </dev/tty || true
  else
    echo; die "no terminal available for confirmation, re-run with --yes"
  fi
  [ "$ans" = yes ] || die "aborted"
}

# ------------------------------------------------------------------ main ---
main() {
  parse_args "$@"
  resolve_release
  preflight
  ensure_tools
  resolve_mirror
  detect_disk
  detect_network
  prepare_password
  show_summary

  if [ "$DRY_RUN" = 1 ]; then
    info "dry run - generated preseed follows, nothing was changed"
    echo "-------- preseed.cfg --------"
    gen_preseed
    echo "-------- reos-late.sh --------"
    gen_late_script
    exit 0
  fi

  confirm
  download_installer
  build_initrd
  install_boot_entry

  info "all set. After the reboot the installer runs by itself (about 5-15 minutes)."
  info "Then connect with:  ssh -p $SSH_PORT root@${IP:-<server-ip>}"
  if [ "$PASSWORD_GENERATED" = 1 ]; then
    info "root password: $PASSWORD"
  fi

  if [ "$NO_REBOOT" = 1 ]; then
    info "--no-reboot given: reboot manually when ready"
    exit 0
  fi
  info "rebooting in 5 seconds (Ctrl+C to cancel)..."
  sleep 5
  sync
  reboot || echo b > /proc/sysrq-trigger
}

main "$@"
