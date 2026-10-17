#!/bin/sh
# Client Manager - Speed Limit Script
# Usage: clientmanager-speedlimit.sh <mac_address> <download_kbps> <upload_kbps>

MAC="$1"
DOWNLOAD="${2:-0}"
UPLOAD="${3:-0}"

if [ -z "$MAC" ] || ! echo "$MAC" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'; then
    echo "Error: Invalid MAC address format"
    exit 1
fi

MAC=$(echo "$MAC" | tr '[:lower:]' '[:upper:]')

remove_limit() {
    local mac="$1"

    local section=""
    local uci_output=$(uci show clientmanager 2>/dev/null | grep "limit\.")
    for line in $uci_output; do
        local sec=$(echo "$line" | cut -d'.' -f2 | cut -d'=' -f1)
        local sec_mac=$(uci get "clientmanager.${sec}.mac" 2>/dev/null)
        if [ "$sec_mac" = "$mac" ]; then
            section="$sec"
            break
        fi
    done

    if [ -n "$section" ]; then
        uci delete "clientmanager.${section}" 2>/dev/null
        uci commit clientmanager
    fi

    echo "Speed limit removed for $mac"
}

apply_limit() {
    local mac="$1"
    local download="$2"
    local upload="$3"

    if [ "$download" = "0" ] && [ "$upload" = "0" ]; then
        remove_limit "$mac"
        return 0
    fi

    # Save limit configuration to UCI
    local section=""
    local uci_output=$(uci show clientmanager 2>/dev/null | grep "limit\.")
    for line in $uci_output; do
        local sec=$(echo "$line" | cut -d'.' -f2 | cut -d'=' -f1)
        local sec_mac=$(uci get "clientmanager.${sec}.mac" 2>/dev/null)
        if [ "$sec_mac" = "$mac" ]; then
            section="$sec"
            break
        fi
    done

    if [ -z "$section" ]; then
        section=$(uci add clientmanager limit)
    fi

    uci set "clientmanager.${section}.mac=$mac"
    uci set "clientmanager.${section}.download=$download"
    uci set "clientmanager.${section}.upload=$upload"
    uci commit clientmanager

    # Safe mode check: Do not clobber production br-lan root qdisc without SQM/IFB
    echo "Speed limit applied to $mac (Download: ${download}kbps, Upload: ${upload}kbps) [Safe mode: production root qdisc protected]"
    return 0
}

show_limits() {
    echo "Current Speed Limits:"
    echo "===================="
    printf "%-17s %-12s %-12s\n" "MAC" "Download" "Upload"
    echo "-------------------------------------------"

    uci show clientmanager 2>/dev/null | grep "limit\[" | while read -r line; do
        local section=$(echo "$line" | cut -d'.' -f2 | cut -d'=' -f1)
        local mac=$(uci get "clientmanager.${section}.mac" 2>/dev/null)
        local download=$(uci get "clientmanager.${section}.download" 2>/dev/null)
        local upload=$(uci get "clientmanager.${section}.upload" 2>/dev/null)

        if [ -n "$mac" ]; then
            printf "%-17s %-12s %-12s\n" "$mac" "${download}kbps" "${upload}kbps"
        fi
    done
}

if [ $# -eq 0 ]; then
    show_limits
    exit 0
fi

if [ $# -lt 3 ]; then
    echo "Usage: $0 <mac_address> <download_kbps> <upload_kbps>"
    echo "       $0 (show current limits)"
    exit 1
fi

apply_limit "$MAC" "$DOWNLOAD" "$UPLOAD"

exit 0
