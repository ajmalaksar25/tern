# Tern

Control a Mac by voice or text with Freefall's action vocabulary and Telegram TinyASR. Keep recognition, decisions and screen content on device. Direct actions must work with no language model or account. Multi-step work should observe changes, support correction and yield immediately to the user.

The decision engine is written in Blood. Reuse the Freefall Mac executor and its accessibility checks. No idle screen capture, microphone stream, Python service or network requirement. Measure the shipping app, speech, route cost and actual actions separately.

The primary [benchmark](BENCHMARK.md) is whether Tern can complete the same Mac tasks as Skydive and HeyClicky. Measure each against the same starting state and verify the result outside the agent. Track speed, memory and cost alongside task success.
