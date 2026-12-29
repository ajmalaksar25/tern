"""Upstream instant router only. No input posting, network, or model."""
import time
from freefall.instant import match
commands = ["open Calculator", "press command l", "scroll down", "new tab",
            "type Hello World", "double click", "zoom out", "undo"]
count = 0
start = time.perf_counter()
for _ in range(10000):
    for line in commands:
        count += match(line, app="Safari", platform="macos") is not None
print(count, "routes in", time.perf_counter()-start, "s")
