"""Run local engine checks or score matched desktop trials. Standard library only."""
import argparse
import csv
import datetime
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import tempfile
from collections import Counter, defaultdict

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "docs/BENCHMARK.md"
SUITES = {
    "meeting": (["tests/outcomes.sh", "--meeting"], ["meeting-guide", "meeting-act", "meeting-read"]),
    "invoice": (["tests/outcomes.sh", "--planner"], ["search", "annotate", "reference", "ordinal", "teach", "recover"]),
    "speech": (["tests/fixture.sh"], ["speech", "multistep"]),
}
TARGETS = {"S": ("Skydive",), "C": ("HeyClicky",), "Both": ("Skydive", "HeyClicky")}
FIELDS = ["case", "trial", "product", "version", "outcome", "evidence", "elapsed_ms", "corrections"]


def catalog(source=CATALOG):
    cases = {}
    automated = []
    listed = False  # the page has other tables too
    for line in source.read_text().splitlines():
        if not line.startswith("| ") or line.startswith("| Case |"):
            listed = line.startswith("| Case |") or listed and line.startswith("|")
            continue
        if not listed:
            continue
        key, target, mode, task, check = [cell.strip() for cell in line.strip("|").split("|")]
        if not key or key in cases or mode not in ("Fixture", "Desktop") or not task or not check:
            raise ValueError(f"Invalid benchmark row: {line}")
        cases[key] = ("Tern", *TARGETS[target])
        if mode == "Fixture":
            automated.append(key)
    if automated != [key for _, keys in SUITES.values() for key in keys]:
        raise ValueError("Fixture rows and suite checkpoints are out of sync")
    return cases


def checkpoints(keys, events, returncode):
    expected = [f"{phase} {key}" for key in keys for phase in ("start", "pass")]
    if events != expected[:len(events)] or (returncode == 0 and events != expected):
        raise ValueError("Invalid or missing checkpoint sequence")
    result = dict.fromkeys(keys, "blocked")
    for index, event in enumerate(events):
        result[keys[index // 2]] = "pass" if event.startswith("pass ") else "fail"
    return result


def worksheet(path, cases):
    with path.open("x", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(FIELDS)
        for key, products in cases.items():
            for product in products:
                writer.writerow([key, "1", product, "", "", "", "", ""])


def read_trials(path, cases):
    trials = {}
    with path.open(newline="", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        if reader.fieldnames != FIELDS:
            raise ValueError("Use the desktop comparison template")
        for row in reader:
            key, trial, product, version, outcome, evidence, _, _ = (row[k].strip() for k in FIELDS)
            identity = (key, trial, product)
            if not trial or product not in cases.get(key, ()) or identity in trials:
                raise ValueError(f"Invalid or duplicate trial: {identity}")
            if outcome not in ("", "pass", "fail", "blocked"):
                raise ValueError(f"Invalid outcome: {identity}")
            if outcome and (not evidence or (outcome != "blocked" and not version)):
                raise ValueError(f"Missing version or evidence: {identity}")
            trials[identity] = outcome
    return trials


def compare(cases, trials, reference):
    # A trial counts only if both products attempted the same case and trial ID.
    labels = {("pass", "pass"): "both pass", ("fail", "pass"): "Tern miss",
              ("pass", "fail"): "Tern only", ("fail", "fail"): "both fail"}
    eligible = [k for k in cases if reference in cases[k]]
    results = defaultdict(set)
    misses = []
    attempts = {(key, trial) for key, trial, product in trials if product in ("Tern", reference)}
    for key, trial in sorted(attempts):
        if key not in eligible:
            continue
        pair = (trials.get((key, trial, "Tern")), trials.get((key, trial, reference)))
        if pair in labels:
            results[key].add(labels[pair])
            if labels[pair] == "Tern miss":
                misses.append(f"{key}/{trial}")
        elif "blocked" in pair:
            results[key].add("blocked")
        elif any(pair):
            results[key].add("unpaired")
    states = {k: ("mixed" if len(results[k]) > 1 else next(iter(results[k]), "untested")) for k in eligible}
    return states, misses


def score(path, cases):
    trials = read_trials(path, cases)
    for reference in TARGETS["Both"]:
        states, misses = compare(cases, trials, reference)
        print(f"{reference} ({len(states)} cases) · " + ", ".join(
            f"{n} {state}" for state, n in sorted(Counter(states.values()).items())))
        if misses:
            print("  Tern missed " + ", ".join(misses))


def run(cases):
    base = ROOT / "build/parity"
    base.mkdir(parents=True, exist_ok=True)
    now = datetime.datetime.now().astimezone()
    dest = Path(tempfile.mkdtemp(prefix=now.strftime("%Y%m%d-%H%M%S-"), dir=base))
    print(dest, flush=True)
    worksheet(dest / "comparison.csv", cases)
    (dest / "catalog.md").write_bytes(CATALOG.read_bytes())
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    dirty = subprocess.call(["git", "diff", "--quiet", "HEAD"], cwd=ROOT)
    plist = ROOT / "build/app.noindex/Tern.app/Contents/Info.plist"
    version = plistlib.loads(plist.read_bytes())["CFBundleShortVersionString"] if plist.exists() else "missing"
    (dest / "run.txt").write_text(f"{now.isoformat()}\n{platform.platform()}\nTern {version}\n"
                                  f"{revision}{' (modified)' if dirty else ''}\n")
    status = dict.fromkeys(cases, "untested")
    failed = False
    for suite, (args, keys) in SUITES.items():
        events = dest / f"{suite}.events"
        events.touch()
        with (dest / f"{suite}.log").open("w") as log:
            process = subprocess.run(["bash", *args], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                                     env=dict(os.environ, TERN_PARITY_EVENTS=str(events)))
            try:
                status.update(checkpoints(keys, events.read_text().splitlines(), process.returncode))
            except ValueError as error:
                print(error, file=log)
                status.update(dict.fromkeys(keys, "blocked"))
                failed = True
        failed |= process.returncode != 0
        print(f"{suite} (exit {process.returncode}) · " + ", ".join(f"{k} {status[k]}" for k in keys), flush=True)
    with (dest / "results.csv").open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["case", "tern_fixture"])
        writer.writerows(status.items())
    print("Tern fixtures · " + ", ".join(f"{n} {label}" for label, n in Counter(status.values()).items()))
    print("No desktop comparison performed.")
    return int(failed)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--score", type=Path, help="Score a completed desktop comparison CSV")
    modes.add_argument("--template", type=Path, help="Create a desktop worksheet without running Tern")
    args = parser.parse_args()
    snapshot = args.score.with_name("catalog.md") if args.score else None
    cases = catalog(snapshot if snapshot and snapshot.is_file() else CATALOG)
    if args.score:
        score(args.score, cases)
    elif args.template:
        worksheet(args.template, cases)
    else:
        raise SystemExit(run(cases))
