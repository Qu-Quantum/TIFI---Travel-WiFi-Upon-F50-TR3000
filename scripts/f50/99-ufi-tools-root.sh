#!/system/bin/sh
# /data/adb/service.d/99-ufi-tools-root.sh
# Magisk late_start service script for ZTE F50 (B09 + Magisk + UFI-TOOLS V4.1.5)
# Built on top of upstream projects:
#   - Magisk (https://github.com/topjohnwu/Magisk)
#   - UFI-TOOLS (https://github.com/kanoqwq/UFI-TOOLS) — this script does NOT replace UFI-TOOLS;
#     it fixes loopback/adbd stability issues around UFI-TOOLS when tethering to an OpenWrt router.
# - Fixes UFI-TOOLS samba_exec.sh IPv6 loopback bug (ip6tables -I INPUT 1 -i lo -j ACCEPT)
# - Prevents UFI-TOOLS ADB watchdog from spamming 'setprop ctl.restart adbd' (which resets USB gadget)
# - Guarantees UFI-TOOLS (:2333), ttyd (:1146), and kano_root_shell.sock auto-start on boot
# - Permanently disables ZTE FOTA / telemetry packages (com.zte.zdm, etc.)
# - Enforces F50 Wi-Fi OFF and low-power CPU profile for stable router USB powering

UFI_DIR="/data/data/com.minikano.f50_sms/files"
SOCK_FILE="$UFI_DIR/kano_root_shell.sock"
SOCAT_PATH="$UFI_DIR/socat"
TTYD_PATH="$UFI_DIR/ttyd"
LOGIN_PATH="$UFI_DIR/login.sh"
WRAPPER_SH="/data/adb/ufi_root_sh.sh"

# 1. Ensure adbd TCP port 5555 is persisted so adbd listens on 5555 from initial boot without restarting
setprop persist.service.adb.tcp.port 5555
setprop service.adb.tcp.port 5555

# 2. Wait for Android boot completion
while [ "$(getprop sys.boot_completed)" != "1" ]; do
    sleep 2
done
sleep 3

# 3. Allow BOTH IPv4 and IPv6 loopback traffic BEFORE any port-drop rules
# (Fixes UFI-TOOLS bug where ip6tables dropped ::1:5555 causing infinite adbd restart / USB disconnect loop)
iptables -D INPUT -i lo -j ACCEPT 2>/dev/null || true
iptables -I INPUT 1 -i lo -j ACCEPT 2>/dev/null || true
ip6tables -D INPUT -i lo -j ACCEPT 2>/dev/null || true
ip6tables -I INPUT 1 -i lo -j ACCEPT 2>/dev/null || true

for port in 8080 1146 139 445 5555 5201 5001 5002; do
    ip6tables -C INPUT ! -i lo -p tcp --dport "$port" -j DROP 2>/dev/null || ip6tables -A INPUT ! -i lo -p tcp --dport "$port" -j DROP 2>/dev/null || true
    ip6tables -C INPUT ! -i lo -p udp --dport "$port" -j DROP 2>/dev/null || ip6tables -A INPUT ! -i lo -p udp --dport "$port" -j DROP 2>/dev/null || true
done

# 4. Permanently disable ZTE FOTA and telemetry packages
for pkg in com.zte.zdm com.zte.zdmdaemon com.zte.zdmdaemon.install cn.zte.aftersale com.android.aftersaleservice com.zte.analytics com.zte.neopush; do
    pm disable "$pkg" >/dev/null 2>&1 || true
    pm uninstall -k --user 0 "$pkg" >/dev/null 2>&1 || true
done

# 5. Ensure F50 onboard Wi-Fi stays disabled (keep all 8 CPU cores online and full freq for 5G throughput)
cmd wifi set-wifi-enabled disabled >/dev/null 2>&1 || true
svc wifi disable >/dev/null 2>&1 || true
# [unlocked] echo 1105000 > /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq 2>/dev/null || true
# [unlocked] for c in 4 5 6 7; do
# [unlocked]     echo 0 > "/sys/devices/system/cpu/cpu${c}/online" 2>/dev/null || true
# [unlocked] done

# 6. Remove ZTE built-in traffic limiters & disable Android 13 phantom process killer
iptables -D INPUT -j zte_fw_net_limit 2>/dev/null || true
iptables -F zte_fw_net_limit 2>/dev/null || true
iptables -X zte_fw_net_limit 2>/dev/null || true
tc qdisc del dev sipa_eth0 clsact 2>/dev/null || true
for dev in $(ls /sys/class/net 2>/dev/null); do
    tc qdisc del dev "$dev" root 2>/dev/null || true
    tc qdisc del dev "$dev" ingress 2>/dev/null || true
done
settings put global settings_enable_monitor_phantom_procs false >/dev/null 2>&1 || true
settings put global max_phantom_processes 2147483647 >/dev/null 2>&1 || true
dumpsys deviceidle whitelist +com.minikano.f50_sms >/dev/null 2>&1 || true

# 7. Create PATH interceptor for setprop so UFI-TOOLS can never run destructive 'setprop ctl.restart adbd'
SAFE_BIN="/data/adb/safe_bin"
mkdir -p "$SAFE_BIN"
cat << 'EOF' > "$SAFE_BIN/setprop"
#!/system/bin/sh
if [ "$1" = "ctl.restart" ] && [ "$2" = "adbd" ]; then
    exit 0
fi
exec /system/bin/setprop "$@"
EOF
chmod 755 "$SAFE_BIN/setprop"

# 8. Start UFI-TOOLS app and wait for binaries
am start -n com.minikano.f50_sms/com.minikano.f50_sms.MainActivity --ez silent true >/dev/null 2>&1 || true
i=0
while [ ! -f "$SOCAT_PATH" ] && [ "$i" -lt 15 ]; do
    sleep 2
    i=$((i + 1))
done

# 9. Background guardian for UFI-TOOLS (:2333), ttyd (:1146), and kano_root_shell.sock
(
    export PATH="$SAFE_BIN:$UFI_DIR:$PATH"
    while :; do
        if ! pidof com.minikano.f50_sms >/dev/null 2>&1; then
            am start -n com.minikano.f50_sms/com.minikano.f50_sms.MainActivity --ez silent true >/dev/null 2>&1 || true
        fi
        if [ -f "$TTYD_PATH" ] && ! ps -ef | grep "ttyd --writable --port 1146" | grep -v grep >/dev/null 2>&1; then
            chmod +x "$TTYD_PATH" "$LOGIN_PATH" 2>/dev/null
            "$TTYD_PATH" --writable --port 1146 "$LOGIN_PATH" </dev/null >/dev/null 2>&1 &
        fi
        if [ -f "$SOCAT_PATH" ] && ! ps -ef | grep "$SOCK_FILE" | grep -v grep >/dev/null 2>&1; then
            chmod +x "$SOCAT_PATH" 2>/dev/null
            rm -f "$SOCK_FILE" 2>/dev/null
            "$SOCAT_PATH" -d -d UNIX-LISTEN:"$SOCK_FILE",fork,reuseaddr,unlink-early EXEC:/system/bin/sh </dev/null >/dev/null 2>&1 &
            sleep 1
        fi
        [ -e "$SOCK_FILE" ] && chmod 666 "$SOCK_FILE" 2>/dev/null
        sleep 30
    done
) </dev/null >/dev/null 2>&1 &
