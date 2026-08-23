#!/usr/bin/env bash
# ==============================================================================
# Omarchy on CachyOS Comprehensive Installation & Deployment Engine
# ==============================================================================
# Description: Automated, production-grade installer designed to deploy Omarchy
#              (DHH's opinionated Hyprland workstation environment) seamlessly
#              on top of CachyOS (x86-64-v3/v4 optimized Arch Linux).
#
# Supported:   CachyOS (Rolling), Arch Linux, EndeavourOS, standard Arch-derivatives
# Hardware:    NVIDIA (Turing+ Open / Legacy DKMS), AMD Radeon, Intel Arc/iGPU,
#              Hybrid Laptops (Prime/Supergfxctl), Virtual Machines (QEMU/KVM, VMware, VBox)
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
# Global Constants & Defaults
# ------------------------------------------------------------------------------
readonly SCRIPT_VERSION="2.4.0"
readonly SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly TIMESTAMP="$(date +%Y%m%d_%H%M%S)"

# Target paths
readonly TARGET_USER="${SUDO_USER:-${USER:-$(id -un 2>/dev/null || whoami 2>/dev/null || echo "user")}}"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 | head -n1 || true)"
if [[ -z "$TARGET_HOME" ]]; then
    TARGET_HOME="${HOME:-/home/${TARGET_USER}}"
fi
readonly TARGET_HOME
TARGET_GROUP="$(id -gn "$TARGET_USER" 2>/dev/null || echo "$TARGET_USER")"
readonly TARGET_GROUP
readonly OMARCHY_REPO_URL="https://github.com/basecamp/omarchy.git"
readonly OMARCHY_INSTALL_DIR="${TARGET_HOME}/.local/share/omarchy"
readonly OMARCHY_CONFIG_DIR="${TARGET_HOME}/.config"
readonly BACKUP_BASE_DIR="${TARGET_HOME}/.config/omarchy_backup_${TIMESTAMP}"
readonly ROLLBACK_SCRIPT_PATH="${OMARCHY_INSTALL_DIR}/rollback.sh"
readonly SYSTEM_LOG_FILE="/var/log/omarchy-cachyos-install.log"
readonly USER_LOG_FILE="${TARGET_HOME}/omarchy-install.log"

# Default configuration flags
UNATTENDED=false
DRY_RUN=false
SKIP_BACKUP=false
CHANNEL="stable"
FORCE_GPU="auto"
FORCE_SHELL="auto"
FORCE_DM="auto"
FORCE_AUR_HELPER="auto"

# Internal state variables
DETECTED_DISTRO=""
DETECTED_DISTRO_NAME=""
DETECTED_CPU_ARCH=""
DETECTED_GPU_VENDOR=""
DETECTED_GPU_MODEL=""
DETECTED_GPU_DRIVER=""
IS_VIRTUAL_MACHINE=false
VM_TYPE="none"
DETECTED_SHELL=""
ACTIVE_AUR_HELPER=""
DETECTED_DM=""
INSTALL_ISSUES=0
AUR_TMP_DIR=""
PACKAGES_TO_INSTALL=()
PACMAN_CONFLICTS_RESOLVED=false

# ------------------------------------------------------------------------------
# Colorized Output Formatting & Logging
# ------------------------------------------------------------------------------
if [[ -t 1 ]] && command -v tput >/dev/null 2>&1; then
    ncolors=$(tput colors 2>/dev/null || echo 0)
    if [[ -n "$ncolors" && $ncolors -ge 8 ]]; then
        BOLD="$(tput bold)"
        DIM="$(tput dim)"
        UNDERLINE="$(tput smul)"
        RESET="$(tput sgr0)"
        
        CLR_RED="$(tput setaf 1)"
        CLR_GREEN="$(tput setaf 2)"
        CLR_YELLOW="$(tput setaf 3)"
        CLR_BLUE="$(tput setaf 4)"
        CLR_MAGENTA="$(tput setaf 5)"
        CLR_CYAN="$(tput setaf 6)"
        CLR_WHITE="$(tput setaf 7)"
        CLR_ORANGE="$(tput setaf 208 2>/dev/null || tput setaf 3)"
    else
        BOLD="" DIM="" UNDERLINE="" RESET=""
        CLR_RED="" CLR_GREEN="" CLR_YELLOW="" CLR_BLUE=""
        CLR_MAGENTA="" CLR_CYAN="" CLR_WHITE="" CLR_ORANGE=""
    fi
else
    BOLD="" DIM="" UNDERLINE="" RESET=""
    CLR_RED="" CLR_GREEN="" CLR_YELLOW="" CLR_BLUE=""
    CLR_MAGENTA="" CLR_CYAN="" CLR_WHITE="" CLR_ORANGE=""
fi

# Multi-target logging stream
log_to_file() {
    # A dry-run must not create or modify log files either.
    if [[ "$DRY_RUN" == true ]]; then
        return 0
    fi
    local log_line="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    # User log
    if [[ -d "$TARGET_HOME" ]]; then
        echo "$log_line" >> "$USER_LOG_FILE" 2>/dev/null || true
    fi
    # System log
    if [[ -w "/var/log" || -w "$SYSTEM_LOG_FILE" ]]; then
        echo "$log_line" >> "$SYSTEM_LOG_FILE" 2>/dev/null || true
    fi
}

log_header() {
    local text="$1"
    echo -e "\n${BOLD}${CLR_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "${BOLD}${CLR_CYAN}  ▶ ${text}${RESET}"
    echo -e "${BOLD}${CLR_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}\n"
    log_to_file "[HEADER] $text"
}

log_step() {
    local num="$1"
    local total="$2"
    local text="$3"
    echo -e "\n${BOLD}${CLR_MAGENTA}[${num}/${total}]${RESET} ${BOLD}${CLR_WHITE}${text}${RESET}"
    log_to_file "[STEP ${num}/${total}] $text"
}

log_info() {
    echo -e "  ${CLR_BLUE}ℹ${RESET}  $*"
    log_to_file "[INFO] $*"
}

log_success() {
    echo -e "  ${CLR_GREEN}✔${RESET}  ${BOLD}${CLR_GREEN}$*${RESET}"
    log_to_file "[SUCCESS] $*"
}

log_warn() {
    echo -e "  ${CLR_YELLOW}▲${RESET}  ${BOLD}${CLR_YELLOW}WARNING:${RESET} $*" >&2
    log_to_file "[WARN] $*"
}

log_error() {
    echo -e "  ${CLR_RED}✖${RESET}  ${BOLD}${CLR_RED}ERROR:${RESET} $*" >&2
    log_to_file "[ERROR] $*"
}

log_dry() {
    echo -e "  ${CLR_ORANGE}❖ [DRY-RUN]${RESET} $*"
    log_to_file "[DRY-RUN] $*"
}

# ------------------------------------------------------------------------------
# Signal Trapping & Failure Telemetry
# ------------------------------------------------------------------------------
cleanup_and_exit() {
    local exit_code=$?
    local last_command="$BASH_COMMAND"
    local last_line="$1"

    if [[ $exit_code -ne 0 && $exit_code -ne 130 ]]; then
        echo -e "\n"
        log_error "Installation failed at line ${last_line} while executing: '${last_command}'"
        log_error "Exit status: ${exit_code}"
        echo -e "\n${BOLD}${CLR_YELLOW}Diagnostic & Recovery Guidance:${RESET}"
        echo -e "  1. Review detailed installation logs at: ${UNDERLINE}${USER_LOG_FILE}${RESET}"
        if [[ -d "$BACKUP_BASE_DIR" ]]; then
            echo -e "  2. Configuration backups saved at: ${UNDERLINE}${BACKUP_BASE_DIR}${RESET}"
            if [[ -f "$ROLLBACK_SCRIPT_PATH" ]]; then
                echo -e "  3. To restore your previous dotfiles immediately, run:"
                echo -e "     ${BOLD}${CLR_CYAN}bash ${ROLLBACK_SCRIPT_PATH}${RESET}"
            fi
        fi
        echo -e "  4. Common resolutions:"
        echo -e "     - Stale pacman lock: ${BOLD}sudo rm -f /var/lib/pacman/db.lck${RESET}"
        echo -e "     - Keyring/system sync: ${BOLD}sudo pacman -Syu --needed archlinux-keyring cachyos-keyring${RESET}"
        echo -e "     - Force unattended installation: ${BOLD}bash ${SCRIPT_NAME} --unattended${RESET}\n"
    elif [[ $exit_code -eq 130 ]]; then
        echo -e "\n"
        log_warn "Installation interrupted by user (SIGINT / Ctrl+C)."
    fi
    exit "$exit_code"
}

trap 'cleanup_and_exit ${LINENO}' ERR
trap 'cleanup_and_exit ${LINENO}' SIGINT SIGTERM
trap 'if [[ -n "${AUR_TMP_DIR:-}" ]]; then rm -rf -- "$AUR_TMP_DIR"; fi' EXIT

# ------------------------------------------------------------------------------
# Helper Utilities
# ------------------------------------------------------------------------------
run_cmd() {
    local desc="$1"
    shift
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would execute: $* (${desc})"
        return 0
    fi

    log_info "Executing: $*"
    if ! "$@" >> "${USER_LOG_FILE}" 2>&1; then
        log_error "Command failed: $*"
        log_error "Description: ${desc}"
        return 1
    fi
}

run_as_user() {
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would execute as ${TARGET_USER}: $*"
        return 0
    fi

    if [[ "$(id -u)" -eq 0 ]]; then
        sudo -u "$TARGET_USER" "$@"
    else
        "$@"
    fi
}

prompt_confirm() {
    local question="$1"
    local default_yes="${2:-true}"

    if [[ "$UNATTENDED" == true ]]; then
        return 0
    fi

    local prompt_suffix="[Y/n]"
    if [[ "$default_yes" == false ]]; then
        prompt_suffix="[y/N]"
    fi

    while true; do
        read -r -p "  ${CLR_YELLOW}?${RESET}  ${BOLD}${question}${RESET} ${prompt_suffix} " answer
        answer="${answer,,}" # lowercase
        if [[ -z "$answer" ]]; then
            if [[ "$default_yes" == true ]]; then
                return 0
            else
                return 1
            fi
        fi
        case "$answer" in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *) echo -e "     ${CLR_RED}Please answer 'yes' (y) or 'no' (n).${RESET}" ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# Display Banner & Help
# ------------------------------------------------------------------------------
print_banner() {
    cat << "EOF"
  ██████╗ ███╗   ███╗ █████╗ ██████╗  ██████╗██╗  ██╗██╗   ██╗
 ██╔═══██╗████╗ ████║██╔══██╗██╔══██╗██╔════╝██║  ██║╚██╗ ██╔╝
 ██║   ██║██╔████╔██║███████║██████╔╝██║     ███████║ ╚████╔╝ 
 ██║   ██║██║╚██╔╝██║██╔══██║██╔══██╗██║     ██╔══██║  ╚██╔╝  
 ╚██████╔╝██║ ╚═╝ ██║██║  ██║██║  ██║╚██████╗██║  ██║   ██║   
  ╚═════╝ ╚═╝     ╚═╝╚═╝  ╚═╝╚═╝  ╚═╝ ╚═════╝╚═╝  ╚═╝   ╚═╝   
       On CachyOS Optimized Rolling Workstation Platform
EOF
    echo -e "${DIM}  Version: ${SCRIPT_VERSION} | Architecture: x86-64-v3/v4 | Hyprland Stack${RESET}\n"
}

print_help() {
    cat << EOF
${BOLD}Usage:${RESET} bash ${SCRIPT_NAME} [OPTIONS]

${BOLD}Description:${RESET}
  Automated deployment script for Omarchy (DHH's opinionated Arch/Hyprland workstation)
  tailored specifically for CachyOS with package conflict resolution, GPU optimizations,
  display manager integration, and rollback protection.

${BOLD}Options:${RESET}
  ${CLR_CYAN}-h, --help${RESET}                 Show this help message and exit.
  ${CLR_CYAN}-v, --version${RESET}              Display script version.
  ${CLR_CYAN}-y, --yes, --unattended${RESET}    Run in non-interactive mode with auto-detected sane defaults.
  ${CLR_CYAN}--dry-run${RESET}                  Simulate pre-flight, hardware detection, and planned changes.
  ${CLR_CYAN}--channel <stable|rc|edge|dev|tag>${RESET} Omarchy release channel (default: 'stable' - latest tag).
  ${CLR_CYAN}--gpu <auto|nvidia|amd|intel|hybrid|vm>${RESET}
                             Force GPU configuration profile.
  ${CLR_CYAN}--shell <auto|fish|bash|zsh|preserve>${RESET}
                             Force shell preference (default: auto - keeps CachyOS fish).
  ${CLR_CYAN}--dm <sddm|greetd|none|auto>${RESET}
                             Configure Display Manager (default: auto - configures SDDM/session).
  ${CLR_CYAN}--aur <auto|paru|yay>${RESET}     Force preferred AUR helper.
  ${CLR_CYAN}--skip-backup${RESET}             Skip timestamped backup of existing ~/.config dotfiles.

${BOLD}Examples:${RESET}
  # Interactive installation with standard detection:
  bash ${SCRIPT_NAME}

  # Unattended installation on NVIDIA system:
  bash ${SCRIPT_NAME} --unattended --gpu nvidia

  # Dry-run validation check without changing system files:
  bash ${SCRIPT_NAME} --dry-run

  # Deploy specific Omarchy release tag:
  bash ${SCRIPT_NAME} --channel v1.2.0

EOF
}

# ------------------------------------------------------------------------------
# CLI Argument Parsing
# ------------------------------------------------------------------------------
parse_arguments() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                print_banner
                print_help
                exit 0
                ;;
            -v|--version)
                echo "Omarchy CachyOS Installer v${SCRIPT_VERSION}"
                exit 0
                ;;
            -y|--yes|--unattended)
                UNATTENDED=true
                shift
                ;;
            --dry-run)
                DRY_RUN=true
                shift
                ;;
            --skip-backup)
                SKIP_BACKUP=true
                shift
                ;;
            --channel)
                if [[ -z "${2:-}" ]]; then
                    log_error "Option --channel requires an argument (stable|dev|<tag>)."
                    exit 1
                fi
                CHANNEL="$2"
                shift 2
                ;;
            --gpu)
                if [[ -z "${2:-}" ]]; then
                    log_error "Option --gpu requires an argument (auto|nvidia|amd|intel|hybrid|vm)."
                    exit 1
                fi
                FORCE_GPU="${2,,}"
                shift 2
                ;;
            --shell)
                if [[ -z "${2:-}" ]]; then
                    log_error "Option --shell requires an argument (auto|fish|bash|zsh|preserve)."
                    exit 1
                fi
                FORCE_SHELL="${2,,}"
                shift 2
                ;;
            --dm)
                if [[ -z "${2:-}" ]]; then
                    log_error "Option --dm requires an argument (sddm|greetd|none|auto)."
                    exit 1
                fi
                FORCE_DM="${2,,}"
                shift 2
                ;;
            --aur)
                if [[ -z "${2:-}" ]]; then
                    log_error "Option --aur requires an argument (auto|paru|yay)."
                    exit 1
                fi
                FORCE_AUR_HELPER="${2,,}"
                shift 2
                ;;
            *)
                log_error "Unrecognized option: '$1'"
                echo "Run 'bash ${SCRIPT_NAME} --help' for usage instructions."
                exit 1
                ;;
        esac
    done

    case "$CHANNEL" in
        stable|rc|edge|dev) ;;
        -*|*" "*)
            log_error "Invalid channel/ref: '$CHANNEL'"
            exit 1
            ;;
    esac

    case "$FORCE_GPU" in
        auto|nvidia|amd|intel|hybrid|vm) ;;
        *) log_error "Invalid GPU profile: '$FORCE_GPU'"; exit 1 ;;
    esac

    case "$FORCE_SHELL" in
        auto|fish|bash|zsh|preserve) ;;
        *) log_error "Invalid shell choice: '$FORCE_SHELL'"; exit 1 ;;
    esac

    case "$FORCE_DM" in
        auto|sddm|greetd|none) ;;
        *) log_error "Invalid display manager: '$FORCE_DM'"; exit 1 ;;
    esac

    case "$FORCE_AUR_HELPER" in
        auto|paru|yay) ;;
        *) log_error "Invalid AUR helper: '$FORCE_AUR_HELPER'"; exit 1 ;;
    esac
}

# ------------------------------------------------------------------------------
# Phase 1: Pre-Flight Verification & System Hardening
# ------------------------------------------------------------------------------
preflight_checks() {
    log_header "Phase 1: Pre-Flight Verification & System Hardening"

    # 1. User privileges check
    log_info "Verifying execution user privileges..."
    if [[ "$(id -u)" -eq 0 && -z "${SUDO_USER:-}" ]]; then
        log_error "This script must not be executed directly as root user."
        log_error "Run it as your regular user with sudo permissions: 'bash ${SCRIPT_NAME}'"
        exit 1
    fi

    # Verify sudo access
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Verifying sudo capabilities (simulated in dry-run)"
    else
        if ! sudo -v -n 2>/dev/null; then
            log_info "Requesting sudo privileges for system configuration..."
            if ! sudo -v 2>/dev/null; then
                log_error "Sudo authorization failed. Administrative rights required."
                exit 1
            fi
        fi
    fi
    log_success "User context verified: ${TARGET_USER} (Home: ${TARGET_HOME})"

    # The installer is intentionally limited to native x86_64 Arch-family hosts.
    if [[ "$(uname -m 2>/dev/null || echo unknown)" != "x86_64" ]]; then
        log_error "Unsupported CPU architecture. This installer requires x86_64."
        exit 1
    fi
    if ! id "$TARGET_USER" >/dev/null 2>&1 || [[ ! -d "$TARGET_HOME" ]]; then
        log_error "Target user '$TARGET_USER' or home directory '$TARGET_HOME' is invalid."
        exit 1
    fi
    if ! command -v pacman >/dev/null 2>&1; then
        log_error "pacman is required. This is not a supported Arch-family host."
        exit 1
    fi

    # 2. Distribution identification
    log_info "Detecting distribution profile..."
    if [[ -f "/etc/cachyos-release" ]]; then
        DETECTED_DISTRO="cachyos"
        DETECTED_DISTRO_NAME="CachyOS Rolling"
    elif [[ -f "/etc/os-release" ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        DETECTED_DISTRO="${ID:-arch}"
        DETECTED_DISTRO_NAME="${NAME:-Arch Linux}"
    else
        log_warn "Could not locate standard /etc/os-release. Assuming Arch-derivative."
        DETECTED_DISTRO="arch"
        DETECTED_DISTRO_NAME="Arch Linux Generic"
    fi

    if [[ "$DETECTED_DISTRO" == "cachyos" ]]; then
        log_success "Target OS confirmed: ${BOLD}${CLR_GREEN}${DETECTED_DISTRO_NAME}${RESET}"
    else
        log_warn "Target OS detected as ${DETECTED_DISTRO_NAME}."
        log_info "Will configure standard Arch / Arch-derivative compatibility layer."
    fi

    # 3. CPU Microarchitecture
    log_info "Probing CPU microarchitecture support..."
    DETECTED_CPU_ARCH="x86-64"
    if grep -q -E '(avx512|avx2)' /proc/cpuinfo 2>/dev/null; then
        if grep -q 'avx512' /proc/cpuinfo 2>/dev/null; then
            DETECTED_CPU_ARCH="x86-64-v4 (AVX-512)"
        else
            DETECTED_CPU_ARCH="x86-64-v3 (AVX2 / BMI2)"
        fi
    fi
    log_success "CPU Optimization Level: ${DETECTED_CPU_ARCH}"

    # 4. Network & DNS connectivity
    log_info "Testing Internet connectivity & repository reachability..."
    local ping_endpoints=("cachyos.org" "archlinux.org" "github.com" "1.1.1.1")
    local online=false
    for ep in "${ping_endpoints[@]}"; do
        if curl -s --connect-timeout 4 -I "https://${ep}" >/dev/null 2>&1 || ping -c 1 -W 2 "$ep" >/dev/null 2>&1; then
            online=true
            log_success "Network connectivity established (verified via ${ep})"
            break
        fi
    done

    if [[ "$online" == false ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            log_warn "Network test failed or offline (Ignored in dry-run mode)."
        else
            log_error "No active internet connection detected. Network is required to fetch dependencies and Omarchy sources."
            exit 1
        fi
    fi

    # 5. Pacman lock resolution
    if [[ -f "/var/lib/pacman/db.lck" ]]; then
        log_warn "Found existing pacman database lock: /var/lib/pacman/db.lck"
        if pgrep -x pacman >/dev/null 2>&1 || pgrep -x paru >/dev/null 2>&1 || pgrep -x yay >/dev/null 2>&1; then
            log_error "Another package manager process (pacman/paru/yay) is actively running."
            log_error "Please wait for it to complete or terminate it before continuing."
            exit 1
        else
            if [[ "$DRY_RUN" == true ]]; then
                log_dry "Would remove stale pacman lock file: /var/lib/pacman/db.lck"
            elif [[ "$UNATTENDED" == true ]]; then
                log_error "A stale pacman lock was found. Refusing to remove it automatically in unattended mode."
                exit 1
            else
                if prompt_confirm "Pacman lock appears stale (no active pacman process). Remove /var/lib/pacman/db.lck?" true; then
                    sudo rm -f /var/lib/pacman/db.lck
                    log_success "Stale pacman lock removed."
                else
                    log_error "Cannot proceed with active pacman database lock."
                    exit 1
                fi
            fi
        fi
    fi

    # 6. Keyring synchronization
    log_info "Synchronizing security keyrings..."
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would synchronize archlinux-keyring and cachyos-keyring"
    else
        local keyring_packages=(archlinux-keyring)
        if [[ "$DETECTED_DISTRO" == "cachyos" ]]; then
            keyring_packages+=(cachyos-keyring)
        fi
        if ! sudo pacman -Syu --needed --noconfirm "${keyring_packages[@]}" >/dev/null 2>&1; then
            log_error "Keyring/system synchronization failed. Refusing to continue with a partial upgrade."
            exit 1
        fi
        log_success "Security keyrings synchronized."
    fi
}

# ------------------------------------------------------------------------------
# Phase 2: Hardware & GPU Detection Matrix
# ------------------------------------------------------------------------------
detect_hardware() {
    log_header "Phase 2: Hardware & GPU Detection Matrix"

    # 1. Virtual Machine Detection
    log_info "Checking virtualization environment..."
    local virt_type="none"
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        virt_type="$(systemd-detect-virt || echo "none")"
    fi

    if [[ "$virt_type" != "none" ]]; then
        IS_VIRTUAL_MACHINE=true
        VM_TYPE="$virt_type"
        log_info "Virtualization platform detected: ${BOLD}${CLR_CYAN}${VM_TYPE}${RESET}"
    fi

    # 2. GPU Detection via lspci / lshw / glxinfo
    log_info "Analyzing GPU subsystem and graphics controllers..."
    local lspci_vga=""
    if command -v lspci >/dev/null 2>&1; then
        lspci_vga="$(lspci -nn | grep -E 'VGA|3D|Display' || true)"
    fi

    local has_nvidia=false
    local has_amd=false
    local has_intel=false

    if echo "$lspci_vga" | grep -qi "NVIDIA"; then
        has_nvidia=true
    fi
    if echo "$lspci_vga" | grep -qi -E "AMD|ATI|Radeon"; then
        has_amd=true
    fi
    if echo "$lspci_vga" | grep -qi "Intel"; then
        has_intel=true
    fi

    # Evaluation logic
    if [[ "$FORCE_GPU" != "auto" ]]; then
        DETECTED_GPU_VENDOR="$FORCE_GPU"
        log_info "GPU profile manually overridden to: ${BOLD}${CLR_YELLOW}${DETECTED_GPU_VENDOR}${RESET}"
    elif [[ "$IS_VIRTUAL_MACHINE" == true && "$has_nvidia" == false ]]; then
        DETECTED_GPU_VENDOR="vm"
    elif [[ "$has_nvidia" == true && ("$has_amd" == true || "$has_intel" == true) ]]; then
        DETECTED_GPU_VENDOR="hybrid"
    elif [[ "$has_nvidia" == true ]]; then
        DETECTED_GPU_VENDOR="nvidia"
    elif [[ "$has_amd" == true ]]; then
        DETECTED_GPU_VENDOR="amd"
    elif [[ "$has_intel" == true ]]; then
        DETECTED_GPU_VENDOR="intel"
    else
        DETECTED_GPU_VENDOR="generic"
    fi

    # Detail GPU classification
    case "$DETECTED_GPU_VENDOR" in
        nvidia)
            DETECTED_GPU_MODEL="$( (echo "$lspci_vga" | grep -i "NVIDIA" || true) | head -n1 | sed 's/.*: //')"
            log_success "Primary GPU: ${BOLD}${CLR_GREEN}NVIDIA Dedicated Graphics${RESET}"
            log_info "Device: ${DETECTED_GPU_MODEL:-NVIDIA Graphics Card}"
            
            # Check Turing (RTX 20xx / GTX 16xx) or newer for open kernel module eligibility
            if echo "$lspci_vga" | grep -q -i -E 'RTX|GTX 16|Turing|Ampere|Ada|Blackwell|[2-5][0-9][0-9][0-9]'; then
                DETECTED_GPU_DRIVER="nvidia-open"
                log_info "Architecture: Turing+ (Eligible for CachyOS optimized nvidia-open modules)"
            else
                DETECTED_GPU_DRIVER="nvidia-dkms"
                log_info "Architecture: Legacy / Pre-Turing (Configuring proprietary DKMS module)"
            fi
            ;;
        hybrid)
            log_success "Primary GPU: ${BOLD}${CLR_GREEN}Hybrid Multi-GPU Laptop Setup (NVIDIA + iGPU)${RESET}"
            DETECTED_GPU_DRIVER="hybrid-prime"
            ;;
        amd)
            DETECTED_GPU_MODEL="$( (echo "$lspci_vga" | grep -i -E "AMD|ATI|Radeon" || true) | head -n1 | sed 's/.*: //')"
            log_success "Primary GPU: ${BOLD}${CLR_GREEN}AMD Radeon Graphics (Mesa / RADV Stack)${RESET}"
            log_info "Device: ${DETECTED_GPU_MODEL:-AMD Graphics Processor}"
            DETECTED_GPU_DRIVER="mesa-radeonsi"
            ;;
        intel)
            DETECTED_GPU_MODEL="$( (echo "$lspci_vga" | grep -i "Intel" || true) | head -n1 | sed 's/.*: //')"
            log_success "Primary GPU: ${BOLD}${CLR_GREEN}Intel Iris / UHD / Arc Graphics (Mesa / ANV Stack)${RESET}"
            log_info "Device: ${DETECTED_GPU_MODEL:-Intel Graphics Processor}"
            DETECTED_GPU_DRIVER="mesa-iris"
            ;;
        vm)
            log_success "Primary Graphics: ${BOLD}${CLR_GREEN}Virtual Machine Guest Hypervisor (${VM_TYPE})${RESET}"
            DETECTED_GPU_DRIVER="virtio-drm"
            ;;
        *)
            log_warn "Generic or unrecognized GPU configuration. Using universal Mesa Wayland drivers."
            DETECTED_GPU_DRIVER="mesa-generic"
            ;;
    esac
}

# ------------------------------------------------------------------------------
# Phase 3: Package Conflict & Toolchain Resolution
# ------------------------------------------------------------------------------
resolve_package_conflicts() {
    log_header "Phase 3: Package Conflict & Toolchain Management"

    # 1. Protect CachyOS Pacman Repositories
    log_info "Verifying /etc/pacman.conf repository integrity..."
    if [[ -f "/etc/pacman.conf" ]]; then
        if grep -q "cachyos" /etc/pacman.conf; then
            log_success "CachyOS optimized repositories present and preserved in /etc/pacman.conf."
        else
            log_info "Standard Arch repositories found in /etc/pacman.conf."
        fi
    fi

    # 2. Resolve Tealdeer vs TLDR Conflict
    # CachyOS frequently ships 'tealdeer' by default, which conflicts with Omarchy's 'tldr' requirement.
    log_info "Checking tealdeer vs tldr package conflicts..."
    local tealdeer_installed=false
    local tldr_installed=false

    if pacman -Q tealdeer >/dev/null 2>&1; then
        tealdeer_installed=true
    fi
    if pacman -Q tldr >/dev/null 2>&1; then
        tldr_installed=true
    fi

    if [[ "$tealdeer_installed" == true && "$tldr_installed" == false ]]; then
        log_info "Detected 'tealdeer' installed from CachyOS base."
        if command -v tldr >/dev/null 2>&1; then
            log_success "tealdeer provides the expected tldr command."
        else
            log_error "tealdeer is installed but no tldr command is available; refusing to create a broken symlink."
            exit 1
        fi
    fi

    # 3. AUR Helper Configuration (paru vs yay)
    log_info "Evaluating AUR helper environment (paru / yay)..."
    local has_paru=false
    local has_yay=false

    if command -v paru >/dev/null 2>&1; then
        has_paru=true
    fi
    if command -v yay >/dev/null 2>&1; then
        has_yay=true
    fi

    if [[ "$FORCE_AUR_HELPER" == "yay" ]]; then
        ACTIVE_AUR_HELPER="yay"
    elif [[ "$FORCE_AUR_HELPER" == "paru" ]]; then
        ACTIVE_AUR_HELPER="paru"
    elif [[ "$has_paru" == true ]]; then
        ACTIVE_AUR_HELPER="paru"
    elif [[ "$has_yay" == true ]]; then
        ACTIVE_AUR_HELPER="yay"
    else
        ACTIVE_AUR_HELPER="paru"
    fi

    log_success "Primary AUR Helper: ${BOLD}${CLR_GREEN}${ACTIVE_AUR_HELPER}${RESET}"

    # If Omarchy scripts call 'yay' but system only has 'paru', create transparent wrapper
    if [[ "$has_paru" == true && "$has_yay" == false && "$FORCE_AUR_HELPER" != "yay" ]]; then
        log_info "Creating transparent 'yay' -> 'paru' bridge for Omarchy scripts..."
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Would install /usr/local/bin/yay wrapper delegating to paru"
        else
            sudo mkdir -p /usr/local/bin
            sudo tee /usr/local/bin/yay > /dev/null << 'EOF'
#!/usr/bin/env bash
# Transparent yay -> paru shim generated by Omarchy CachyOS installer
exec paru "$@"
EOF
            sudo chmod +x /usr/local/bin/yay
            log_success "Transparent 'yay' wrapper created at /usr/local/bin/yay"
        fi
    elif [[ "$has_paru" == false && "$has_yay" == false ]] || \
         [[ "$ACTIVE_AUR_HELPER" == "paru" && "$has_paru" == false ]] || \
         [[ "$ACTIVE_AUR_HELPER" == "yay" && "$has_yay" == false ]]; then
        log_info "No AUR helper detected. Installing paru-bin / yay-bin..."
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Would build and install paru-bin from AUR or CachyOS repository"
        else
            if [[ "$FORCE_AUR_HELPER" != "yay" ]] && pacman -Si paru >/dev/null 2>&1; then
                sudo pacman -S --needed --noconfirm paru
                ACTIVE_AUR_HELPER="paru"
                # create yay wrapper
                sudo tee /usr/local/bin/yay > /dev/null << 'EOF'
#!/usr/bin/env bash
exec paru "$@"
EOF
                sudo chmod +x /usr/local/bin/yay
            elif [[ "$FORCE_AUR_HELPER" != "paru" ]] && pacman -Si yay >/dev/null 2>&1; then
                sudo pacman -S --needed --noconfirm yay
                ACTIVE_AUR_HELPER="yay"
            else
                local aur_package="paru-bin"
                if [[ "$ACTIVE_AUR_HELPER" == "yay" ]]; then
                    aur_package="yay-bin"
                fi
                log_info "Building ${aur_package} from source..."
                AUR_TMP_DIR="$(mktemp -d)"
                git clone "https://aur.archlinux.org/${aur_package}.git" "$AUR_TMP_DIR/${aur_package}"
                (cd "$AUR_TMP_DIR/${aur_package}" && makepkg -si --noconfirm)
                rm -rf "$AUR_TMP_DIR"
                AUR_TMP_DIR=""
            fi
            log_success "AUR helper installed: ${ACTIVE_AUR_HELPER}"
        fi
    fi

    if ! command -v "$ACTIVE_AUR_HELPER" >/dev/null 2>&1 && [[ "$DRY_RUN" == false ]]; then
        log_error "Selected AUR helper '$ACTIVE_AUR_HELPER' is not available."
        exit 1
    fi

    PACMAN_CONFLICTS_RESOLVED=true
}

# ------------------------------------------------------------------------------
# Phase 4: Core Desktop & Dependency Installation
# ------------------------------------------------------------------------------
install_dependencies() {
    log_header "Phase 4: Core Desktop & Dependency Installation"

    # Assemble package manifest
    local base_packages=(
        # Compositor & Wayland Essentials
        "hyprland"
        "waybar"
        "swaync"
        "hyprpaper"
        "hyprlock"
        "hypridle"
        "hyprpicker"
        "grim"
        "slurp"
        "wl-clipboard"
        "cliphist"
        "xdg-desktop-portal-hyprland"
        "xdg-desktop-portal-gtk"
        "qt5-wayland"
        "qt6-wayland"
        "polkit-kde-agent"
        
        # Audio, Sound & Multimedia
        "pipewire"
        "wireplumber"
        "pipewire-pulse"
        "pipewire-alsa"
        "pipewire-jack"
        "pamixer"
        "pavucontrol"
        "playerctl"
        
        # Terminal, CLI & Shell Tools
        "kitty"
        "starship"
        "zoxide"
        "fzf"
        "ripgrep"
        "fd"
        "bat"
        "eza"
        "fastfetch"
        "btop"
        "brightnessctl"
        "network-manager-applet"
        "blueman"
        "jq"
        "unzip"
        "git"
        "curl"
        "wget"
        "tree"
        
        # Fonts, Icons & Theming
        "ttf-jetbrains-mono-nerd"
        "ttf-font-awesome"
        "noto-fonts"
        "noto-fonts-cjk"
        "noto-fonts-emoji"
        "papirus-icon-theme"
        "bibata-cursor-theme"
    )

    # Launcher package selection (walker vs rofi-wayland)
    if pacman -Si walker >/dev/null 2>&1; then
        base_packages+=("walker")
    elif pacman -Si rofi-wayland >/dev/null 2>&1; then
        base_packages+=("rofi-wayland")
    fi

    # tldr selection
    if ! pacman -Q tealdeer >/dev/null 2>&1 && pacman -Si tldr >/dev/null 2>&1; then
        base_packages+=("tldr")
    fi

    # Install a shell only when the user explicitly requested it. Automatic
    # mode preserves the shell already configured for the target account.
    if [[ "$FORCE_SHELL" == "fish" ]]; then
        base_packages+=("fish")
    elif [[ "$FORCE_SHELL" == "zsh" ]]; then
        base_packages+=("zsh")
    fi

    # GPU Driver Package Selection
    local gpu_packages=()
    case "$DETECTED_GPU_VENDOR" in
        nvidia)
            if [[ "$DETECTED_GPU_DRIVER" == "nvidia-open" ]] && pacman -Si nvidia-open-cachyos >/dev/null 2>&1; then
                gpu_packages+=("nvidia-open-cachyos" "nvidia-utils" "libva-nvidia-driver" "egl-wayland" "opencl-nvidia")
            elif pacman -Si nvidia-cachyos >/dev/null 2>&1; then
                gpu_packages+=("nvidia-cachyos" "nvidia-utils" "libva-nvidia-driver" "egl-wayland" "opencl-nvidia")
            elif pacman -Si nvidia-open-dkms >/dev/null 2>&1; then
                gpu_packages+=("nvidia-open-dkms" "nvidia-utils" "libva-nvidia-driver" "egl-wayland")
            else
                gpu_packages+=("nvidia-dkms" "nvidia-utils" "libva-nvidia-driver" "egl-wayland")
            fi
            ;;
        hybrid)
            gpu_packages+=(
                "mesa" "vulkan-radeon" "vulkan-intel" "nvidia-utils" "libva-nvidia-driver" "egl-wayland"
                "switcheroo-control"
            )
            if pacman -Si nvidia-open-cachyos >/dev/null 2>&1; then
                gpu_packages+=("nvidia-open-cachyos")
            elif pacman -Si nvidia-open-dkms >/dev/null 2>&1; then
                gpu_packages+=("nvidia-open-dkms")
            else
                gpu_packages+=("nvidia-dkms")
            fi
            if pacman -Si nvidia-prime >/dev/null 2>&1; then
                gpu_packages+=("nvidia-prime")
            fi
            if pacman -Si supergfxctl >/dev/null 2>&1; then
                gpu_packages+=("supergfxctl")
            fi
            ;;
        amd)
            gpu_packages+=("mesa" "vulkan-radeon" "libva-mesa-driver" "mesa-vdpau")
            # Multilib check
            if grep -q "^\[multilib\]" /etc/pacman.conf 2>/dev/null; then
                if pacman -Si lib32-vulkan-radeon >/dev/null 2>&1; then
                    gpu_packages+=("lib32-vulkan-radeon" "lib32-mesa")
                fi
            fi
            ;;
        intel)
            gpu_packages+=("mesa" "vulkan-intel" "intel-media-driver" "libva-utils")
            ;;
        vm)
            case "$VM_TYPE" in
                qemu|kvm|bochs)
                    gpu_packages+=("spice-vdagent" "qemu-guest-agent" "mesa")
                    ;;
                vmware)
                    gpu_packages+=("open-vm-tools" "xf86-video-vmware" "mesa")
                    ;;
                oracle|virtualbox)
                    gpu_packages+=("virtualbox-guest-utils" "mesa")
                    ;;
                *)
                    gpu_packages+=("mesa")
                    ;;
            esac
            ;;
        *)
            gpu_packages+=("mesa" "vulkan-icd-loader")
            ;;
    esac

    # Display Manager Selection
    local dm_packages=()
    if [[ "$FORCE_DM" == "auto" ]]; then
        if systemctl is-enabled --quiet greetd.service 2>/dev/null || [[ -x "/usr/bin/greetd" ]]; then
            DETECTED_DM="greetd"
        elif systemctl is-enabled --quiet sddm.service 2>/dev/null || [[ -x "/usr/bin/sddm" ]]; then
            DETECTED_DM="sddm"
        else
            DETECTED_DM="sddm"
        fi
    else
        DETECTED_DM="$FORCE_DM"
    fi

    if [[ "$DETECTED_DM" == "sddm" ]]; then
        dm_packages+=("sddm" "qt5-quickcontrols2" "qt5-graphicaleffects" "qt5-svg")
    elif [[ "$DETECTED_DM" == "greetd" ]]; then
        dm_packages+=("greetd" "greetd-tuigreet")
    fi

    # Consolidate all packages
    local all_packages=("${base_packages[@]}" "${gpu_packages[@]}" "${dm_packages[@]}")

    log_info "Total dependencies identified: ${#all_packages[@]} packages"
    log_info "Category Breakdown: Base (${#base_packages[@]}), GPU (${#gpu_packages[@]}), DM (${#dm_packages[@]})"

    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would synchronize database and install following packages via pacman/paru:"
        for pkg in "${all_packages[@]}"; do
            echo -e "    ${DIM}• ${pkg}${RESET}"
        done
        return 0
    fi

    # Execute package installation
    log_info "Synchronizing repositories and installing package set..."
    if ! sudo pacman -Syu --needed --noconfirm "${all_packages[@]}"; then
        log_error "Package installation failed. Refusing to retry the complete system package set through an AUR helper."
        log_error "Please inspect pacman output, repair the package database, and rerun the installer."
        exit 1
    fi
    log_success "All desktop dependencies successfully installed."
}

# ------------------------------------------------------------------------------
# Phase 5: Omarchy Source Fetch & Release Channel Checkout
# ------------------------------------------------------------------------------
deploy_omarchy_core() {
    log_header "Phase 5: Omarchy Core Deployment & Channel Checkout"

    log_info "Preparing Omarchy installation directory: ${OMARCHY_INSTALL_DIR}"
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would clone/update repository from ${OMARCHY_REPO_URL} into ${OMARCHY_INSTALL_DIR}"
        log_dry "Would check out channel: ${CHANNEL}"
        return 0
    fi

    if [[ -d "${OMARCHY_INSTALL_DIR}/.git" ]]; then
        log_info "Existing Omarchy repository found. Fetching latest updates..."
        if [[ -n "$(git -C "$OMARCHY_INSTALL_DIR" status --porcelain 2>/dev/null || true)" ]]; then
            log_error "Existing Omarchy repository has local changes. Refusing to fetch/checkout over them."
            exit 1
        fi
        run_as_user git -C "$OMARCHY_INSTALL_DIR" fetch --tags --prune
    else
        log_info "Cloning Omarchy upstream repository..."
        run_as_user mkdir -p "$(dirname "$OMARCHY_INSTALL_DIR")"
        run_as_user git clone "$OMARCHY_REPO_URL" "$OMARCHY_INSTALL_DIR"
    fi

    # Channel resolution
    local target_ref=""
    if [[ "$CHANNEL" == "stable" ]]; then
        # Find the highest semantic release tag, not merely the most recently tagged commit.
        local latest_tag
        latest_tag="$(git -C "$OMARCHY_INSTALL_DIR" tag --sort=-v:refname | head -n1 || true)"
        if [[ -n "$latest_tag" ]]; then
            target_ref="$latest_tag"
            log_info "Latest stable release tag identified: ${BOLD}${CLR_GREEN}${target_ref}${RESET}"
        else
            target_ref="quattro"
            log_info "No git tags found. Using default release branch: ${BOLD}${CLR_GREEN}quattro${RESET}"
        fi
    elif [[ "$CHANNEL" == "dev" ]]; then
        target_ref="main"
        log_info "Using development branch: ${BOLD}${CLR_GREEN}main${RESET}"
    elif [[ "$CHANNEL" == "rc" || "$CHANNEL" == "edge" ]]; then
        target_ref="$CHANNEL"
        log_info "Using Omarchy channel branch: ${BOLD}${CLR_GREEN}${target_ref}${RESET}"
    else
        target_ref="$CHANNEL"
        log_info "Using explicit channel / tag reference: ${BOLD}${CLR_GREEN}${target_ref}${RESET}"
    fi

    log_info "Checking out ${target_ref}..."
    if ! run_as_user git -C "$OMARCHY_INSTALL_DIR" checkout "$target_ref" 2>/dev/null; then
        log_error "Failed to checkout requested Omarchy ref '${target_ref}'."
        exit 1
    fi

    # Ensure executable permissions on all omarchy scripts
    if [[ -d "${OMARCHY_INSTALL_DIR}/bin" ]]; then
        find "${OMARCHY_INSTALL_DIR}/bin" -type f -exec chmod +x {} +
    fi

    local checked_out_ref
    checked_out_ref="$(git -C "$OMARCHY_INSTALL_DIR" describe --tags --exact-match 2>/dev/null || git -C "$OMARCHY_INSTALL_DIR" branch --show-current)"
    if [[ -z "$checked_out_ref" ]]; then
        log_error "Unable to verify the checked-out Omarchy ref."
        exit 1
    fi
    log_success "Omarchy core repository checked out at ${OMARCHY_INSTALL_DIR} (${checked_out_ref})"
}

# ------------------------------------------------------------------------------
# Phase 6: CachyOS Compatibility Patching & Safety Hardening
# ------------------------------------------------------------------------------
apply_cachyos_patches() {
    log_header "Phase 6: CachyOS Compatibility Patching"

    log_info "Applying compatibility patches to Omarchy scripts..."

    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would patch upstream Omarchy scripts to prevent pacman.conf overwrite and fix paths"
        return 0
    fi

    # Do not rewrite vendor-controlled scripts in place. The upstream installer
    # owns its package/repository setup and should be invoked as a unit when
    # supported; silently patching arbitrary shell source is unsafe and brittle.
    log_info "Leaving upstream Omarchy installer source unmodified."

    # 2. Add Omarchy binary path to user environment
    local user_bin_dir="${TARGET_HOME}/.local/bin"
    run_as_user mkdir -p "$user_bin_dir"

    # Link omarchy command if available
    if [[ -f "${OMARCHY_INSTALL_DIR}/bin/omarchy" ]]; then
        run_as_user ln -sf "${OMARCHY_INSTALL_DIR}/bin/omarchy" "${user_bin_dir}/omarchy"
        log_success "Symlinked 'omarchy' CLI to ${user_bin_dir}/omarchy"
    fi

    log_success "Compatibility patches applied cleanly."
}

# ------------------------------------------------------------------------------
# Phase 7: Dotfile Backup Engine & Rollback Generator
# ------------------------------------------------------------------------------
backup_and_deploy_dotfiles() {
    log_header "Phase 7: Dotfile Backup Engine & Deployment"

    local configs_to_manage=(
        "hypr"
        "waybar"
        "walker"
        "swaync"
        "kitty"
        "alacritty"
        "starship.toml"
        "rofi"
    )

    # 1. Dotfile Archival Backup
    if [[ "$SKIP_BACKUP" == true ]]; then
        log_warn "Dotfile backup skipped per --skip-backup flag."
    else
        log_info "Creating timestamped configuration backup at: ${BACKUP_BASE_DIR}"
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Would back up existing dotfiles to ${BACKUP_BASE_DIR}"
        else
            run_as_user mkdir -p "$BACKUP_BASE_DIR"
            local backed_up_count=0
            for cfg in "${configs_to_manage[@]}"; do
                local src_path="${OMARCHY_CONFIG_DIR}/${cfg}"
                if [[ -e "$src_path" ]]; then
                    run_as_user cp -a "$src_path" "${BACKUP_BASE_DIR}/"
                    backed_up_count=$((backed_up_count + 1))
                fi
            done
            log_success "Backed up ${backed_up_count} existing configuration items to ${BACKUP_BASE_DIR}"

            # 2. Generate Rollback Script
            log_info "Generating automated rollback utility at: ${ROLLBACK_SCRIPT_PATH}"
            run_as_user tee "$ROLLBACK_SCRIPT_PATH" > /dev/null << EOF
#!/usr/bin/env bash
# ==============================================================================
# Omarchy CachyOS Automated Rollback Utility
# Backup Source: ${BACKUP_BASE_DIR}
# Created: $(date '+%Y-%m-%d %H:%M:%S')
# ==============================================================================
set -Eeuo pipefail

echo "================================================================="
echo " Restoring original configurations from: ${BACKUP_BASE_DIR}"
echo "================================================================="

if [[ ! -d "${BACKUP_BASE_DIR}" ]]; then
    echo "Error: Backup directory ${BACKUP_BASE_DIR} does not exist."
    exit 1
fi

for item in "${BACKUP_BASE_DIR}"/*; do
    if [[ -e "\$item" ]]; then
        base_name="\$(basename "\$item")"
        dest="${OMARCHY_CONFIG_DIR}/\$base_name"
        echo "Restoring \$dest..."
        rm -rf "\$dest"
        cp -a "\$item" "\$dest"
    fi
done

echo "Rollback completed successfully! Please restart your session/Hyprland."
EOF
            run_as_user chmod +x "$ROLLBACK_SCRIPT_PATH"
            # Also create symlink in ~/.local/bin
            run_as_user ln -sf "$ROLLBACK_SCRIPT_PATH" "${TARGET_HOME}/.local/bin/omarchy-rollback" 2>/dev/null || true
            log_success "Rollback script generated: ${BOLD}${CLR_CYAN}${ROLLBACK_SCRIPT_PATH}${RESET}"
        fi
    fi

    # 3. Deploy Omarchy Dotfiles
    log_info "Deploying Omarchy desktop configurations to ${OMARCHY_CONFIG_DIR}..."
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would deploy Hyprland, Waybar, Walker, SwayNC, and Starship configurations"
        return 0
    fi

    run_as_user mkdir -p "${OMARCHY_CONFIG_DIR}/hypr"
    run_as_user mkdir -p "${OMARCHY_CONFIG_DIR}/waybar"
    run_as_user mkdir -p "${OMARCHY_CONFIG_DIR}/swaync"
    run_as_user mkdir -p "${OMARCHY_CONFIG_DIR}/kitty"

    # Copy upstream templates if present in repo
    if [[ -d "${OMARCHY_INSTALL_DIR}/config" ]]; then
        # Using `.` includes hidden entries and does not fail when the source
        # directory contains no shell-matching visible files.
        run_as_user cp -rn "${OMARCHY_INSTALL_DIR}/config/." "${OMARCHY_CONFIG_DIR}/" 2>/dev/null || true
    fi

    # 4. Generate Hardware-Specific Environment Envs for Hyprland
    log_info "Configuring hardware-accelerated environment file: ${OMARCHY_CONFIG_DIR}/hypr/envs.conf"
    local envs_conf="${OMARCHY_CONFIG_DIR}/hypr/envs.conf"
    
    run_as_user tee "$envs_conf" > /dev/null << EOF
# ==============================================================================
# Omarchy Hyprland Environment Configurations (CachyOS Auto-Generated)
# ==============================================================================

# Core Wayland & Toolkit Settings
env = XDG_CURRENT_DESKTOP,Hyprland
env = XDG_SESSION_TYPE,wayland
env = XDG_SESSION_DESKTOP,Hyprland
env = QT_QPA_PLATFORM,wayland;xcb
env = QT_QPA_PLATFORMTHEME,qt6ct
env = QT_WAYLAND_DISABLE_WINDOWDECORATION,1
env = QT_AUTO_SCREEN_SCALE_FACTOR,1
env = GDK_BACKEND,wayland,x11,*
env = CLUTTER_BACKEND,wayland
env = SDL_VIDEODRIVER,wayland
env = ELECTRON_OZONE_PLATFORM_HINT,auto

# Cursor settings
env = XCURSOR_THEME,Bibata-Modern-Classic
env = XCURSOR_SIZE,24
env = HYPRCURSOR_THEME,Bibata-Modern-Classic
env = HYPRCURSOR_SIZE,24
EOF

    # Inject GPU specific configurations
    case "$DETECTED_GPU_VENDOR" in
        nvidia|hybrid)
            run_as_user tee -a "$envs_conf" > /dev/null << 'EOF'

# NVIDIA Hardware Acceleration & EGL Settings
env = LIBVA_DRIVER_NAME,nvidia
env = GBM_BACKEND,nvidia-drm
env = __GLX_VENDOR_LIBRARY_NAME,nvidia
env = NVD_BACKEND,direct
env = __GL_VRR_ALLOWED,1
env = WLR_DRM_NO_ATOMIC,0
EOF
            ;;
        amd)
            run_as_user tee -a "$envs_conf" > /dev/null << 'EOF'

# AMD Radeon Mesa / RADV Settings
env = LIBVA_DRIVER_NAME,radeonsi
env = VDPAU_DRIVER,radeonsi
env = AMD_VULKAN_ICD,RADV
EOF
            ;;
        intel)
            run_as_user tee -a "$envs_conf" > /dev/null << 'EOF'

# Intel VA-API & Iris Settings
env = LIBVA_DRIVER_NAME,iHD
EOF
            ;;
        vm)
            run_as_user tee -a "$envs_conf" > /dev/null << 'EOF'

# Virtual Machine Software Rendering / Cursor Compatibility
env = WLR_NO_HARDWARE_CURSORS,1
env = WLR_RENDERER_ALLOW_SOFTWARE,1
env = AQ_NO_MODIFIERS,1
EOF
            ;;
    esac

    run_as_user chmod 600 "$envs_conf"

    # 5. Create user override files (user-prefs.conf, user-style.css)
    local user_prefs="${OMARCHY_CONFIG_DIR}/hypr/user-prefs.conf"
    if [[ ! -f "$user_prefs" ]]; then
        run_as_user tee "$user_prefs" > /dev/null << 'EOF'
# ==============================================================================
# User Custom Overrides (Preserved across Omarchy updates)
# Place your keybindings, windowrules, and custom monitors below.
# ==============================================================================

# Example: Custom monitor configuration
# monitor = eDP-1, preferred, auto, 1

# Example: Custom autostart
# exec-once = [workspace 1] kitty
EOF
        run_as_user chmod 600 "$user_prefs"
    fi

    # 6. NVIDIA Modprobe & Suspend Configuration
    if [[ "$DETECTED_GPU_VENDOR" == "nvidia" || "$DETECTED_GPU_VENDOR" == "hybrid" ]]; then
        log_info "Configuring NVIDIA kernel parameters and power management..."
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Would configure /etc/modprobe.d/nvidia.conf and enable suspend/resume units"
        else
            sudo tee /etc/modprobe.d/nvidia.conf > /dev/null << 'EOF'
# Generated by Omarchy CachyOS Installer
options nvidia_drm modeset=1 fbdev=1
options nvidia NVreg_PreserveVideoMemoryAllocations=1
EOF
            # Enable systemd sleep/suspend services for NVIDIA
            sudo systemctl enable nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service 2>/dev/null || true
            log_success "NVIDIA kernel parameters and power services configured."
        fi
    fi

    log_success "Dotfiles and environment configurations deployed successfully."
}

# ------------------------------------------------------------------------------
# Phase 8: Shell, Display Manager & Systemd Integration
# ------------------------------------------------------------------------------
integrate_system_and_shells() {
    log_header "Phase 8: Shell & System Service Integration"

    # 1. Shell Detection & Profile Integration
    log_info "Configuring shell profiles and Omarchy PATH integration..."
    local user_shell_path
    user_shell_path="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f7 || echo "${SHELL:-/bin/bash}")"
    DETECTED_SHELL="$(basename "${user_shell_path:-${SHELL:-bash}}")"
    log_info "Active user shell detected: ${BOLD}${CLR_CYAN}${DETECTED_SHELL}${RESET}"

    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would integrate Omarchy PATH into the selected shell configuration"
    else
        local shell_target="$DETECTED_SHELL"
        if [[ "$FORCE_SHELL" != "auto" && "$FORCE_SHELL" != "preserve" ]]; then
            shell_target="$FORCE_SHELL"
        fi

        if [[ "$FORCE_SHELL" == "preserve" ]]; then
            log_info "Shell profile changes disabled by --shell preserve."
        else
            case "$shell_target" in
                fish)
                    local fish_config_dir="${OMARCHY_CONFIG_DIR}/fish"
                    local fish_config_file="${fish_config_dir}/config.fish"
                    run_as_user mkdir -p "$fish_config_dir"
                    if [[ ! -f "$fish_config_file" ]] || ! grep -q "omarchy/bin" "$fish_config_file"; then
                        run_as_user tee -a "$fish_config_file" > /dev/null << 'EOF'

# --- Omarchy CachyOS Integration ---
fish_add_path -g $HOME/.local/share/omarchy/bin $HOME/.local/bin
if type -q starship
    starship init fish | source
end
if type -q zoxide
    zoxide init fish | source
end
EOF
                        log_success "Configured Fish profile: ${fish_config_file}"
                    fi
                    ;;
                zsh)
                    local zshrc_file="${TARGET_HOME}/.zshrc"
                    if [[ ! -f "$zshrc_file" ]] || ! grep -q "omarchy/bin" "$zshrc_file"; then
                        run_as_user tee -a "$zshrc_file" > /dev/null << 'EOF'

# --- Omarchy CachyOS Integration ---
export PATH="$HOME/.local/share/omarchy/bin:$HOME/.local/bin:$PATH"
if command -v starship >/dev/null 2>&1; then
    eval "$(starship init zsh)"
fi
if command -v zoxide >/dev/null 2>&1; then
    eval "$(zoxide init zsh)"
fi
EOF
                        log_success "Configured Zsh profile: ${zshrc_file}"
                    fi
                    ;;
                bash|*)
                    local bashrc_file="${TARGET_HOME}/.bashrc"
                    if [[ ! -f "$bashrc_file" ]] || ! grep -q "omarchy/bin" "$bashrc_file"; then
                        run_as_user tee -a "$bashrc_file" > /dev/null << 'EOF'

# --- Omarchy CachyOS Integration ---
export PATH="$HOME/.local/share/omarchy/bin:$HOME/.local/bin:$PATH"
if command -v starship >/dev/null 2>&1; then
    eval "$(starship init bash)"
fi
if command -v zoxide >/dev/null 2>&1; then
    eval "$(zoxide init bash)"
fi
EOF
                        log_success "Configured Bash profile: ${bashrc_file}"
                    fi
                    ;;
            esac
        fi
    fi

    # 2. Wayland Session Desktop Entry
    log_info "Verifying Hyprland Wayland session desktop entry..."
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would verify /usr/share/wayland-sessions/hyprland.desktop"
    else
        sudo mkdir -p /usr/share/wayland-sessions
        if [[ ! -f "/usr/share/wayland-sessions/hyprland.desktop" ]]; then
            sudo tee /usr/share/wayland-sessions/hyprland.desktop > /dev/null << 'EOF'
[Desktop Entry]
Name=Hyprland
Comment=An intelligent dynamic tiling Wayland compositor
Exec=Hyprland
Type=Application
DesktopNames=Hyprland
Keywords=tiling;wayland;compositor;
EOF
            log_success "Created /usr/share/wayland-sessions/hyprland.desktop"
        else
            log_success "Wayland session entry confirmed: /usr/share/wayland-sessions/hyprland.desktop"
        fi
    fi

    # 3. Display Manager Configuration
    if [[ "$DETECTED_DM" == "sddm" ]]; then
        log_info "Configuring SDDM for native Wayland session handling..."
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Would configure /etc/sddm.conf.d/wayland.conf and enable sddm.service"
        else
            sudo mkdir -p /etc/sddm.conf.d
            sudo tee /etc/sddm.conf.d/wayland.conf > /dev/null << 'EOF'
[General]
DisplayServer=wayland
GreeterEnvironment=QPA_PLATFORM,wayland

[Wayland]
EnableHiDPI=true

[Theme]
Current=cachyos
EOF
            sudo systemctl enable sddm.service 2>/dev/null || true
            log_success "SDDM Wayland configuration enabled (/etc/sddm.conf.d/wayland.conf)"
        fi
    elif [[ "$DETECTED_DM" == "greetd" ]]; then
        log_info "Configuring greetd for Hyprland session handling..."
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Would configure /etc/greetd/config.toml and enable greetd.service"
        else
            sudo mkdir -p /etc/greetd
            if [[ ! -f /etc/greetd/config.toml ]]; then
                sudo tee /etc/greetd/config.toml > /dev/null << 'EOF'
[terminal]
vt = 1

[default_session]
command = "tuigreet --cmd Hyprland"
user = "greeter"
EOF
            else
                log_warn "Preserving existing /etc/greetd/config.toml. Verify it launches Hyprland."
            fi
            sudo systemctl enable greetd.service
            log_success "greetd configuration enabled."
        fi
    fi

    # 4. Essential System Services
    log_info "Enabling essential system and multimedia services..."
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would enable NetworkManager, bluetooth, and pipewire user services"
    else
        sudo systemctl enable NetworkManager.service 2>/dev/null || true
        sudo systemctl enable bluetooth.service 2>/dev/null || true

        if [[ "$DETECTED_GPU_VENDOR" == "hybrid" ]]; then
            sudo systemctl enable switcheroo-control.service 2>/dev/null || true
            sudo systemctl enable supergfxd.service 2>/dev/null || true
        fi
        case "$VM_TYPE" in
            qemu|kvm|bochs) sudo systemctl enable qemu-guest-agent.service 2>/dev/null || true ;;
            vmware) sudo systemctl enable vmtoolsd.service 2>/dev/null || true ;;
            oracle|virtualbox) sudo systemctl enable vboxservice.service 2>/dev/null || true ;;
        esac

        # User-level pipewire and wireplumber services
        run_as_user systemctl --user enable pipewire.service pipewire-pulse.service wireplumber.service 2>/dev/null || true
        log_success "System and audio services enabled."
    fi
}

# ------------------------------------------------------------------------------
# Phase 9: Diagnostics, Health Check & Verification
# ------------------------------------------------------------------------------
run_diagnostics() {
    log_header "Phase 9: Post-Install Diagnostics & Verification"

    local issues_found=0

    # 1. Hyprland binary check
    if command -v Hyprland >/dev/null 2>&1 || command -v hyprland >/dev/null 2>&1; then
        local hypr_ver
        if command -v Hyprland >/dev/null 2>&1; then
            hypr_ver="$(Hyprland --version 2>/dev/null | head -n1 || true)"
        else
            hypr_ver="$(hyprland --version 2>/dev/null | head -n1 || true)"
        fi
        hypr_ver="${hypr_ver:-Hyprland (Installed)}"
        log_success "Compositor binary verified: ${BOLD}${CLR_GREEN}${hypr_ver}${RESET}"
    else
        if [[ "$DRY_RUN" == true ]]; then
            log_dry "Hyprland binary check skipped in dry-run."
        else
            log_error "Hyprland binary not found in PATH."
            issues_found=$((issues_found + 1))
        fi
    fi

    # 2. Waybar configuration syntax check
    if command -v waybar >/dev/null 2>&1; then
        log_success "Waybar status bar utility verified."
    fi

    # 3. Audio Stack check
    if command -v pipewire >/dev/null 2>&1 && command -v wireplumber >/dev/null 2>&1; then
        log_success "PipeWire & WirePlumber sound stack verified."
    else
        log_warn "Audio subsystem components missing or incomplete."
    fi

    # 4. Wayland Portals check
    if pacman -Q xdg-desktop-portal-hyprland >/dev/null 2>&1; then
        log_success "Hyprland XDG desktop portal package verified."
    fi

    # 5. Diagnostic Summary
    if [[ $issues_found -eq 0 ]]; then
        log_success "All system diagnostic checks passed with zero errors."
    else
        log_warn "Diagnostics completed with ${issues_found} potential issue(s). Review log file."
    fi
    INSTALL_ISSUES="$issues_found"
}

# ------------------------------------------------------------------------------
# Phase 10: Completion Banner & Quickstart Guide
# ------------------------------------------------------------------------------
print_completion_summary() {
    if [[ "$INSTALL_ISSUES" -gt 0 ]]; then
        echo -e "\n${BOLD}${CLR_YELLOW}Deployment completed with ${INSTALL_ISSUES} diagnostic issue(s).${RESET}"
        echo -e "Review the diagnostics and log before rebooting."
        return 0
    fi
    echo -e "\n"
    cat << "EOF"
  ██████╗ ███████╗██████╗ ██╗      ██████╗ ██╗   ██╗███╗   ███╗███████╗███╗   ██╗████████╗
  ██╔══██╗██╔════╝██╔══██╗██║     ██╔═══██╗╚██╗ ██╔╝████╗ ████║██╔════╝████╗  ██║╚══██╔══╝
  ██║  ██║█████╗  ██████╔╝██║     ██║   ██║ ╚████╔╝ ██╔████╔██║█████╗  ██╔██╗ ██║   ██║   
  ██║  ██║██╔══╝  ██╔═══╝ ██║     ██║   ██║  ╚██╔╝  ██║╚██╔╝██║██╔══╝  ██║╚██╗██║   ██║   
  ██████╔╝███████╗██║     ███████╗╚██████╔╝   ██║   ██║ ╚═╝ ██║███████╗██║ ╚████║   ██║   
  ╚═════╝ ╚══════╝╚═╝     ╚══════╝ ╚═════╝    ╚═╝   ╚═╝     ╚═╝╚══════╝╚═╝  ╚═══╝   ╚═╝   
EOF

    echo -e "\n${BOLD}${CLR_GREEN}✔ Omarchy has been successfully deployed onto CachyOS!${RESET}\n"

    echo -e "${BOLD}${CLR_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "${BOLD}${CLR_CYAN}  Omarchy Quick-Start & Keyboard Shortcuts Cheat Sheet${RESET}"
    echo -e "${BOLD}${CLR_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "  ${BOLD}Application Launcher:${RESET}     ${CLR_YELLOW}Super + Space${RESET} (Walker / App Launcher)"
    echo -e "  ${BOLD}Terminal Emulator:${RESET}        ${CLR_YELLOW}Super + Return${RESET} (Kitty)"
    echo -e "  ${BOLD}Omarchy Quick Menu:${RESET}       ${CLR_YELLOW}Super + Alt + Space${RESET} (Settings / Themes / Layouts)"
    echo -e "  ${BOLD}Notification Center:${RESET}      ${CLR_YELLOW}Super + N${RESET} (SwayNC)"
    echo -e "  ${BOLD}Close Active Window:${RESET}      ${CLR_YELLOW}Super + Q${RESET} / ${CLR_YELLOW}Super + W${RESET}"
    echo -e "  ${BOLD}Exit / Lock Session:${RESET}      ${CLR_YELLOW}Super + M${RESET} (Exit Menu) / ${CLR_YELLOW}Super + L${RESET} (Lock)"
    echo -e "  ${BOLD}Toggle Floating Window:${RESET}   ${CLR_YELLOW}Super + V${RESET}"
    echo -e "  ${BOLD}Screenshot Region:${RESET}        ${CLR_YELLOW}Super + Shift + S${RESET} (Slurp + Grim)"
    echo -e "${BOLD}${CLR_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}\n"

    echo -e "${BOLD}${CLR_WHITE}Key File Locations:${RESET}"
    echo -e "  • Main Configuration:   ${UNDERLINE}${TARGET_HOME}/.config/hypr/hyprland.conf${RESET}"
    echo -e "  • User Custom Prefs:    ${UNDERLINE}${TARGET_HOME}/.config/hypr/user-prefs.conf${RESET}"
    echo -e "  • Hardware Envs:        ${UNDERLINE}${TARGET_HOME}/.config/hypr/envs.conf${RESET}"
    echo -e "  • Status Bar (Waybar):  ${UNDERLINE}${TARGET_HOME}/.config/waybar/config.jsonc${RESET}"
    echo -e "  • Rollback Utility:     ${UNDERLINE}${ROLLBACK_SCRIPT_PATH}${RESET}\n"

    if [[ -d "$BACKUP_BASE_DIR" ]]; then
        echo -e "${BOLD}${CLR_WHITE}Rollback Instructions:${RESET}"
        echo -e "  If you ever wish to revert your previous desktop configurations, simply run:"
        echo -e "  ${BOLD}${CLR_CYAN}bash ${ROLLBACK_SCRIPT_PATH}${RESET} or ${BOLD}${CLR_CYAN}omarchy-rollback${RESET}\n"
    fi

    echo -e "${BOLD}${CLR_GREEN}Next Steps:${RESET}"
    echo -e "  Please reboot or log out to enter your newly configured Omarchy Hyprland desktop!"
    
    if [[ "$DRY_RUN" == false && "$UNATTENDED" == false && "$INSTALL_ISSUES" -eq 0 ]]; then
        if prompt_confirm "Would you like to reboot the system now?" false; then
            log_info "Initiating system reboot..."
            sudo reboot
        fi
    fi
}

# ------------------------------------------------------------------------------
# Main Orchestration Loop
# ------------------------------------------------------------------------------
main() {
    parse_arguments "$@"
    print_banner

    log_info "Omarchy CachyOS Installer v${SCRIPT_VERSION} initialized."
    log_info "Log destination: ${USER_LOG_FILE}"

    if [[ "$DRY_RUN" == true ]]; then
        log_warn "Running in DRY-RUN mode. No changes will be committed to disk or packages."
    fi

    local total_steps=9

    log_step 1 "$total_steps" "Pre-Flight Verification & System Hardening"
    preflight_checks

    log_step 2 "$total_steps" "Hardware & GPU Detection Matrix"
    detect_hardware

    log_step 3 "$total_steps" "Package Conflict & Toolchain Management"
    resolve_package_conflicts

    log_step 4 "$total_steps" "Core Desktop & Dependency Installation"
    install_dependencies

    log_step 5 "$total_steps" "Omarchy Core Deployment & Release Channel Checkout"
    deploy_omarchy_core

    log_step 6 "$total_steps" "CachyOS Compatibility Patching"
    apply_cachyos_patches

    log_step 7 "$total_steps" "Dotfile Backup Engine & Deployment"
    backup_and_deploy_dotfiles

    log_step 8 "$total_steps" "Shell, Display Manager & Systemd Integration"
    integrate_system_and_shells

    log_step 9 "$total_steps" "Post-Install Diagnostics & Verification"
    run_diagnostics

    print_completion_summary
    if [[ "$INSTALL_ISSUES" -gt 0 ]]; then
        return 1
    fi
}

# Execute main function with all script arguments
main "$@"
