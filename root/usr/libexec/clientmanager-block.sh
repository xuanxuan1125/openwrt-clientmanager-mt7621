#!/bin/sh
# Client Manager - Device Blocking Script
# Usage: clientmanager-block.sh <mac_address> [action]
# Actions: block, unblock, check, restore

if [ "$1" = "restore" ]; then
    ACTION="restore"
    MAC=""
else
    MAC="$1"
    ACTION="${2:-block}"
fi

if [ -n "$MAC" ]; then
    if ! echo "$MAC" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'; then
        echo "Error: Invalid MAC address format"
        exit 1
    fi
    MAC=$(echo "$MAC" | tr '[:lower:]' '[:upper:]')
fi

get_ip_by_mac() {
    local mac="$1"
    cat /proc/net/arp 2>/dev/null | grep -i "$mac" | awk '{print $1}' | head -1
}

ensure_block_chain() {
    if ! iptables -L CLIENTMGR_BLOCK -n >/dev/null 2>&1; then
        iptables -N CLIENTMGR_BLOCK 2>/dev/null
        iptables -I FORWARD 1 -j CLIENTMGR_BLOCK 2>/dev/null
        iptables -I INPUT 1 -j CLIENTMGR_BLOCK 2>/dev/null
    fi
}

is_protected_target() {
    local mac="$1"
    local ip="$2"

    [ "$mac" = "A0:36:BC:D2:36:0F" ] && return 0
    [ "$ip" = "192.168.6.237" ] && return 0
    [ "$ip" = "192.168.6.1" ] && return 0
    [ "$ip" = "192.168.8.1" ] && return 0

    return 1
}

block_device() {
    local mac="$1"
    local ip=$(get_ip_by_mac "$mac")

    if is_protected_target "$mac" "$ip"; then
        echo "Error: Cannot block protected management computer or gateway ($mac / $ip)"
        return 1
    fi

    ensure_block_chain

    if iptables -C CLIENTMGR_BLOCK -m mac --mac-source "$mac" -j DROP 2>/dev/null; then
        echo "Device $mac is already blocked"
        return 0
    fi

    iptables -I CLIENTMGR_BLOCK 1 -m mac --mac-source "$mac" -j DROP 2>/dev/null

    if [ -n "$ip" ]; then
        iptables -I CLIENTMGR_BLOCK 1 -s "$ip" -j DROP 2>/dev/null
        iptables -I CLIENTMGR_BLOCK 1 -d "$ip" -j DROP 2>/dev/null
    fi

    # Update UCI list
    local existing=$(uci get_list clientmanager.global.blocked 2>/dev/null | grep -i "$mac")
    if [ -z "$existing" ]; then
        uci add_list clientmanager.global.blocked="$mac"
        uci commit clientmanager
    fi

    echo "Device $mac blocked successfully"
    return 0
}

unblock_device() {
    local mac="$1"
    local ip=$(get_ip_by_mac "$mac")

    ensure_block_chain

    iptables -D CLIENTMGR_BLOCK -m mac --mac-source "$mac" -j DROP 2>/dev/null

    if [ -n "$ip" ]; then
        iptables -D CLIENTMGR_BLOCK -s "$ip" -j DROP 2>/dev/null
        iptables -D CLIENTMGR_BLOCK -d "$ip" -j DROP 2>/dev/null
    fi

    uci del_list clientmanager.global.blocked="$mac" 2>/dev/null
    uci commit clientmanager

    echo "Device $mac unblocked successfully"
    return 0
}

check_device() {
    local mac="$1"
    ensure_block_chain

    if iptables -C CLIENTMGR_BLOCK -m mac --mac-source "$mac" -j DROP 2>/dev/null; then
        echo "blocked"
    else
        echo "unblocked"
    fi
    return 0
}

restore_rules() {
    ensure_block_chain
    local blocked_list=$(uci get_list clientmanager.global.blocked 2>/dev/null)

    for mac in $blocked_list; do
        [ -z "$mac" ] && continue
        local ip=$(get_ip_by_mac "$mac")

        if is_protected_target "$mac" "$ip"; then
            continue
        fi

        if ! iptables -C CLIENTMGR_BLOCK -m mac --mac-source "$mac" -j DROP 2>/dev/null; then
            iptables -I CLIENTMGR_BLOCK 1 -m mac --mac-source "$mac" -j DROP 2>/dev/null
            if [ -n "$ip" ]; then
                iptables -I CLIENTMGR_BLOCK 1 -s "$ip" -j DROP 2>/dev/null
                iptables -I CLIENTMGR_BLOCK 1 -d "$ip" -j DROP 2>/dev/null
            fi
        fi
    done

    echo "Blocked device rules restored"
}

case "$ACTION" in
    block)
        block_device "$MAC"
        ;;
    unblock)
        unblock_device "$MAC"
        ;;
    check)
        check_device "$MAC"
        ;;
    restore)
        restore_rules
        ;;
    *)
        echo "Usage: $0 <mac_address> [block|unblock|check|restore]"
        exit 1
        ;;
esac

exit 0
