import urllib.request, os, sys, time, concurrent.futures, threading

def download_range(url, start, end, out_path, lock, progress, idx):
    headers = {'User-Agent': 'Mozilla/5.0', 'Range': f'bytes={start}-{end}'}
    for attempt in range(5):
        try:
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=60) as r:
                offset = start
                while True:
                    chunk = r.read(131072)
                    if not chunk:
                        break
                    with lock:
                        with open(out_path, 'r+b') as f:
                            f.seek(offset)
                            f.write(chunk)
                        progress[0] += len(chunk)
                    offset += len(chunk)
            if offset != end + 1:
                raise IOError(f'Short read on part {idx}: {offset} != {end + 1}')
            return True
        except Exception as e:
            print(f'[part {idx}] attempt {attempt+1} err: {e}', flush=True)
            time.sleep(2 * (attempt + 1))
    raise RuntimeError(f'Part {idx} failed after 5 attempts')

def main():
    url = sys.argv[1]
    out_path = sys.argv[2]
    workers = int(sys.argv[3]) if len(sys.argv) > 3 else 8

    req = urllib.request.Request(url, method='HEAD', headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=30) as r:
        final_url = r.geturl()
        total = int(r.headers.get('Content-Length', '0'))
    print(f'Final URL: {final_url[:100]}... Total: {total} bytes ({total/1048576:.1f} MB)', flush=True)
    if total <= 0:
        raise RuntimeError('Server did not return Content-Length')

    # Pre-allocate file
    with open(out_path, 'wb') as f:
        f.truncate(total)

    part_size = (total + workers - 1) // workers
    ranges = []
    for i in range(workers):
        s = i * part_size
        e = min(total - 1, s + part_size - 1)
        if s <= e:
            ranges.append((i, s, e))

    lock = threading.Lock()
    progress = [0]
    t0 = time.time()
    stop_flag = [False]

    def reporter():
        while not stop_flag[0]:
            time.sleep(5)
            elapsed = max(1, time.time() - t0)
            done = progress[0]
            pct = done * 100.0 / total
            spd = done / elapsed / 1048576.0
            print(f'Progress: {done/1048576:.1f}/{total/1048576:.1f} MB ({pct:.1f}%) @ {spd:.2f} MB/s', flush=True)

    rep = threading.Thread(target=reporter, daemon=True)
    rep.start()

    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
            futs = [ex.submit(download_range, final_url, s, e, out_path, lock, progress, i) for i, s, e in ranges]
            for fut in concurrent.futures.as_completed(futs):
                fut.result()
    finally:
        stop_flag[0] = True

    elapsed = max(0.1, time.time() - t0)
    print(f'DONE! {total} bytes in {elapsed:.1f}s ({total/elapsed/1048576:.2f} MB/s)', flush=True)

if __name__ == '__main__':
    main()
