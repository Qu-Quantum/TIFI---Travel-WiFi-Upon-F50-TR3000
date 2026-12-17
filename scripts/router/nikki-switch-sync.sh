#!/bin/sh
# /usr/bin/nikki-switch-sync.sh
# Syncs Nikki (transparent proxy) ON/OFF state with Cudy TR3000 physical side slider switch (gpio-512 / mode)
# Calibrated polarity (TR3000 upright, facing side switch):
#   - Switch RIGHT -> gpio-512 in lo (ACTIVE LOW) -> Nikki ENABLED  (GLOBAL + TUN + Auto-Best)
#   - Switch LEFT  -> gpio-512 in hi              -> Nikki DISABLED (Direct routing)

LOG_TAG="nikki-switch"
LOCK_DIR="/tmp/nikki-switch.lock"
PENDING_FLAG="/tmp/nikki-switch.pending"
STARTING_FLAG="/tmp/nikki-starting"
PROXY_NET_FILE="/tmp/tr3000-proxy-net.state"
AUTO_GROUP="🚀全自动故障切换"

log() {
    logger -t "$LOG_TAG" "$1"
}

read_switch_want() {
    if [ ! -r /sys/kernel/debug/gpio ]; then
        mount -t debugfs none /sys/kernel/debug 2>/dev/null || true
    fi
    local line
    line="$(grep -E 'gpio-512 |\bm?mode\b' /sys/kernel/debug/gpio 2>/dev/null | grep 'mode' | head -n 1)"
    case "$line" in
        *" in  lo"*|*" in lo"*)
            echo "1"
            return 0
            ;;
        *" in  hi"*|*" in hi"*)
            echo "0"
            return 0
            ;;
    esac
    # Fallback to current UCI value if GPIO unreadable
    uci -q get nikki.config.enabled || echo "0"
}

get_api_port() {
    local listen port
    listen="$(uci -q get nikki.mixin.api_listen)"
    port="${listen##*:}"
    [ -n "$port" ] || port="9090"
    echo "$port"
}

ensure_global_auto_group() {
    local secret port i cur
    secret="$(uci -q get nikki.mixin.api_secret)"
    port="$(get_api_port)"
    i=0
    while [ "$i" -lt 25 ]; do
        if [ -n "$secret" ]; then
            curl -s -m 2 -H "Authorization: Bearer ${secret}" "http://127.0.0.1:${port}/version" >/dev/null 2>&1 && break
        else
            curl -s -m 2 "http://127.0.0.1:${port}/version" >/dev/null 2>&1 && break
        fi
        sleep 1
        i=$((i + 1))
    done
    [ "$i" -lt 25 ] || return 1

    if [ -n "$secret" ]; then
        cur="$(curl -s -m 3 -H "Authorization: Bearer ${secret}" "http://127.0.0.1:${port}/proxies/GLOBAL" | jsonfilter -e '@.now' 2>/dev/null)"
    else
        cur="$(curl -s -m 3 "http://127.0.0.1:${port}/proxies/GLOBAL" | jsonfilter -e '@.now' 2>/dev/null)"
    fi

    if [ "$cur" != "$AUTO_GROUP" ]; then
        if [ -n "$secret" ]; then
            curl -s -m 3 -X PUT -H "Authorization: Bearer ${secret}" -H "Content-Type: application/json" \
                -d "{\"name\":\"${AUTO_GROUP}\"}" "http://127.0.0.1:${port}/proxies/GLOBAL" >/dev/null 2>&1 || true
        else
            curl -s -m 3 -X PUT -H "Content-Type: application/json" \
                -d "{\"name\":\"${AUTO_GROUP}\"}" "http://127.0.0.1:${port}/proxies/GLOBAL" >/dev/null 2>&1 || true
        fi
        log "Set GLOBAL proxy group -> ${AUTO_GROUP} (was '${cur:-none}')"
    fi
    return 0
}

probe_proxy_once() {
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
    if [ "$code" = "204" ] || [ "$code" = "200" ]; then
        echo "ok" > "$PROXY_NET_FILE"
        return 0
    else
        echo "err" > "$PROXY_NET_FILE"
        return 1
    fi
}

sync_uci_enabled() {
    local want="$1"
    local cur
    cur="$(uci -q get nikki.config.enabled)"
    if [ "$cur" != "$want" ]; then
        uci set "nikki.config.enabled=$want"
        uci commit nikki
        log "Updated nikki.config.enabled=${want} (was ${cur:-unset})"
    fi
}

apply_runtime_once() {
    local want
    want="$(read_switch_want)"
    if [ "$want" = "1" ]; then
        log "Switch RIGHT -> Enabling Nikki (GLOBAL + TUN + Auto-Best)"
        touch "$STARTING_FLAG"
        echo "ok" > "$PROXY_NET_FILE"
        sync_uci_enabled "1"
        /usr/bin/tr3000-led-sync.sh
        if ! pidof mihomo >/dev/null 2>&1; then
            /etc/init.d/nikki start >/dev/null 2>&1 || true
        fi
        ensure_global_auto_group || true
        sleep 2
        probe_proxy_once || true
        rm -f "$STARTING_FLAG"
        /usr/bin/tr3000-led-sync.sh
    else
        log "Switch LEFT -> Disabling Nikki (Direct routing)"
        rm -f "$STARTING_FLAG"
        sync_uci_enabled "0"
        if pidof mihomo >/dev/null 2>&1 || nft list table inet nikki >/dev/null 2>&1; then
            /etc/init.d/nikki stop >/dev/null 2>&1 || true
        fi
        /usr/bin/tr3000-led-sync.sh
    fi
}

if [ "$1" = "--boot" ]; then
    want="$(read_switch_want)"
    log "Boot sync: switch position -> nikki.config.enabled=${want}"
    sync_uci_enabled "$want"
    if [ "$want" = "1" ]; then
        touch "$STARTING_FLAG"
        echo "ok" > "$PROXY_NET_FILE"
        /usr/bin/tr3000-led-sync.sh --force
        # Wait asynchronously for START=99 nikki to boot, verify GLOBAL auto group, then release starting flag
        (
            sleep 5
            ensure_global_auto_group || true
            sleep 3
            probe_proxy_once || true
            rm -f "$STARTING_FLAG"
            /usr/bin/tr3000-led-sync.sh
        ) </dev/null >/dev/null 2>&1 &
    else
        rm -f "$STARTING_FLAG"
        /usr/bin/tr3000-led-sync.sh --force
    fi
    exit 0
fi

# Runtime mode: acquire lock with pending-retry to absorb switch bounce cleanly
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    # Check if holder PID is still alive
    old_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null)"
    if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
        touch "$PENDING_FLAG"
        exit 0
    fi
    rm -rf "$LOCK_DIR"
    mkdir "$LOCK_DIR" 2>/dev/null || { touch "$PENDING_FLAG"; exit 0; }
fi

echo $$ > "$LOCK_DIR/pid"
trap 'rm -rf "$LOCK_DIR"' EXIT INT TERM HUP

while true; do
    rm -f "$PENDING_FLAG"
    # Absorb physical switch mechanical bounce
    sleep 1
    apply_runtime_once
    [ -f "$PENDING_FLAG" ] || break
done
