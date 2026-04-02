#!/usr/bin/env bash

# Auto-restart with root privileges if script is run without sudo
if [[ "${EUID}" -ne 0 ]]; then
    echo "Root privileges required. Restarting via sudo..."
    exec sudo bash "${BASH_SOURCE[0]}" "$@"
fi

set -euo pipefail

# --- Colors ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# --- Paths ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/opt/metasploit"

# --- Target files inside installed Metasploit ---
LICENSE_RB="${INSTALL_DIR}/apps/pro/ui/app/models/license.rb"
TASKS_RB="${INSTALL_DIR}/apps/pro/engine/app/concerns/metasploit/pro/engine/rpc/tasks.rb"
APP_HTML_ERB="${INSTALL_DIR}/apps/pro/ui/app/views/layouts/application.html.erb"

# --- Patch files (must be placed next to this script) ---
PATCH_LICENSE="${SCRIPT_DIR}/license.rb"
PATCH_TASKS="${SCRIPT_DIR}/tasks.rb"
PATCH_HTML="${SCRIPT_DIR}/application.html.erb"

# =============================================================================
# Helper functions
# =============================================================================

log_info()  { echo -e "${BLUE}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }
log_ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
log_step()  { echo -e "\n${BOLD}${CYAN}══════ $* ══════${NC}"; }

check_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        log_error "This step requires root privileges. Run: sudo ${0}"
        exit 1
    fi
}

confirm() {
    local answer
    echo -en "${YELLOW}${1} [y/N]: ${NC}"
    read -r answer
    [[ "${answer}" =~ ^[Yy]$ ]]
}

press_enter() {
    echo ""
    echo -en "${YELLOW}Press Enter to continue...${NC}"
    read -r
}

# =============================================================================
# FUNCTIONS
# =============================================================================

# --- Stop services ---
stop_services() {
    log_step "Stopping Metasploit services"
    check_root

    if systemctl stop metasploit.target 2>/dev/null; then
        log_ok "Services stopped."
    else
        log_warn "Could not stop services (may not be running — that's OK)."
    fi
}

# --- Start services ---
start_services() {
    log_step "Starting Metasploit services"
    check_root

    systemctl start metasploit.target || {
        log_error "Failed to start services. Check the log: journalctl -xe"
        exit 1
    }

    log_ok "Services started."
    log_warn "Initialization takes a few minutes — please be patient ;)"
}

# --- Create backups ---
backup_files() {
    log_step "Creating backups of original files"
    check_root

    local -a targets=(
        "${LICENSE_RB}"
        "${TASKS_RB}"
        "${APP_HTML_ERB}"
    )

    local missing=false
    for f in "${targets[@]}"; do
        if [[ ! -f "${f}" ]]; then
            log_error "File not found: ${f}"
            missing=true
        fi
    done

    if [[ "${missing}" == true ]]; then
        log_error "Make sure Metasploit Pro is installed in ${INSTALL_DIR}"
        exit 1
    fi

    local created=0
    for f in "${targets[@]}"; do
        if [[ -f "${f}.bak" ]]; then
            log_warn "Backup already exists, skipping: ${f}.bak"
        else
            cp "${f}" "${f}.bak"
            log_ok "Backup created: ${f}.bak"
            (( created++ )) || true
        fi
    done

    if [[ "${created}" -gt 0 ]]; then
        log_ok "New backups created: ${created}."
    else
        log_warn "All backups already existed — nothing changed."
    fi
}

# --- Activation (replace files) ---
patch_files() {
    log_step "Activation — replacing files"
    check_root

    local missing=false
    for pf in "${PATCH_LICENSE}" "${PATCH_TASKS}" "${PATCH_HTML}"; do
        if [[ ! -f "${pf}" ]]; then
            log_error "Patch file not found: ${pf}"
            missing=true
        fi
    done

    if [[ "${missing}" == true ]]; then
        log_error "Place next to the script: license.rb, tasks.rb, application.html.erb"
        log_error "Expected in directory: ${SCRIPT_DIR}/"
        return 1
    fi

    cp "${PATCH_LICENSE}" "${LICENSE_RB}"
    log_ok "Copied: license.rb"
    cp "${PATCH_TASKS}"   "${TASKS_RB}"
    log_ok "Copied: tasks.rb"
    cp "${PATCH_HTML}"    "${APP_HTML_ERB}"
    log_ok "Copied: application.html.erb"

    log_ok "Patch files applied."
}

# --- Set file permissions ---
fix_permissions() {
    log_step "Setting file permissions"
    check_root

    chmod 755 "${LICENSE_RB}"   && log_ok "chmod 755 → license.rb"
    chmod 644 "${TASKS_RB}"     && log_ok "chmod 644 → tasks.rb"
    chmod 755 "${APP_HTML_ERB}" && log_ok "chmod 755 → application.html.erb"

    log_ok "Permissions set."
}

# --- Restore from backups ---
restore_backup() {
    log_step "Restoring files from backups"
    check_root

    local -a targets=(
        "${LICENSE_RB}"
        "${TASKS_RB}"
        "${APP_HTML_ERB}"
    )

    local missing=false
    for f in "${targets[@]}"; do
        if [[ ! -f "${f}.bak" ]]; then
            log_error "Backup not found: ${f}.bak"
            missing=true
        fi
    done

    if [[ "${missing}" == true ]]; then
        log_error "Create backups first."
        return 2
    fi

    if ! confirm "Restore all files from backups?"; then
        log_info "Cancelled."
        return 1
    fi

    for f in "${targets[@]}"; do
        cp "${f}.bak" "${f}"
        log_ok "Restored: ${f}"
    done

    log_ok "All files restored from backups."
}

# --- Check file permissions ---
check_file_permissions() {
    log_step "File permissions (current files and backups)"

    local -a all_files=(
        "${LICENSE_RB}"
        "${TASKS_RB}"
        "${APP_HTML_ERB}"
        "${LICENSE_RB}.bak"
        "${TASKS_RB}.bak"
        "${APP_HTML_ERB}.bak"
    )

    for f in "${all_files[@]}"; do
        if [[ -f "${f}" ]]; then
            stat -c "Perms: %a | Owner: %U | File: %n" "${f}"
        else
            log_warn "Not found: ${f}"
        fi
    done
}

# --- Service status ---
check_status() {
    log_step "Metasploit service status"
    systemctl list-units 'metasploit*' || true
}

# --- Uninstall Metasploit Pro ---
uninstall_metasploit() {
    log_step "Uninstalling Metasploit Pro"
    check_root

    echo ""
    log_warn "WARNING! This will completely remove Metasploit Pro:"
    log_warn "  • all systemd services"
    log_warn "  • PostgreSQL database"
    log_warn "  • directory ${INSTALL_DIR}"
    echo ""

    if ! confirm "Are you sure you want to uninstall Metasploit Pro?"; then
        log_info "Uninstall cancelled."
        return 0
    fi

    # Second confirmation — action is irreversible
    if ! confirm "Confirm once more — this action cannot be undone!"; then
        log_info "Uninstall cancelled."
        return 0
    fi

    log_step "Stopping services before uninstall"
    if systemctl stop metasploit.target 2>/dev/null; then
        log_ok "Services stopped."
    else
        log_warn "Services were not running."
    fi

    local uninstaller="${INSTALL_DIR}/uninstall"
    if [[ ! -f "${uninstaller}" ]]; then
        log_error "Uninstaller not found: ${uninstaller}"
        log_error "Metasploit Pro is not installed or already removed."
        exit 1
    fi

    log_step "Running uninstaller"
    cd "${INSTALL_DIR}" && ./uninstall || {
        log_error "Error during uninstall. Check the log: journalctl -xe"
        exit 1
    }

    log_ok "Metasploit Pro successfully removed."
}

# --- Autostart ---
enable_autostart() {
    log_step "Enabling autostart"
    check_root
    systemctl enable metasploit.target && log_ok "Autostart enabled."
}

disable_autostart() {
    log_step "Disabling autostart"
    check_root
    systemctl disable metasploit.target && log_ok "Autostart disabled."
}

# =============================================================================
# COMPOSITE SCENARIOS
# =============================================================================

# ERR trap handler for activate_full — restarts services on unexpected failure
_activate_error_handler() {
    log_error "An error occurred. Attempting to restart services..."
    systemctl start metasploit.target 2>/dev/null || true
    trap - ERR
}

# Full activation: stop → backup → patch → permissions → start
activate_full() {
    check_root

    # If any step fails after services are stopped — restart them automatically
    trap '_activate_error_handler' ERR

    stop_services
    backup_files
    patch_files
    fix_permissions

    trap - ERR

    start_services
    check_status

    echo ""
    echo -e "${BOLD}${GREEN}╔══════════════════════════════════════════╗${NC}"
    echo -e "${BOLD}${GREEN}║         Activation complete!             ║${NC}"
    echo -e "${BOLD}${GREEN}╚══════════════════════════════════════════╝${NC}"
    echo ""
    log_info "Web interface:   https://localhost:3790/"
    log_info "Pro console:     sudo msfpro"
    log_info "Standard console: /usr/bin/msfconsole"
}

# Full rollback: stop → restore → permissions → start
restore_full() {
    check_root
    stop_services

    # restore_backup: return 1 = user cancelled, return 2 = backups not found
    local rc=0
    restore_backup || rc=$?
    if [[ "${rc}" -ne 0 ]]; then
        if [[ "${rc}" -eq 2 ]]; then
            log_error "No backups found — nothing to restore."
        else
            log_warn "Restore cancelled by user."
        fi
        log_warn "Restarting services with current files..."
        start_services
        return 0
    fi

    fix_permissions
    start_services
    check_status

    echo ""
    log_ok "Rollback complete. Metasploit is running with original files."
}

# =============================================================================
# INTERACTIVE MENU
# =============================================================================

show_menu() {
    clear
    echo -e "${BOLD}${CYAN}"
    echo "  ╔════════════════════════════════════════════════╗"
    echo "  ║   Metasploit Pro 5.0.0 script by M1lshu       ║"
    echo "  ╚════════════════════════════════════════════════╝"
    echo -e "${NC}"
    echo -e "  ${BOLD}1.${NC}  Activate                 ${YELLOW}← stop → backup → patch → start${NC}"
    echo -e "  ${BOLD}2.${NC}  Restore from backup      ${YELLOW}← roll back the patch${NC}"
    echo -e "  ${BOLD}──${NC}"
    echo -e "  ${BOLD}3.${NC}  Backup only"
    echo -e "  ${BOLD}4.${NC}  Apply patch only"
    echo -e "  ${BOLD}5.${NC}  Fix permissions only"
    echo -e "  ${BOLD}──${NC}"
    echo -e "  ${BOLD}6.${NC}  Service status"
    echo -e "  ${BOLD}7.${NC}  Restart services"
    echo -e "  ${BOLD}8.${NC}  Check file permissions"
    echo -e "  ${BOLD}9.${NC}  Enable autostart"
    echo -e "  ${BOLD}d.${NC}  Disable autostart"
    echo -e "  ${BOLD}──${NC}"
    echo -e "  ${BOLD}u.${NC}  ${RED}Uninstall Metasploit Pro${NC}"
    echo -e "  ${BOLD}0.${NC}  Exit"
    echo ""
    echo -en "  ${YELLOW}Your choice: ${NC}"
}

run_menu() {
    while true; do
        show_menu
        local choice
        read -r choice
        echo ""

        case "${choice}" in
            1) activate_full ;;
            2) restore_full ;;
            3) backup_files ;;
            4) patch_files ;;
            5) fix_permissions ;;
            6) check_status ;;
            7) stop_services; start_services; check_status ;;
            8) check_file_permissions ;;
            9) enable_autostart ;;
            d|D) disable_autostart ;;
            u|U) uninstall_metasploit ;;
            0) log_info "Exiting."; exit 0 ;;
            *) log_warn "Unknown choice: '${choice}'. Please try again." ;;
        esac

        press_enter
    done
}

# =============================================================================
# HELP
# =============================================================================

show_help() {
    echo -e "${BOLD}Usage:${NC} sudo ${0} [command]"
    echo ""
    echo -e "${BOLD}Commands:${NC}"
    echo "  activate   — full activation (backup + patch + permissions + restart)"
    echo "  restore    — rollback from backup (restore + permissions + restart)"
    echo "  uninstall  — remove Metasploit Pro"
    echo "  status     — service status (no sudo needed)"
    echo "  menu       — interactive menu (default)"
    echo "  help       — this help"
    echo ""
    echo -e "${BOLD}Patch files must be placed next to the script:${NC}"
    echo "  ${SCRIPT_DIR}/license.rb"
    echo "  ${SCRIPT_DIR}/tasks.rb"
    echo "  ${SCRIPT_DIR}/application.html.erb"
    echo ""
    echo -e "${BOLD}Web interface:${NC} https://localhost:3790/"
}

# =============================================================================
# ENTRY POINT
# =============================================================================

main() {
    local cmd="${1:-menu}"

    case "${cmd}" in
        activate|--activate)     activate_full ;;
        restore|--restore)       restore_full ;;
        uninstall|--uninstall)   uninstall_metasploit ;;
        status|--status)         check_status ;;
        menu|--menu)             run_menu ;;
        help|--help|-h)          show_help ;;
        *)
            log_error "Unknown command: '${cmd}'"
            log_info "Use: ${0} --help"
            exit 1
            ;;
    esac
}

main "$@"
