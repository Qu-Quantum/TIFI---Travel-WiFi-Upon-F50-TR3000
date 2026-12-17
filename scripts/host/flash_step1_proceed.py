import os
import socket
import time
import urllib.error
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
LOG_PATH = Path(os.environ.get("FLASH_LOG_PATH", REPO_ROOT / "logs" / "cudy_flash_step1.log"))
SYSAUTH_PATH = Path(os.environ.get("CUDY_SYSAUTH_PATH", REPO_ROOT / "firmware" / "cudy_sysauth.txt"))
LOG_PATH.parent.mkdir(parents=True, exist_ok=True)


def log(msg):
    ts = time.strftime('%Y-%m-%d %H:%M:%S')
    line = f'[{ts}] {msg}'
    print(line, flush=True)
    with open(LOG_PATH, 'a', encoding='utf-8') as f:
        f.write(line + '\n')


with open(LOG_PATH, 'w', encoding='utf-8') as f:
    f.write('')

log('Armed! Waiting 6s before firing /cgi-bin/luci/admin/system/reboot/apply?upgrade=true...')
time.sleep(6)

with open(SYSAUTH_PATH, 'r', encoding='utf-8') as f:
    sysauth = f.read().strip()

url = 'http://192.168.10.1/cgi-bin/luci/admin/system/reboot/apply?upgrade=true'
req = urllib.request.Request(
    url,
    headers={
        'User-Agent': 'Mozilla/5.0',
        'Cookie': f'sysauth={sysauth}',
        'X-Requested-With': 'XMLHttpRequest',
        'Referer': 'http://192.168.10.1/cgi-bin/luci/admin/setup?active=autoupgrade',
    }
)
log('Calling ' + url)
try:
    with urllib.request.urlopen(req, timeout=20) as r:
        body = r.read().decode('utf-8', errors='ignore')
        log(f'apply HTTP {r.status}, len={len(body)}, body={body[:300]!r}')
except Exception as e:
    log(f'apply exception (expected when router drops network to flash): {e}')

log('Waiting for 192.168.10.1 to go down and OpenWrt dropbear SSH on 192.168.1.1:22 to come up...')
start_t = time.time()
old_down_logged = False
ssh_ready = False

while time.time() - start_t < 240:
    time.sleep(5)
    elapsed = int(time.time() - start_t)
    if not old_down_logged and elapsed >= 15:
        try:
            urllib.request.urlopen('http://192.168.10.1/', timeout=2)
            log(f'[{elapsed}s] 192.168.10.1 still up...')
        except Exception:
            log(f'[{elapsed}s] CONFIRMED: 192.168.10.1 is DOWN (flashing & rebooting!)')
            old_down_logged = True
    if old_down_logged:
        try:
            s = socket.create_connection(('192.168.1.1', 22), timeout=2)
            s.settimeout(2)
            banner = s.recv(128).decode('utf-8', errors='ignore').strip()
            s.close()
            log(f'[{elapsed}s] 192.168.1.1:22 banner: {banner}')
            if 'dropbear' in banner.lower() or 'ssh-2.0' in banner.lower():
                ssh_ready = True
                break
        except Exception:
            pass

if ssh_ready:
    log('OpenWrt SSH is UP! Waiting up to 45s for WAN DHCP & internet restoration...')
    for i in range(15):
        time.sleep(3)
        try:
            s = socket.create_connection(('223.5.5.5', 53), timeout=2)
            s.close()
            log(f'Internet connectivity restored after {(i+1)*3}s!')
            break
        except Exception:
            pass

log(f'Step 1 watcher finished. old_down={old_down_logged}, ssh_ready={ssh_ready}')
