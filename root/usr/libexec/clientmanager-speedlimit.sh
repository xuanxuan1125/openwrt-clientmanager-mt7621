#!/bin/sh
# Client Manager - QoS Speed Limit & Hardware Offload Bypass Engine
# Copyright (C) 2024-2026 xuanxuan1125 (MT7621 PPE + tc HTB optimization)
#
# Usage:
#   clientmanager-speedlimit.sh apply <mac> <download_kbps> <upload_kbps> [enabled: 1|0]
#   clientmanager-speedlimit.sh remove <mac>
#   clientmanager-speedlimit.sh enable <mac>
#   clientmanager-speedlimit.sh disable <mac>
#   clientmanager-speedlimit.sh restore
#   clientmanager-speedlimit.sh cleanup
#   clientmanager-speedlimit.sh status [mac]
#   clientmanager-speedlimit.sh healthcheck

LOG_TAG="clientmanager-speedlimit"
MODULES_DIR="/lib/modules/5.10.127"

log() {
    logger -t "$LOG_TAG" "$1"
    echo "[$LOG_TAG] $1"
}

# Safety check: Protect router and management PC
is_protected_target() {
    local mac="$1"
    local ip="$2"
    local mac_upper=$(echo "$mac" | tr 'a-z' 'A-Z')

    [ "$mac_upper" = "A0:36:BC:D2:36:0F" ] && return 0
    [ "$ip" = "192.168.6.237" ] && return 0
    [ "$ip" = "192.168.6.1" ] && return 0
    [ "$ip" = "192.168.8.1" ] && return 0
    [ "$ip" = "192.168.8.111" ] && return 0

    return 1
}

load_kernel_modules() {
    for mod in sch_htb cls_u32 cls_fw; do
        if ! lsmod | grep -q "$mod"; then
            if [ -f "${MODULES_DIR}/${mod}.ko" ]; then
                insmod "${MODULES_DIR}/${mod}.ko" 2>/dev/null
            elif command -v modprobe >/dev/null 2>&1; then
                modprobe "$mod" 2>/dev/null
            fi
        fi
    done
}

get_ipv4_by_mac() {
    local mac="$1"
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
    local ip=""

    # 1. ARP table
    ip=$(cat /proc/net/arp 2>/dev/null | grep -i "$mac_lower" | awk '{print $1}' | head -1)
    if [ -n "$ip" ] && [ "$ip" != "0.0.0.0" ]; then
        echo "$ip"
        return 0
    fi

    # 2. DHCP leases
    ip=$(cat /tmp/dhcp.leases 2>/dev/null | grep -i "$mac_lower" | awk '{print $3}' | head -1)
    if [ -n "$ip" ]; then
        echo "$ip"
        return 0
    fi

    # 3. ip neigh
    ip=$(ip neigh show dev br-lan 2>/dev/null | grep -i "$mac_lower" | grep -v ":" | awk '{print $1}' | head -1)
    if [ -n "$ip" ]; then
        echo "$ip"
        return 0
    fi

    # 4. Traffic database fallback (for recently active or sleeping clients)
    ip=$(grep -i "^$mac_lower|" /etc/clientmanager/traffic.db 2>/dev/null | cut -d'|' -f2 | head -1)
    if [ -n "$ip" ] && [ "$ip" != "-" ] && [ "$ip" != "0.0.0.0" ]; then
        echo "$ip"
        return 0
    fi

    return 1
}

get_ipv6_by_mac() {
    local mac="$1"
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
    # Extract global unicast addresses (2000::/3)
    local v6_list=$(ip -6 neigh show dev br-lan 2>/dev/null | grep -i "$mac_lower" | grep -E '^[23]' | awk '{print $1}')
    if [ -z "$v6_list" ]; then
        # Traffic database fallback
        local db_v6=$(grep -i "^$mac_lower|" /etc/clientmanager/traffic.db 2>/dev/null | cut -d'|' -f8 | head -1)
        if [ -n "$db_v6" ] && [ "$db_v6" != "-" ]; then
            v6_list="$db_v6"
        fi
    fi
    echo "$v6_list"
}

cleanup_kernel() {
    # 1. Remove tc qdiscs on br-lan and wan
    tc qdisc del dev br-lan root 2>/dev/null
    tc qdisc del dev wan root 2>/dev/null

    # 2. Clean iptables / ip6tables mangle mark chain
    iptables -t mangle -D PREROUTING -j CLIENTMGR_MARK 2>/dev/null
    iptables -t mangle -F CLIENTMGR_MARK 2>/dev/null
    iptables -t mangle -X CLIENTMGR_MARK 2>/dev/null

    ip6tables -t mangle -D PREROUTING -j CLIENTMGR_MARK 2>/dev/null
    ip6tables -t mangle -F CLIENTMGR_MARK 2>/dev/null
    ip6tables -t mangle -X CLIENTMGR_MARK 2>/dev/null

    # 3. Restore unconditional flow offloading rule if custom rules present
    local handles=$(nft -a list chain inet fw4 forward 2>/dev/null | grep -E 'clientmanager_qos_v[46]' | sed -n 's/.*handle \([0-9]*\).*/\1/p')
    if [ -n "$handles" ]; then
        for h in $handles; do
            nft delete rule inet fw4 forward handle "$h" 2>/dev/null
        done
        # Ensure default rule exists
        if ! nft -a list chain inet fw4 forward 2>/dev/null | grep -q 'flow add @ft'; then
            nft insert rule inet fw4 forward meta l4proto '{ tcp, udp }' flow add @ft 2>/dev/null
        fi
    fi

    # 4. Remove nft exclusion sets
    nft delete set inet fw4 qos_exclude_v4 2>/dev/null
    nft delete set inet fw4 qos_exclude_v6 2>/dev/null

    rm -f /var/run/clientmanager_speedlimit_active 2>/dev/null
    log "Kernel QoS queues and offload bypass rules cleaned up."
}

sync_kernel() {
    # Read all active limits from UCI
    local active_count=0
    local limits_data=""

    local uci_sections=$(uci show clientmanager 2>/dev/null | grep "=limit$" | cut -d'.' -f2 | cut -d'=' -f1 | sort -u)
    for sec in $uci_sections; do
        local mac=$(uci get "clientmanager.${sec}.mac" 2>/dev/null)
        local dl=$(uci get "clientmanager.${sec}.download" 2>/dev/null || echo 0)
        local ul=$(uci get "clientmanager.${sec}.upload" 2>/dev/null || echo 0)
        local en=$(uci get "clientmanager.${sec}.enabled" 2>/dev/null || echo 0)

        [ -z "$mac" ] && continue
        [ "$en" != "1" ] && continue
        [ "$dl" -le 0 ] && [ "$ul" -le 0 ] && continue

        local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
        limits_data="${limits_data}${mac_lower}|${dl}|${ul} "
        active_count=$((active_count + 1))
    done

    if [ "$active_count" -eq 0 ]; then
        cleanup_kernel
        return 0
    fi

    load_kernel_modules

    # 1. Initialize TC on br-lan (download shaping)
    tc qdisc del dev br-lan root 2>/dev/null
    tc qdisc add dev br-lan root handle 1: htb default 1
    tc class add dev br-lan parent 1: classid 1:1 htb rate 1000mbit ceil 1000mbit

    # 2. Initialize TC on wan (upload shaping)
    tc qdisc del dev wan root 2>/dev/null
    tc qdisc add dev wan root handle 1: htb default 1
    tc class add dev wan parent 1: classid 1:1 htb rate 1000mbit ceil 1000mbit

    # 3. Initialize iptables / ip6tables mangle mark chain
    iptables -t mangle -D PREROUTING -j CLIENTMGR_MARK 2>/dev/null
    iptables -t mangle -F CLIENTMGR_MARK 2>/dev/null
    iptables -t mangle -X CLIENTMGR_MARK 2>/dev/null
    iptables -t mangle -N CLIENTMGR_MARK 2>/dev/null
    iptables -t mangle -I PREROUTING 1 -j CLIENTMGR_MARK 2>/dev/null

    ip6tables -t mangle -D PREROUTING -j CLIENTMGR_MARK 2>/dev/null
    ip6tables -t mangle -F CLIENTMGR_MARK 2>/dev/null
    ip6tables -t mangle -X CLIENTMGR_MARK 2>/dev/null
    ip6tables -t mangle -N CLIENTMGR_MARK 2>/dev/null
    ip6tables -t mangle -I PREROUTING 1 -j CLIENTMGR_MARK 2>/dev/null

    # 4. Prepare nftables exclusion sets
    nft add set inet fw4 qos_exclude_v4 '{ type ipv4_addr; }' 2>/dev/null
    nft flush set inet fw4 qos_exclude_v4 2>/dev/null
    nft add set inet fw4 qos_exclude_v6 '{ type ipv6_addr; }' 2>/dev/null
    nft flush set inet fw4 qos_exclude_v6 2>/dev/null

    # 5. Populate rules for each active device
    local dev_idx=10
    for item in $limits_data; do
        local mac=$(echo "$item" | cut -d'|' -f1)
        local dl=$(echo "$item" | cut -d'|' -f2)
        local ul=$(echo "$item" | cut -d'|' -f3)

        local ipv4=$(get_ipv4_by_mac "$mac")
        if is_protected_target "$mac" "$ipv4"; then
            log "Notice: Skipping protected target ($mac / $ipv4)"
            continue
        fi

        local classid="1:$dev_idx"
        local mark_hex=$(printf "0x%x" "$dev_idx")

        # Download HTB class on br-lan
        if [ "$dl" -gt 0 ]; then
            tc class add dev br-lan parent 1: classid "$classid" htb rate "${dl}kbit" ceil "${dl}kbit"
        fi

        # Upload HTB class on wan
        if [ "$ul" -gt 0 ]; then
            tc class add dev wan parent 1: classid "$classid" htb rate "${ul}kbit" ceil "${ul}kbit"
        fi

        # Process IPv4
        if [ -n "$ipv4" ]; then
            nft add element inet fw4 qos_exclude_v4 "{ $ipv4 }" 2>/dev/null
            iptables -t mangle -A CLIENTMGR_MARK -s "$ipv4" -j MARK --set-mark "$mark_hex" 2>/dev/null

            if [ "$dl" -gt 0 ]; then
                tc filter add dev br-lan protocol ip parent 1: prio 1 u32 match ip dst "$ipv4" flowid "$classid" 2>/dev/null
            fi
            if [ "$ul" -gt 0 ]; then
                tc filter add dev wan parent 1: protocol ip prio 1 handle "$mark_hex" fw flowid "$classid" 2>/dev/null
            fi
        fi

        # Process IPv6
        local ipv6_list=$(get_ipv6_by_mac "$mac")
        for v6 in $ipv6_list; do
            nft add element inet fw4 qos_exclude_v6 "{ $v6 }" 2>/dev/null
            ip6tables -t mangle -A CLIENTMGR_MARK -s "$v6" -j MARK --set-mark "$mark_hex" 2>/dev/null
            ip6tables -t mangle -A CLIENTMGR_MARK -d "$v6" -j MARK --set-mark "$mark_hex" 2>/dev/null
        done

        if [ -n "$ipv6_list" ]; then
            if [ "$dl" -gt 0 ]; then
                tc filter add dev br-lan protocol ipv6 parent 1: prio 2 handle "$mark_hex" fw flowid "$classid" 2>/dev/null
            fi
            if [ "$ul" -gt 0 ]; then
                tc filter add dev wan parent 1: protocol ipv6 prio 2 handle "$mark_hex" fw flowid "$classid" 2>/dev/null
            fi
        fi

        dev_idx=$((dev_idx + 1))
    done

    # 6. Install selective flow offloading rules in inet fw4 forward
    local has_custom=$(nft -a list chain inet fw4 forward 2>/dev/null | grep 'clientmanager_qos_v4')
    if [ -z "$has_custom" ]; then
        local orig_handle=$(nft -a list chain inet fw4 forward 2>/dev/null | grep 'flow add @ft' | sed -n 's/.*handle \([0-9]*\).*/\1/p' | head -1)
        if [ -n "$orig_handle" ]; then
            nft insert rule inet fw4 forward position "$orig_handle" meta nfproto ipv4 meta l4proto '{ tcp, udp }' ip saddr != @qos_exclude_v4 ip daddr != @qos_exclude_v4 flow add @ft comment "clientmanager_qos_v4" 2>/dev/null
            nft insert rule inet fw4 forward position "$orig_handle" meta nfproto ipv6 meta l4proto '{ tcp, udp }' ip6 saddr != @qos_exclude_v6 ip6 daddr != @qos_exclude_v6 flow add @ft comment "clientmanager_qos_v6" 2>/dev/null
            nft delete rule inet fw4 forward handle "$orig_handle" 2>/dev/null
            log "Installed selective flow offload exclusion rules into inet fw4 forward."
        fi
    fi

    touch /var/run/clientmanager_speedlimit_active
    log "Kernel QoS and offload bypass synchronized for $active_count active client(s)."
    return 0
}

find_section_by_mac() {
    local mac="$1"
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
    local uci_sections=$(uci show clientmanager 2>/dev/null | grep "=limit$" | cut -d'.' -f2 | cut -d'=' -f1 | sort -u)
    for sec in $uci_sections; do
        local sec_mac=$(uci get "clientmanager.${sec}.mac" 2>/dev/null | tr 'A-Z' 'a-z')
        if [ "$sec_mac" = "$mac_lower" ]; then
            echo "$sec"
            return 0
        fi
    done
    return 1
}

apply_limit() {
    local mac="$1"
    local download="${2:-0}"
    local upload="${3:-0}"
    local enabled="${4:-1}"

    if [ -z "$mac" ] || ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'; then
        echo "Error: Invalid MAC address format"
        return 1
    fi

    local mac_upper=$(echo "$mac" | tr 'a-z' 'A-Z')
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
    local ipv4=$(get_ipv4_by_mac "$mac")

    if is_protected_target "$mac_upper" "$ipv4"; then
        echo "Error: Cannot apply speed limit to protected management host or gateway ($mac_upper)"
        return 1
    fi

    # If speed is 0 and 0, disable or remove
    if [ "$download" = "0" ] && [ "$upload" = "0" ]; then
        remove_limit "$mac"
        return 0
    fi

    local sec=$(find_section_by_mac "$mac")
    if [ -z "$sec" ]; then
        sec=$(uci add clientmanager limit)
    fi

    uci set "clientmanager.${sec}.mac=$mac_lower"
    uci set "clientmanager.${sec}.download=$download"
    uci set "clientmanager.${sec}.upload=$upload"
    uci set "clientmanager.${sec}.enabled=$enabled"
    uci commit clientmanager

    sync_kernel

    if [ "$enabled" = "1" ]; then
        echo "Speed limit active for $mac_upper (Download: ${download}kbps, Upload: ${upload}kbps) [QoS active, PPE offload excluded]"
    else
        echo "Speed limit saved for $mac_upper (Download: ${download}kbps, Upload: ${upload}kbps) [Saved only, disabled in kernel]"
    fi
    return 0
}

remove_limit() {
    local mac="$1"
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
    local uci_sections=$(uci show clientmanager 2>/dev/null | grep "=limit$" | cut -d'.' -f2 | cut -d'=' -f1 | sort -u)
    local found=0

    for sec in $uci_sections; do
        local sec_mac=$(uci get "clientmanager.${sec}.mac" 2>/dev/null | tr 'A-Z' 'a-z')
        if [ "$sec_mac" = "$mac_lower" ]; then
            uci delete "clientmanager.${sec}" 2>/dev/null
            found=1
        fi
    done

    if [ "$found" -eq 1 ]; then
        uci commit clientmanager
    fi

    sync_kernel
    echo "Speed limit removed for $mac"
    return 0
}

enable_limit() {
    local mac="$1"
    local sec=$(find_section_by_mac "$mac")
    if [ -n "$sec" ]; then
        uci set "clientmanager.${sec}.enabled=1"
        uci commit clientmanager
        sync_kernel
        echo "Speed limit enabled for $mac"
        return 0
    else
        echo "Error: No limit configuration found for $mac"
        return 1
    fi
}

disable_limit() {
    local mac="$1"
    local sec=$(find_section_by_mac "$mac")
    if [ -n "$sec" ]; then
        uci set "clientmanager.${sec}.enabled=0"
        uci commit clientmanager
        sync_kernel
        echo "Speed limit disabled for $mac"
        return 0
    else
        echo "Error: No limit configuration found for $mac"
        return 1
    fi
}

healthcheck() {
    local active_uci=$(uci show clientmanager 2>/dev/null | grep "\.enabled='1'" | wc -l)
    if [ "$active_uci" -gt 0 ]; then
        local has_nft=$(nft -a list chain inet fw4 forward 2>/dev/null | grep 'clientmanager_qos_v4')
        local has_tc=$(tc qdisc show dev br-lan 2>/dev/null | grep htb)
        if [ -z "$has_nft" ] || [ -z "$has_tc" ]; then
            log "Healthcheck: Missing QoS or bypass rules detected! Restoring..."
            sync_kernel
            return 1
        fi
    fi
    return 0
}

show_status() {
    local query_mac="$1"
    echo "ClientManager QoS Speed Limit Status:"
    echo "====================================="
    printf "%-17s %-10s %-10s %-10s %-15s\n" "MAC" "Download" "Upload" "Status" "Kernel Active"
    echo "-------------------------------------------------------------"

    local uci_sections=$(uci show clientmanager 2>/dev/null | grep "=limit$" | cut -d'.' -f2 | cut -d'=' -f1 | sort -u)
    for sec in $uci_sections; do
        local mac=$(uci get "clientmanager.${sec}.mac" 2>/dev/null)
        local dl=$(uci get "clientmanager.${sec}.download" 2>/dev/null || echo 0)
        local ul=$(uci get "clientmanager.${sec}.upload" 2>/dev/null || echo 0)
        local en=$(uci get "clientmanager.${sec}.enabled" 2>/dev/null || echo 0)

        [ -z "$mac" ] && continue
        if [ -n "$query_mac" ] && [ "$(echo "$mac" | tr 'A-Z' 'a-z')" != "$(echo "$query_mac" | tr 'A-Z' 'a-z')" ]; then
            continue
        fi

        local status_str="Disabled"
        [ "$en" = "1" ] && status_str="Enabled"

        local k_active="No"
        if [ "$en" = "1" ] && [ -f /var/run/clientmanager_speedlimit_active ]; then
            k_active="Yes (HTB+Bypass)"
        fi

        printf "%-17s %-10s %-10s %-10s %-15s\n" "$mac" "${dl}kbps" "${ul}kbps" "$status_str" "$k_active"
    done

    echo ""
    echo "TC Classes (br-lan download):"
    tc class show dev br-lan 2>/dev/null | grep -E 'class htb'
    echo "TC Classes (wan upload):"
    tc class show dev wan 2>/dev/null | grep -E 'class htb'
    echo ""
    echo "Flow Offload Exclusions (IPv4):"
    nft list set inet fw4 qos_exclude_v4 2>/dev/null
    echo "Flow Offload Exclusions (IPv6):"
    nft list set inet fw4 qos_exclude_v6 2>/dev/null
}

case "$1" in
    apply)
        apply_limit "$2" "$3" "$4" "$5"
        ;;
    remove)
        remove_limit "$2"
        ;;
    enable)
        enable_limit "$2"
        ;;
    disable)
        disable_limit "$2"
        ;;
    restore)
        sync_kernel
        ;;
    cleanup)
        cleanup_kernel
        ;;
    healthcheck)
        healthcheck
        ;;
    status)
        show_status "$2"
        ;;
    *)
        if [ $# -ge 3 ]; then
            apply_limit "$1" "$2" "$3" "$4"
        elif [ $# -eq 0 ]; then
            show_status
        else
            echo "Usage: $0 {apply <mac> <dl_kbps> <ul_kbps> [enabled]|remove <mac>|enable <mac>|disable <mac>|restore|cleanup|status [mac]|healthcheck}"
            exit 1
        fi
        ;;
esac

exit 0
