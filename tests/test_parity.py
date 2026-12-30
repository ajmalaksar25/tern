import tempfile
import unittest
from pathlib import Path

from parity import catalog, checkpoints, compare, read_trials, worksheet


class ParityTests(unittest.TestCase):
    def test_partial_failure_is_not_a_pass_or_a_cascade(self):
        keys = ["one", "two", "three"]
        actual = checkpoints(keys, ["start one", "pass one", "start two"], 1)
        self.assertEqual(actual, {"one": "pass", "two": "fail", "three": "blocked"})
        self.assertEqual(checkpoints(keys, [], 1), dict.fromkeys(keys, "blocked"))

    def test_untrusted_events_do_not_score(self):
        for events in ([], ["pass one"], ["start other"], ["start one", "start one"]):
            with self.assertRaises(ValueError):
                checkpoints(["one"], events, 0)

    def test_empty_worksheet_has_no_evidence(self):
        cases = catalog()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "comparison.csv"
            worksheet(path, cases)
            trials = read_trials(path, cases)
            for reference in ("Skydive", "HeyClicky"):
                states, misses = compare(cases, trials, reference)
                self.assertTrue(states)
                self.assertEqual(set(states.values()), {"untested"})
                self.assertFalse(misses)

    def test_reject_claim_without_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "comparison.csv"
            cases = {"demo": ("Tern",)}
            worksheet(path, cases)
            path.write_text(path.read_text().replace("Tern,,,,,", "Tern,v1,pass,,,"))
            with self.assertRaises(ValueError):
                read_trials(path, cases)

    def test_blocked_reference_stays_blocked(self):
        cases = {"demo": ("Tern", "Skydive")}
        trials = {("demo", "1", "Tern"): "pass", ("demo", "1", "Skydive"): "blocked"}
        self.assertEqual(compare(cases, trials, "Skydive"), ({"demo": "blocked"}, []))

    def test_compare_only_matching_trials_and_preserve_misses(self):
        cases = {"demo": ("Tern", "Skydive"), "other": ("Tern", "HeyClicky")}
        trials = {("demo", "1", "Tern"): "fail", ("demo", "2", "Skydive"): "pass"}
        self.assertEqual(compare(cases, trials, "Skydive"), ({"demo": "unpaired"}, []))
        trials["demo", "1", "Skydive"] = "pass"
        trials["demo", "2", "Tern"] = "pass"
        self.assertEqual(compare(cases, trials, "Skydive"), ({"demo": "mixed"}, ["demo/1"]))


if __name__ == "__main__":
    unittest.main()
