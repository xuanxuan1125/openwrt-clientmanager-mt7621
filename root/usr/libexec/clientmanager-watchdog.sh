#!/bin/sh
# Client Manager - Watchdog script (runs as procd service)
# Periodically collects traffic data, tracks online status,
# enforces scheduled blocking, and cleans up old records

DATA_DIR="/etc/clientmanager"
LAST_CLEANUP_FILE="$DATA_DIR/.last_cleanup"
LAST_SCHEDULE_FILE="$DATA_DIR/.last_schedule"

cleanup_if_needed() {
    local retention_days=$(uci get clientmanager.global.data_retention 2>/dev/null || echo 30)
    local now=$(date '+%s')
    local last_cleanup=0

    if [ -f "$LAST_CLEANUP_FILE" ]; then
        last_cleanup=$(cat "$LAST_CLEANUP_FILE" 2>/dev/null)
    fi

    local cleanup_interval=$((24 * 3600))
    if [ $((now - last_cleanup)) -ge "$cleanup_interval" ]; then
        /usr/libexec/clientmanager-traffic.sh cleanup "$retention_days" 2>/dev/null
        echo "$now" > "$LAST_CLEANUP_FILE"
    fi
}

enforce_schedules() {
    local now=$(date '+%s')
    local last_schedule=0

    if [ -f "$LAST_SCHEDULE_FILE" ]; then
        last_schedule=$(cat "$LAST_SCHEDULE_FILE" 2>/dev/null)
    fi

    if [ $((now - last_schedule)) -lt 60 ]; then
        return
    fi

    echo "$now" > "$LAST_SCHEDULE_FILE"

    local current_day=$(date '+%a' | tr 'A-Z' 'a-z')
    local current_time=$(date '+%H:%M')
    local current_mins=$(echo "$current_time" | awk -F: '{print ($1 * 60) + $2}')

    uci show clientmanager 2>/dev/null | grep "schedule\[" | while read -r line; do
        local section=$(echo "$line" | cut -d'.' -f2 | cut -d'=' -f1)
        local mac=$(uci get "clientmanager.${section}.mac" 2>/dev/null)
        local action=$(uci get "clientmanager.${section}.action" 2>/dev/null)
        local name=$(uci get "clientmanager.${section}.name" 2>/dev/null)

        [ -z "$mac" ] && continue
        # Protect management host
        [ "$(echo "$mac" | tr 'a-z' 'A-Z')" = "A0:36:BC:D2:36:0F" ] && continue

        local day_start_key="${current_day}_start"
        local day_end_key="${current_day}_end"

        local start_time=$(uci get "clientmanager.${section}.${day_start_key}" 2>/dev/null)
        local end_time=$(uci get "clientmanager.${section}.${day_end_key}" 2>/dev/null)

        [ -z "$start_time" ] || [ -z "$end_time" ] && continue

        local start_mins=$(echo "$start_time" | awk -F: '{print ($1 * 60) + $2}')
        local end_mins=$(echo "$end_time" | awk -F: '{print ($1 * 60) + $2}')

        if [ "$current_mins" -ge "$start_mins" ] && [ "$current_mins" -lt "$end_mins" ] 2>/dev/null; then
            if [ "$action" = "block" ]; then
                /usr/libexec/clientmanager-block.sh "$mac" block 2>/dev/null
            else
                /usr/libexec/clientmanager-block.sh "$mac" unblock 2>/dev/null
            fi
        else
            if [ "$action" = "block" ]; then
                /usr/libexec/clientmanager-block.sh "$mac" unblock 2>/dev/null
            else
                /usr/libexec/clientmanager-block.sh "$mac" block 2>/dev/null
            fi
        fi
    done
}

check_whitelist_mode() {
    local mode=$(uci get clientmanager.global.mode 2>/dev/null)
    [ "$mode" != "whitelist" ] && return

    # In safe-mode, never drop all non-allowed packets without guaranteeing management access
    local allowed_list=$(uci get_list clientmanager.global.allowed 2>/dev/null)
    if ! iptables -L CLIENTMGR_WHITELIST -n >/dev/null 2>&1; then
        iptables -N CLIENTMGR_WHITELIST 2>/dev/null
        iptables -I FORWARD 1 -j CLIENTMGR_WHITELIST 2>/dev/null
    else
        iptables -F CLIENTMGR_WHITELIST 2>/dev/null
    fi

    # Always allow management host and gateways
    iptables -A CLIENTMGR_WHITELIST -s 192.168.6.237 -j RETURN 2>/dev/null
    iptables -A CLIENTMGR_WHITELIST -d 192.168.6.237 -j RETURN 2>/dev/null
    iptables -A CLIENTMGR_WHITELIST -m mac --mac-source A0:36:BC:D2:36:0F -j RETURN 2>/dev/null

    for mac in $allowed_list; do
        [ -z "$mac" ] && continue
        iptables -A CLIENTMGR_WHITELIST -m mac --mac-source "$mac" -j RETURN 2>/dev/null
    done

    iptables -A CLIENTMGR_WHITELIST -j DROP 2>/dev/null
}

check_new_devices() {
    local alert=$(uci get clientmanager.global.new_device_alert 2>/dev/null || echo 0)
    [ "$alert" != "1" ] && return

    local known_devices_file="$DATA_DIR/known_devices.list"
    touch "$known_devices_file"

    local wan_ips="192.168.8.1 192.168.8.111 192.168.6.1 127.0.0.1"
    local gw=$(ip -4 route show default 2>/dev/null | awk '{print $3}' | head -1)
    [ -n "$gw" ] && wan_ips="$wan_ips $gw"

    while read -r line; do
        local iface=$(echo "$line" | awk '{print $6}')
        [ "$iface" = "wan" ] || [ "$iface" = "eth0" ] && continue

        local ip=$(echo "$line" | awk '{print $1}')
        local is_wan=0
        for wip in $wan_ips; do
            if [ "$ip" = "$wip" ]; then
                is_wan=1
                break
            fi
        done
        [ "$is_wan" -eq 1 ] && continue

        local mac=$(echo "$line" | awk '{print $4}')
        [ -z "$mac" ] || [ "$mac" = "00:00:00:00:00:00" ] && continue
        ! echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' && continue

        local mac_upper=$(echo "$mac" | tr 'a-z' 'A-Z')

        if ! grep -qi "^${mac_upper}$" "$known_devices_file" 2>/dev/null; then
            echo "$mac_upper" >> "$known_devices_file"

            local hostname=$(grep -i "$mac_upper" /tmp/dhcp.leases 2>/dev/null | awk '{print $4}')

            local log_line="$(date '+%Y-%m-%d %H:%M:%S')|new_device|$mac_upper|${hostname:-Unknown}"
            echo "$log_line" >> "$DATA_DIR/events.log"
        fi
    done < /proc/net/arp
}

while true; do
    ENABLED=$(uci get clientmanager.global.enabled 2>/dev/null)
    [ "$ENABLED" = "1" ] || {
        sleep 60
        continue
    }

    TRAFFIC_MONITOR=$(uci get clientmanager.global.traffic_monitor 2>/dev/null || echo 0)
    if [ "$TRAFFIC_MONITOR" = "1" ]; then
        # Check if already running to prevent overlap
        if ! pgrep -f "clientmanager-traffic.sh collect" >/dev/null 2>&1; then
            /usr/libexec/clientmanager-traffic.sh collect 2>/dev/null
        fi
    fi

    enforce_schedules
    check_whitelist_mode
    check_new_devices
    cleanup_if_needed
    /usr/libexec/clientmanager-speedlimit.sh healthcheck 2>/dev/null

    INTERVAL=$(uci get clientmanager.global.scan_interval 2>/dev/null || echo 60)
    [ "$INTERVAL" -lt 30 ] 2>/dev/null && INTERVAL=30
    sleep "$INTERVAL"
done
