#!/bin/sh
# Client Manager - Traffic Monitoring Script
# Usage: clientmanager-traffic.sh [action] [parameters]
# Actions: collect, stats, reset, device, cleanup, realtime, track_online

DATA_DIR="/etc/clientmanager"
TRAFFIC_FILE="$DATA_DIR/traffic.db"
ONLINE_FILE="$DATA_DIR/online.db"
SPEED_FILE="$DATA_DIR/speed.db"
PREV_COUNTERS="$DATA_DIR/.prev_counters"
PREV_FILE="/tmp/.clientmanager_speed_prev"
ACTION="${1:-collect}"

mkdir -p "$DATA_DIR"

init_db() {
    if [ ! -f "$TRAFFIC_FILE" ]; then
        echo "# Client Manager Traffic Database" > "$TRAFFIC_FILE"
        echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6|STAT_SRC" >> "$TRAFFIC_FILE"
    fi
}

get_wan_ips() {
    local wan_ips="192.168.8.1 192.168.8.111 192.168.6.1 127.0.0.1"
    local gw=$(ip -4 route show default 2>/dev/null | awk '{print $3}' | head -1)
    [ -n "$gw" ] && wan_ips="$wan_ips $gw"
    local ubus_gw=$(ubus call network.interface.wan status 2>/dev/null | grep '"nexthop"' | awk -F'"' '{print $4}')
    [ -n "$ubus_gw" ] && wan_ips="$wan_ips $ubus_gw"
    echo "$wan_ips"
}

get_wifi_ifaces() {
    local wlans=$(iw dev 2>/dev/null | grep Interface | awk '{print $2}')
    [ -z "$wlans" ] && wlans="wlan0 wlan1"
    echo "$wlans"
}

ensure_accounting_rules() {
    if ! iptables -L CLIENTMGR_ACCT -n >/dev/null 2>&1; then
        iptables -N CLIENTMGR_ACCT 2>/dev/null
        iptables -I FORWARD 1 -j CLIENTMGR_ACCT 2>/dev/null
    fi
    if which ip6tables >/dev/null 2>&1; then
        if ! ip6tables -L CLIENTMGR_ACCT -n >/dev/null 2>&1; then
            ip6tables -N CLIENTMGR_ACCT 2>/dev/null
            ip6tables -I FORWARD 1 -j CLIENTMGR_ACCT 2>/dev/null
        fi
    fi
}

add_accounting_rule() {
    local mac="$1"
    local ip="$2"
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')

    [ -z "$mac" ] && return 1

    # IPv4 accounting rules
    if [ -n "$ip" ] && [ "$ip" != "-" ]; then
        if ! iptables -C CLIENTMGR_ACCT -d "$ip" -m comment --comment "CM_DL_${mac}" -j RETURN 2>/dev/null; then
            iptables -A CLIENTMGR_ACCT -d "$ip" -m comment --comment "CM_DL_${mac}" -j RETURN 2>/dev/null
        fi
        if ! iptables -C CLIENTMGR_ACCT -s "$ip" -m comment --comment "CM_UL_${mac}" -j RETURN 2>/dev/null; then
            iptables -A CLIENTMGR_ACCT -s "$ip" -m comment --comment "CM_UL_${mac}" -j RETURN 2>/dev/null
        fi
    fi

    # IPv6 accounting rules:
    # Match source MAC for upload to capture ALL privacy/temporary IPv6 addresses
    if which ip6tables >/dev/null 2>&1; then
        if ! ip6tables -C CLIENTMGR_ACCT -m mac --mac-source "$mac" -m comment --comment "CM6_UL_${mac}" -j RETURN 2>/dev/null; then
            ip6tables -A CLIENTMGR_ACCT -m mac --mac-source "$mac" -m comment --comment "CM6_UL_${mac}" -j RETURN 2>/dev/null
        fi

        # Download: match each global IPv6 address associated with this MAC in neighbor table
        local ip6_list=$(ip -6 neigh show dev br-lan 2>/dev/null | grep -i "$mac_lower" | grep -E '^2[0-9a-fA-F]|^3[0-9a-fA-F]' | awk '{print $1}')
        for ip6 in $ip6_list; do
            if ! ip6tables -C CLIENTMGR_ACCT -d "$ip6" -m comment --comment "CM6_DL_${mac}" -j RETURN 2>/dev/null; then
                ip6tables -A CLIENTMGR_ACCT -d "$ip6" -m comment --comment "CM6_DL_${mac}" -j RETURN 2>/dev/null
            fi
        done
    fi

    return 0
}

get_ipv6_for_mac() {
    local mac="$1"
    local mac_lower=$(echo "$mac" | tr 'A-Z' 'a-z')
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
    local dev_map_file=$(mktemp)
    local wifi_tmp=$(mktemp)
    local new_prev_counters=$(mktemp)
    local current_time=$(date '+%Y-%m-%d %H:%M:%S')
    local wan_ips=$(get_wan_ips)
    local wlan_list=$(get_wifi_ifaces)

    # 1. Collect Wi-Fi hardware stats dynamically across all active wireless interfaces
    for wlan in $wlan_list; do
        iw dev $wlan station dump 2>/dev/null | awk '
            /^Station/ { mac=$2; rx=0; tx=0 }
            /rx bytes:/ { rx=$3 }
            /tx bytes:/ { tx=$3; if (mac != "") print mac "|" rx "|" tx }
        ' | tr 'a-z' 'A-Z' >> "$wifi_tmp"
    done

    # 2. Dump iptables and ip6tables accounting counters once
    local iptables_dump=$(iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null)
    local ip6tables_dump=""
    which ip6tables >/dev/null 2>&1 && ip6tables_dump=$(ip6tables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null)

    # 3. Read /proc/net/arp, filter out WAN interfaces and WAN IPs, deduplicate by MAC
    while read -r line; do
        local ip=$(echo "$line" | awk '{print $1}')
        local mac=$(echo "$line" | awk '{print $4}' | tr 'a-z' 'A-Z')
        local iface=$(echo "$line" | awk '{print $6}')

        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue

        # Exclude WAN interfaces
        [ "$iface" = "wan" ] || [ "$iface" = "eth0" ] && continue

        # Exclude WAN gateway and router IPs
        local is_wan=0
        for wip in $wan_ips; do
            if [ "$ip" = "$wip" ]; then
                is_wan=1
                break
            fi
        done
        [ "$is_wan" -eq 1 ] && continue

        local prev_entry=$(grep "^${mac}|" "$dev_map_file" 2>/dev/null | tail -1)
        if [ -n "$prev_entry" ]; then
            case "$ip" in
                169.254.*) ;;
                *)
                    grep -v "^${mac}|" "$dev_map_file" > "${dev_map_file}.tmp" 2>/dev/null
                    mv "${dev_map_file}.tmp" "$dev_map_file"
                    echo "$mac|$ip|$iface" >> "$dev_map_file"
                    ;;
            esac
        else
            echo "$mac|$ip|$iface" >> "$dev_map_file"
        fi
    done < /proc/net/arp

    # 4. Process deduplicated LAN devices with clean data-source separation
    while IFS='|' read -r mac ip iface; do
        [ -z "$mac" ] && continue

        local hostname=$(grep -i "$mac" /tmp/dhcp.leases 2>/dev/null | awk '{print $4}')
        [ -z "$hostname" ] || [ "$hostname" = "*" ] && hostname="Unknown"

        local ipv6=$(get_ipv6_for_mac "$mac")

        add_accounting_rule "$mac" "$ip"

        # Check if device is active Wi-Fi station
        local wf_entry=$(grep -i "^${mac}|" "$wifi_tmp" 2>/dev/null | tail -1)
        local cur_dl=0
        local cur_ul=0
        local stat_src="netfilter"

        if [ -n "$wf_entry" ]; then
            # Wi-Fi hardware station statistics (immune to hardware/software Flow Offload)
            cur_ul=$(echo "$wf_entry" | cut -d'|' -f2) # client upload (station rx)
            cur_dl=$(echo "$wf_entry" | cut -d'|' -f3) # client download (station tx)
            stat_src="wifi_hw"
        else
            # Wired Ethernet / offline device: Netfilter accounting
            local dl_v4=$(echo "$iptables_dump" | grep -F "CM_DL_${mac}" | head -1 | awk '{print $2}')
            local ul_v4=$(echo "$iptables_dump" | grep -F "CM_UL_${mac}" | head -1 | awk '{print $2}')
            local dl_v6=0
            local ul_v6=0
            if [ -n "$ip6tables_dump" ]; then
                dl_v6=$(echo "$ip6tables_dump" | grep -F "CM6_DL_${mac}" | awk '{s+=$2} END {print s+0}')
                ul_v6=$(echo "$ip6tables_dump" | grep -F "CM6_UL_${mac}" | head -1 | awk '{print $2}')
            fi
            cur_dl=$(( ${dl_v4:-0} + ${dl_v6:-0} ))
            cur_ul=$(( ${ul_v4:-0} + ${ul_v6:-0} ))
            stat_src="netfilter"
        fi

        # Monotonic cumulative traffic accounting (never jumps across incompatible sources)
        local prev_line=$(grep "^${mac}|" "$PREV_COUNTERS" 2>/dev/null | tail -1)
        local prev_dl=0
        local prev_ul=0
        local prev_src=""
        if [ -n "$prev_line" ]; then
            prev_dl=$(echo "$prev_line" | cut -d'|' -f2)
            prev_ul=$(echo "$prev_line" | cut -d'|' -f3)
            prev_src=$(echo "$prev_line" | cut -d'|' -f4)
        fi

        local delta_dl=0
        local delta_ul=0

        if [ -n "$prev_src" ] && [ "$prev_src" = "$stat_src" ]; then
            if [ "$cur_dl" -ge "$prev_dl" ] 2>/dev/null; then
                delta_dl=$(( cur_dl - prev_dl ))
            else
                delta_dl=$cur_dl
            fi

            if [ "$cur_ul" -ge "$prev_ul" ] 2>/dev/null; then
                delta_ul=$(( cur_ul - prev_ul ))
            else
                delta_ul=$cur_ul
            fi
        else
            # Initial sampling or source transition: baseline delta
            delta_dl=$cur_dl
            delta_ul=$cur_ul
        fi

        local existing=$(grep -i "^${mac}|" "$TRAFFIC_FILE" 2>/dev/null | tail -1)
        local total_download=0
        local total_upload=0
        local first_seen="$current_time"

        if [ -n "$existing" ]; then
            local old_download=$(echo "$existing" | cut -d'|' -f4)
            local old_upload=$(echo "$existing" | cut -d'|' -f5)
            local old_first_seen=$(echo "$existing" | cut -d'|' -f7)
            [ -n "$old_first_seen" ] && first_seen="$old_first_seen"

            total_download=$(( ${old_download:-0} + delta_dl ))
            total_upload=$(( ${old_upload:-0} + delta_ul ))
        else
            total_download=$delta_dl
            total_upload=$delta_ul
        fi

        echo "$mac|$ip|$hostname|$total_download|$total_upload|$current_time|$first_seen|$ipv6|$stat_src" >> "$temp_file"
        echo "$mac|$cur_dl|$cur_ul|$stat_src" >> "$new_prev_counters"
    done < "$dev_map_file"

    echo "# Client Manager Traffic Database" > "$TRAFFIC_FILE"
    echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6|STAT_SRC" >> "$TRAFFIC_FILE"
    cat "$temp_file" >> "$TRAFFIC_FILE"
    cat "$new_prev_counters" > "$PREV_COUNTERS"
    rm -f "$temp_file" "$dev_map_file" "$wifi_tmp" "$new_prev_counters"
}

track_online() {
    local current_ts=$(date '+%s')
    local current_arp=$(mktemp)
    local prev_online=$(mktemp)
    local wan_ips=$(get_wan_ips)
    local wlan_list=$(get_wifi_ifaces)

    grep -v '^#' "$ONLINE_FILE" 2>/dev/null | while IFS='|' read -r mac start_ts end_ts; do
        [ -z "$mac" ] && continue
        echo "$mac|$start_ts|$end_ts" >> "$prev_online"
    done

    # Collect active Wi-Fi MACs
    local active_wifi=$(mktemp)
    for wlan in $wlan_list; do
        iw dev $wlan station dump 2>/dev/null | awk '
            /^Station/ { mac=$2; inact=999999 }
            /inactive time:/ { inact=$3; if (mac != "" && inact < 60000) print mac }
        ' | tr 'a-z' 'A-Z' >> "$active_wifi"
    done

    cat /proc/net/arp 2>/dev/null | while read -r line; do
        local ip=$(echo "$line" | awk '{print $1}')
        local mac=$(echo "$line" | awk '{print $4}' | tr 'a-z' 'A-Z')
        local flags=$(echo "$line" | awk '{print $3}')
        local iface=$(echo "$line" | awk '{print $6}')

        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue

        # Exclude WAN
        [ "$iface" = "wan" ] || [ "$iface" = "eth0" ] && continue
        local is_wan=0
        for wip in $wan_ips; do
            if [ "$ip" = "$wip" ]; then
                is_wan=1
                break
            fi
        done
        [ "$is_wan" -eq 1 ] && continue

        local is_online="0"
        if grep -q "^${mac}$" "$active_wifi" 2>/dev/null; then
            is_online="1"
        elif [ "$flags" = "0x2" ] || [ "$flags" = "0x6" ]; then
            # Verify reachable/delay in neighbor table
            if ip neigh show dev br-lan 2>/dev/null | grep -i "$mac" | grep -E -q 'REACHABLE|DELAY'; then
                is_online="1"
            elif [ "$flags" = "0x2" ]; then
                is_online="1"
            fi
        fi

        if [ "$is_online" = "1" ]; then
            local existing_start=$(grep "^${mac}|" "$prev_online" 2>/dev/null | tail -1 | cut -d'|' -f2)
            if [ -n "$existing_start" ] && [ "$existing_start" != "" ]; then
                echo "${mac}|${existing_start}|${current_ts}"
            else
                echo "${mac}|${current_ts}|${current_ts}"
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
    rm -f "$current_arp" "$prev_online" "$active_wifi"
}

get_realtime_speed() {
    ensure_accounting_rules

    local current_ts=$(date '+%s')
    local cur_data=$(mktemp)
    local dev_map_file=$(mktemp)
    local wifi_tmp=$(mktemp)
    local wan_ips=$(get_wan_ips)
    local wlan_list=$(get_wifi_ifaces)

    for wlan in $wlan_list; do
        iw dev $wlan station dump 2>/dev/null | awk '
            /^Station/ { mac=$2; rx=0; tx=0 }
            /rx bytes:/ { rx=$3 }
            /tx bytes:/ { tx=$3; if (mac != "") print mac "|" rx "|" tx }
        ' | tr 'a-z' 'A-Z' >> "$wifi_tmp"
    done

    local iptables_dump=$(iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null)
    local ip6tables_dump=""
    which ip6tables >/dev/null 2>&1 && ip6tables_dump=$(ip6tables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null)

    while read -r line; do
        local ip=$(echo "$line" | awk '{print $1}')
        local mac=$(echo "$line" | awk '{print $4}' | tr 'a-z' 'A-Z')
        local iface=$(echo "$line" | awk '{print $6}')

        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue
        [ "$iface" = "wan" ] || [ "$iface" = "eth0" ] && continue

        local is_wan=0
        for wip in $wan_ips; do
            if [ "$ip" = "$wip" ]; then
                is_wan=1
                break
            fi
        done
        [ "$is_wan" -eq 1 ] && continue

        local prev_entry=$(grep "^${mac}|" "$dev_map_file" 2>/dev/null | tail -1)
        if [ -n "$prev_entry" ]; then
            case "$ip" in
                169.254.*) ;;
                *)
                    grep -v "^${mac}|" "$dev_map_file" > "${dev_map_file}.tmp" 2>/dev/null
                    mv "${dev_map_file}.tmp" "$dev_map_file"
                    echo "$mac|$ip" >> "$dev_map_file"
                    ;;
            esac
        else
            echo "$mac|$ip" >> "$dev_map_file"
        fi
    done < /proc/net/arp

    echo "{"
    echo "  \"devices\": ["

    local first=1

    while IFS='|' read -r mac ip; do
        [ -z "$mac" ] && continue

        local hostname=$(grep -i "$mac" /tmp/dhcp.leases 2>/dev/null | awk '{print $4}')
        [ -z "$hostname" ] || [ "$hostname" = "*" ] && hostname="Unknown"

        local wf_entry=$(grep -i "^${mac}|" "$wifi_tmp" 2>/dev/null | tail -1)
        local live_dl=0
        local live_ul=0
        local stat_src="netfilter"

        if [ -n "$wf_entry" ]; then
            live_ul=$(echo "$wf_entry" | cut -d'|' -f2)
            live_dl=$(echo "$wf_entry" | cut -d'|' -f3)
            stat_src="wifi_hw"
        else
            local dl_v4=$(echo "$iptables_dump" | grep -F "CM_DL_${mac}" | head -1 | awk '{print $2}')
            local ul_v4=$(echo "$iptables_dump" | grep -F "CM_UL_${mac}" | head -1 | awk '{print $2}')
            local dl_v6=0
            local ul_v6=0
            if [ -n "$ip6tables_dump" ]; then
                dl_v6=$(echo "$ip6tables_dump" | grep -F "CM6_DL_${mac}" | awk '{s+=$2} END {print s+0}')
                ul_v6=$(echo "$ip6tables_dump" | grep -F "CM6_UL_${mac}" | head -1 | awk '{print $2}')
            fi
            live_dl=$(( ${dl_v4:-0} + ${dl_v6:-0} ))
            live_ul=$(( ${ul_v4:-0} + ${ul_v6:-0} ))
            stat_src="netfilter"
        fi

        echo "$mac|$live_dl|$live_ul|$current_ts|$stat_src" >> "$cur_data"

        local dl_speed=0
        local ul_speed=0

        if [ -f "$PREV_FILE" ]; then
            local prev_line=$(grep "^${mac}|" "$PREV_FILE" 2>/dev/null | tail -1)
            if [ -n "$prev_line" ]; then
                local prev_dl=$(echo "$prev_line" | cut -d'|' -f2)
                local prev_ul=$(echo "$prev_line" | cut -d'|' -f3)
                local prev_ts=$(echo "$prev_line" | cut -d'|' -f4)
                local prev_src=$(echo "$prev_line" | cut -d'|' -f5)
                local time_diff=$((current_ts - prev_ts))

                if [ "$time_diff" -gt 0 ] && [ "$time_diff" -lt 60 ] && [ "$prev_src" = "$stat_src" ] 2>/dev/null; then
                    if [ "$live_dl" -ge "$prev_dl" ] 2>/dev/null; then
                        dl_speed=$(( (live_dl - prev_dl) / time_diff ))
                    else
                        dl_speed=0
                    fi

                    if [ "$live_ul" -ge "$prev_ul" ] 2>/dev/null; then
                        ul_speed=$(( (live_ul - prev_ul) / time_diff ))
                    else
                        ul_speed=0
                    fi
                fi
            fi
        fi

        local db_line=$(grep -i "^${mac}|" "$TRAFFIC_FILE" 2>/dev/null | tail -1)
        local total_dl=0
        local total_ul=0
        if [ -n "$db_line" ]; then
            total_dl=$(echo "$db_line" | cut -d'|' -f4)
            total_ul=$(echo "$db_line" | cut -d'|' -f5)
        fi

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
        echo -n "\"total_upload\":$total_ul,"
        echo -n "\"stat_source\":\"$stat_src\""
        echo -n "}"

    done < "$dev_map_file"

    echo ""
    echo "  ],"
    echo "  \"timestamp\": $current_ts"
    echo "}"

    cat "$cur_data" > "$PREV_FILE"
    rm -f "$cur_data" "$dev_map_file" "$wifi_tmp"
}

get_stats() {
    init_db

    local format="${2:-text}"

    if [ "$format" = "json" ]; then
        echo "{"
        echo "  \"devices\": ["

        local first=1
        while IFS='|' read -r mac ip hostname download upload last_seen first_seen ipv6 stat_src; do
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
            echo -n "\"ipv6\":\"$ipv6\","
            echo -n "\"stat_source\":\"${stat_src:-netfilter}\""
            echo -n "}"
        done < "$TRAFFIC_FILE"

        echo ""
        echo "  ]"
        echo "}"
    else
        printf "%-17s %-15s %-20s %12s %12s %-20s %s\n" "MAC" "IP" "Hostname" "Download" "Upload" "IPv6" "Last Seen"
        echo "---------------------------------------------------------------------------------------------------------------"

        while IFS='|' read -r mac ip hostname download upload last_seen first_seen ipv6 stat_src; do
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
    rm -f "$PREV_COUNTERS"
    rm -f "/tmp/.clientmanager_speed_prev"
    init_db
    iptables -F CLIENTMGR_ACCT 2>/dev/null
    which ip6tables >/dev/null 2>&1 && ip6tables -F CLIENTMGR_ACCT 2>/dev/null
    echo "Traffic statistics reset successfully"
}

get_device_traffic() {
    local mac="$1"
    mac=$(echo "$mac" | tr 'a-z' 'A-Z')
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
    echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6|STAT_SRC" >> "$temp_file"

    local active_macs=""

    while IFS='|' read -r mac ip hostname download upload last_seen first_seen ipv6 stat_src; do
        [ -z "$mac" ] && continue
        [ "${mac:0:1}" = "#" ] && continue

        local last_ts=$(date -d "$last_seen" '+%s' 2>/dev/null)
        if [ -n "$last_ts" ] && [ "$last_ts" -lt "$cutoff_time" ] 2>/dev/null; then
            continue
        fi

        echo "$mac|$ip|$hostname|$download|$upload|$last_seen|$first_seen|${ipv6:--}|${stat_src:-netfilter}" >> "$temp_file"
        active_macs="$active_macs $mac"
    done < "$TRAFFIC_FILE"

    cat "$temp_file" > "$TRAFFIC_FILE"
    rm -f "$temp_file"

    # Prune stale accounting rules that are no longer in traffic db
    iptables -L CLIENTMGR_ACCT -v -n --line-numbers 2>/dev/null | grep -E 'CM_DL_|CM_UL_' | tac | while read -r line; do
        local rnum=$(echo "$line" | awk '{print $1}')
        local rcomm=$(echo "$line" | grep -o 'CM_[DU]L_[^ ]*')
        local rmac=$(echo "$rcomm" | sed 's/CM_[DU]L_//')
        if [ -n "$rmac" ] && ! echo "$active_macs" | grep -qi "$rmac"; then
            iptables -D CLIENTMGR_ACCT "$rnum" 2>/dev/null
        fi
    done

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
