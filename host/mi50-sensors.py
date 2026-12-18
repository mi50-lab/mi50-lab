#!/usr/bin/env python3
"""Central sensor reader for MI50 cards. Runs as root on the host.

Why: every sensor read makes amdgpu request a metrics table from the card's power management firmware (SMU).
On our machine several readers at the same time (metrics exporter, temperature guard, benchmark sampler) hit
clock changes and caused `Failed to send message 0x10`. So only this service reads the cards, every 5 s, and
everything else reads its file. The power limit script also has to talk to the cards. A lock keeps the two apart.

Output
  /run/mi50-sensors/current.json               latest sample (written atomically), for the emergency shutdown, the fan
                                               control and others. Everybody on the host may read it.
  /var/lib/prometheus/node-exporter/mi50.prom  for a Prometheus node exporter, only if that directory exists
  /var/log/mi50-sensors/YYYY-MM-DD.csv         every sample, one line per card with its PCI address (kept for 14 days)
  /var/log/mi50-sensors/events/*.json          amdgpu/SMU/RAS kernel messages with context: 2 min before, 30 s after,
                                               process numbers (PIDs) that use a card, uptime. The newest 200 are kept.
If the Prometheus file, the CSV or an event cannot be written, the service says so once and goes on measuring.
Events are a help, not a complete record: messages from before the service started are missing, and a shutdown can
come before an event is written. The kernel log (journalctl -k) has all of them.

The JSON key "karten" (German for "cards") is kept on purpose: the engine patch reads it when STRATA_GPU_BUSY_FILE
points to this file.

For tests these can be set from outside: SYS (a copy of /sys), RUN, LOG, PROM, LOCK.
"""
import collections, datetime, fcntl, glob, json, os, re, subprocess, sys, threading, time

INTERVAL = 5.0
SYS = os.environ.get('SYS', '/sys')
RUN = os.environ.get('RUN', '/run/mi50-sensors')
LOG = os.environ.get('LOG', '/var/log/mi50-sensors')
PROM = os.environ.get('PROM', '/var/lib/prometheus/node-exporter/mi50.prom')
LOCK = os.environ.get('LOCK', '/run/mi50-io.lock' if SYS == '/sys' else SYS + '/mi50-io.lock')
KEEP_DAYS = 14
KEEP_EVENTS = 200
BURST_LINES = 500            # an event is closed at this many lines ...
BURST_SECONDS = 30           # ... or at this age, even if the messages go on
PATTERN = re.compile(r'amdgpu|powerplay|SMU|smu|ERREVENT|RAS|ring \S+ timeout|kfd|DMAR|AMD-Vi', re.I)
HARMLESS = re.compile(r'(lock|unlock) the bus from SMU|RAS: Correctable Errors collector initialized|ras initialized successfully', re.I)

history = collections.deque(maxlen=int(600 / INTERVAL))   # 10 minutes in memory
lock = threading.Lock()
counts = collections.Counter()
read_errors = collections.Counter()
warned = set()


def warn_once(what, error):
    """An optional output failed. Say it once and go on: measuring must not stop because of a full disk."""
    if what not in warned:
        warned.add(what)
        print(f'{what} cannot be written: {error}. Measuring goes on.', file=sys.stderr, flush=True)


def cards():
    """All MI50 with a loaded driver. Reads only the Linux device tree, not the cards."""
    out = []
    for dev in sorted(glob.glob(SYS + '/bus/pci/devices/*')):
        try:
            if open(dev + '/vendor').read().strip() == '0x1002' and open(dev + '/device').read().strip() == '0x66a1':
                hw = glob.glob(dev + '/hwmon/hwmon*')
                if hw:
                    out.append((os.path.basename(dev), dev, hw[0]))
        except OSError:
            pass
    return out


def read(path, divisor=1):
    try:
        return int(open(path).read().strip()) / divisor
    except (OSError, ValueError):
        return None


def measure(card_list):
    sample = {'ts': time.time(), 'time': datetime.datetime.now().astimezone().isoformat(timespec='seconds'), 'karten': {},
              'boot_s': time.clock_gettime(time.CLOCK_BOOTTIME),   # for the age of the sample: does not jump with the clock
              'read_errors': {}}   # only errors of THIS sample (sum since start: read_errors_total)
    for i, (bdf, dev, hw) in enumerate(card_list, 1):
        k = {'bdf': bdf}
        sample['karten'][f'k{i}'] = k
        for j, field in enumerate(('edge', 'junction', 'mem'), 1):
            v = read(f'{hw}/temp{j}_input', 1000)
            k[field] = v if v is not None and v > 0 else None
            if v is not None and v >= 80:
                # Preserve a hot reading even if the very next read hangs.
                write_atomic(RUN + '/current.json', json.dumps(sample))
    for i, (bdf, dev, hw) in enumerate(card_list, 1):
        k = sample['karten'][f'k{i}']
        k.update({
            'power_w': read(hw + '/power1_input', 1e6) if os.path.exists(hw + '/power1_input') else read(hw + '/power1_average', 1e6),
            'cap_w': read(hw + '/power1_cap', 1e6),
            'sclk_mhz': read(hw + '/freq1_input', 1e6), 'mclk_mhz': read(hw + '/freq2_input', 1e6), 'vddgfx_mv': read(hw + '/in0_input'),
            'busy_pct': read(dev + '/gpu_busy_percent'),
            'vram_used_mib': read(dev + '/mem_info_vram_used', 1048576), 'vram_total_mib': read(dev + '/mem_info_vram_total', 1048576),
        })
        for f, v in k.items():
            if v is None and f != 'bdf':
                read_errors[(bdf, f)] += 1
                sample['read_errors'][f'{bdf}:{f}'] = 1
    return sample


def measure_locked():
    """One sample, while neither the power limit script nor a direct check by the guard talks to the cards."""
    with open(LOCK, 'a') as io_lock:
        fcntl.flock(io_lock, fcntl.LOCK_EX)
        return measure(cards())


def write_atomic(path, text, mode=0o644):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        f.write(text)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


FIELDS = ['edge', 'junction', 'mem', 'power_w', 'cap_w', 'sclk_mhz', 'mclk_mhz', 'vddgfx_mv', 'busy_pct', 'vram_used_mib']


def csv_line(sample):
    """One line per card. The columns never change, whichever card is missing."""
    path = f'{LOG}/{sample["time"][:10]}.csv'
    new = not os.path.exists(path)
    with open(path, 'a') as f:
        if new:
            f.write('time,bdf,' + ','.join(FIELDS) + '\n')
        for _, d in sorted(sample['karten'].items()):
            values = ['' if d[field] is None else (f'{d[field]:.1f}' if field == 'power_w' else f'{d[field]:.0f}')
                      for field in FIELDS]
            f.write(','.join([sample['time'], d['bdf']] + values) + '\n')


def prom(sample):
    if not os.path.isdir(os.path.dirname(PROM)):
        return                                # no Prometheus on this machine
    lines = ['# HELP mi50_sensor Value from the central MI50 sensor reader (5 s)', '# TYPE mi50_sensor gauge']
    for k, d in sorted(sample['karten'].items()):
        for field in FIELDS + ['vram_total_mib']:
            if d.get(field) is not None:
                lines.append(f'mi50_sensor{{card="{k}",bdf="{d["bdf"]}",field="{field}"}} {d[field]}')
    lines += ['# HELP mi50_sensor_time_seconds Time of the last sample', '# TYPE mi50_sensor_time_seconds gauge',
              f'mi50_sensor_time_seconds {sample["ts"]:.0f}',
              '# HELP mi50_kernel_events_total amdgpu/SMU/RAS kernel messages since the service started', '# TYPE mi50_kernel_events_total counter']
    for kind in ('smu', 'ras', 'reset', 'other'):
        lines.append(f'mi50_kernel_events_total{{kind="{kind}"}} {counts[kind]}')
    write_atomic(PROM, '\n'.join(lines) + '\n')


def gpu_processes():
    """Numbers of all processes (also in containers) that have /dev/kfd open, read from /proc, without fuser.
    Only the number: a command line can contain keys and private paths."""
    out = []
    for p in glob.glob('/proc/[0-9]*'):
        try:
            if any(os.readlink(fd) == '/dev/kfd' for fd in glob.glob(p + '/fd/*')):
                out.append({'pid': int(p[6:])})
        except OSError:
            pass
    return out


def kind_of(lines):
    t = ' '.join(lines)
    if re.search(r'reset', t, re.I): return 'reset'
    if re.search(r'RAS|ERREVENT|ECC|uncorrectable', t, re.I): return 'ras'
    if re.search(r'SMU|smu|powerplay|Failed to send message', t): return 'smu'
    return 'other'


def event(lines):
    kind = kind_of(lines)
    counts[kind] += 1
    t0 = time.time()
    with lock:
        before = list(history)[-int(120 / INTERVAL):]
    processes = gpu_processes()
    time.sleep(30)                       # record another 30 s
    with lock:
        after = [s for s in history if s['ts'] > t0]
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    path = f'{LOG}/events/{stamp}-{kind}.json'
    try:
        data = {'kind': kind, 'kernel': lines, 'detected': datetime.datetime.fromtimestamp(t0).astimezone().isoformat(timespec='seconds'),
                'uptime_s': float(open('/proc/uptime').read().split()[0]), 'gpu_processes': processes,
                'samples_before_2min': before, 'samples_after_30s': after, 'interval_s': INTERVAL}
        write_atomic(path, json.dumps(data, ensure_ascii=False, indent=1), 0o600)
        subprocess.run(['logger', '-t', 'mi50-sensors', f'kernel event {kind} recorded: {path}'])
    except OSError as e:
        warn_once('event file', e)


pending = {'lines': [], 'first': 0.0, 'last': 0.0}
pending_lock = threading.Lock()


def journal_watcher():
    """Follows the kernel log; lines that belong together (less than 3 s apart) become one event."""
    while True:
        p = subprocess.Popen(['journalctl', '-kf', '-n', '0', '-o', 'short-iso'], stdout=subprocess.PIPE, text=True)
        for line in p.stdout:
            line = line.rstrip()
            if PATTERN.search(line) and not HARMLESS.search(line):
                with pending_lock:
                    now = time.time()
                    if not pending['lines']:
                        pending['first'] = now
                    if len(pending['lines']) < BURST_LINES:      # the rest of a flood is only in the kernel log
                        pending['lines'].append(line)
                    pending['last'] = now
        p.wait(); time.sleep(5)


def collector():
    while True:
        time.sleep(1)
        now = time.time()
        with pending_lock:
            if pending['lines'] and (now - pending['last'] >= 3 or now - pending['first'] >= BURST_SECONDS):
                lines, pending['lines'] = pending['lines'], []
            else:
                continue
        threading.Thread(target=event, args=(lines,), daemon=True).start()


def clean_up():
    limit = time.time() - KEEP_DAYS * 86400
    for f in glob.glob(LOG + '/*.csv'):
        if os.path.getmtime(f) < limit:
            os.remove(f)
    for f in sorted(glob.glob(LOG + '/events/*.json'))[:-KEEP_EVENTS]:      # the names begin with the date
        os.remove(f)


def optional(what, function, *args):
    try:
        function(*args)
    except OSError as e:
        warn_once(what, e)


def main():
    os.umask(0o077)
    os.makedirs(RUN, exist_ok=True)
    os.chmod(RUN, 0o755)                      # others may read the current values ...
    optional('log directory', lambda: os.makedirs(LOG + '/events', exist_ok=True))        # ... but not the logs
    threading.Thread(target=journal_watcher, daemon=True).start()
    threading.Thread(target=collector, daemon=True).start()
    last_cleanup = 0
    next_run = time.monotonic()
    while True:
        sample = measure_locked()
        sample['read_errors_total'] = {f'{b}:{f}': n for (b, f), n in read_errors.items()}
        with lock:
            history.append(sample)
        write_atomic(RUN + '/current.json', json.dumps(sample, ensure_ascii=False))
        optional('CSV file', csv_line, sample)
        optional('Prometheus file', prom, sample)
        if time.time() - last_cleanup > 3600:
            optional('old log files', clean_up); last_cleanup = time.time()
        next_run = max(next_run + INTERVAL, time.monotonic())      # after a delay, do not catch up with extra readings
        time.sleep(max(0.0, next_run - time.monotonic()))


if __name__ == '__main__':
    main()
