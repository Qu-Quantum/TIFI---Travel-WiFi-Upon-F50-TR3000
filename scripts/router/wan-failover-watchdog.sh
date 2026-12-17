#!/bin/sh
# wan-failover-watchdog.sh
# Home WAN (wan, metric 10) primary + ZTE F50 USB (usbwan, metric 20) zero-leak failover
# - Auto-detects USB network interface (cdc_ether/rndis_host/cdc_ncm/qmi_wwan/cdc_mbim -> eth2/usb0/...)
# - When Home WAN is healthy: usbwan is kept DOWN -> 0 bytes F50 traffic.
# - When Home WAN cable is unplugged OR broadband fails (3 consecutive checks):
#     brings usbwan UP and routes all traffic through F50 (only if USB modem is present).
# - When Home WAN recovers (2 consecutive checks):
#     restores Home WAN (metric 10) and brings usbwan DOWN immediately.

LOG_TAG="wan-failover"
CHECK_INTERVAL=10
FAIL_THRESHOLD=3
RECOVER_THRESHOLD=2

# Dedicated ICMP-verified probe IPs (NOT used by Nikki 223.5.5.5 / 223.6.6.6 or DNSPod 119.29.29.29)
PROBE_IPS="180.76.76.76 119.28.28.28"
BASE_NET_FILE="/tmp/tr3000-base-net.state"
PROXY_NET_FILE="/tmp/tr3000-proxy-net.state"

STATE="unknown"
FAIL_COUNT=0
RECOVER_COUNT=0
USB_FAIL_COUNT=0
PROXY_FAIL_COUNT=0
LOOP_TICK=0
FORCE_PROXY_PROBE=1

log() {
    logger -t "$LOG_TAG" "$1"
}

get_iface_field() {
    local iface="$1"
    local field="$2"
    ubus call "network.interface.${iface}" status 2>/dev/null | jsonfilter -e "$field" 2>/dev/null
}

get_wan_dev() {
    get_iface_field wan '@.l3_device'
}

get_wan_gw() {
    get_iface_field wan '@.route[@.target="0.0.0.0"].nexthop' | head -n 1
}

detect_usb_net_dev() {
    local d name drv
    for d in /sys/class/net/*; do
        name="${d##*/}"
        case "$name" in
            lo|eth0|eth1|br-*|phy*|wlan*|nikki*|dummy*) continue ;;
        esac
        if [ -L "$d/device/driver" ]; then
            drv="$(basename "$(readlink "$d/device/driver")")"
            case "$drv" in
                cdc_ether|rndis_host|cdc_ncm|qmi_wwan|cdc_mbim|ipheth)
                    echo "$name"
                    return 0
                    ;;
            esac
        fi
    done
    # Fallback to configured device if present
    local cfg
    cfg="$(uci -q get network.usbwan.device)"
    if [ -n "$cfg" ] && [ -d "/sys/class/net/${cfg}" ]; then
        echo "$cfg"
        return 0
    fi
    return 1
}

sync_usbwan_device() {
    local detected cfg cur_mac first_hex new_first new_mac
    detected="$(detect_usb_net_dev)" || return 1
    cfg="$(uci -q get network.usbwan.device)"
    if [ "$detected" != "$cfg" ]; then
        log "Detected USB modem interface '$detected' (was '${cfg:-none}'), updating network.usbwan.device"
        uci set "network.usbwan.device=$detected"
        uci commit network
        /etc/init.d/network reload >/dev/null 2>&1
        sleep 2
    fi
    # Work around ZTE F50 CDC-ECM bug where host USB NIC and F50 br0/usb0 share the exact same MAC
    # (causes thousands of "br0: received packet on usb0 with own address as source address" errors on F50)
    if ! usbwan_is_up && [ -r "/sys/class/net/${detected}/address" ]; then
        cur_mac="$(cat "/sys/class/net/${detected}/address" 2>/dev/null)"
        first_hex="${cur_mac%%:*}"
        if [ -n "$first_hex" ]; then
            new_first="$(printf '%02x' $(( 0x${first_hex} | 0x02 )))"
            if [ "$new_first" != "$first_hex" ]; then
                new_mac="${new_first}:${cur_mac#*:}"
                ip link set dev "$detected" down 2>/dev/null || true
                if ip link set dev "$detected" address "$new_mac" 2>/dev/null; then
                    log "Assigned non-colliding LAA MAC $new_mac to $detected (was $cur_mac)"
                fi
            fi
        fi
    fi
    return 0
}

flush_nikki_connections() {
    local enabled secret listen port
    enabled="$(uci -q get nikki.config.enabled)"
    [ "$enabled" = "1" ] || return 0
    secret="$(uci -q get nikki.mixin.api_secret)"
    listen="$(uci -q get nikki.mixin.api_listen)"
    port="${listen##*:}"
    [ -n "$port" ] || port="9090"
    if [ -n "$secret" ]; then
        curl -s -m 3 -X DELETE -H "Authorization: Bearer ${secret}" "http://127.0.0.1:${port}/connections" >/dev/null 2>&1 || true
        # Trigger immediate node latency re-test on the new uplink carrier
        curl -s -m 8 -H "Authorization: Bearer ${secret}" \
            "http://127.0.0.1:${port}/group/%E2%9A%A1AI%E4%BD%8E%E5%BB%B6%E8%BF%9F%E8%87%AA%E5%8A%A8%E6%8B%A9%E4%BC%98/delay?url=https://www.gstatic.com/generate_204&timeout=3000" >/dev/null 2>&1 &
    else
        curl -s -m 3 -X DELETE "http://127.0.0.1:${port}/connections" >/dev/null 2>&1 || true
        curl -s -m 8 \
            "http://127.0.0.1:${port}/group/%E2%9A%A1AI%E4%BD%8E%E5%BB%B6%E8%BF%9F%E8%87%AA%E5%8A%A8%E6%8B%A9%E4%BC%98/delay?url=https://www.gstatic.com/generate_204&timeout=3000" >/dev/null 2>&1 &
    fi
    log "Flushed Nikki/Mihomo active connections & triggered node re-test after uplink transition"
}

usb_modem_present() {
    detect_usb_net_dev >/dev/null 2>&1
}

usbwan_is_up() {
    [ "$(get_iface_field usbwan '@.up')" = "true" ]
}

wan_is_up() {
    [ "$(get_iface_field wan '@.up')" = "true" ]
}

wan_carrier_up() {
    local dev="$1"
    [ -n "$dev" ] && [ -r "/sys/class/net/${dev}/carrier" ] && [ "$(cat "/sys/class/net/${dev}/carrier" 2>/dev/null)" = "1" ]
}

set_probe_routes() {
    local dev="$1"
    local gw="$2"
    [ -z "$dev" ] || [ -z "$gw" ] && return
    for ip in $PROBE_IPS; do
        ip route replace "${ip}/32" via "$gw" dev "$dev" 2>/dev/null
    done
}

clear_probe_routes() {
    for ip in $PROBE_IPS; do
        ip route del "${ip}/32" 2>/dev/null
    done
}

probe_wan() {
    local dev="$1"
    local gw="$2"
    [ -z "$dev" ] || [ -z "$gw" ] && return 1
    wan_carrier_up "$dev" || return 1
    set_probe_routes "$dev" "$gw"
    for ip in $PROBE_IPS; do
        if ping -I "$dev" -c 1 -W 2 "$ip" >/dev/null 2>&1; then
            return 0
        fi
    done
    return 1
}

switch_to_wan() {
    local dev gw switched=0
    dev="$(get_wan_dev)"
    gw="$(get_wan_gw)"
    clear_probe_routes
    if [ -n "$dev" ] && [ -n "$gw" ]; then
        ip route replace default via "$gw" dev "$dev" metric 10 2>/dev/null
        ip route del default via "$gw" dev "$dev" metric 100 2>/dev/null
    fi
    if usbwan_is_up; then
        log "Home WAN healthy -> shutting down usbwan (F50) for zero mobile data usage"
        ifdown usbwan >/dev/null 2>&1
        switched=1
    fi
    if [ "$STATE" = "usbwan" ]; then
        switched=1
    fi
    if [ "$STATE" != "wan" ]; then
        log "Active uplink: HOME WAN (${dev:-unknown} via ${gw:-unknown})"
        STATE="wan"
    fi
    if [ "$switched" = "1" ]; then
        flush_nikki_connections
        FORCE_PROXY_PROBE=1
    fi
    FAIL_COUNT=0
    RECOVER_COUNT=0
    USB_FAIL_COUNT=0
}

switch_to_usbwan() {
    local switched=0
    if ! usb_modem_present; then
        # No F50 connected; keep wan untouched so we don't break local access
        STATE="down"
        return 1
    fi
    sync_usbwan_device || { STATE="down"; return 1; }
    if ! usbwan_is_up; then
        log "Bringing up usbwan (ZTE F50)..."
        ifup usbwan >/dev/null 2>&1
        sleep 4
        switched=1
    fi
    if ! usbwan_is_up; then
        log "usbwan failed to come UP; waiting for retry"
        STATE="down"
        return 1
    fi
    local dev gw
    dev="$(get_wan_dev)"
    gw="$(get_wan_gw)"
    if [ -n "$dev" ] && [ -n "$gw" ]; then
        # Demote dead wan default route below usbwan (metric 20) while keeping probe routes
        ip route replace default via "$gw" dev "$dev" metric 100 2>/dev/null
        ip route del default via "$gw" dev "$dev" metric 10 2>/dev/null
        set_probe_routes "$dev" "$gw"
    fi
    if [ "$STATE" != "usbwan" ]; then
        log "Active uplink: ZTE F50 (usbwan on $(uci -q get network.usbwan.device))"
        STATE="usbwan"
        switched=1
    fi
    if [ "$switched" = "1" ]; then
        flush_nikki_connections
        FORCE_PROXY_PROBE=1
    fi
    FAIL_COUNT=0
    RECOVER_COUNT=0
    USB_FAIL_COUNT=0
    return 0
}

probe_usbwan() {
    local udev
    udev="$(get_iface_field usbwan '@.l3_device')"
    [ -n "$udev" ] || udev="$(uci -q get network.usbwan.device)"
    [ -n "$udev" ] && ping -I "$udev" -c 1 -W 2 223.5.5.5 >/dev/null 2>&1
}

probe_proxy_204() {
    local port user pass proxy_url code
    port="$(uci -q get nikki.mixin.mixed_port)"
    [ -n "$port" ] || port="7890"
    user="$(uci -q get nikki.@authentication[0].username)"
    pass="$(uci -q get nikki.@authentication[0].password)"
    if [ "$(uci -q get nikki.mixin.authentication)" = "1" ] && [ -n "$user" ]; then
        proxy_url="http://${user}:${pass}@127.0.0.1:${port}"
    else
        proxy_url="http://127.0.0.1:${port}"
    fi
    code="$(curl -s -m 5 -x "$proxy_url" -o /dev/null -w '%{http_code}' http://www.gstatic.com/generate_204 2>/dev/null)"
    [ "$code" = "204" ] || [ "$code" = "200" ]
}

update_led_health() {
    local base_ok="$1"
    echo "$base_ok" > "$BASE_NET_FILE"

    if [ "$(uci -q get nikki.config.enabled)" = "1" ] && [ ! -f /tmp/nikki-starting ]; then
        if [ "$base_ok" != "ok" ]; then
            PROXY_FAIL_COUNT=2
            echo "err" > "$PROXY_NET_FILE"
        else
            local interval=3
            [ "$STATE" = "usbwan" ] && interval=6
            if [ "$FORCE_PROXY_PROBE" = "1" ] || [ $((LOOP_TICK % interval)) -eq 0 ]; then
                FORCE_PROXY_PROBE=0
                if pidof mihomo >/dev/null 2>&1 && probe_proxy_204; then
                    PROXY_FAIL_COUNT=0
                    echo "ok" > "$PROXY_NET_FILE"
                else
                    PROXY_FAIL_COUNT=$((PROXY_FAIL_COUNT + 1))
                    if [ "$PROXY_FAIL_COUNT" -ge 2 ]; then
                        echo "err" > "$PROXY_NET_FILE"
                    fi
                fi
            fi
        fi
    else
        PROXY_FAIL_COUNT=0
    fi

    [ -x /usr/bin/tr3000-led-sync.sh ] && /usr/bin/tr3000-led-sync.sh
}

log "Watchdog started (interval=${CHECK_INTERVAL}s, fail=${FAIL_THRESHOLD}, recover=${RECOVER_THRESHOLD})"

while true; do
    LOOP_TICK=$((LOOP_TICK + 1))
    BASE_OK="err"

    if wan_is_up; then
        WAN_DEV="$(get_wan_dev)"
        WAN_GW="$(get_wan_gw)"
        if probe_wan "$WAN_DEV" "$WAN_GW"; then
            FAIL_COUNT=0
            BASE_OK="ok"
            if [ "$STATE" = "usbwan" ]; then
                RECOVER_COUNT=$((RECOVER_COUNT + 1))
                log "Home WAN probe OK (${RECOVER_COUNT}/${RECOVER_THRESHOLD})"
                if [ "$RECOVER_COUNT" -ge "$RECOVER_THRESHOLD" ]; then
                    switch_to_wan
                fi
            else
                clear_probe_routes
                switch_to_wan
            fi
        else
            RECOVER_COUNT=0
            if [ "$STATE" != "usbwan" ]; then
                FAIL_COUNT=$((FAIL_COUNT + 1))
                log "Home WAN probe failed (${FAIL_COUNT}/${FAIL_THRESHOLD})"
                if [ "$FAIL_COUNT" -ge "$FAIL_THRESHOLD" ]; then
                    switch_to_usbwan || true
                else
                    [ "$STATE" = "wan" ] && BASE_OK="ok"
                fi
            fi
        fi
    else
        # Home WAN cable unplugged or interface down -> immediately use F50 if plugged in
        clear_probe_routes
        RECOVER_COUNT=0
        if [ "$STATE" != "usbwan" ] || ! usbwan_is_up; then
            switch_to_usbwan || true
        fi
    fi

    # Verify usbwan health when running on F50
    if [ "$STATE" = "usbwan" ] && [ "$BASE_OK" != "ok" ]; then
        if ! usbwan_is_up; then
            STATE="down"
            BASE_OK="err"
        else
            if [ "$FORCE_PROXY_PROBE" = "1" ] || [ $((LOOP_TICK % 3)) -eq 0 ]; then
                if probe_usbwan; then
                    USB_FAIL_COUNT=0
                    BASE_OK="ok"
                else
                    USB_FAIL_COUNT=$((USB_FAIL_COUNT + 1))
                    if [ "$USB_FAIL_COUNT" -ge 2 ]; then
                        BASE_OK="err"
                    else
                        BASE_OK="ok"
                    fi
                fi
            else
                [ "$USB_FAIL_COUNT" -ge 2 ] && BASE_OK="err" || BASE_OK="ok"
            fi
        fi
    fi

    update_led_health "$BASE_OK"
    sleep "$CHECK_INTERVAL"
done
