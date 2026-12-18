#!/usr/bin/env python3
"""The measurement behind docs/MEASUREMENTS.md: same prompts, same reading texts, same sensor list.

Run it against a server that is already running and has nothing else to do. It only sends requests.

  python3 tools/measure.py --url http://127.0.0.1:8080 --out result.json
  python3 tools/measure.py --parts v --out pictures.json          # only the pictures (mode full)
  python3 tools/measure.py --dump-texts texts/                     # write the two reading prompts and stop

Use --parts dec18 for the 18 December sequence, including both picture rounds.
Parts (default pdelh, add v for pictures, a for answer times):
  p  writing, short: the 4 prompts with up to 256 tokens each, 3 blocks. Block 1 warms up and does not count.
  d  writing, long: the same 4 prompts with up to 512 tokens each, thinking off, 2 blocks
  e  reading 7.6K: a generated log of 172 entries, 3 times with a different first line
  l  reading 26K: the same with 600 entries, once
  h  sensor list: 160 invented sensors in the system prompt, 4 questions, conversation cache on
  v  pictures: the 4 pictures in data/images one by one, then all 4 in one question
  a  answer time after a long prompt: 7.6K + 512 tokens and 26K + 1,024 tokens, thinking off

Every request uses temperature 0, and the cache only where noted. The result file has times and token counts
from the server, a checksum of every answer (same checksum = same answer), and the answers to the pictures.
If /run/mi50-sensors/current.json exists (host/mi50-sensors.py), it also notes temperatures, power and free memory.
The engine counts the tokens. Speed = all counted tokens / all counted time, per part, as in MEASUREMENTS.
"""
import argparse, base64, hashlib, json, os, statistics, sys, threading, time, urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

# The four prompts of every measurement since November 2026. Two German, two English, like our daily use.
PROMPTS = [
    ("de_technik", "Erkläre ausführlich, wie eine Wärmepumpe funktioniert, und nenne Vor- und Nachteile für ein Einfamilienhaus."),
    ("en_code", "Write a Python function that parses a CSV file of bank transactions and returns monthly totals per category. Include type hints, a docstring and pytest unit tests."),
    ("de_prosa", "Schreibe eine kurze Geschichte über einen kleinen schwarzen Hund, der nachts im Garten einem Fuchs begegnet."),
    ("en_wissen", "Summarize the key differences between TCP and UDP and give three real-world examples where each protocol is preferred."),
]
GREEDY = {"temperature": 0, "top_k": 1, "seed": 1}
THINK_OFF = {"enable_thinking": False}

# The generated reading text: an invented operating log in German with one hidden code word in the middle.
PHRASES = ["Druck stabil", "leichte Schwankung", "Wartung empfohlen", "Filter gereinigt", "Sensor geprüft",
           "Ventil nachgestellt", "kein Befund", "Lüfter laut", "Kondensat abgeleitet", "Messung wiederholt"]


def long_prompt(entries, needle_at, first):
    lines = [f"Anlage {first}. Hier ist ein langes technisches Betriebsprotokoll. Lies es vollständig; danach folgt eine Frage."]
    for i in range(1, entries + 1):
        if i == needle_at:
            lines.append(f"Abschnitt {i}: Sonderhinweis der Schichtleitung: Das Codewort für die Übergabe lautet SCHWALBENNEST-42.")
        lines.append(f"Abschnitt {i}: Pumpe P{i % 7} meldet {(i * 37) % 1000} kPa bei {(i * 13) % 90} °C, "
                     f"Durchfluss {(i * 53) % 400} l/min, Bemerkung: {PHRASES[i % len(PHRASES)]}.")
    lines.append("Frage: Wie lautet das Codewort für die Übergabe, und in welchem Abschnitt steht es? Antworte in einem Satz.")
    return "\n".join(lines)


def sensor_list(value_150):
    # 160 invented pressure sensors. Only sensor 150 changes between the questions.
    return "Du beantwortest Fragen zum Haus. Zustände:\n" + "\n".join(
        f"sensor.druck_{i:03d}: {value_150 if i == 150 else (i * 37) % 900 + 100} hPa, Raum {i % 12}, "
        f"aktualisiert vor {(i * 7) % 60} Minuten, Batterie {(i * 13) % 100} %" for i in range(1, 161))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--url", default="http://127.0.0.1:8080")
    ap.add_argument("--key", default=os.environ.get("STRATA_API_KEY", ""), help="only if the server asks for one")
    ap.add_argument("--out", default="result.json")
    ap.add_argument("--parts", default="pdelh")
    ap.add_argument("--images", default=str(REPO / "data" / "images"))
    ap.add_argument("--sensors", default="/run/mi50-sensors/current.json")
    ap.add_argument("--dump-texts", metavar="DIR", help="write the reading prompts as text files and stop")
    a = ap.parse_args()

    if a.dump_texts:
        d = Path(a.dump_texts); d.mkdir(parents=True, exist_ok=True)
        for name, n, first in (("reading-7.6K", 172, "Nordhafen"), ("reading-26K", 600, "Osttor")):
            (d / f"{name}.txt").write_text(long_prompt(n, n // 2, first), encoding="utf-8")
        (d / "sensor-list.txt").write_text(sensor_list(444), encoding="utf-8")
        print(f"written to {d}")
        return

    headers = {"Content-Type": "application/json"}
    if a.key:
        headers.update({"x-api-key": a.key, "Authorization": "Bearer " + a.key})

    def post(path, body, timeout=900):
        req = urllib.request.Request(a.url.rstrip("/") + path, data=json.dumps(body).encode(), headers=headers)
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read())

    samples, stop = [], threading.Event()

    def watch():                                        # reads the file of the sensor service, never the cards
        last = 0
        while not stop.is_set():
            try:
                s = json.load(open(a.sensors))
                if s["ts"] != last:
                    cards = sorted(s["karten"].values(), key=lambda c: c["bdf"])
                    samples.append((s["ts"], [(c["junction"], c["mem"], c["vram_used_mib"], c["power_w"],
                                               c.get("vram_total_mib"), c["bdf"]) for c in cards]))
                    last = s["ts"]
            except Exception:
                pass
            time.sleep(0.5)
    threading.Thread(target=watch, daemon=True).start()

    result = {"start": time.time(), "url": a.url, "parts": {}}

    def ask(messages, n, think=None, cache=False):
        body = {"messages": messages, **GREEDY, "max_tokens": n, "cache_prompt": cache}
        if think:
            body["chat_template_kwargs"] = think
        t = time.time(); r = post("/v1/chat/completions", body); wall = time.time() - t
        m = r["choices"][0]["message"]; tm = r.get("timings") or {}
        g = lambda k: tm.get(k) or 0
        text = (m.get("reasoning_content") or "") + "\n<<C>>\n" + (m.get("content") or "")
        return dict(sha=hashlib.sha256(text.encode()).hexdigest()[:16], wall=round(wall, 3),
                    prompt_tokens=(r.get("usage") or {}).get("prompt_tokens"), read=g("prompt_n"), read_ms=round(g("prompt_ms"), 1),
                    written=g("predicted_n"), written_ms=round(g("predicted_ms"), 1), drafted=g("draft_n"), accepted=g("draft_n_accepted"),
                    until_writing=round(wall - g("predicted_ms") / 1000, 3), finish=r["choices"][0].get("finish_reason"),
                    answer=m.get("content") or "")

    def part(name, requests, keep_answers=False):
        t0 = time.time(); rs = requests(); t1 = time.time()
        w = [s for s in samples if t0 - 0.2 <= s[0] <= t1 + 2]
        wn = sum(r["written"] for r in rs); wms = sum(r["written_ms"] for r in rs)
        rn = sum(r["read"] for r in rs); rms = sum(r["read_ms"] for r in rs)
        dn = sum(r["drafted"] for r in rs); da = sum(r["accepted"] for r in rs)
        if not keep_answers:
            for r in rs:
                r.pop("answer")
        if any(r["written"] and not r["written_ms"] for r in rs):
            wms = 0
        if any(r["read"] and not r["read_ms"] for r in rs):
            rms = 0
        p = dict(seconds=round(t1 - t0, 2), write_tps=round(wn / wms * 1000, 2) if wms else None,
                 read_tps=round(rn / rms * 1000, 1) if rms else None, accepted=round(da / dn, 3) if dn else None,
                 wall=round(sum(r["wall"] for r in rs), 3), requests=rs)
        if w:
            ids = [c[5] for c in w[0][1]]
            if (not ids or len(ids) != len(set(ids)) or
                    any([c[5] for c in row] != ids or
                        any(type(x) not in (int, float) for c in row for x in c[:5])
                        for _, row in w)):
                print(f"{name}: incomplete sensor data, omitting hardware statistics", file=sys.stderr)
            else:
                cols = list(zip(*(row for _, row in w)))
                p.update(bdfs=ids,
                         free_mib=[round(min(c[4] - c[2] for c in col)) for col in cols],
                         junction_max=[max(c[0] for c in col) for col in cols],
                         hbm_max=[max(c[1] for c in col) for col in cols],
                         watt=[round(statistics.mean(c[3] for c in col), 1) for col in cols])
        result["parts"][name] = p
        Path(a.out).write_text(json.dumps(result, ensure_ascii=False, indent=1))
        acc = f", drafts accepted {p['accepted'] * 100:.1f} %" if p["accepted"] is not None else ""
        print(f"{time.strftime('%T')} {name}: {p['seconds']} s, writing {p['write_tps']} t/s, reading {p['read_tps']} t/s{acc}"
              f", temperature {p.get('junction_max')}", flush=True)

    U = lambda text: [{"role": "user", "content": text}]
    ask(U("Hallo"), 8); ask(U("Hallo"), 8, THINK_OFF)              # warm-up, not counted
    dec18 = a.parts == "dec18"
    if dec18:
        for i in (1, 2):
            part(f"short_{i}", lambda: [ask(U(q), 256) for _, q in PROMPTS])
            time.sleep(3)
            part(f"long_{i}", lambda: [ask(U(q), 512, THINK_OFF) for _, q in PROMPTS])
            time.sleep(3)
        a.parts = "av"
    if "p" in a.parts:
        for i in (1, 2, 3):
            part(f"short_{i}", lambda: [ask(U(q), 256) for _, q in PROMPTS]); time.sleep(4)
    if "d" in a.parts:
        for i in (1, 2):
            part(f"long_{i}", lambda: [ask(U(q), 512, THINK_OFF) for _, q in PROMPTS]); time.sleep(6)
    if "e" in a.parts:                                  # another first line each time, so the cache cannot help
        for i, first in enumerate(("Nordhafen", "Suedkai", "Westwerk"), 1):
            part(f"read7k_{i}", lambda: [ask(U(long_prompt(172, 86, first)), 48, THINK_OFF)]); time.sleep(6)
    if "l" in a.parts:
        part("read26k", lambda: [ask(U(long_prompt(600, 300, "Osttor")), 48, THINK_OFF)]); time.sleep(15)
    if "h" in a.parts:
        def sensors():
            return [ask([{"role": "system", "content": sensor_list(v)},
                         {"role": "user", "content": f"Welchen Druck meldet sensor.druck_{q:03d}? Nur Zahl und Einheit."}],
                        24, THINK_OFF, cache=True) for v, q in ((444, 17), (444, 93), (555, 150), (555, 21))]
        part("sensors160", sensors); time.sleep(6)
    def pictures(suffix):
        d = Path(a.images); tasks = [json.loads((d / f"B0{i}.json").read_text()) for i in range(1, 5)]
        img = lambda t: {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + base64.b64encode((d / t["image"]).read_bytes()).decode()}}
        part("pictures_one_by_one" + suffix, lambda: [ask([{"role": "system", "content": t["system"]},
                                                  {"role": "user", "content": [{"type": "text", "text": t["user"]}, img(t)]}], 384) for t in tasks], True)
        time.sleep(4)
        part("pictures_4_in_one" + suffix, lambda: [ask([{"role": "system", "content": "Beschreibe knapp und sachlich auf Deutsch."},
                                                {"role": "user", "content": [{"type": "text", "text": "Was ist auf den vier Aufnahmen zu sehen? Je Bild ein Satz."}]
                                                 + [img(t) for t in tasks]}], 384, THINK_OFF)], True)
    if "v" in a.parts and not dec18:
        pictures("")
    if "a" in a.parts:
        for i, (f1, f2) in enumerate((("Nordmole", "Ostkai"), ("Suedhafen", "Westdock")), 1):
            part(f"answer7k_{i}", lambda: [ask(U(long_prompt(172, 86, f1)), 512, THINK_OFF)]); time.sleep(8)
            part(f"answer26k_{i}", lambda: [ask(U(long_prompt(600, 300, f2) + "\nDanach: Fasse das Protokoll ausführlich zusammen."), 1024, THINK_OFF)])
            time.sleep(15)
    if dec18:
        for i in (1, 2):
            pictures(f"_{i}")
            time.sleep(4)
    stop.set(); result["end"] = time.time()
    Path(a.out).write_text(json.dumps(result, ensure_ascii=False, indent=1))

    P = result["parts"]
    def tps(keys, f):
        rows = [x for k in keys if k in P for x in P[k]["requests"]]
        ms = sum(x[f + "_ms"] for x in rows)
        if not ms or any(x[f] > 0 and not x[f + "_ms"] for x in rows):
            return "n/a"
        return round(sum(x[f] for x in rows) * 1000 / ms, 1)
    print("\nSUMMARY (as in MEASUREMENTS: all counted tokens / all counted time)")
    short = (("writing, short (both rounds)", ["short_1", "short_2"], "written") if dec18 else
             ("writing, short (blocks 2 and 3)", ["short_2", "short_3"], "written"))
    for label, keys, f in (short,
                           ("writing, long", ["long_1", "long_2"], "written"),
                           ("reading 7.6K", ["read7k_1", "read7k_2", "read7k_3"], "read"),
                           ("reading 26K", ["read26k"], "read")):
        if any(k in P for k in keys):
            print(f"  {label + ':':33s}{tps(keys, f)} t/s")
    for label, key in (("sensor list, 4 questions", "sensors160"), ("4 pictures one by one", "pictures_one_by_one"),
                       ("4 pictures in one question", "pictures_4_in_one")):
        if key in P:
            print(f"  {label + ':':33s}{P[key]['wall']} s")
    print(f"written to {a.out}")


if __name__ == "__main__":
    sys.exit(main())
