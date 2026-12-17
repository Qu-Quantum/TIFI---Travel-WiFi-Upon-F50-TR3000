#!/bin/sh
set -e

# 1. Hostname, Timezone & Fast Domestic NTP (replace %%%%%%% or set ROUTER_HOSTNAME env)
ROUTER_HOSTNAME="${ROUTER_HOSTNAME:-%%%%%%%}"
[ "$ROUTER_HOSTNAME" != "%%%%%%%" ] && uci set "system.@system[0].hostname=$ROUTER_HOSTNAME"
uci set system.@system[0].zonename='Asia/Shanghai'
uci set system.@system[0].timezone='CST-8'
uci -q delete system.ntp.server
uci add_list system.ntp.server='ntp.aliyun.com'
uci add_list system.ntp.server='ntp.tencent.com'
uci add_list system.ntp.server='cn.pool.ntp.org'
uci add_list system.ntp.server='time.apple.com'
uci commit system

# 2. WAN metric=10 + USBWAN (ZTE F50) metric=20, auto=0 (managed by wan-failover watchdog)
uci set network.wan.metric='10'
uci set network.wan6.metric='10'
uci set network.usbwan=interface
uci set network.usbwan.proto='dhcp'
uci set network.usbwan.device='usb0'
uci set network.usbwan.metric='20'
uci set network.usbwan.auto='0'
uci set network.usbwan.peerdns='1'
uci commit network

# 3. Add usbwan to firewall 'wan' zone (find by name safely)
WAN_ZONE_IDX=""
i=0
while uci -q get "firewall.@zone[$i]" >/dev/null 2>&1; do
    if [ "$(uci -q get "firewall.@zone[$i].name")" = "wan" ]; then
        WAN_ZONE_IDX="$i"
        break
    fi
    i=$((i + 1))
done
if [ -n "$WAN_ZONE_IDX" ]; then
    CUR_NETS="$(uci -q get "firewall.@zone[$WAN_ZONE_IDX].network" || true)"
    case " $CUR_NETS " in
        *" usbwan "*) ;;
        *) uci add_list "firewall.@zone[$WAN_ZONE_IDX].network=usbwan" ;;
    esac
    uci commit firewall
fi

# 4. Pre-tune Nikki (remains disabled until Clash subscription is added)
uci set nikki.subscription.prefer='local'
uci set nikki.subscription.user_agent='clash.meta'
uci set nikki.config.start_delay='2'
uci set nikki.procd.fast_reload='1'
uci set nikki.mixin.fake_ip_filter='1'
for dom in '+.lan' '+.local' 'ntp.aliyun.com' 'ntp.tencent.com' '+.ntp.org' 'time.apple.com' 'time.windows.com' '+.msftconnecttest.com' '+.msftncsi.com'; do
    CUR_F="$(uci -q get nikki.mixin.fake_ip_filters || true)"
    case " $CUR_F " in
        *" $dom "*) ;;
        *) uci add_list "nikki.mixin.fake_ip_filters=$dom" ;;
    esac
done
uci commit nikki

# 5. Restart system/ntp/firewall safely (no LAN IP change yet)
/etc/init.d/system reload >/dev/null 2>&1 || true
/etc/init.d/sysntpd restart >/dev/null 2>&1 || true
/etc/init.d/firewall reload >/dev/null 2>&1 || true
/etc/init.d/wan-failover enable
/etc/init.d/wan-failover restart

echo "BASE_SETUP_COMPLETE"
