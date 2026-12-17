#!/bin/sh
# Parameterized template for setting OpenWrt admin password and Wi-Fi 6 (AX3000)
# Usage: ROOT_PASS='%%%%%%%' WIFI_SSID='%%%%%%%' WIFI_PASS='%%%%%%%' sh finalize-wifi-pw.sh
set -e

: "${ROOT_PASS:?Please set ROOT_PASS}"
: "${WIFI_PASS:?Please set WIFI_PASS}"
WIFI_SSID="${WIFI_SSID:-%%%%%%%}"
[ "$WIFI_SSID" != "%%%%%%%" ] || { echo "Please set WIFI_SSID"; exit 1; }

# 1. Set root password (LuCI + SSH)
printf '%s\n%s\n' "$ROOT_PASS" "$ROOT_PASS" | passwd root >/dev/null 2>&1

# 2. Configure Wi-Fi 6 (AX3000)
# 5GHz (radio1): full 160MHz AX3000, primary recommended band (zero USB 3.0 interference)
uci set wireless.radio1.disabled='0'
uci set wireless.radio1.country='CN'
uci set wireless.radio1.channel='36'
uci set wireless.radio1.htmode='HE160'
uci set wireless.default_radio1.ssid="$WIFI_SSID"
uci set wireless.default_radio1.encryption='sae-mixed'
uci set wireless.default_radio1.key="$WIFI_PASS"
uci set wireless.default_radio1.ieee80211w='1'

# 2.4GHz (radio0): 20MHz (cleanest coexistence with USB 3.0), secondary band
uci set wireless.radio0.disabled='0'
uci set wireless.radio0.country='CN'
uci set wireless.radio0.channel='1'
uci set wireless.radio0.htmode='HE20'
uci set wireless.default_radio0.ssid="${WIFI_SSID}-2.4G"
uci set wireless.default_radio0.encryption='sae-mixed'
uci set wireless.default_radio0.key="$WIFI_PASS"
uci set wireless.default_radio0.ieee80211w='1'

uci commit wireless
wifi reload

echo "WIFI_AND_PASSWORD_APPLIED"
