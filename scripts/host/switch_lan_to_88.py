import os
import subprocess
import time
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
LOG_PATH = Path(os.environ.get("LAN_SWITCH_LOG_PATH", REPO_ROOT / "logs" / "lan_switch_88.log"))
SSH_KEY = os.environ.get("TR3000_SSH_KEY", str(REPO_ROOT / ".ssh" / "%%%%%%%"))
SSH_USER = os.environ.get("ROUTER_SSH_USER", "%%%%%%%")
OLD_LAN_IP = os.environ.get("OLD_LAN_IP", "192.168.1.1")
TARGET_LAN_IP = os.environ.get("TARGET_LAN_IP", "%%%%%%%")
WIN_IFACE = os.environ.get("WIN_ETH_IFACE", "以太网")
LOG_PATH.parent.mkdir(parents=True, exist_ok=True)

def log(msg):
    ts = time.strftime('%Y-%m-%d %H:%M:%S')
    line = f'[{ts}] {msg}'
    print(line, flush=True)
    with open(LOG_PATH, 'a', encoding='utf-8') as f:
        f.write(line + '\n')

with open(LOG_PATH, 'w', encoding='utf-8') as f:
    f.write('')

log(f'Armed! Waiting 5s before switching TR3000 LAN IP {OLD_LAN_IP} -> {TARGET_LAN_IP}...')
time.sleep(5)

ssh_base = [
    'ssh', '-i', SSH_KEY,
    '-o', 'StrictHostKeyChecking=no',
    '-o', 'UserKnownHostsFile=NUL',
    '-o', 'ConnectTimeout=8',
    '-o', 'BatchMode=yes',
]

# Trigger LAN IP change asynchronously on router so SSH closes cleanly
remote_cmd = (
    f"uci set network.lan.ipaddr='{TARGET_LAN_IP}' && "
    "uci commit network && "
    "(sleep 1; /etc/init.d/network reload; sleep 2; /etc/init.d/dnsmasq restart; /etc/init.d/nikki restart) >/dev/null 2>&1 &"
)
log(f'Sending LAN IP change command to {OLD_LAN_IP}...')
p = subprocess.run(ssh_base + [f'{SSH_USER}@{OLD_LAN_IP}', remote_cmd], capture_output=True, text=True, timeout=15)
log(f'Command rc={p.returncode}')

time.sleep(5)
log('Renewing Windows Ethernet DHCP lease...')
subprocess.run(['ipconfig', '/release', WIN_IFACE], capture_output=True, timeout=15)
time.sleep(2)
r = subprocess.run(['ipconfig', '/renew', WIN_IFACE], capture_output=True, text=True, timeout=30)
log('ipconfig /renew rc=' + str(r.returncode))

# Wait for TARGET_LAN_IP SSH and verify Nikki + Google
ok = False
for i in range(15):
    time.sleep(3)
    try:
        chk = subprocess.run(
            ssh_base + [f'{SSH_USER}@{TARGET_LAN_IP}',
                "ip -4 -br addr show br-lan; "
                "echo '---GOOGLE---'; "
                "curl -s -o /dev/null -w 'HTTP=%{http_code} TIME=%{time_total}s\n' --max-time 8 https://www.google.com/generate_204; "
                "echo '---BAIDU---'; "
                "curl -s -o /dev/null -w 'HTTP=%{http_code} TIME=%{time_total}s\n' --max-time 8 https://www.baidu.com/; "
                "echo '---UI---'; "
                "curl -s -o /dev/null -w 'UI=%{http_code}\n' --max-time 5 http://127.0.0.1:9090/ui/; "
                "echo '---WATCHDOG---'; "
                "logread | grep wan-failover | tail -n 3"
            ],
            capture_output=True, text=True, timeout=20
        )
        if chk.returncode == 0 and TARGET_LAN_IP in chk.stdout:
            log(f'SUCCESS on attempt {i+1}!')
            log(chk.stdout.strip())
            if 'HTTP=204' in chk.stdout:
                ok = True
                break
    except Exception as e:
        log(f'attempt {i+1}: {e}')

# Also verify Windows can reach http://<TARGET_LAN_IP>/ directly
try:
    with urllib.request.urlopen(f'http://{TARGET_LAN_IP}/', timeout=5) as resp:
        log(f'Windows -> http://{TARGET_LAN_IP}/ HTTP {resp.status}')
except Exception as e:
    log(f'Windows -> http://{TARGET_LAN_IP}/ err: {e}')

log(f'LAN switch finished. ok={ok}')
