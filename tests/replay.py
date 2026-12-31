"""Local replay. Only generated speech ever reaches the command router."""
import argparse
import io
import json
import pathlib
import re
import random
import sqlite3
import struct
import subprocess
import wave

def words(text):
    return re.findall(r"\w+", text.casefold().replace("’", "").replace("'", ""))

def distance(a, b):
    row = list(range(len(b)+1))
    for i, x in enumerate(a):
        nxt = [i+1]
        for j, y in enumerate(b):
            nxt.append(min(row[j+1]+1, nxt[j]+1, row[j]+(x != y)))
        row = nxt
    return row[-1]

def replay(proc, pcm):
    proc.stdin.write(struct.pack("<I", len(pcm)))
    proc.stdin.write(pcm)
    proc.stdin.flush()
    return json.loads(proc.stdout.readline())

def wispr(proc, count, continuous, offset=0):
    db = pathlib.Path.home() / "Library/Application Support/Wispr Flow/flow.sqlite"
    conn = sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
    seconds = runtime = clips = exact = errors = total = empty = drafts = skipped = 0
    flushed = segments = changed = improved = worse = corrected_errors = 0
    correction_time = 0.0
    rows = []
    query = """SELECT audio, asrText FROM History WHERE length(audio)>0
        AND length(asrText)>0 AND detectedLanguage='en' ORDER BY rowid DESC LIMIT -1 OFFSET ?"""
    for audio, ref in conn.execute(query, (offset,)):
        expected = words(ref)
        try:
            with wave.open(io.BytesIO(audio), "rb") as f:
                if f.getparams()[:3] != (1, 2, 16000) or not expected:
                    skipped += 1
                    continue
                pcm = f.readframes(f.getnframes())
        except (wave.Error, EOFError):
            skipped += 1
            continue
        # A recorded clip has no subsequent room tone. Give the native
        # endpoint detector its full three seconds, then score only events
        # delivered while listening, before the end-of-file flush.
        result = replay(proc, pcm + (bytes(115200) if continuous else b""))
        turns = result["turns"]
        if continuous:
            flushed += len(turns) - result["emitted"]
            turns = turns[:result["emitted"]]
        segments += len(turns)
        actual = words(" ".join(turns))
        seconds += len(pcm) / 32000
        runtime += result["elapsed"]
        clips += 1
        drafts += result["partials"] > 0
        empty += not actual
        exact += expected == actual
        edits = distance(expected, actual)
        rows.append((edits, len(expected), len(pcm)/32000, len(turns), expected == actual, result["elapsed"]))
        if "corrected" in result:
            corrected = result["corrected"][:len(turns)]
            changed += corrected != turns
            new_errors = distance(expected, words(" ".join(corrected))) if corrected != turns else edits
            improved += new_errors < edits
            worse += new_errors > edits
            corrected_errors += new_errors
            correction_time += result["correction_time"]
        errors += edits
        total += len(expected)
        if clips == count:
            break
    conn.close()
    if not total:
        raise SystemExit("No matching local recordings")
    print(f"{clips} clips, {seconds:.2f}s, {total} reference words, {errors} edits, "
          f"WER vs Wispr ASR {errors/total:.2%}, {exact} exact, {empty} empty, "
          f"{segments} segments, {flushed} flush-only, {drafts} with drafts, {runtime:.3f}s decode, RTF {runtime/seconds:.4f}, {skipped} skipped")

    if correction_time:
        print(f"Dictionary changed {changed} clips, {improved} improved, {worse} worse, "
              f"{corrected_errors} edits after correction, {1000*correction_time/clips:.3f} ms/clip")

    # Cluster by clip so a word-heavy dictation is sampled as one unit.
    rng = random.Random(2601)
    rates = []
    for _ in range(5000):
        sample = rng.choices(rows, k=len(rows))
        rates.append(sum(r[0] for r in sample) / sum(r[1] for r in sample))
    rates.sort()
    print(f"Clip bootstrap 95% interval {rates[125]:.2%} to {rates[4874]:.2%}")
    for lo, hi in [(0,5), (5,15), (15,float('inf'))]:
        group = [r for r in rows if lo <= r[2] < hi]
        if group:
            print(f"{lo}–{hi}s: {len(group)} clips, {sum(r[0] for r in group)} edits / "
                  f"{sum(r[1] for r in group)} words, {sum(r[4] for r in group)} exact, "
                  f"{sum(r[3]>1 for r in group)} split, {sum(r[5] for r in group):.2f}s decode")

def synthetic(proc, continuous):
    phrases = ["Open Calculator, then press Command N", "Scroll down", "Open TextEdit",
               "Press Command L", "New tab", "Double click", "Click", "Copy", "Paste", "Save", "Undo"]
    def route(s):
        return subprocess.check_output(["build/tern", "route", s], text=True).strip().lower().replace(" ", "") # names split by speech resolve on launch
    def speak(s):
        # Only synthetic phrases use the audio file.
        subprocess.run(["say", "-o", "build/spoken.wav", "--data-format=LEI16@16000", s], check=True)
        with wave.open("build/spoken.wav", "rb") as f:
            return f.readframes(f.getnframes())
    groups = [phrases[:4]] if continuous else [[s] for s in phrases]
    failed = False
    for group in groups:
        pcm = (bytes(64000)).join(speak(s) for s in group)
        result = replay(proc, pcm + (bytes(64000) if continuous else b""))
        print(result, flush=True)
        expected = list(map(route, group))
        failed |= not all(expected) or list(map(route, result["turns"])) != expected or not result["levels"]
        if continuous:
            failed |= not result["partials"] or result["emitted"] != len(group)
    if continuous:
        # An immediate one-word request must finish before the stream closes.
        result = replay(proc, speak("Copy") + bytes(115200))
        failed |= result["emitted"] != 1 or list(map(route, result["turns"])) != [route("Copy")]
        # Long pauses must keep neither stale turns nor false commands.
        result = replay(proc, bytes(32000 * 300) + speak("Open Calculator") + bytes(115200))
        print("Five minutes of silence, then a command", result, flush=True)
        failed |= result["emitted"] != 1 or list(map(route, result["turns"])) != [route("Open Calculator")]
    if failed:
        raise SystemExit("Synthetic replay mismatch")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--wispr", type=int, metavar="CLIPS", help="latest local English clips, 0 for all")
    parser.add_argument("--offset", type=int, default=0, help="skip newest matching database rows")
    parser.add_argument("--continuous", action="store_true")
    parser.add_argument("--accurate", action="store_true")
    parser.add_argument("--dictionary", action="store_true", help="measure local Tern corrections on --wispr clips")
    args = parser.parse_args()
    if args.dictionary and args.wispr is None:
        parser.error("--dictionary requires --wispr")
    cmd = ["build/replay"]
    if args.dictionary:
        cmd.append("--dictionary")
    if args.continuous:
        cmd.append("--continuous")
    if args.accurate:
        cmd.append("--accurate")
    with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            if args.wispr is not None:
                wispr(proc, args.wispr, args.continuous, args.offset)
            else:
                synthetic(proc, args.continuous)
        finally:
            proc.stdin.close()
