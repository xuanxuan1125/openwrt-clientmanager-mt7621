#!/bin/sh
# Client Manager - Traffic Monitoring Script (High-Performance Zero-Fork Edition)
# Usage: clientmanager-traffic.sh [action] [parameters]
# Actions: collect, stats, reset, device, cleanup, realtime, track_online

DATA_DIR="/etc/clientmanager"
TRAFFIC_FILE="$DATA_DIR/traffic.db"
ONLINE_FILE="$DATA_DIR/online.db"
SPEED_FILE="$DATA_DIR/speed.db"
PREV_COUNTERS="$DATA_DIR/.prev_counters"
PREV_FILE="/tmp/.clientmanager_cli_speed_prev"
ACTION="${1:-collect}"

mkdir -p "$DATA_DIR"

# Serialize changes to totals and their baselines.
case "$ACTION" in
collect|reset|cleanup)
    LOCK_FILE="/var/run/clientmanager_collect.lock"
    exec 200>"$LOCK_FILE"
    flock 200 || exit 1
    ;;
esac

init_db() {
    if [ ! -f "$TRAFFIC_FILE" ]; then
        echo "# Client Manager Traffic Database" > "$TRAFFIC_FILE"
        echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6|STAT_SRC|RAW_DL|RAW_UL|COUNTER_ID" >> "$TRAFFIC_FILE"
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
    local wlans=""
    if which iw >/dev/null 2>&1; then
        wlans=$(iw dev 2>/dev/null | awk '$1=="Interface"{print $2}')
    fi
    if [ -z "$wlans" ]; then
        for dev in /sys/class/net/br-lan/brif/*; do
            [ -e "$dev" ] || continue
            local ifn="${dev##*/}"
            if [ -d "/sys/class/net/$ifn/wireless" ] || [ -d "/sys/class/net/$ifn/phy80211" ]; then
                case "$ifn" in
                    apcli*|mon*) continue ;;
                    *) wlans="$wlans $ifn" ;;
                esac
            fi
        done
    fi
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

read_link_counters() {
    for wlan in $1; do
        iw dev $wlan station dump 2>/dev/null | awk '
            /^Station/ { mac=$2; rx=0; tx=0 }
            /rx bytes:/ { rx=$3 }
            /tx bytes:/ { tx=$3; if (mac != "") print toupper(mac) "|" rx "|" tx }
        '
    done
    /usr/libexec/clientmanager-air6-ports.sh
}

collect_traffic() {
    init_db
    ensure_accounting_rules

    local wan_ips=$(get_wan_ips)
    local wlan_list=$(get_wifi_ifaces)
    local current_time=$(date '+%Y-%m-%d %H:%M:%S')

    local wifi_tmp=$(mktemp)
    read_link_counters "$wlan_list" > "$wifi_tmp"

    local iptables_tmp=$(mktemp)
    local ip6tables_tmp=$(mktemp)
    iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null > "$iptables_tmp" || > "$iptables_tmp"

    local has_ip6=0
    if which ip6tables >/dev/null 2>&1; then
        ip6tables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null > "$ip6tables_tmp" || > "$ip6tables_tmp"
        has_ip6=1
    else
        > "$ip6tables_tmp"
    fi

    local neigh6_tmp=$(mktemp)
    ip -6 neigh show dev br-lan 2>/dev/null > "$neigh6_tmp" || > "$neigh6_tmp"

    local dhcp_leases="/tmp/dhcp.leases"
    [ -f "$dhcp_leases" ] || dhcp_leases="/dev/null"
    local prev_counters="$PREV_COUNTERS"
    [ -f "$prev_counters" ] || prev_counters="/dev/null"
    local traffic_db="$TRAFFIC_FILE"
    [ -f "$traffic_db" ] || traffic_db="/dev/null"

    local temp_traffic=$(mktemp "$DATA_DIR/.traffic.XXXXXX") || return 1
    local temp_prev=$(mktemp)
    local missing_rules=$(mktemp)
    > "$missing_rules"
    echo "# Client Manager Traffic Database" > "$temp_traffic"
    echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6|STAT_SRC|RAW_DL|RAW_UL|COUNTER_ID" >> "$temp_traffic"
    > "$temp_prev"

    awk -v cur_time="$current_time" \
        -v wan_ips="$wan_ips" \
        -v has_ip6tables="$has_ip6" \
        -v out_traffic="$temp_traffic" \
        -v out_prev="$temp_prev" \
        -v missing_rules_file="$missing_rules" '
    BEGIN {
        CONVFMT = "%.0f"
        OFMT = "%.0f"
        split(wan_ips, warr, " ")
        for (i in warr) if (warr[i] != "") wip[warr[i]] = 1
    }

    # 1. DHCP leases
    ARGIND == 1 {
        mac = toupper($2)
        h = $4
        if (h == "" || h == "*") h = "Unknown"
        dhcp_ip[mac] = $3
        dhcp_host[mac] = h
    }

    # 2. IPv6 neighbor table
    ARGIND == 2 {
        if ($0 ~ /FAILED/) next
        ip6 = $1
        mac = ""
        for (i = 1; i < NF; i++) {
            if ($i == "lladdr") {
                mac = toupper($(i+1))
                break
            }
        }
        if (mac == "" || length(mac) != 17) next
        if (ip6 ~ /^[23]/) {
            if (!(mac in ip6_first_global)) ip6_first_global[mac] = ip6
            ip6_all_global[mac] = (mac in ip6_all_global) ? (ip6_all_global[mac] " " ip6) : ip6
        }
        if (!(mac in ip6_first_any)) ip6_first_any[mac] = ip6
    }

    # 3. Link counters
    ARGIND == 3 {
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            link_rx[mac] = arr[2] + 0
            link_tx[mac] = arr[3] + 0
            link_source[mac] = (arr[4] == "" ? "wifi_hw" : arr[4])
        }
    }

    # 4. iptables dump
    ARGIND == 4 {
        bytes = $2 + 0
        if ($0 ~ /\/\* CM_DL_/) {
            match($0, /CM_DL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 6, RLENGTH - 6))
                v4_dl[cm_mac] = bytes
                has_v4_dl[cm_mac] = 1
            }
        } else if ($0 ~ /\/\* CM_UL_/) {
            match($0, /CM_UL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 6, RLENGTH - 6))
                v4_ul[cm_mac] = bytes
                has_v4_ul[cm_mac] = 1
            }
        }
    }

    # 5. ip6tables dump
    ARGIND == 5 {
        bytes = $2 + 0
        if ($0 ~ /\/\* CM6_DL_/) {
            match($0, /CM6_DL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 7, RLENGTH - 7))
                v6_dl[cm_mac] += bytes
                has_v6_dl[cm_mac] = 1
                for (i = 1; i <= NF; i++) {
                    if ($i ~ /^[23][0-9a-fA-F:]+/) ip6_rule_exists[$i] = 1
                }
            }
        } else if ($0 ~ /\/\* CM6_UL_/) {
            match($0, /CM6_UL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 7, RLENGTH - 7))
                v6_ul[cm_mac] = bytes
                has_v6_ul[cm_mac] = 1
            }
        }
    }

    # 6. .prev_counters
    ARGIND == 6 {
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            prev_dl[mac] = arr[2] + 0
            prev_ul[mac] = arr[3] + 0
            prev_src[mac] = arr[4]
            has_prev[mac] = 1
        }
    }

    # 7. traffic.db
    ARGIND == 7 {
        if ($0 ~ /^#/) next
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            old_row[mac] = $0
            # Totals and the baseline that produced them share one atomic snapshot.
            if (length(arr[12])) {
                delete has_prev[mac]
                if (arr[10] ~ /^[0-9]+$/ && arr[11] ~ /^[0-9]+$/) {
                    has_prev[mac] = 1
                    prev_dl[mac] = arr[10] + 0
                    prev_ul[mac] = arr[11] + 0
                    prev_src[mac] = arr[12]
                }
            }
            old_download[mac] = arr[4] + 0
            old_upload[mac] = arr[5] + 0
            old_first_seen[mac] = arr[7]
            has_old[mac] = 1
        }
    }

    # 8. /proc/net/arp
    ARGIND == 8 {
        ip = $1
        mac = toupper($4)
        iface = $6

        if (mac == "" || mac == "00:00:00:00:00:00" || length(mac) != 17) next
        if (iface == "wan" || iface == "eth0") next
        if (ip in wip) next

        if (ip ~ /^169\.254\./) {
            if (!(mac in lan_dev_ip)) {
                lan_dev_ip[mac] = ip
                lan_dev_list[++dev_count] = mac
            }
        } else {
            if (!(mac in lan_dev_ip)) {
                lan_dev_list[++dev_count] = mac
            }
            lan_dev_ip[mac] = ip
        }
    }

    END {
        # The hardware can keep forwarding after an IPv4 neighbor entry expires.
        for (mac in link_source) {
            if (link_source[mac] ~ /^air6_port:/ && !(mac in lan_dev_ip)) {
                lan_dev_ip[mac] = (mac in dhcp_ip) ? dhcp_ip[mac] : "-"
                lan_dev_list[++dev_count] = mac
            }
        }
        for (i = 1; i <= dev_count; i++) {
            mac = lan_dev_list[i]
            ip = lan_dev_ip[mac]

            hostname = (mac in dhcp_host) ? dhcp_host[mac] : "Unknown"
            ipv6 = (mac in ip6_first_global) ? ip6_first_global[mac] : ((mac in ip6_first_any) ? ip6_first_any[mac] : "-")

            # Missing accounting rules: only generate commands for unconfigured devices
            if (ip != "" && ip != "-") {
                if (!(mac in has_v4_dl)) {
                    print "iptables -A CLIENTMGR_ACCT -d " ip " -m comment --comment CM_DL_" mac " -j RETURN 2>/dev/null" >> missing_rules_file
                }
                if (!(mac in has_v4_ul)) {
                    print "iptables -A CLIENTMGR_ACCT -s " ip " -m comment --comment CM_UL_" mac " -j RETURN 2>/dev/null" >> missing_rules_file
                }
            }
            if (has_ip6tables == 1) {
                if (!(mac in has_v6_ul)) {
                    print "ip6tables -A CLIENTMGR_ACCT -m mac --mac-source " mac " -m comment --comment CM6_UL_" mac " -j RETURN 2>/dev/null" >> missing_rules_file
                }
                if (mac in ip6_all_global) {
                    n_g = split(ip6_all_global[mac], g_arr, " ")
                    for (j = 1; j <= n_g; j++) {
                        g_ip = g_arr[j]
                        if (!(g_ip in ip6_rule_exists)) {
                            print "ip6tables -A CLIENTMGR_ACCT -d " g_ip " -m comment --comment CM6_DL_" mac " -j RETURN 2>/dev/null" >> missing_rules_file
                        }
                    }
                }
            }

            # Traffic calculation
            cur_dl = 0
            cur_ul = 0
            stat_src = "netfilter"
            if (mac in link_source) {
                cur_ul = link_rx[mac]
                cur_dl = link_tx[mac]
                stat_src = link_source[mac]
            } else {
                dl_v4 = (mac in v4_dl) ? v4_dl[mac] : 0
                ul_v4 = (mac in v4_ul) ? v4_ul[mac] : 0
                dl_v6 = (mac in v6_dl) ? v6_dl[mac] : 0
                ul_v6 = (mac in v6_ul) ? v6_ul[mac] : 0
                cur_dl = dl_v4 + dl_v6
                cur_ul = ul_v4 + ul_v6
                stat_src = "netfilter"
            }

            delta_dl = 0
            delta_ul = 0
            if ((mac in has_prev) && prev_src[mac] == stat_src) {
                if (cur_dl >= prev_dl[mac]) delta_dl = cur_dl - prev_dl[mac]
                else if (stat_src !~ /^air6_port:/) delta_dl = cur_dl

                if (cur_ul >= prev_ul[mac]) delta_ul = cur_ul - prev_ul[mac]
                else if (stat_src !~ /^air6_port:/) delta_ul = cur_ul
            } else if (!(mac in has_old) && stat_src !~ /^air6_port:/) {
                delta_dl = cur_dl
                delta_ul = cur_ul
            }

            total_dl = 0
            total_ul = 0
            first_seen = cur_time
            if (mac in has_old) {
                first_seen = (old_first_seen[mac] != "") ? old_first_seen[mac] : cur_time
                total_dl = old_download[mac] + delta_dl
                total_ul = old_upload[mac] + delta_ul
            } else {
                total_dl = delta_dl
                total_ul = delta_ul
            }

            label = stat_src
            sub(/@.*/, "", label)
            print mac "|" ip "|" hostname "|" total_dl "|" total_ul "|" cur_time "|" first_seen "|" ipv6 "|" label "|" cur_dl "|" cur_ul "|" stat_src >> out_traffic
            print mac "|" cur_dl "|" cur_ul "|" stat_src >> out_prev
        }
        for (mac in old_row) {
            if (mac in lan_dev_ip) continue
            split(old_row[mac], arr, "|")
            # The port may change owners while this device is absent.
            print arr[1] "|" arr[2] "|" arr[3] "|" arr[4] "|" arr[5] "|" arr[6] "|" arr[7] "|" arr[8] "|" arr[9] "|-|-|absent" >> out_traffic
        }
    }
    ' "$dhcp_leases" "$neigh6_tmp" "$wifi_tmp" "$iptables_tmp" "$ip6tables_tmp" "$prev_counters" "$traffic_db" /proc/net/arp || {
        rm -f "$temp_traffic" "$temp_prev" "$missing_rules" "$wifi_tmp" "$iptables_tmp" "$ip6tables_tmp" "$neigh6_tmp"
        return 1
    }

    # Apply missing accounting rules safely if any
    [ -s "$missing_rules" ] && sh "$missing_rules" 2>/dev/null || true

    # Atomically replace DB files
    mv -f "$temp_traffic" "$TRAFFIC_FILE" || return 1
    cat "$temp_prev" > "$PREV_COUNTERS"

    rm -f "$wifi_tmp" "$iptables_tmp" "$ip6tables_tmp" "$neigh6_tmp" "$temp_traffic" "$temp_prev" "$missing_rules"
}

track_online() {
    local current_ts=$(date '+%s')
    local wan_ips=$(get_wan_ips)
    local wlan_list=$(get_wifi_ifaces)

    local active_wifi_tmp=$(mktemp)
    > "$active_wifi_tmp"
    for wlan in $wlan_list; do
        if which iwinfo >/dev/null 2>&1; then
            iwinfo "$wlan" assoclist 2>/dev/null | awk '
                /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/ {
                    mac = toupper($1)
                    inact = 999999
                    for (i=2; i<=NF; i++) {
                        if ($(i+1) == "ms") { inact = $i; break }
                    }
                    if (inact < 180000) print mac
                }
            ' >> "$active_wifi_tmp"
        fi
        iw dev "$wlan" station dump 2>/dev/null | awk '
            /^Station/ { mac=toupper($2); inact=999999 }
            /inactive time:/ { inact=$3; if (mac != "" && inact < 180000) print mac }
        ' >> "$active_wifi_tmp"
    done

    local neigh_online_tmp=$(mktemp)
    ip neigh show dev br-lan 2>/dev/null > "$neigh_online_tmp" || > "$neigh_online_tmp"

    local fdb_online_tmp=$(mktemp)
    bridge fdb show dev br-lan 2>/dev/null | awk '$3!="self" && !/permanent/ && length($1)==17 { print toupper($1) }' > "$fdb_online_tmp" || > "$fdb_online_tmp"
    if [ ! -s "$fdb_online_tmp" ]; then
        bridge fdb show 2>/dev/null | awk '$3!="self" && !/permanent/ && length($1)==17 { print toupper($1) }' > "$fdb_online_tmp" || > "$fdb_online_tmp"
    fi

    local online_db="$ONLINE_FILE"
    [ -f "$online_db" ] || online_db="/dev/null"
    local temp_online=$(mktemp)
    > "$temp_online"

    awk -v cur_ts="$current_ts" \
        -v wan_ips="$wan_ips" \
        -v out_online="$temp_online" '
    BEGIN {
        CONVFMT = "%.0f"
        OFMT = "%.0f"
        split(wan_ips, warr, " ")
        for (i in warr) if (warr[i] != "") wip[warr[i]] = 1
    }

    # 1. active wifi
    ARGIND == 1 {
        active_wifi[toupper($1)] = 1
    }

    # 2. ip neigh
    ARGIND == 2 {
        mac = ""
        for (i = 1; i < NF; i++) {
            if ($i == "lladdr") {
                mac = toupper($(i+1))
                break
            }
        }
        if (mac != "") {
            state = $NF
            if (state ~ /^(REACHABLE|DELAY|PROBE)$/) neigh_active[mac] = 1
        }
    }

    # 3. bridge fdb active ports
    ARGIND == 3 {
        fdb_active[toupper($1)] = 1
    }

    # 4. online.db
    ARGIND == 4 {
        if ($0 ~ /^#/) next
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            prev_start[mac] = arr[2]
            prev_end[mac] = arr[3]
            all_prev[++prev_count] = mac
        }
    }

    # 5. /proc/net/arp
    ARGIND == 5 {
        ip = $1
        flags = $3
        mac = toupper($4)
        iface = $6

        if (mac == "" || mac == "00:00:00:00:00:00" || length(mac) != 17) next
        if (iface == "wan" || iface == "eth0") next
        if (ip in wip) next
        if (mac in processed_arp) next
        processed_arp[mac] = 1

        is_online = 0
        if (mac in active_wifi) {
            is_online = 1
        } else if (flags == "0x2" || flags == "0x6") {
            if (mac in neigh_active) is_online = 1
            else if (mac in fdb_active) is_online = 1
            else if ((mac in prev_end) && (cur_ts - prev_end[mac] < 180)) is_online = 1
        }

        if (is_online == 1) {
            start_ts = (mac in prev_start) ? prev_start[mac] : cur_ts
            print mac "|" start_ts "|" cur_ts >> out_online
            current_online[mac] = 1
        }
    }

    END {
        for (i = 1; i <= prev_count; i++) {
            m = all_prev[i]
            if (!(m in current_online)) {
                print m "|" prev_start[m] "|" prev_end[m] >> out_online
            }
        }
    }
    ' "$active_wifi_tmp" "$neigh_online_tmp" "$fdb_online_tmp" "$online_db" /proc/net/arp

    cat "$temp_online" > "$ONLINE_FILE"
    rm -f "$active_wifi_tmp" "$neigh_online_tmp" "$fdb_online_tmp" "$temp_online"
}

get_realtime_speed() {
    ensure_accounting_rules

    local current_ts=$(date '+%s')
    local wan_ips=$(get_wan_ips)
    local wlan_list=$(get_wifi_ifaces)

    local wifi_tmp=$(mktemp)
    read_link_counters "$wlan_list" > "$wifi_tmp"

    local iptables_tmp=$(mktemp)
    local ip6tables_tmp=$(mktemp)
    iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null > "$iptables_tmp" || > "$iptables_tmp"
    if which ip6tables >/dev/null 2>&1; then
        ip6tables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null > "$ip6tables_tmp" || > "$ip6tables_tmp"
    else
        > "$ip6tables_tmp"
    fi

    local dhcp_leases="/tmp/dhcp.leases"
    [ -f "$dhcp_leases" ] || dhcp_leases="/dev/null"
    local prev_speed_file="$PREV_FILE"
    [ -f "$prev_speed_file" ] || prev_speed_file="/dev/null"
    local traffic_db="$TRAFFIC_FILE"
    [ -f "$traffic_db" ] || traffic_db="/dev/null"

    local cur_data=$(mktemp)

    awk -v cur_ts="$current_ts" \
        -v wan_ips="$wan_ips" \
        -v prev_file="$cur_data" '
    BEGIN {
        CONVFMT = "%.0f"
        OFMT = "%.0f"
        split(wan_ips, warr, " ")
        for (i in warr) if (warr[i] != "") wip[warr[i]] = 1
        print "{"
        print "  \"devices\": ["
    }

    # 1. DHCP leases
    ARGIND == 1 {
        mac = toupper($2)
        h = $4
        if (h == "" || h == "*") h = "Unknown"
        dhcp_ip[mac] = $3
        dhcp_host[mac] = h
    }

    # 2. Link counters
    ARGIND == 2 {
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            link_rx[mac] = arr[2] + 0
            link_tx[mac] = arr[3] + 0
            link_source[mac] = (arr[4] == "" ? "wifi_hw" : arr[4])
        }
    }

    # 3. iptables dump
    ARGIND == 3 {
        bytes = $2 + 0
        if ($0 ~ /\/\* CM_DL_/) {
            match($0, /CM_DL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 6, RLENGTH - 6))
                v4_dl[cm_mac] = bytes
            }
        } else if ($0 ~ /\/\* CM_UL_/) {
            match($0, /CM_UL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 6, RLENGTH - 6))
                v4_ul[cm_mac] = bytes
            }
        }
    }

    # 4. ip6tables dump
    ARGIND == 4 {
        bytes = $2 + 0
        if ($0 ~ /\/\* CM6_DL_/) {
            match($0, /CM6_DL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 7, RLENGTH - 7))
                v6_dl[cm_mac] += bytes
            }
        } else if ($0 ~ /\/\* CM6_UL_/) {
            match($0, /CM6_UL_[0-9A-Fa-f:]+/)
            if (RSTART > 0) {
                cm_mac = toupper(substr($0, RSTART + 7, RLENGTH - 7))
                v6_ul[cm_mac] = bytes
            }
        }
    }

    # 5. PREV_FILE (speed prev)
    ARGIND == 5 {
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            prev_live_dl[mac] = arr[2] + 0
            prev_live_ul[mac] = arr[3] + 0
            prev_live_ts[mac] = arr[4] + 0
            prev_live_src[mac] = arr[5]
            has_prev_live[mac] = 1
        }
    }

    # 6. traffic.db
    ARGIND == 6 {
        if ($0 ~ /^#/) next
        split($0, arr, "|")
        mac = toupper(arr[1])
        if (mac != "") {
            tot_dl[mac] = arr[4] + 0
            tot_ul[mac] = arr[5] + 0
        }
    }

    # 7. /proc/net/arp
    ARGIND == 7 {
        ip = $1
        mac = toupper($4)
        iface = $6

        if (mac == "" || mac == "00:00:00:00:00:00" || length(mac) != 17) next
        if (iface == "wan" || iface == "eth0") next
        if (ip in wip) next

        if (ip ~ /^169\.254\./) {
            if (!(mac in lan_dev_ip)) {
                lan_dev_ip[mac] = ip
                lan_dev_list[++dev_count] = mac
            }
        } else {
            if (!(mac in lan_dev_ip)) {
                lan_dev_list[++dev_count] = mac
            }
            lan_dev_ip[mac] = ip
        }
    }

    END {
        # The hardware can keep forwarding after an IPv4 neighbor entry expires.
        for (mac in link_source) {
            if (link_source[mac] ~ /^air6_port:/ && !(mac in lan_dev_ip)) {
                lan_dev_ip[mac] = (mac in dhcp_ip) ? dhcp_ip[mac] : "-"
                lan_dev_list[++dev_count] = mac
            }
        }
        for (i = 1; i <= dev_count; i++) {
            mac = lan_dev_list[i]
            ip = lan_dev_ip[mac]
            hostname = (mac in dhcp_host) ? dhcp_host[mac] : "Unknown"

            live_dl = 0
            live_ul = 0
            stat_src = "netfilter"
            if (mac in link_source) {
                live_ul = link_rx[mac]
                live_dl = link_tx[mac]
                stat_src = link_source[mac]
            } else {
                dl_v4 = (mac in v4_dl) ? v4_dl[mac] : 0
                ul_v4 = (mac in v4_ul) ? v4_ul[mac] : 0
                dl_v6 = (mac in v6_dl) ? v6_dl[mac] : 0
                ul_v6 = (mac in v6_ul) ? v6_ul[mac] : 0
                live_dl = dl_v4 + dl_v6
                live_ul = ul_v4 + ul_v6
                stat_src = "netfilter"
            }

            print mac "|" live_dl "|" live_ul "|" cur_ts "|" stat_src > prev_file

            dl_speed = 0
            ul_speed = 0
            if (mac in has_prev_live) {
                time_diff = cur_ts - prev_live_ts[mac]
                if (time_diff > 0 && time_diff < 60 && prev_live_src[mac] == stat_src) {
                    if (live_dl >= prev_live_dl[mac]) dl_speed = (live_dl - prev_live_dl[mac]) / time_diff
                    if (live_ul >= prev_live_ul[mac]) ul_speed = (live_ul - prev_live_ul[mac]) / time_diff
                }
            }

            sub(/@.*/, "", stat_src)
            t_dl = (mac in tot_dl) ? tot_dl[mac] : 0
            t_ul = (mac in tot_ul) ? tot_ul[mac] : 0

            if (i > 1) print ","
            gsub(/"/, "\\\"", hostname)
            printf "    {\"mac\":\"%s\",\"ip\":\"%s\",\"hostname\":\"%s\",\"download_speed\":%.0f,\"upload_speed\":%.0f,\"total_download\":%.0f,\"total_upload\":%.0f,\"stat_source\":\"%s\"}", mac, ip, hostname, dl_speed, ul_speed, t_dl, t_ul, stat_src
        }

        print ""
        print "  ],"
        print "  \"timestamp\": " cur_ts
        print "}"
    }
    ' "$dhcp_leases" "$wifi_tmp" "$iptables_tmp" "$ip6tables_tmp" "$prev_speed_file" "$traffic_db" /proc/net/arp

    cat "$cur_data" > "$PREV_FILE"
    rm -f "$cur_data" "$wifi_tmp" "$iptables_tmp" "$ip6tables_tmp"
}

get_stats() {
    init_db

    local format="${2:-text}"

    if [ "$format" = "json" ]; then
        awk -F'|' '
            BEGIN {
                CONVFMT = "%.0f"
                OFMT = "%.0f"
                print "{"
                print "  \"devices\": ["
                first = 1
            }
            /^#/ { next }
            NF >= 8 {
                if (first == 0) print ","
                first = 0
                mac = $1; ip = $2; h = $3; dl = $4 + 0; ul = $5 + 0; last = $6; ipv6 = ($8 == "" ? "-" : $8); src = ($9 == "" ? "netfilter" : $9)
                gsub(/"/, "\\\"", h)
                gsub(/"/, "\\\"", last)
                gsub(/"/, "\\\"", ipv6)
                printf "    {\"mac\":\"%s\",\"ip\":\"%s\",\"hostname\":\"%s\",\"download\":%.0f,\"upload\":%.0f,\"last_seen\":\"%s\",\"ipv6\":\"%s\",\"stat_source\":\"%s\"}", mac, ip, h, dl, ul, last, ipv6, src
            }
            END {
                print ""
                print "  ]"
                print "}"
            }
        ' "$TRAFFIC_FILE"
    else
        printf "%-17s %-15s %-20s %12s %12s %-20s %s\n" "MAC" "IP" "Hostname" "Download" "Upload" "IPv6" "Last Seen"
        echo "---------------------------------------------------------------------------------------------------------------"

        awk -F'|' '
            BEGIN {
                CONVFMT = "%.0f"
                OFMT = "%.0f"
            }
            /^#/ { next }
            NF >= 8 {
                ipv6 = ($8 == "" ? "-" : $8)
                printf "%-17s %-15s %-20s %12.0f %12.0f %-20s %s\n", $1, $2, $3, $4+0, $5+0, ipv6, $6
            }
        ' "$TRAFFIC_FILE"
    fi
}

reset_stats() {
    rm -f "$TRAFFIC_FILE"
    rm -f "$SPEED_FILE"
    rm -f "$PREV_FILE" /tmp/.clientmanager_speed_prev
    rm -f "$PREV_COUNTERS"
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
    case "$retention_days" in ""|*[!0-9]*) return 1 ;; esac
    local cutoff_time=$(( $(date +%s) - retention_days * 86400 ))
    local temp_file=$(mktemp "$DATA_DIR/.traffic.XXXXXX") || return 1
    echo "# Client Manager Traffic Database" > "$temp_file"
    echo "# Format: MAC|IP|HOSTNAME|DOWNLOAD|UPLOAD|LAST_SEEN|FIRST_SEEN|IPV6|STAT_SRC|RAW_DL|RAW_UL|COUNTER_ID" >> "$temp_file"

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

    mv -f "$temp_file" "$TRAFFIC_FILE" || return 1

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
        collect_traffic || exit 1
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
