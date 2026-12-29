"""Summarize the synthetic trials from study.py and tasks.py."""
import csv
import statistics
import sys
from collections import Counter
from pathlib import Path


def load(folder, name):
    with (folder / name).open(newline="", encoding="utf-8") as source:
        return list(csv.DictReader(source))


def summarize(folder):
    trials = load(folder, "commands.csv")
    tasks = load(folder, "tasks.csv")
    for mode in ("text", "hold", "live"):
        rows = [r for r in trials if r["mode"] == mode]
        outcomes = Counter(r["outcome"] for r in rows)
        correct = outcomes["correct"]
        positive = sum(r["kind"] != "negative" for r in rows)
        predicted = sum(int(r["plans"]) > 0 for r in rows)
        errors = sum(int(r["edits"]) for r in rows)
        words = sum(int(r["words"]) for r in rows)
        print(f"{mode}  {len(rows)} trials  {dict(outcomes)}")
        print(f"  precision {correct}/{predicted} = {correct/predicted:.1%}"
              f"  recall {correct}/{positive} = {correct/positive:.1%}"
              f"  WER {errors}/{words} = {errors/words:.2%}")
        for field in ("kind", "voice"):
            for key in sorted({r[field] for r in rows}):
                group = [r for r in rows if r[field] == key and r['kind'] != 'negative']
                if group:
                    print(f"  {key}  {sum(r['outcome']=='correct' for r in group)}/{len(group)}")
        runs = [r for r in tasks if r["mode"] == mode]
        if runs:
            verified = sum(r["outcome"] == "verified" for r in runs)
            ms = statistics.median(int(r["elapsed_ms"]) for r in runs)
            print(f"  fixture {verified}/{len(runs)} verified, median {ms} ms")


if __name__ == "__main__":
    summarize(Path(sys.argv[1] if len(sys.argv) > 1 else "build"))
