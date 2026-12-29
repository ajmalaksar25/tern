"""Replay synthetic speech only. Target a disposable Freefall window by name."""
import csv
import subprocess
import time
from contextlib import ExitStack
from pathlib import Path

from replay import replay
from study import VOICES, compare, decoder, route, speech

TASKS = [
    ("Search for invoice, then press Search", '@search "invoice"\n@name click "Search"',
     "No search yet", "Results for invoice"),
    ("Click invoice result two", '@name click "invoice result 2"',
     "Nothing opened", "Opened invoice result 2"),
    ("Click the Search button", '@name click "Search"',
     "Opened invoice result 2", "Nothing opened"),
]

def act(*cmd):
    return subprocess.check_output(["build/tern", "background", "--app", "SlipFixture", *cmd],
                                   text=True, timeout=12)

def visible(label):
    return any(line.endswith("StaticText " + label) for line in act("list controls").splitlines())

def evaluate():
    if subprocess.run(["pgrep","-x","SlipFixture"], stdout=subprocess.DEVNULL).returncode != 1:
        raise RuntimeError("Close the existing test fixture first")
    source = Path(".deps/freefall/app/Sources/FixtureApp/main.swift")
    subprocess.run(["swiftc", "-Osize", str(source), "-o", "build/SlipFixture"], check=True)
    with ExitStack() as stack:
        out = stack.enter_context(open("build/tasks.csv","w", newline=""))
        writer = csv.writer(out, lineterminator="\n")
        writer.writerow(["voice","mode","task","outcome","elapsed_ms"])
        for live in (False, True):
            proc = decoder(stack, live)
            for voice in VOICES:
                fixture = subprocess.Popen(["build/SlipFixture"], stderr=subprocess.DEVNULL)
                try:
                    time.sleep(1)
                    for index, (phrase, expected, start, end) in enumerate(TASKS):
                        # Restore a missed prerequisite outside the trial.
                        if index == 1 and not visible("Results for invoice"):
                            act("--lines", 'type #1 "invoice"\nclick #2')
                        if index == 2 and not visible(start):
                            act("click invoice result 2")
                        if fixture.poll() is not None or not visible(start):
                            raise RuntimeError("Fixture prerequisite failed")
                        pcm = speech(voice, phrase) + (bytes(115200) if live else b"")
                        begin = time.monotonic()
                        result = replay(proc, pcm)
                        turns = result["turns"][:result["emitted"]] if live else result["turns"]
                        outcome = "miss" if not turns else "mismatch"
                        # Do not post stray keys if a sample is misrecognized.
                        if len(turns) == 1 and compare(route(turns[0])) == compare(expected):
                            try:
                                act(turns[0])
                                outcome = "verified" if visible(end) else "state_error"
                            except subprocess.SubprocessError:
                                outcome = "action_error"
                        duration = round(1000 * (time.monotonic() - begin))
                        writer.writerow([voice, "live" if live else "hold", phrase, outcome, duration])
                        out.flush()
                finally:
                    fixture.terminate()
                    fixture.wait(timeout=5)

if __name__ == "__main__":
    evaluate()
