"""Local replay. Only generated speech ever reaches the command router."""
import argparse
import io
import json
import pathlib
import re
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

def wispr(proc, count, continuous):
    db = pathlib.Path.home() / "Library/Application Support/Wispr Flow/flow.sqlite"
    conn = sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
    seconds = runtime = clips = exact = errors = total = empty = drafts = skipped = 0
    flushed = segments = 0
    query = """SELECT audio, asrText FROM History WHERE length(audio)>0
        AND length(asrText)>0 AND detectedLanguage='en' ORDER BY rowid DESC"""
    for audio, ref in conn.execute(query):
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
        errors += distance(expected, actual)
        total += len(expected)
        if clips == count:
            break
    conn.close()
    if not total:
        raise SystemExit("No matching local recordings")
    print(f"{clips} clips, {seconds:.2f}s, {total} reference words, {errors} edits, "
          f"WER vs Wispr ASR {errors/total:.2%}, {exact} exact, {empty} empty, "
          f"{segments} segments, {flushed} flush-only, {drafts} with drafts, {runtime:.3f}s decode, RTF {runtime/seconds:.4f}, {skipped} skipped")

def synthetic(proc, continuous):
    phrases = ["Open Calculator, then press Command N", "Scroll down", "Open TextEdit",
               "Press Command L", "New tab", "Double click", "Click", "Copy", "Paste", "Save", "Undo"]
    def route(s):
        return subprocess.check_output(["build/slip", "route", s], text=True).strip().lower()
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
        # Long pauses must keep neither stale turns nor false commands.
        result = replay(proc, bytes(32000 * 300) + speak("Open Calculator") + bytes(115200))
        print("Five minutes of silence, then a command", result, flush=True)
        failed |= result["emitted"] != 1 or list(map(route, result["turns"])) != [route("Open Calculator")]
    if failed:
        raise SystemExit("Synthetic replay mismatch")

parser = argparse.ArgumentParser()
parser.add_argument("--wispr", type=int, metavar="CLIPS", help="latest local English clips, 0 for all")
parser.add_argument("--continuous", action="store_true")
parser.add_argument("--accurate", action="store_true")
args = parser.parse_args()
cmd = ["build/replay"]
if args.continuous:
    cmd.append("--continuous")
if args.accurate:
    cmd.append("--accurate")
with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
    try:
        if args.wispr is not None:
            wispr(proc, args.wispr, args.continuous)
        else:
            synthetic(proc, args.continuous)
    finally:
        proc.stdin.close()
