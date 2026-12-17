#!/bin/sh
# /usr/bin/tr3000-led-sync.sh
# Unified 2x2 LED status controller for Cudy TR3000 (white:status & red:power)
#   - White solid      : Direct mode (Nikki OFF) + Network OK
#   - White slow-blink : Proxy mode  (Nikki ON)  + Network & Proxy OK
#   - Red solid        : Direct mode (Nikki OFF) + Network ERR
#   - Red slow-blink   : Proxy mode  (Nikki ON)  + Network or Proxy ERR

WHITE_LED="/sys/class/leds/white:status"
RED_LED="/sys/class/leds/red:power"
STATE_FILE="/tmp/tr3000-led.state"
BASE_NET_FILE="/tmp/tr3000-base-net.state"
PROXY_NET_FILE="/tmp/tr3000-proxy-net.state"
BLINK_ON_MS=1000
BLINK_OFF_MS=1000

FORCE=0
[ "$1" = "--force" ] && FORCE=1

set_led_off() {
    local led="$1"
    [ -d "$led" ] || return 0
    echo none > "$led/trigger" 2>/dev/null || true
    echo 0 > "$led/brightness" 2>/dev/null || true
}

set_led_solid() {
    local led="$1"
    [ -d "$led" ] || return 0
    echo none > "$led/trigger" 2>/dev/null || true
    echo 1 > "$led/brightness" 2>/dev/null || true
}

set_led_blink() {
    local led="$1"
    [ -d "$led" ] || return 0
    echo timer > "$led/trigger" 2>/dev/null || true
    echo "$BLINK_ON_MS" > "$led/delay_on" 2>/dev/null || true
    echo "$BLINK_OFF_MS" > "$led/delay_off" 2>/dev/null || true
}

nikki_enabled="$(uci -q get nikki.config.enabled)"
base_net="$(cat "$BASE_NET_FILE" 2>/dev/null)"
proxy_net="$(cat "$PROXY_NET_FILE" 2>/dev/null)"
[ -n "$base_net" ] || base_net="ok"
[ -n "$proxy_net" ] || proxy_net="ok"

if [ "$nikki_enabled" = "1" ]; then
    mode="proxy"
    if [ "$base_net" != "ok" ] || [ "$proxy_net" != "ok" ]; then
        health="err"
    elif [ ! -f /tmp/nikki-starting ] && ! pidof mihomo >/dev/null 2>&1; then
        health="err"
    else
        health="ok"
    fi
else
    mode="direct"
    if [ "$base_net" != "ok" ]; then
        health="err"
    else
        health="ok"
    fi
fi

target="${mode}_${health}"
prev="$(cat "$STATE_FILE" 2>/dev/null)"

if [ "$FORCE" != "1" ] && [ "$target" = "$prev" ]; then
    exit 0
fi

case "$target" in
    direct_ok)
        set_led_off "$RED_LED"
        set_led_solid "$WHITE_LED"
        ;;
    proxy_ok)
        set_led_off "$RED_LED"
        set_led_blink "$WHITE_LED"
        ;;
    direct_err)
        set_led_off "$WHITE_LED"
        set_led_solid "$RED_LED"
        ;;
    proxy_err)
        set_led_off "$WHITE_LED"
        set_led_blink "$RED_LED"
        ;;
esac

echo "$target" > "$STATE_FILE"
logger -t "tr3000-led" "LED state -> $target (base=$base_net, proxy=$proxy_net)"
