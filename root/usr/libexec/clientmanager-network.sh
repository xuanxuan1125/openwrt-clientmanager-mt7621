#!/bin/sh
# Shared by traffic accounting, the watchdog and access control.
get_wan_ips() {
    {
        ip -4 addr show 2>/dev/null | awk '$1 == "inet" {split($2, a, "/"); print a[1]}'
        ip -4 route show default 2>/dev/null | awk '$1 == "default" && $2 == "via" {print $3}'
        ubus call network.interface.wan status 2>/dev/null |
            jsonfilter -e '@.route[*].nexthop' -e '@.data.dhcpserver' 2>/dev/null
    } | awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && !seen[$0]++ {printf "%s ", $0}'
}

management_macs() {
    uci -q get clientmanager.global.management_mac | tr ' ' '\n' |
        awk '/^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$/ {print toupper($0)}'
}

is_protected_target() {
    local mac=$(printf '%s' "$1" | tr 'a-f' 'A-F')
    local ip="$2"
    local admin addr
    for admin in $(management_macs); do
        [ "$mac" = "$admin" ] && return 0
    done
    for addr in $(get_wan_ips); do
        [ "$ip" = "$addr" ] && return 0
    done
    return 1
}
