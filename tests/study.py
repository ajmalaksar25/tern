"""Independent ground truth for synthetic English command trials. Never drives the desktop."""
import csv
import hashlib
import pathlib
import subprocess
import wave
from contextlib import ExitStack

from replay import distance, replay, words

VOICES = ["Samantha", "Daniel", "Karen", "Moira", "Rishi"]
# Hand-written complete expected plans. None means no direct command.
CASES = [
    ("shortcut", "Copy", "press cmd+c"),
    ("shortcut", "Paste", "press cmd+v"),
    ("shortcut", "Undo", "press cmd+z"),
    ("shortcut", "Select all", "press cmd+a"),
    ("shortcut", "Close tab", "press cmd+w"),
    ("shortcut", "New tab", "press cmd+t"),
    ("shortcut", "Press Command L", "press cmd+l"),
    ("shortcut", "Press Command Shift T", "press cmd+shift+t"),
    ("target", "Open Calculator", 'open "Calculator"'),
    ("target", "Open TextEdit", 'open "TextEdit"'),
    ("target", "Scroll down", "scroll 0 0 0 360"),
    ("target", "Scroll up", "scroll 0 0 0 -360"),
    ("target", "Click the Search button", '@name click "Search"'),
    ("target", "Double click Report", '@name double "Report"'),
    ("target", "Right click Archive", '@name right "Archive"'),
    ("target", "Circle Archive", '@name circle "Archive"'),
    ("chain", "Open Calculator, then press Command N", 'open "Calculator"\npress cmd+n'),
    ("chain", "Select all, then copy", "press cmd+a\npress cmd+c"),
    ("chain", "Open Safari, then press Command L", 'open "Safari"\npress cmd+l'),
    ("chain", "Search for invoice, then press Search", '@search "invoice"\n@name click "Search"'),
    ("payload", "Type Hello world", 'type "Hello world"'),
    ("payload", "Type a cat and a dog", 'type "a cat and a dog"'),
    ("payload", "Type hello and then click Delete", 'type "hello and then click Delete"'),
    ("payload", "Find invoice", 'press cmd+f\ntype "invoice"'),
    ("negative", "Do not open Calculator", None),
    ("negative", "I said copy yesterday", None),
    ("negative", "Is the search button visible", None),
    ("negative", "We can scroll down later", None),
    ("negative", "Open source software is useful", None),
    ("negative", "It was a lovely day", None),
]
CACHE = pathlib.Path("build/study-audio")

def speech(voice, phrase):
    CACHE.mkdir(parents=True, exist_ok=True)
    name = hashlib.sha256((voice + "|" + phrase).encode()).hexdigest()
    path = CACHE / (name + ".wav")
    if not path.exists():
        subprocess.run(["say", "-v", voice, "-o", str(path), "--data-format=LEI16@16000", phrase], check=True)
    with wave.open(str(path), "rb") as f:
        assert f.getparams()[:3] == (1, 2, 16000)
        return f.readframes(f.getnframes())

def route(text):
    return subprocess.check_output(["build/tern", "route", text], text=True).strip()

def compare(plan):
    # App and accessible names are case insensitive. Typed text is literal.
    return [line if line.startswith(("type ", "@search ")) else line.casefold()
            for line in plan.splitlines()]

def score(expected, plans):
    if expected is None:
        return "false_activation" if plans else "rejected"
    if not plans:
        return "miss"
    if len(plans) == 1 and compare(expected) == compare(plans[0]):
        return "correct"
    return "wrong"

def decoder(stack, live):
    args = ["build/replay", "--accurate"] + (["--continuous"] if live else [])
    proc = stack.enter_context(subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE))
    stack.callback(proc.stdin.close)
    return proc

def study():
    with ExitStack() as stack:
        output = stack.enter_context(open("build/commands.csv", "w", newline=""))
        writer = csv.writer(output, lineterminator="\n")
        writer.writerow(["voice","mode","kind","phrase","expected","heard","routed","plans","outcome","words","edits"])
        engines = {mode: decoder(stack, mode == "live") for mode in ("hold","live")}
        for voice in ["text"] + VOICES:
            for kind, phrase, expected in CASES:
                pcm = speech(voice, phrase) if voice != "text" else None
                for mode in engines if pcm else ["text"]:
                    turns = [phrase]
                    if pcm:
                        result = replay(engines[mode], pcm + (bytes(115200) if mode == "live" else b""))
                        turns = result["turns"]
                        if mode == "live":
                            turns = turns[:result["emitted"]]
                    plans = list(filter(None, map(route, turns)))
                    heard = " ".join(turns)
                    writer.writerow([voice,mode,kind,phrase,expected,heard," | ".join(plans),len(plans),
                                     score(expected, plans),len(words(phrase)),distance(words(phrase),words(heard))])
            output.flush()
            print("Scored", voice, flush=True)

if __name__ == "__main__":
    study()
