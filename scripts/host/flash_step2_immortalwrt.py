import os
import socket
import subprocess
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
LOG_PATH = Path(os.environ.get("FLASH_LOG_PATH", REPO_ROOT / "logs" / "cudy_flash_step2.log"))
LOG_PATH.parent.mkdir(parents=True, exist_ok=True)

def log(msg):
    ts = time.strftime('%Y-%m-%d %H:%M:%S')
    line = f'[{ts}] {msg}'
    print(line, flush=True)
    with open(LOG_PATH, 'a', encoding='utf-8') as f:
        f.write(line + '\n')

with open(LOG_PATH, 'w', encoding='utf-8') as f:
    f.write('')

log('Armed! Waiting 6s before executing sysupgrade -n /tmp/immortalwrt.bin...')
time.sleep(6)

cmd = [
    'ssh', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL',
    '-o', 'ConnectTimeout=10', '-o', 'BatchMode=yes',
    'root@192.168.1.1', 'sysupgrade -n /tmp/immortalwrt.bin'
]
log('Executing sysupgrade -n /tmp/immortalwrt.bin ...')
try:
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
    log(f'sysupgrade rc={p.returncode}')
    if p.stdout:
        log('stdout: ' + p.stdout.strip())
    if p.stderr:
        log('stderr: ' + p.stderr.strip())
except Exception as e:
    log(f'sysupgrade connection closed/exception (expected during reboot): {e}')

log('Waiting 20s for NAND write & reboot to begin...')
time.sleep(20)

start_t = time.time()
immortal_ready = False
while time.time() - start_t < 240:
    time.sleep(5)
    elapsed = int(time.time() - start_t) + 20
    try:
        s = socket.create_connection(('192.168.1.1', 22), timeout=2)
        s.settimeout(2)
        banner = s.recv(128).decode('utf-8', errors='ignore').strip()
        s.close()
        if 'dropbear' in banner.lower() or 'ssh-2.0' in banner.lower():
            # Verify it is ImmortalWrt 24.10.6
            check = subprocess.run(
                ['ssh', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL',
                 '-o', 'ConnectTimeout=5', '-o', 'BatchMode=yes',
                 'root@192.168.1.1', 'cat /etc/openwrt_release'],
                capture_output=True, text=True, timeout=10
            )
            if 'ImmortalWrt' in check.stdout and '24.10.6' in check.stdout:
                log(f'[{elapsed}s] CONFIRMED ImmortalWrt 24.10.6 is LIVE!')
                log(check.stdout.strip())
                immortal_ready = True
                break
            else:
                log(f'[{elapsed}s] SSH up, release check: {check.stdout.strip()[:120]}')
    except Exception:
        pass

if immortal_ready:
    log('Waiting up to 45s for WAN DHCP & internet connectivity...')
    for i in range(15):
        time.sleep(3)
        try:
            s = socket.create_connection(('223.5.5.5', 53), timeout=2)
            s.close()
            log(f'Internet restored after {(i+1)*3}s!')
            break
        except Exception:
            pass

log(f'Step 2 finished. immortal_ready={immortal_ready}')
