#!/bin/sh
# /tmp/router/install-all.sh
# One-click idempotent installer for Cudy TR3000 (ImmortalWrt 24.10.6 + OpenWrt-nikki + ZTE F50)
# Usage:
#   scp -r scripts/router %%%%%%%@%%%%%%%:/tmp/router
#   ssh %%%%%%%@%%%%%%% "sh /tmp/router/install-all.sh"
set -e

SRC_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

install_file() {
    local src="$1" dst="$2" mode="$3"
    mkdir -p "$(dirname "$dst")"
    tr -d '\r' < "$src" > "$dst"
    chmod "$mode" "$dst"
    echo "[installed] $dst (mode $mode)"
}

echo "=== 1. Installing scripts, hotplugs, init services, and mixin ==="
install_file "$SRC_DIR/wan-failover-watchdog.sh"           /usr/bin/wan-failover-watchdog.sh           755
install_file "$SRC_DIR/wan-failover.init"                  /etc/init.d/wan-failover                    755
install_file "$SRC_DIR/tr3000-led-sync.sh"                 /usr/bin/tr3000-led-sync.sh                 755
install_file "$SRC_DIR/nikki-switch-sync.sh"               /usr/bin/nikki-switch-sync.sh               755
install_file "$SRC_DIR/nikki-switch.init"                  /etc/init.d/nikki-switch                    755
install_file "$SRC_DIR/BTN_0.button"                       /etc/rc.button/BTN_0                        755
install_file "$SRC_DIR/99-ntp-sync.hotplug"                /etc/hotplug.d/iface/99-ntp-sync            755
install_file "$SRC_DIR/10-disable-usb-autosuspend.hotplug" /etc/hotplug.d/usb/10-disable-usb-autosuspend 755
install_file "$SRC_DIR/20-usb-core.module"                 /etc/modules.d/20-usb-core                  644
install_file "$SRC_DIR/nikki-mixin.yaml"                   /etc/nikki/mixin.yaml                       644

echo "=== 2. Applying base UCI network / firewall / NTP config ==="
sh "$SRC_DIR/setup-base.sh"

echo "=== 3. Applying Phase 2 USB MAC de-duplication & Nikki GLOBAL+TUN+Sniffer tuning ==="
# Prevent ZTE F50 CDC-ECM host/device MAC collision (br0: received packet on usb0 with own address)
# Replace %%%%%%% with a custom locally-administered MAC (bit 1 of first octet set),
# or leave %%%%%%% to let wan-failover-watchdog.sh auto-assign a non-colliding LAA MAC at runtime.
USBWAN_LAA_MAC="${USBWAN_LAA_MAC:-%%%%%%%}"
uci set network.usbwan.device='eth2'
if [ "$USBWAN_LAA_MAC" != "%%%%%%%" ]; then
    uci set network.usbwan_dev=device
    uci set network.usbwan_dev.name='eth2'
    uci set network.usbwan_dev.macaddr="$USBWAN_LAA_MAC"
fi
uci commit network

# Tune Nikki for GLOBAL + full TUN (MTU 1400 for 4G/5G LTE) + clean DoH + TLS/QUIC Sniffer
if uci -q get nikki.config >/dev/null 2>&1; then
    uci set nikki.mixin.mode='global'
    uci set nikki.mixin.tun_enabled='1'
    uci set nikki.mixin.tun_stack='mixed'
    uci set nikki.mixin.tun_mtu='1400'
    uci set nikki.mixin.tun_gso='0'
    uci set nikki.mixin.unify_delay='1'
    uci set nikki.mixin.tcp_concurrent='1'
    uci set nikki.mixin.mixin_file_content='1'
    uci set nikki.mixin.fake_ip_range='198.19.0.1/16'
    uci set nikki.mixin.ipv6='0'
    uci set nikki.mixin.dns_ipv6='0'
    uci set nikki.mixin.dns_respect_rules='1'
    uci set nikki.mixin.sniffer='1'
    uci set nikki.mixin.sniffer_sniff='1'
    uci set nikki.mixin.sniffer_sniff_pure_ip='1'
    uci set nikki.mixin.sniffer_sniff_dns_mapping='1'
    uci set nikki.proxy.tcp_mode='tun'
    uci set nikki.proxy.udp_mode='tun'
    uci set nikki.proxy.ipv6_proxy='0'
    uci set nikki.proxy.ipv6_dns_hijack='1'
    # Enable proxy-server-nameserver & direct-nameserver to avoid GLOBAL mode DNS deadlock
    uci -q set nikki.@nameserver[1].enabled='1' || true
    uci -q set nikki.@nameserver[2].enabled='1' || true
    if uci -q get nikki.@nameserver_policy[0] >/dev/null 2>&1; then
        uci -q delete nikki.@nameserver_policy[0].nameserver || true
        uci add_list nikki.@nameserver_policy[0].nameserver='https://223.5.5.5/dns-query#DIRECT'
        uci add_list nikki.@nameserver_policy[0].nameserver='https://223.6.6.6/dns-query#DIRECT'
    fi
    uci commit nikki
fi

echo "=== 4. Registering all custom files in /etc/sysupgrade.conf ==="
for p in \
    /usr/bin/wan-failover-watchdog.sh \
    /etc/init.d/wan-failover \
    /usr/bin/tr3000-led-sync.sh \
    /usr/bin/nikki-switch-sync.sh \
    /etc/init.d/nikki-switch \
    /etc/rc.button/BTN_0 \
    /etc/hotplug.d/iface/99-ntp-sync \
    /etc/hotplug.d/usb/10-disable-usb-autosuspend \
    /etc/modules.d/20-usb-core \
    /etc/nikki/mixin.yaml \
    /etc/nikki/subscriptions/ \
    /etc/nikki/run/cache.db \
    /etc/rc.local; do
    grep -qxF "$p" /etc/sysupgrade.conf 2>/dev/null || echo "$p" >> /etc/sysupgrade.conf
done

echo "=== 5. Enabling services & syncing physical switch/LED ==="
/etc/init.d/nikki-switch enable
/etc/init.d/wan-failover enable
/etc/hotplug.d/usb/10-disable-usb-autosuspend
/etc/init.d/wan-failover restart
/usr/bin/nikki-switch-sync.sh --runtime >/dev/null 2>&1 &

echo "INSTALL_ALL_COMPLETE"
