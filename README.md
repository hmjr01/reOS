# reOS

Reinstall a VPS with a clean **Debian** or **Ubuntu** straight over the network — no ISO upload, no rescue mode. One script, root password login.

```bash
curl -O https://raw.githubusercontent.com/hmjr01/reOS/main/reinstall.sh && bash reinstall.sh Debian 12
```

> ⚠️ **This erases the entire system disk.** Take a snapshot/backup first, and try it on a throwaway VPS before using it on anything that matters. Keep your provider's VNC/web console handy in case something goes wrong.

## Supported systems

| System | Versions                                   |
|--------|--------------------------------------------|
| Debian | 10 (buster), 11 (bullseye), 12 (bookworm), 13 (trixie) |
| Ubuntu | 20.04 (focal), 22.04 (jammy), 24.04 (noble) |

Architectures: `amd64` (arm64 is experimental). Boot: BIOS and UEFI, with GRUB 2 on the running system.
Debian 10 is end-of-life and is installed from `archive.debian.org`.

## Usage

```
bash reinstall.sh <Debian|Ubuntu> <version> [options]
```

| Option | Description |
|--------|-------------|
| `-p, --password PASS` | Root password. If omitted, a random one is generated and printed. Can also be set with `REOS_PASSWORD`. |
| `--ssh-port N` | SSH port of the new system (default `22`). |
| `--hostname NAME` | Hostname (default `reos`). |
| `--mirror URL` | Custom package mirror, e.g. `http://mirror.example.com/debian`. |
| `--disk DEV` | Target disk, e.g. `/dev/vda`. Default: the disk that holds `/`. |
| `--dhcp` | Use DHCP instead of copying the current static network settings. |
| `-y, --yes` | Skip the confirmation prompt. |
| `--no-reboot` | Prepare everything but don't reboot. |
| `--dry-run` | Print the plan and generated preseed, change nothing (works without root). |

Examples:

```bash
bash reinstall.sh Debian 10
bash reinstall.sh Ubuntu 22.04 -p 'MyStr0ngPass' --ssh-port 2222
REOS_PASSWORD='MyStr0ngPass' bash reinstall.sh Debian 12 -y   # keeps the password out of `ps` and shell history
bash reinstall.sh Ubuntu 24.04 --dry-run
```

## How it works

1. Detects CPU architecture, boot mode, system disk and the current IPv4 settings (IP, gateway, DNS).
2. Downloads the official **debian-installer** netboot kernel + initrd from the Debian/Ubuntu mirror and verifies them against the mirror's `SHA256SUMS`.
3. Generates a **preseed** file (locale, network, mirror, partitioning, root password hash, SSH) and appends it to the initrd together with a small post-install hook.
4. Backs up `grub.cfg` (`grub.cfg.reos-bak`) and replaces it with a single entry that boots the installer.
5. Reboots. The installer runs unattended, partitions the disk, installs the system and reboots into it.
6. The post-install hook enables `PermitRootLogin yes` and `PasswordAuthentication yes` and sets the SSH port.

The root password is stored only as a SHA-512 crypt hash inside the temporary initrd (`/boot/reos/initrd.gz`, mode 600), which is gone once the disk is rewritten.

## Requirements

- Linux VPS with full virtualization (KVM, Xen, VMware, Hyper-V…). **Containers (OpenVZ, LXC) are not supported.**
- Root access and GRUB 2 (`/boot/grub/grub.cfg` or `/boot/grub2/grub.cfg`).
- At least 512 MB RAM (the installer runs from memory).
- Outbound HTTPS/HTTP to the mirror.

## Troubleshooting

- **Server doesn't come back:** open the provider's VNC/serial console and watch the installer. The kernel is started with `console=tty0 console=ttyS0,115200n8`.
- **Network not coming up:** re-run with `--dhcp`, or the reverse if your provider doesn't offer DHCP.
- **Can't log in as root:** wait for the install to finish (5–15 min), check the SSH port, and confirm the password printed by the script.
- **Wrong disk:** pass `--disk /dev/vda` (or whichever disk is correct).

## Security notes

- Root login with a password on a public IP gets brute-forced within minutes. Use a long random password, change the SSH port, and consider installing `fail2ban` and switching to key-only auth once you've logged in.
- Prefer `REOS_PASSWORD=...` over `-p` so the password doesn't land in `ps` output or shell history.

## Project layout

```
reOS/
├── reinstall.sh              # the installer (single file, bash)
├── README.md
├── LICENSE
└── .github/workflows/lint.yml  # bash -n, shellcheck, dry-run matrix
```

## Development

```bash
shellcheck reinstall.sh
bash reinstall.sh Debian 12 --dry-run -p testpass123   # prints generated preseed
```

Ideas for later: SSH key injection, IPv6 static config, custom partition layouts, other distributions.

## License

MIT — see [LICENSE](LICENSE).
