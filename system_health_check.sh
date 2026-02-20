#!/bin/bash
# =============================================================================
# system_health_check.sh
# Monitors CPU, memory, disk, network, and services — saves a timestamped log.
# Usage: bash system_health_check.sh [--log /custom/path.log] [--no-color]
# =============================================================================

# ── Defaults ──────────────────────────────────────────────────────────────────
LOG_FILE="/var/log/system_health.log"
USE_COLOR=true
PING_HOST="google.com"
DISK_WARN_THRESHOLD=80
SERVICES=("sshd" "apache2" "nginx" "cron" "ufw")

# ── Argument Parsing ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --log)      LOG_FILE="$2"; shift 2 ;;
        --no-color) USE_COLOR=false; shift ;;
        --host)     PING_HOST="$2"; shift 2 ;;
        --help)
            echo "Usage: $0 [--log FILE] [--no-color] [--host PING_HOST]"
            exit 0 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# ── Color Codes ───────────────────────────────────────────────────────────────
if $USE_COLOR; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_CYAN='\033[0;36m'
    C_GREEN='\033[0;32m'
    C_YELLOW='\033[1;33m'
    C_RED='\033[0;31m'
    C_WHITE='\033[1;37m'
else
    C_RESET=''; C_BOLD=''; C_CYAN=''; C_GREEN=''
    C_YELLOW=''; C_RED=''; C_WHITE=''
fi

# ── Helpers ───────────────────────────────────────────────────────────────────
REPORT=""          # accumulates plain-text lines for the log file
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")

# Print a line to terminal (with color) AND append plain text to $REPORT
print_line() {
    local color="$1"
    local text="$2"
    echo -e "${color}${text}${C_RESET}"
    REPORT+="${text}"$'\n'
}

divider() {
    print_line "$C_CYAN" "$(printf '─%.0s' {1..52})"
}

section() {
    echo ""
    REPORT+=$'\n'
    print_line "$C_BOLD$C_WHITE" "  $1"
    divider
}

status_ok()   { print_line "$C_GREEN"  "  ✔  $1"; }
status_warn() { print_line "$C_YELLOW" "  ⚠  $1"; }
status_fail() { print_line "$C_RED"    "  ✘  $1"; }
info_line()   { print_line "$C_RESET"  "     $1"; }

# ── Privilege Check ───────────────────────────────────────────────────────────
check_log_writeable() {
    local log_dir
    log_dir=$(dirname "$LOG_FILE")
    if [[ ! -d "$log_dir" ]]; then
        mkdir -p "$log_dir" 2>/dev/null || {
            echo -e "${C_RED}Cannot create log directory: $log_dir${C_RESET}"
            LOG_FILE="$HOME/system_health.log"
            echo -e "${C_YELLOW}Falling back to $LOG_FILE${C_RESET}"
        }
    fi
    if [[ ! -w "$log_dir" ]]; then
        LOG_FILE="$HOME/system_health.log"
        echo -e "${C_YELLOW}No write permission — log saved to $LOG_FILE${C_RESET}"
    fi
}

# =============================================================================
# REPORT HEADER
# =============================================================================
clear
echo ""
print_line "$C_BOLD$C_CYAN" "╔══════════════════════════════════════════════════╗"
print_line "$C_BOLD$C_CYAN" "║          SYSTEM HEALTH REPORT                   ║"
print_line "$C_BOLD$C_CYAN" "╚══════════════════════════════════════════════════╝"
print_line "$C_WHITE" "  Generated : $TIMESTAMP"

# =============================================================================
# 1. SYSTEM INFORMATION
# =============================================================================
section "SYSTEM INFORMATION"

HOSTNAME=$(hostname)
KERNEL=$(uname -r)
UPTIME_PRETTY=$(uptime -p 2>/dev/null || uptime | awk -F'up ' '{print $2}' | cut -d',' -f1,2)
ARCH=$(uname -m)

# Try lsb_release first, fall back to /etc/os-release
if command -v lsb_release &>/dev/null; then
    OS_DESC=$(lsb_release -ds 2>/dev/null)
else
    OS_DESC=$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)
    OS_DESC="${OS_DESC:-Unknown OS}"
fi

info_line "Hostname  : $HOSTNAME"
info_line "OS        : $OS_DESC"
info_line "Kernel    : $KERNEL ($ARCH)"
info_line "Uptime    : $UPTIME_PRETTY"

# =============================================================================
# 2. CPU USAGE
# =============================================================================
section "CPU USAGE"

CPU_CORES=$(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo)
CPU_MODEL=$(grep "model name" /proc/cpuinfo 2>/dev/null | head -1 | cut -d':' -f2 | xargs)

# Calculate CPU idle % from /proc/stat (reliable across distros)
read -r cpu user nice system idle iowait irq softirq steal _ < /proc/stat
TOTAL1=$((user + nice + system + idle + iowait + irq + softirq + steal))
IDLE1=$idle
sleep 0.5
read -r cpu user nice system idle iowait irq softirq steal _ < /proc/stat
TOTAL2=$((user + nice + system + idle + iowait + irq + softirq + steal))
IDLE2=$idle
CPU_USAGE=$(( (100 * (TOTAL2 - TOTAL1 - (IDLE2 - IDLE1))) / (TOTAL2 - TOTAL1) ))

info_line "Model     : ${CPU_MODEL:-N/A}"
info_line "Cores     : $CPU_CORES"

if (( CPU_USAGE >= 90 )); then
    status_fail "CPU Usage : ${CPU_USAGE}%  (CRITICAL)"
elif (( CPU_USAGE >= 70 )); then
    status_warn "CPU Usage : ${CPU_USAGE}%  (HIGH)"
else
    status_ok   "CPU Usage : ${CPU_USAGE}%"
fi

# Top 5 CPU-consuming processes
info_line ""
info_line "Top 5 CPU-consuming processes:"
info_line "$(printf '  %-6s %-10s %6s  %s\n' 'PID' 'USER' '%CPU' 'COMMAND')"
while IFS= read -r line; do
    info_line "  $line"
done < <(ps aux --sort=-%cpu 2>/dev/null | awk 'NR>1 {printf "%-6s %-10s %6s  %s\n", $2, $1, $3, $11}' | head -5)

# =============================================================================
# 3. MEMORY USAGE
# =============================================================================
section "MEMORY USAGE"

MEM_TOTAL=$(free -h | awk '/^Mem:/ {print $2}')
MEM_USED=$(free -h  | awk '/^Mem:/ {print $3}')
MEM_FREE=$(free -h  | awk '/^Mem:/ {print $4}')
MEM_PCT=$(free      | awk '/^Mem:/ {printf "%d", ($3/$2)*100}')
SWAP_TOTAL=$(free -h | awk '/^Swap:/ {print $2}')
SWAP_USED=$(free -h  | awk '/^Swap:/ {print $3}')

info_line "RAM       : ${MEM_USED} used / ${MEM_TOTAL} total  (${MEM_PCT}% used, ${MEM_FREE} free)"
info_line "Swap      : ${SWAP_USED} used / ${SWAP_TOTAL} total"

if (( MEM_PCT >= 90 )); then
    status_fail "Memory pressure is CRITICAL (${MEM_PCT}%)"
elif (( MEM_PCT >= 75 )); then
    status_warn "Memory usage is HIGH (${MEM_PCT}%)"
else
    status_ok   "Memory usage is normal (${MEM_PCT}%)"
fi

# =============================================================================
# 4. DISK USAGE
# =============================================================================
section "DISK USAGE"

DISK_WARNED=false
info_line "$(printf '  %-20s %6s %6s %6s %5s  %s\n' 'Filesystem' 'Size' 'Used' 'Avail' 'Use%' 'Mount')"

while IFS= read -r line; do
    USAGE=$(echo "$line" | awk '{print $5}' | tr -d '%')
    FS=$(echo "$line"    | awk '{print $1}')
    SIZE=$(echo "$line"  | awk '{print $2}')
    USED=$(echo "$line"  | awk '{print $3}')
    AVAIL=$(echo "$line" | awk '{print $4}')
    MOUNT=$(echo "$line" | awk '{print $6}')

    FORMATTED=$(printf '%-20s %6s %6s %6s %4s%%  %s' "$FS" "$SIZE" "$USED" "$AVAIL" "$USAGE" "$MOUNT")

    if (( USAGE >= DISK_WARN_THRESHOLD )); then
        status_warn "$FORMATTED"
        DISK_WARNED=true
    else
        status_ok   "$FORMATTED"
    fi
done < <(df -h --output=source,size,used,avail,pcent,target 2>/dev/null \
         | grep -v "^Filesystem\|tmpfs\|udev\|overlay\|loop" \
         | grep -v "^$" \
         | sort -t'%' -k1 -rn)

$DISK_WARNED && status_warn "One or more partitions exceed ${DISK_WARN_THRESHOLD}% usage!"

# =============================================================================
# 5. NETWORK STATUS
# =============================================================================
section "NETWORK STATUS"

# Gather non-loopback IPv4 addresses
mapfile -t IP_ADDRS < <(ip -4 addr show 2>/dev/null \
    | awk '/inet / && !/127\.0\.0\.1/ {split($2,a,"/"); print a[1], "(" $NF ")"}')

if [[ ${#IP_ADDRS[@]} -eq 0 ]]; then
    status_warn "No non-loopback IPv4 addresses found"
else
    for addr in "${IP_ADDRS[@]}"; do
        info_line "IP Address: $addr"
    done
fi

# Default gateway
GW=$(ip route show default 2>/dev/null | awk '/default/ {print $3; exit}')
info_line "Gateway   : ${GW:-N/A}"

# DNS
DNS=$(grep "^nameserver" /etc/resolv.conf 2>/dev/null | awk '{print $2}' | head -1)
info_line "DNS       : ${DNS:-N/A}"

# Connectivity test
info_line ""
info_line "Testing connectivity to $PING_HOST …"
if ping -c 2 -W 3 "$PING_HOST" &>/dev/null; then
    RTT=$(ping -c 2 -W 3 "$PING_HOST" 2>/dev/null \
          | tail -1 | awk -F'/' '{print $5}')
    status_ok   "Internet  : Reachable  (avg RTT: ${RTT}ms)"
else
    status_fail "Internet  : UNREACHABLE (could not ping $PING_HOST)"
fi

# =============================================================================
# 6. RUNNING SERVICES
# =============================================================================
section "SERVICE STATUS"

if ! command -v systemctl &>/dev/null; then
    status_warn "systemctl not found — skipping service checks"
else
    for svc in "${SERVICES[@]}"; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            status_ok   "$(printf '%-12s' "$svc")  active (running)"
        elif systemctl list-unit-files --quiet "$svc.service" &>/dev/null; then
            status_warn "$(printf '%-12s' "$svc")  inactive / stopped"
        else
            info_line   "$(printf '%-12s' "$svc")  not installed"
        fi
    done
fi

# =============================================================================
# 7. LOAD AVERAGE
# =============================================================================
section "LOAD AVERAGE"

LOAD=$(uptime | awk -F'load average:' '{print $2}' | xargs)
LOAD1=$(echo "$LOAD" | cut -d',' -f1 | xargs)
info_line "Load Avg  : $LOAD  (1m / 5m / 15m)"

# Warn if 1-minute load > number of cores
if awk "BEGIN {exit !($LOAD1 > $CPU_CORES)}"; then
    status_warn "1-minute load (${LOAD1}) exceeds CPU core count (${CPU_CORES})"
else
    status_ok   "Load is within acceptable limits"
fi

# =============================================================================
# FOOTER
# =============================================================================
echo ""
REPORT+=$'\n'
check_log_writeable

# Write to log file
{
    echo "======================================================================"
    echo "  SYSTEM HEALTH REPORT — $TIMESTAMP"
    echo "======================================================================"
    echo "$REPORT"
} >> "$LOG_FILE" 2>/dev/null

if [[ $? -eq 0 ]]; then
    print_line "$C_GREEN" "  Report saved to: $LOG_FILE"
else
    print_line "$C_RED"   "  Could not write log to $LOG_FILE"
fi

print_line "$C_CYAN" "══════════════════════════════════════════════════════"
echo ""
