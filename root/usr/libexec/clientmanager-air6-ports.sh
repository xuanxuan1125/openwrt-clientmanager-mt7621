#!/bin/sh
# MAC|client upload|client download|counter identity, for single-peer LAN ports.
read -r board < /tmp/sysinfo/board_name || exit 0
[ "$board" = "mediatek,evb6990_cpe_mt7990_emmc" ] || exit 0
read -r boot < /proc/sys/kernel/random/boot_id || exit 0

bridge fdb show br br-lan 2>/dev/null | awk '
    $1 ~ /^[0-9a-fA-F][02468aAcCeE]:/ && $2 == "dev" &&
    $3 ~ /^eth[01]$/ && / master br-lan( |$)/ && !/ permanent( |$)/ {
        mac = toupper($1)
        if (!seen[$3,mac]++) {
            peers[$3]++
            ports[mac]++
            owner[$3] = mac
        }
    }
    END {
        for (p in peers)
            if (peers[p] == 1 && ports[owner[p]] == 1) print p, owner[p]
    }
' | while read -r port mac; do
    path="/sys/class/net/$port"
    [ -d "/sys/class/net/br-lan/brif/$port" ] || continue
    read -r generation < "$path/carrier_changes" &&
    read -r carrier < "$path/carrier" && [ "$carrier" = 1 ] &&
    read -r index < "$path/ifindex" &&
    read -r rx < "$path/statistics/rx_bytes" &&
    read -r tx < "$path/statistics/tx_bytes" &&
    read -r current < "$path/carrier_changes" && [ "$current" = "$generation" ] || continue
    printf '%s|%s|%s|air6_port:%s@%s/%s/%s\n' "$mac" "$rx" "$tx" "$port" "$boot" "$index" "$generation"
done
