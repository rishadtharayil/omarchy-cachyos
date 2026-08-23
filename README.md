
do not run. this is not ready


# Omarchy on CachyOS Installer

An automated deployment engine designed to prepare an existing **CachyOS** or compatible Arch-family desktop for **Omarchy** (DHH's opinionated Hyprland workstation), with hardware profiles, package handling, and managed configuration backups.

This is an existing-system desktop deployment tool. It does not partition disks, install an operating system or kernel, or replace the official Omarchy ISO workflow. It requires an x86_64 Arch-family system with a working `pacman` installation.

---

## Features

- **Pre-Flight Checks**: Verifies user privileges, microarchitecture level (`x86-64-v3`/`v4`), network connectivity, pacman database locks, and keyring synchronization.
- **Hardware & GPU Detection Matrix**:
  - **NVIDIA**: Turing+ open-kernel modules (`nvidia-open-cachyos`) vs legacy DKMS, `/etc/modprobe.d/nvidia.conf` power management, and Hyprland Wayland environment variables.
  - **AMD Radeon**: Mesa RADV Vulkan stack and VA-API hardware decoding.
  - **Intel Arc / iGPU**: Iris/ANV drivers, `intel-media-driver` (VA-API).
  - **Hybrid Laptops**: `switcheroo-control`, `supergfxctl`, and `prime-run` offloading.
  - **Virtual Machines**: QEMU/KVM, VMware, and VirtualBox guest tools with software cursor compatibility.
- **Conflict Resolution**:
  - Automatically handles `tealdeer` vs `tldr`.
  - Configures `paru` (CachyOS default) with transparent `yay` wrapper for upstream Omarchy scripts.
  - Preserves CachyOS repository priority in `/etc/pacman.conf`.
- **Backup & Rollback Protection**:
  - Creates timestamped managed-configuration backups at `~/.config/omarchy_backup_<TIMESTAMP>`.
  - Generates a restore script for those managed user configurations at `~/.local/share/omarchy/rollback.sh` (aliased as `omarchy-rollback`).
- **Shell & Display Manager Integration**:
  - Integrates Omarchy PATH and starship into the selected Fish (`~/.config/fish/config.fish`), Bash (`~/.bashrc`), or Zsh (`~/.zshrc`) profile.
  - Configures SDDM or greetd when selected, plus `/usr/share/wayland-sessions/hyprland.desktop`.

---

## Usage

```bash
# Make executable (if needed)
chmod +x install-omarchy-cachyos.sh

# Interactive installation:
./install-omarchy-cachyos.sh

# Unattended / non-interactive installation:
./install-omarchy-cachyos.sh --unattended

# Dry-run validation (simulates checks and package installs without writing changes):
./install-omarchy-cachyos.sh --dry-run
```

### CLI Options

| Flag | Description |
|---|---|
| `-h, --help` | Show help menu and exit |
| `-v, --version` | Display version information |
| `-y, --yes, --unattended` | Run non-interactively with auto-detected defaults |
| `--dry-run` | Simulate installation without modifying system files or log files |
| `--channel <stable\|rc\|edge\|dev\|tag>` | Select Omarchy release channel (default: `stable`) |
| `--gpu <auto\|nvidia\|amd\|intel\|hybrid\|vm>` | Force specific GPU profile |
| `--shell <auto\|fish\|bash\|zsh\|preserve>` | Force shell configuration target |
| `--dm <sddm\|greetd\|none\|auto>` | Configure Display Manager |
| `--aur <auto\|paru\|yay>` | Set preferred AUR helper |
| `--skip-backup` | Skip configuration backup |

---

## Keyboard Shortcuts (Hyprland Quick-Start)

- **Application Launcher**: `Super + Space` (Walker / Launcher)
- **Terminal**: `Super + Return` (Kitty)
- **Omarchy Menu**: `Super + Alt + Space` (Settings & Themes)
- **Notification Center**: `Super + N` (SwayNC)
- **Close Window**: `Super + Q` / `Super + W`
- **Lock / Exit**: `Super + L` / `Super + M`
- **Screenshot Region**: `Super + Shift + S`
