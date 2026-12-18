#!/usr/bin/env python3
"""Fan control by GPU temperature. EXAMPLE FOR OUR BOARD, it does not start unchanged.

Our board is an ASUS PRIME Z270-A with an NCT6793D fan chip (Linux driver nct6775). Which PWM number drives which fan
is different on every board. Before you use this script:
  1. Switch the machine off, unplug it, and follow every fan cable to its header. The board manual has the names.
  2. Find the chip: the directory /sys/class/hwmon/hwmon*/ whose file `name` says nct6793. If there is none, or if
     Linux reports that ACPI uses the chip, leave it. Let the BIOS run the fans at full speed and do without this script.
  3. Enter in CHANNELS only headers you know, add a verified 'min_rpm' to each, then set CHANNELS_CHECKED to True.
Never slow down an unknown fan to find out what it is: it can be the one on the CPU.
This script also assumes that fanN_input belongs to pwmN. That is true on our board. Check it on yours.

Controlled value: T = highest of edge, junction and memory over all cards, read ONLY from
/run/mi50-sensors/current.json (mi50-sensors.py, every 5 s; this service never touches the cards itself).
Cascade: duct (CHA_FAN2) first, then front (CHA_FAN1), then exhaust (H_AMP_FAN, also by CPU temperature).
Rules: minimum PWM > 0 (our fans stop at 0 %), up at once, down slowly, 3 K hysteresis.
Fail-safe, all fans in CHANNELS at full speed (pwm_enable=0, read back):
  sample older than 20 s, a card or a temperature missing, CPU temperature missing, a fan slower than its min_rpm or
  without a readable speed, the script ends for whatever reason.
If a fan cannot be controlled, the script ends with an error and leaves the fans at full speed.
Measuring mode: while /run/mi50-fans/full-speed exists, all three run at full speed.

Usage: mi50-fans.py [--dry-run | --release]
  --dry-run  shows what it would do and writes nothing, no file either
  --release  sets the fans in CHANNELS to full speed and ends
Optional, from /etc/default/mi50-guard: CARDS (default 2) and EXPECTED_BDFS="0000:03:00.0 0000:06:00.0"
Output: /run/mi50-fans/state.json, journal (changes only), and /var/lib/prometheus/node-exporter/mi50-fans.prom if that
directory exists.
"""
import collections, glob, json, math, os, signal, sys, time

CHANNELS_CHECKED = False    # set this to True when CHANNELS below fits YOUR board

SYS = os.environ.get('SYS', '/sys')          # for tests: a copy of /sys
SENSOR = '/run/mi50-sensors/current.json'
RUN = '/run/mi50-fans'
FULL_SPEED = RUN + '/full-speed'
PROM = '/var/lib/prometheus/node-exporter/mi50-fans.prom'
CYCLE = 2.0
MAX_AGE = 20.0
HYST = 3.0
DOWN_PER_CYCLE = 4          # PWM steps (of 255) per cycle downwards -> 100 % to 35 % in about 80 s
HOLD = 0.0                  # s: speed up only for temperatures that have lasted this long. We use 30, so that short
                            # jobs do not spin the fans up. Keep 0 until you trust your cooling.
IMMEDIATE_FROM = 70.0       # °C: from here on speed up at once (the 85 °C shutdown in mi50-guard is separate)

# pwm index on the NCT6793D -> connector. VALID FOR OUR BOARD ONLY. Channels that are not listed are never touched.
CHANNELS = {
    # min_rpm: below this speed a fan counts as faulty. In one week of use, ours never turned slower than 1231, 958 and 988 rpm.
    'duct':    {'pwm': 3, 'name': 'CHA_FAN2 (MI50 duct)',   'min_rpm': 900, 'curve': [(40, 35), (60, 100)]},
    'front':   {'pwm': 1, 'name': 'CHA_FAN1 (front)',       'min_rpm': 700, 'curve': [(50, 30), (68, 100)]},
    'exhaust': {'pwm': 6, 'name': 'H_AMP_FAN (top + rear)', 'min_rpm': 700, 'curve': [(55, 30), (72, 100)],
                'cpu_curve': [(55, 30), (80, 100)]},
}
MIN_PERCENT = 30


def hwmon(name):
    for h in glob.glob(SYS + '/class/hwmon/hwmon*'):
        try:
            if open(h + '/name').read().strip() == name:
                return h
        except OSError:
            pass
    return None


def read(p):
    return open(p).read().strip()


def write(p, v):
    with open(p, 'w') as f:
        f.write(str(v))


def curve(points, t):
    (t0, p0), (t1, p1) = points
    if t <= t0:
        return p0
    if t >= t1:
        return p1
    return p0 + (p1 - p0) * (t - t0) / (t1 - t0)


def log(msg):
    print(time.strftime('%H:%M:%S'), msg, flush=True)


class Controller:
    def __init__(self, dry_run):
        self.dry_run = dry_run
        self.nct = hwmon('nct6793')
        self.core = hwmon('coretemp')
        if not self.nct:
            raise SystemExit('fan chip nct6793 not found, leave the fans to the BIOS')
        self.current = {k: 255 for k in CHANNELS}       # value currently set, 0..255
        self.last_reason = None
        self.history = collections.deque()          # (ts, T_gpu) of the last HOLD s
        self.warned = set()

    def release(self):
        """Full speed for every fan in CHANNELS: pwm_enable=0 and read back. Goes on if one of them fails."""
        failed = []
        for k, c in CHANNELS.items():
            pwm = f"{self.nct}/pwm{c['pwm']}"
            try:
                write(pwm + '_enable', 0)
                if read(pwm + '_enable') != '0':
                    raise OSError('the chip did not take full-speed mode')
            except OSError as e:
                failed.append(f'{k}: {e}')
                try:
                    write(pwm, 255)                  # second best: highest value in the mode it is in
                except OSError:
                    pass
            self.current[k] = 255
        if failed:
            raise RuntimeError('Check the fans now! ' + ', '.join(failed))

    def temperatures(self):
        """(highest temperature, None) or (None, reason). Every card must give all three values."""
        with open(SENSOR) as f:
            d = json.load(f)
        age = (time.clock_gettime(time.CLOCK_BOOTTIME) - float(d['boot_s'])    # seconds since boot: no clock jumps
               if 'boot_s' in d else time.time() - float(d['ts']))
        if not 0 <= age <= MAX_AGE:
            return None, f'sensor sample is {age:.0f} s old'
        values, complete = [], set()
        wanted = int(os.environ.get('CARDS') or 2)
        addresses = os.environ.get('EXPECTED_BDFS', '').split()
        if wanted not in (1, 2) or (addresses and len(set(addresses)) != wanted):
            return None, 'check CARDS and EXPECTED_BDFS'
        if len(addresses) != len(set(addresses)):
            return None, 'duplicate EXPECTED_BDFS'
        for key, card in d['karten'].items():        # "karten" = cards, see mi50-sensors.py
            three = [card.get(field) for field in ('edge', 'junction', 'mem')]
            if not all(type(v) in (int, float) and math.isfinite(v) and v > 0 for v in three):
                return None, f"temperature missing on {card.get('bdf') or key}"
            values += three
            bdf = card.get('bdf')
            if not isinstance(bdf, str) or not bdf or bdf in complete:
                return None, 'invalid or duplicate BDF'
            complete.add(bdf)
        expected = set(os.environ.get('EXPECTED_BDFS', '').split())
        if expected - complete:
            return None, 'card missing: ' + ' '.join(sorted(expected - complete))
        if not values or len(complete) != wanted:
            return None, f'only {len(complete)} of {wanted} cards in the sensor file'
        return max(values), None

    def cpu_temp(self):
        try:
            return int(read(self.core + '/temp1_input')) / 1000
        except (OSError, TypeError, ValueError):
            return None

    def speeds(self):
        rpm = {}
        for k, c in CHANNELS.items():
            try:
                rpm[k] = int(read(f"{self.nct}/fan{c['pwm']}_input"))
            except (OSError, ValueError):
                rpm[k] = -1                          # not readable, treated like a fan that stands still
        return rpm

    def set_pwm(self, k, value):
        pwm = f"{self.nct}/pwm{CHANNELS[k]['pwm']}"
        if read(pwm + '_enable') != '1':
            write(pwm + '_enable', 1)
        write(pwm, int(value))

    def targets(self, t, tcpu):
        """PWM values for normal control, and the temperature used for speeding up."""
        now = time.monotonic()
        self.history.append((now, t))
        while len(self.history) > 1 and (HOLD <= 0 or now - self.history[0][0] > HOLD):
            self.history.popleft()
        t_up = t if t >= IMMEDIATE_FROM else min(v for _, v in self.history)
        target = {}
        for k, c in CHANNELS.items():
            pc_up = curve(c['curve'], t_up)
            pc_down = curve(c['curve'], t + HYST)          # hysteresis: down only when 3 K below the step
            if 'cpu_curve' in c:
                pc_up = max(pc_up, curve(c['cpu_curve'], tcpu))
                pc_down = max(pc_down, curve(c['cpu_curve'], tcpu + HYST))
            up = round(max(pc_up, MIN_PERCENT) * 2.55)
            down = round(max(pc_down, MIN_PERCENT) * 2.55)
            if up > self.current[k]:
                target[k] = up                                  # up at once
            elif down < self.current[k]:
                target[k] = max(down, self.current[k] - DOWN_PER_CYCLE)   # down slowly
            else:
                target[k] = self.current[k]
        return target, t_up

    def cycle(self):
        # 1. Is there any reason for full speed?
        try:
            t, reason = self.temperatures()
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            t, reason = None, f'sensor file: {type(e).__name__}'
        tcpu = self.cpu_temp()
        if tcpu is None and any('cpu_curve' in c for c in CHANNELS.values()):
            reason = reason or 'CPU temperature missing'
        rpm = self.speeds()
        for k, v in rpm.items():
            floor = CHANNELS[k].get('min_rpm')
            if type(floor) is not int or floor <= 0:
                reason = reason or f'set a verified min_rpm for {k}'
            elif 0 < v < floor:
                reason = reason or f'fan {k} below {floor} rpm'
            if v <= 0:
                reason = reason or (f'fan {k} stands still' if v == 0 else f'speed of fan {k} cannot be read')
        fault = reason is not None
        if not fault and os.path.exists(FULL_SPEED):
            reason = 'Measuring mode (full speed)'

        # 2. Set the fans
        t_up = None
        if reason:
            self.history.clear()
            self.current = {k: 255 for k in CHANNELS}
            if not self.dry_run:
                self.release()
        else:
            target, t_up = self.targets(t, tcpu)
            for k, v in target.items():
                if not self.dry_run:
                    self.set_pwm(k, v)
                self.current[k] = v

        # 3. Report
        if reason != self.last_reason:
            log(f'Fail-safe/mode: {reason}' if reason else 'Normal control')
            self.last_reason = reason
        state = {'ts': time.time(), 't_gpu': t, 't_up': t_up, 't_cpu': tcpu, 'reason': reason, 'dry_run': self.dry_run,
                 'pwm': dict(self.current), 'rpm': rpm}
        if not self.dry_run:
            self.report(state, fault)
        return state

    def report(self, state, fault):
        lines = ['# HELP mi50_fan_pwm Set value 0-255', '# TYPE mi50_fan_pwm gauge']
        lines += [f'mi50_fan_pwm{{channel="{k}"}} {v}' for k, v in state['pwm'].items()]
        lines += ['# TYPE mi50_fan_rpm gauge'] + [f'mi50_fan_rpm{{channel="{k}"}} {v}' for k, v in state['rpm'].items()]
        lines += ['# TYPE mi50_fan_failsafe gauge', f'mi50_fan_failsafe {1 if fault else 0}']
        files = [(RUN + '/state.json', json.dumps(state))]
        if os.path.isdir(os.path.dirname(PROM)):
            files.append((PROM, '\n'.join(lines) + '\n'))
        for path, text in files:
            try:
                write(path + '.tmp', text)
                os.replace(path + '.tmp', path)
            except OSError as e:                     # only a report: cooling goes on
                if path not in self.warned:
                    self.warned.add(path)
                    log(f'{path} cannot be written: {e}')


def main():
    if sys.argv[1:] not in ([], ['--dry-run'], ['--release']):
        raise SystemExit('usage: mi50-fans.py [--dry-run | --release]')
    dry_run = '--dry-run' in sys.argv
    if not CHANNELS_CHECKED and not dry_run:
        raise SystemExit('CHANNELS is the list for our board. Edit it for yours, then set CHANNELS_CHECKED = True in this file.')
    r = Controller(dry_run)
    if '--release' in sys.argv:
        r.release()
        return
    if not dry_run:
        try:
            os.makedirs(RUN, exist_ok=True)      # only for the report, cooling does not depend on it
        except OSError as e:
            log(f'{RUN} cannot be made: {e}')
    stop = {'x': False}
    signal.signal(signal.SIGTERM, lambda *_: stop.__setitem__('x', True))
    signal.signal(signal.SIGINT, lambda *_: stop.__setitem__('x', True))
    log(f"Start ({'DRY RUN, writes nothing' if dry_run else 'active'}), nct={r.nct}")
    last = None
    try:
        while not stop['x']:
            z = r.cycle()
            short = (z['reason'], tuple(v // 26 for v in z['pwm'].values()))   # journal only for steps of about 10 %
            if short != last:
                log(f"T_gpu={z['t_gpu']} T_up={z['t_up']} T_cpu={z['t_cpu']} pwm={z['pwm']} rpm={z['rpm']}")
                last = short
            time.sleep(CYCLE)
    finally:                                 # also after an error, which then ends the service
        if not dry_run:
            r.release()
            log('End, fans in CHANNELS are at full speed')


if __name__ == '__main__':
    main()
