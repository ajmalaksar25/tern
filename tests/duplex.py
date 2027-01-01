"""End of turn, echo and barge-in on synthetic speech. Nothing is played."""
import json
import os
import pathlib
import random
import re
import statistics
import subprocess
import sys
import wave

OUT = pathlib.Path("build/duplex-audio")
VOICES = ["Samantha", "Daniel", "Karen", "Moira", "Tessa"]
COMPLETE = ["Open Calculator", "Scroll down", "New tab", "Copy", "Open the Downloads folder",
            "Press Command L", "Click the search button", "What is on my screen"]
# Each has one pause in the middle of the sentence.
SPLIT = [("Open the calculator and then", "type hello"), ("Send a message to", "John"),
         ("Scroll down to the", "bottom of the page"), ("Open Safari and", "go to example dot com")]
PAUSES = [500, 900, 1300]
CASES = [("after", "build/duplex")]
if os.environ.get("BEFORE"):
    CASES.insert(0, ("before", "build/duplex-before"))

def words(text):
    return re.findall(r"\w+", text.casefold().replace("’", "").replace("'", ""))

def samples(path):
    with wave.open(str(path), "rb") as f:
        data = memoryview(f.readframes(f.getnframes())).cast("h")
        return data.tolist()

def save(path, data):
    with wave.open(str(path), "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(16000)
        f.writeframes(b"".join(int(x).to_bytes(2, "little", signed=True) for x in data))

def bounds(data):
    loud = [i for i, x in enumerate(data) if abs(x) > 160]
    return loud[0] / 16000, (loud[-1] + 1) / 16000

def say(voice, text, name):
    path = OUT / f"{name}.wav"
    if not path.exists():
        subprocess.run(["say", "-v", voice, "-o", str(path), "--data-format=LEI16@16000", text], check=True)
    return path

def run(command, lines):
    done = subprocess.run(command, input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
    return [json.loads(x) for x in done.stdout.splitlines()]

def live(binary, jobs, *flags):
    return run([binary, "live", *flags], [json.dumps(j) for j in jobs])

def turns_of(result):
    return [e for e in result["events"] if e["kind"] == "turn"]

def percentile(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(q * len(values)))]

def turns():
    complete, split, cuts, finished = [], [], [], []
    for voice in VOICES:
        for i, phrase in enumerate(COMPLETE):
            path = say(voice, phrase, f"{voice}-c{i}")
            data = samples(path)
            end = bounds(data)[1]
            complete.append({"user": str(path), "phrase": phrase, "end": end})
            cut = OUT / f"{voice}-c{i}-cut.wav"
            save(cut, data[:int(end * 16000)] + [0] * 3840)
            finished.append(str(cut))
        for i, (head, tail) in enumerate(SPLIT):
            for pause in PAUSES:
                path = say(voice, f"{head} [[slnc {pause}]] {tail}", f"{voice}-s{i}-{pause}")
                data = samples(path)
                split.append({"user": str(path), "phrase": f"{head} {tail}", "pause": pause, "end": bounds(data)[1]})
            # The audio up to the pause, as the model first hears it.
            quiet, start = 0, None
            for n, x in enumerate(data):
                quiet = quiet + 1 if abs(x) <= 160 else 0
                if quiet == 3840 and n > 8000:
                    start = n
                    break
            cut = OUT / f"{voice}-s{i}-cut.wav"
            save(cut, data[:start])
            cuts.append(str(cut))
    probability = run(["build/duplex", "probability"], finished + cuts)
    yes, no = probability[:len(finished)], probability[len(finished):]
    ms = [r["ms"] for r in probability[1:]]
    print(f"Smart Turn: complete {sum(r['p'] > .5 for r in yes)}/{len(yes)}, "
          f"incomplete {sum(r['p'] <= .5 for r in no)}/{len(no)} judged right; inference median "
          f"{statistics.median(ms):.1f} ms, p95 {percentile(ms, .95):.1f} ms, load {probability[0]['load']:.0f} ms")

    for label, binary in CASES:
        results = live(binary, complete)
        delays, missing, extra, wrong = [], 0, 0, []
        for job, result in zip(complete, results):
            out = turns_of(result)
            if not out:
                missing += 1
                continue
            extra += len(out) > 1
            delays.append(out[-1]["t"] - job["end"])
            if words(" ".join(e["text"] for e in out)) != words(job["phrase"]):
                wrong.append(f"{job['phrase']} -> {' / '.join(e['text'] for e in out)}")
        print(f"{label}: {len(complete)} complete phrases, end of speech to turn median "
              f"{statistics.median(delays):.2f} s, p90 {percentile(delays, .9):.2f} s, max {max(delays):.2f} s; "
              f"{missing} lost, {extra} split, {len(wrong)} differ from the script")
        if os.environ.get("VERBOSE"):
            print("  " + "\n  ".join(wrong))
        results = live(binary, split)
        for pause in PAUSES:
            rows = [(j, r) for j, r in zip(split, results) if j["pause"] == pause]
            counts = [len(turns_of(r)) for _, r in rows]
            delays = [turns_of(r)[-1]["t"] - j["end"] for j, r in rows if turns_of(r)]
            print(f"{label}: {pause} ms pause mid-sentence, {sum(c > 1 for c in counts)}/{len(rows)} split, "
                  f"{sum(c == 0 for c in counts)} lost, last turn {statistics.median(delays):.2f} s after speech")

def room():
    """The same phrases with a fan, or people talking in the next room."""
    rng = random.Random(2)
    fan, last = [], 0
    for _ in range(16000 * 6):
        last = .9 * last + .1 * rng.uniform(-1, 1)
        fan.append(last)
    talk = samples(say("Fred", "So I told him that the whole thing was moved to next week, and then nobody called me back about it. "
                       "We could ask at the front desk, or wait until they open again on Monday. I really do not mind either way.", "talk"))
    talk = [(talk + talk)[i] for i in range(16000 * 6)]
    def level(data):
        loud = [x * x for x in data if x]
        return (sum(loud) / len(loud)) ** .5
    jobs = []
    for voice in VOICES[:2]:
        for i, phrase in enumerate(COMPLETE):
            path = say(voice, phrase, f"{voice}-c{i}")
            data = samples(path)
            jobs.append({"user": str(path), "phrase": phrase, "end": .5 + bounds(data)[1], "userAt": .5, "level": level(data)})
    for name, noise, below in [("a fan 20 dB below the voice", fan, 20), ("a fan 10 dB below", fan, 10), ("talk next door, 20 dB below", talk, 20)]:
        path = OUT / f"room-{re.sub("[^a-z0-9]+", "-", name)}.wav"
        peak = max(abs(x) for x in noise)
        scaled = [x * 20000 / peak for x in noise]
        save(path, scaled)
        mixed = [j | {"echo": str(path), "echoAt": 0, "bargeStops": False, "gain": j["level"] / level(scaled) * 10 ** (-below / 20)} for j in jobs]
        for label, binary in CASES:
            delays, right, lost = [], 0, 0
            for job, r in zip(mixed, live(binary, mixed)):
                out = turns_of(r)
                said = [e for e in out if e["t"] >= job["end"] - .3]
                if not said:
                    lost += 1
                    continue
                delays.append(said[0]["t"] - job["end"])
                right += words(said[0]["text"]) == words(job["phrase"])
            print(f"{name}, {label}: {right}/{len(jobs)} turns exactly the phrase, {lost} lost, "
                  f"{statistics.median(delays):.2f} s after speech, p90 {percentile(delays, .9):.2f} s")

def lone():
    singles = ["Stop", "Copy", "Click", "Save", "Undo", "Cancel", "Paste", "Yes", "No", "Done"]
    jobs = [{"user": str(say(v, w, f"{v}-w{i}"))} for v in VOICES for i, w in enumerate(singles)]
    rng = random.Random(1)
    noises = []
    for i in range(30):
        # Key clicks, thumps and hisses, which must not become words.
        length, level = [80, 1600, 6400, 12000, 32000][i % 5], [600, 3000, 12000][i % 3]
        data = [rng.uniform(-level, level) for _ in range(length)]
        if i % 2:
            for n in range(1, length):
                data[n] = .9 * data[n - 1] + .1 * data[n]
        save(OUT / f"noise{i}.wav", [0] * 8000 + data)
        noises.append({"user": str(OUT / f"noise{i}.wav")})
    for label, binary in CASES:
        heard, stops, delays = 0, 0, []
        for job, r in zip(jobs, live(binary, jobs)):
            word = singles[int(job["user"].rsplit("-w", 1)[1][:-4])]
            ok = words(" ".join(e["text"] for e in turns_of(r))) == words(word)
            heard += ok
            if ok and word == "Stop":
                stops += 1
                delays.append(turns_of(r)[-1]["t"] - bounds(samples(job["user"]))[1])
        false = sum(bool(turns_of(r)) for r in live(binary, noises))
        print(f"{label}: {heard}/{len(jobs)} lone words heard exactly, \"Stop\" {stops}/{len(VOICES)}"
              f"{f' ({statistics.median(delays):.2f} s after speech)' if delays else ''}; "
              f"{false}/{len(noises)} noises became a turn")

def echo():
    lines = ["Do you want me to open Safari or Google Chrome for that?",
             "I added the card to your board. Say undo if that is wrong.", "Done."]
    users = ["No, open the notes app instead", "Scroll down", "Stop"]
    tern = []
    for i, text in enumerate(lines):
        path = OUT / f"tern{i}.wav"
        if not path.exists():
            subprocess.run(["build/duplex", "synth", text, str(path)], check=True)
        length = float(re.search(r"duration: ([\d.]+)", subprocess.check_output(["afinfo", str(path)], text=True))[1])
        tern.append((str(path), text, length))
    gains = [0, -10, -20, -30, -40]
    jobs = [{"echo": p, "said": t, "gain": 10 ** (db / 20), "echoAt": .5, "bargeStops": False}
            for p, t, _ in tern for db in gains]
    for label, extra in [("with the backstop", {}), ("without it", {"said": None})]:
        results = live("build/duplex", [{k: v for k, v in (j | extra).items() if v is not None} for j in jobs])
        heard = [r for r in results if r["events"]]
        print(f"Echo only, {len(jobs)} runs, {label}: {sum(bool(turns_of(r)) for r in results)} obeyed itself, "
              f"{len(heard)} showed words")
        if label == "with the backstop" and os.environ.get("VERBOSE"):
            for j, r in zip(jobs, results):
                for e in r["events"]:
                    print("  ", j["said"][:12], f"{j['gain']:.3f}", e)

    speech = {}
    for voice in VOICES[:3]:
        for u, text in enumerate(users):
            path = say(voice, text, f"{voice}-u{u}")
            speech[voice, u] = (str(path), bounds(samples(path)))
    clean = live("build/duplex", [{"user": p} for p, _ in speech.values()])
    reference = {key: words(" ".join(e["text"] for e in turns_of(r))) for key, r in zip(speech, clean)}
    for db in [-10, -20, -30, -40]:
        for moment in ["before", "during", "just after"]:
            jobs, keys = [], []
            for p, t, length in tern[:2]:
                for key, (path, (onset, _)) in speech.items():
                    at = {"before": .5, "during": 2.0, "just after": .5 + length + .2}[moment]
                    start = at + .8 if moment == "before" else .5
                    jobs.append({"user": path, "userAt": at, "echo": p, "said": t, "echoAt": start,
                                 "gain": 10 ** (db / 20)})
                    keys.append((key, at + onset))
            full, alone, delays, lost, bad = 0, 0, [], 0, []
            for job, (key, onset), r in zip(jobs, keys, live("build/duplex", jobs)):
                out = turns_of(r)
                text = words(" ".join(e["text"] for e in out))
                ref = reference[key]
                alone += text == ref
                full += any(text[i:i + len(ref)] == ref for i in range(len(text)))
                lost += not out
                if not out and os.environ.get("VERBOSE"):
                    print("   lost", key, r["events"])
                if text != ref:
                    bad.append((key, " / ".join(e["text"] for e in out)))
                first = next((e["t"] for e in r["events"] if e["t"] >= onset), None)
                if first is not None and moment == "during":
                    delays.append(first - onset)
            stop = f", speech stops {statistics.median(delays):.2f} s after the user starts (max {max(delays):.2f})" if delays else ""
            print(f"User {moment}, echo {db} dB: {alone}/{len(jobs)} exactly the user's words, "
                  f"{full}/{len(jobs)} contain them, {lost} lost{stop}")
            if os.environ.get("VERBOSE"):
                for b in bad[:4]:
                    print("  ", b)

def voice():
    print("Voice, offline engine:", run(["build/duplex", "voice"], [])[0])
    m = run(["build/duplex", "memory"], [])[0]
    print(f"Memory footprint: recognizer {m['asr']:.0f} MB, with Smart Turn {m['live']:.0f} MB, "
          f"after release {m['released']:.0f} MB")
    checks = [("open the notes app", "Do you want me to open the notes app?", True),
              ("Open the note app now please", "Do you want me to open the notes app now, please?", True),
              ("scroll down", "Do you want me to open the notes app?", False),
              ("stop", "Say stop to end.", False), ("Stop listening.", "Say stop listening to finish.", False)]
    swift = OUT / "echo-check.swift"
    swift.write_text("struct Problem: Error { init(_ m: String) {} }\n@main struct Check { static func main() {\n"
                     + "".join(f'precondition(Voice.repeats({json.dumps(h)}, of: {json.dumps(s)}) == {str(e).lower()}, {json.dumps(h)})\n'
                               for h, s, e in checks) + '} }\n')
    binary = OUT / "echo-check"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", "mac/Voice.swift", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
    print(f"Echo text rule: {len(checks)} cases pass")

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for name in sys.argv[1:] or ["turns", "room", "words", "echo", "voice"]:
        {"turns": turns, "room": room, "words": lone, "echo": echo, "voice": voice}[name]()
