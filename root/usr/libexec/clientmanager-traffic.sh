#!/bin/sh
# Client Manager - Traffic Monitoring Script
# Usage: clientmanager-traffic.sh [action] [parameters]
# Actions: collect, stats, reset, device, cleanup, realtime, track_online

DATA_DIR="/etc/clientmanager"
TRAFFIC_FILE="$DATA_DIR/traffic.db"
ONLINE_FILE="$DATA_DIR/online.db"
SPEED_FILE="$DATA_DIR/speed.db"
PREV_FILE="$DATA_DIR/.speed_prev"
ACTION="${1:-collect}"

mkdir -p "$DATA_DIR"

init_db() {
    if [ ! -f "$TRAFFIC_FILE" ]; then
        echo "# Client Manager Traffic Database" > "$TRAFFIC_FILE"
        echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6" >> "$TRAFFIC_FILE"
    fi
}

ensure_accounting_rules() {
    if ! iptables -L CLIENTMGR_ACCT -n >/dev/null 2>&1; then
        iptables -N CLIENTMGR_ACCT 2>/dev/null
        iptables -I FORWARD 1 -j CLIENTMGR_ACCT 2>/dev/null
    fi
}

add_accounting_rule() {
    local mac="$1"
    local ip="$2"

    [ -z "$mac" ] || [ -z "$ip" ] && return 1

    # Download accounting: WAN to LAN client IP
    if ! iptables -C CLIENTMGR_ACCT -d "$ip" -m comment --comment "CM_DL_${mac}" -j RETURN 2>/dev/null; then
        iptables -A CLIENTMGR_ACCT -d "$ip" -m comment --comment "CM_DL_${mac}" -j RETURN 2>/dev/null
    fi

    # Upload accounting: LAN client IP to WAN
    if ! iptables -C CLIENTMGR_ACCT -s "$ip" -m comment --comment "CM_UL_${mac}" -j RETURN 2>/dev/null; then
        iptables -A CLIENTMGR_ACCT -s "$ip" -m comment --comment "CM_UL_${mac}" -j RETURN 2>/dev/null
    fi

    return 0
}

get_traffic_for_device() {
    local mac="$1"
    local ip="$2"
    local download=0
    local upload=0

    if [ -n "$mac" ]; then
        download=$(iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null | grep -F "CM_DL_${mac}" | head -1 | awk '{print $2}')
        [ -z "$download" ] && download=0

        upload=$(iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null | grep -F "CM_UL_${mac}" | head -1 | awk '{print $2}')
        [ -z "$upload" ] && upload=0
    fi

    echo "$download $upload"
}

get_ipv6_for_mac() {
    local mac="$1"
    local mac_lower=$(echo "$mac" | tr '[:upper:]' '[:lower:]')
    local ipv6=""

    # Prefer global unicast (2xxx / 3xxx) from neighbor table
    ipv6=$(ip -6 neigh show dev br-lan 2>/dev/null | grep -i "$mac_lower" | grep -E '^2[0-9a-fA-F]|^3[0-9a-fA-F]' | grep -v 'FAILED' | head -1 | awk '{print $1}')
    if [ -z "$ipv6" ]; then
        ipv6=$(ip -6 neigh show dev br-lan 2>/dev/null | grep -i "$mac_lower" | grep -v 'FAILED' | head -1 | awk '{print $1}')
    fi

    echo "${ipv6:--}"
}

collect_traffic() {
    init_db
    ensure_accounting_rules

    local temp_file=$(mktemp)
    local current_time=$(date '+%Y-%m-%d %H:%M:%S')

    while read -r line; do
        local ip=$(echo "$line" | awk '{print $1}')
        local mac=$(echo "$line" | awk '{print $4}' | tr '[:lower:]' '[:upper:]')
        local flags=$(echo "$line" | awk '{print $3}')

        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue

        local hostname=$(grep -i "$mac" /tmp/dhcp.leases 2>/dev/null | awk '{print $4}')
        [ -z "$hostname" ] || [ "$hostname" = "*" ] && hostname="Unknown"

        local ipv6=$(get_ipv6_for_mac "$mac")

        add_accounting_rule "$mac" "$ip"

        local traffic=$(get_traffic_for_device "$mac" "$ip")
        local new_download=$(echo "$traffic" | awk '{print $1}')
        local new_upload=$(echo "$traffic" | awk '{print $2}')

        local existing=$(grep -i "^${mac}|" "$TRAFFIC_FILE" 2>/dev/null | tail -1)
        local total_download=$new_download
        local total_upload=$new_upload
        local first_seen="$current_time"

        if [ -n "$existing" ]; then
            local old_download=$(echo "$existing" | cut -d'|' -f4)
            local old_upload=$(echo "$existing" | cut -d'|' -f5)
            local old_first_seen=$(echo "$existing" | cut -d'|' -f7)
            [ -n "$old_first_seen" ] && first_seen="$old_first_seen"

            # Monotonic cumulative traffic accounting
            if [ -n "$old_download" ] && [ "$old_download" -gt 0 ] 2>/dev/null; then
                if [ "$new_download" -ge "$old_download" ] 2>/dev/null; then
                    total_download=$new_download
                else
                    total_download=$((old_download + new_download))
                fi
            fi

            if [ -n "$old_upload" ] && [ "$old_upload" -gt 0 ] 2>/dev/null; then
                if [ "$new_upload" -ge "$old_upload" ] 2>/dev/null; then
                    total_upload=$new_upload
                else
                    total_upload=$((old_upload + new_upload))
                fi
            fi
        fi

        echo "$mac|$ip|$hostname|$total_download|$total_upload|$current_time|$first_seen|$ipv6" >> "$temp_file"
    done < /proc/net/arp

    echo "# Client Manager Traffic Database" > "$TRAFFIC_FILE"
    echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6" >> "$TRAFFIC_FILE"
    cat "$temp_file" >> "$TRAFFIC_FILE"
    rm -f "$temp_file"
}

track_online() {
    local current_ts=$(date '+%s')
    local current_arp=$(mktemp)
    local prev_online=$(mktemp)

    grep -v '^#' "$ONLINE_FILE" 2>/dev/null | while IFS='|' read -r mac start_ts end_ts; do
        [ -z "$mac" ] && continue
        echo "$mac|$start_ts|$end_ts" >> "$prev_online"
    done

    cat /proc/net/arp 2>/dev/null | while read -r line; do
        local mac=$(echo "$line" | awk '{print $4}')
        local flags=$(echo "$line" | awk '{print $3}')

        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue

        local is_online="0"
        [ "$flags" = "0x2" ] || [ "$flags" = "0x6" ] && is_online="1"

        local mac_upper=$(echo "$mac" | tr '[:lower:]' '[:upper:]')

        if [ "$is_online" = "1" ]; then
            local existing_start=$(grep "^${mac_upper}|" "$prev_online" 2>/dev/null | tail -1 | cut -d'|' -f2)
            if [ -n "$existing_start" ] && [ "$existing_start" != "" ]; then
                echo "${mac_upper}|${existing_start}|${current_ts}"
            else
                echo "${mac_upper}|${current_ts}|${current_ts}"
            fi
        fi
    done > "$current_arp"

    while IFS='|' read -r mac start_ts end_ts; do
        [ -z "$mac" ] && continue
        if ! grep -q "^${mac}|" "$current_arp" 2>/dev/null; then
            echo "${mac}|${start_ts}|${end_ts}"
        fi
    done < "$prev_online" >> "$current_arp"

    cat "$current_arp" > "$ONLINE_FILE"
    rm -f "$current_arp" "$prev_online"
}

get_realtime_speed() {
    ensure_accounting_rules

    local current_ts=$(date '+%s')
    local cur_data=$(mktemp)
    local iptables_dump=$(iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null)

    echo "{"
    echo "  \"devices\": ["

    local first=1

    while read -r line; do
        local ip=$(echo "$line" | awk '{print $1}')
        local mac=$(echo "$line" | awk '{print $4}' | tr '[:lower:]' '[:upper:]')
        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue

        local hostname=$(grep -i "$mac" /tmp/dhcp.leases 2>/dev/null | awk '{print $4}')
        [ -z "$hostname" ] || [ "$hostname" = "*" ] && hostname="Unknown"

        local live_dl=$(echo "$iptables_dump" | grep -F "CM_DL_${mac}" | head -1 | awk '{print $2}')
        local live_ul=$(echo "$iptables_dump" | grep -F "CM_UL_${mac}" | head -1 | awk '{print $2}')
        [ -z "$live_dl" ] && live_dl=0
        [ -z "$live_ul" ] && live_ul=0

        echo "$mac|$ip|$live_dl|$live_ul|$current_ts" >> "$cur_data"

        local dl_speed=0
        local ul_speed=0

        if [ -f "$PREV_FILE" ]; then
            local prev_line=$(grep "^${mac}|" "$PREV_FILE" 2>/dev/null | tail -1)
            if [ -n "$prev_line" ]; then
                local prev_dl=$(echo "$prev_line" | cut -d'|' -f3)
                local prev_ul=$(echo "$prev_line" | cut -d'|' -f4)
                local prev_ts=$(echo "$prev_line" | cut -d'|' -f5)
                local time_diff=$((current_ts - prev_ts))

                if [ "$time_diff" -gt 0 ] 2>/dev/null; then
                    if [ "$live_dl" -ge "$prev_dl" ] 2>/dev/null; then
                        dl_speed=$(( (live_dl - prev_dl) / time_diff ))
                    else
                        dl_speed=$(( live_dl / time_diff ))
                    fi

                    if [ "$live_ul" -ge "$prev_ul" ] 2>/dev/null; then
                        ul_speed=$(( (live_ul - prev_ul) / time_diff ))
                    else
                        ul_speed=$(( live_ul / time_diff ))
                    fi

                    [ "$dl_speed" -lt 0 ] && dl_speed=0
                    [ "$ul_speed" -lt 0 ] && ul_speed=0
                fi
            fi
        fi

        # Get cumulative totals from db
        local db_line=$(grep -i "^${mac}|" "$TRAFFIC_FILE" 2>/dev/null | tail -1)
        local total_dl=0
        local total_ul=0
        if [ -n "$db_line" ]; then
            total_dl=$(echo "$db_line" | cut -d'|' -f4)
            total_ul=$(echo "$db_line" | cut -d'|' -f5)
        fi
        [ "$total_dl" -lt "$live_dl" ] 2>/dev/null && total_dl=$live_dl
        [ "$total_ul" -lt "$live_ul" ] 2>/dev/null && total_ul=$live_ul

        if [ $first -eq 0 ]; then
            echo ","
        fi
        first=0

        hostname=$(echo "$hostname" | sed 's/"/\\"/g')

        echo -n "    {"
        echo -n "\"mac\":\"$mac\","
        echo -n "\"ip\":\"$ip\","
        echo -n "\"hostname\":\"$hostname\","
        echo -n "\"download_speed\":$dl_speed,"
        echo -n "\"upload_speed\":$ul_speed,"
        echo -n "\"total_download\":$total_dl,"
        echo -n "\"total_upload\":$total_ul"
        echo -n "}"

    done < /proc/net/arp

    echo ""
    echo "  ],"
    echo "  \"timestamp\": $current_ts"
    echo "}"

    cat "$cur_data" > "$PREV_FILE"
    rm -f "$cur_data"
}

get_stats() {
    init_db

    local format="${2:-text}"

    if [ "$format" = "json" ]; then
        echo "{"
        echo "  \"devices\": ["

        local first=1
        while IFS='|' read -r mac ip hostname download upload last_seen first_seen ipv6; do
            [ -z "$mac" ] && continue
            [ "${mac:0:1}" = "#" ] && continue

            if [ $first -eq 0 ]; then
                echo ","
            fi
            first=0

            hostname=$(echo "$hostname" | sed 's/"/\\"/g')
            last_seen=$(echo "$last_seen" | sed 's/"/\\"/g')
            ipv6=$(echo "${ipv6:--}" | sed 's/"/\\"/g')

            echo -n "    {"
            echo -n "\"mac\":\"$mac\","
            echo -n "\"ip\":\"$ip\","
            echo -n "\"hostname\":\"$hostname\","
            echo -n "\"download\":${download:-0},"
            echo -n "\"upload\":${upload:-0},"
            echo -n "\"last_seen\":\"$last_seen\","
            echo -n "\"ipv6\":\"$ipv6\""
            echo -n "}"
        done < "$TRAFFIC_FILE"

        echo ""
        echo "  ]"
        echo "}"
    else
        printf "%-17s %-15s %-20s %12s %12s %-20s %s\n" "MAC" "IP" "Hostname" "Download" "Upload" "IPv6" "Last Seen"
        echo "---------------------------------------------------------------------------------------------------------------"

        while IFS='|' read -r mac ip hostname download upload last_seen first_seen ipv6; do
            [ -z "$mac" ] && continue
            [ "${mac:0:1}" = "#" ] && continue

            printf "%-17s %-15s %-20s %12s %12s %-20s %s\n" "$mac" "$ip" "$hostname" "$download" "$upload" "${ipv6:--}" "$last_seen"
        done < "$TRAFFIC_FILE"
    fi
}

reset_stats() {
    rm -f "$TRAFFIC_FILE"
    rm -f "$SPEED_FILE"
    rm -f "$PREV_FILE"
    init_db
    iptables -F CLIENTMGR_ACCT 2>/dev/null
    echo "Traffic statistics reset successfully"
}

get_device_traffic() {
    local mac="$1"
    mac=$(echo "$mac" | tr '[:lower:]' '[:upper:]')
    grep -i "^$mac|" "$TRAFFIC_FILE" 2>/dev/null
}

cleanup_old_data() {
    init_db

    local retention_days="${2:-30}"
    local cutoff_time=$(date -d "-${retention_days} days" '+%s' 2>/dev/null)

    if [ -z "$cutoff_time" ]; then
        cutoff_time=$(date -v-${retention_days}d '+%s' 2>/dev/null)
    fi

    if [ -z "$cutoff_time" ]; then
        echo "Warning: Cannot calculate cutoff date, skipping cleanup"
        return 1
    fi

    local temp_file=$(mktemp)
    echo "# Client Manager Traffic Database" > "$temp_file"
    echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6" >> "$temp_file"

    while IFS='|' read -r mac ip hostname download upload last_seen first_seen ipv6; do
        [ -z "$mac" ] && continue
        [ "${mac:0:1}" = "#" ] && continue

        local last_ts=$(date -d "$last_seen" '+%s' 2>/dev/null)
        if [ -n "$last_ts" ] && [ "$last_ts" -lt "$cutoff_time" ] 2>/dev/null; then
            continue
        fi

        echo "$mac|$ip|$hostname|$download|$upload|$last_seen|$first_seen|${ipv6:--}" >> "$temp_file"
    done < "$TRAFFIC_FILE"

    cat "$temp_file" > "$TRAFFIC_FILE"
    rm -f "$temp_file"

    echo "Cleaned up data older than $retention_days days"
}

case "$ACTION" in
    collect)
        collect_traffic
        track_online
        ;;
    stats)
        get_stats "$@"
        ;;
    reset)
        reset_stats
        ;;
    device)
        get_device_traffic "$2"
        ;;
    cleanup)
        cleanup_old_data "$@"
        ;;
    realtime)
        get_realtime_speed
        ;;
    track_online)
        track_online
        ;;
    *)
        echo "Usage: $0 [collect|stats [json]|reset|device <mac>|cleanup [days]|realtime|track_online]"
        exit 1
        ;;
esac

exit 0
