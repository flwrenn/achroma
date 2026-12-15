#!/usr/bin/env python3
"""Computes every number docs/architecture.md cites from achroma-probe transcripts.

usage: analyze-probe.py <transcript> [<transcript> ...]
"""
import re
import statistics
import sys
from collections import defaultdict

LINE = re.compile(r"\s*(-?[\d.]+)\s+(.*)")


def sections(path):
    """Yields (scenario name, [(t, text)], result line) per scenario run."""
    name, events = None, []
    for raw in open(path):
        m = LINE.match(raw)
        if not m:
            continue
        t, text = float(m.group(1)), m.group(2)
        if text.startswith("== "):
            name, events = text[3:], []
        elif text.startswith("RESULT ") and name:
            yield name, events, text
            name = None
        elif name:
            events.append((t, text))


def kind(name):
    if name.startswith("cut-off write"):
        return "cut 80 ms" if "80 ms" in name else "cut 0/20 ms"
    if name.startswith("intent while"):
        return "intent in flight"
    if name.startswith("intent 50 ms"):
        return "intent after failure"
    if name.startswith("reopen"):
        return "reopen 0 ms" if name.startswith("reopen 0 ms") else "reopen 10-500 ms"
    if name.startswith("first read"):
        return "first read 0 ms" if "reopen 0 ms" in name else "first read 50 ms"
    return name


def main(paths):
    runs = defaultdict(lambda: {"n": 0, "pass": 0})
    answered, cut_gap, cut80, first_answer80 = [], [], [], []
    late_drop0, late_read0, reconnect_before_failure = 0, 0, 0
    for path in paths:
        for name, events, result in sections(path):
            k = kind(name)
            runs[k]["n"] += 1
            runs[k]["pass"] += result.startswith("RESULT PASS")
            start = None
            last_disconnect = None
            latest_connect = 0
            saw_late_drop = saw_late_read = False
            # The 80 ms statistics describe a cut queued write; a run where the release cut the first write instead
            # has no queued write to time.
            answered_before_cut = False
            cut_seen = False
            for i, (t, text) in enumerate(events):
                if text.startswith("write start"):
                    start = t
                elif text == "write ok" and start is not None:
                    answered_before_cut = answered_before_cut or not cut_seen
                    answered.append((t - start) * 1000)
                    start = None
                elif text == "disconnect":
                    last_disconnect = t
                elif text.startswith("write failed: unreachable") and last_disconnect is not None:
                    cut_gap.append((t - last_disconnect) * 1000)
                    # anything other than probe bookkeeping logged between the disconnect and the failure
                    between = [x for tt, x in events if last_disconnect <= tt <= t and x not in ("disconnect",)]
                    between = between[: between.index(text)] if text in between else between
                    if any(x.startswith("connect ->") for x in between):
                        reconnect_before_failure += 1
                    cut_seen = True
                    if k == "cut 80 ms" and start is not None and answered_before_cut:
                        cut80.append(round((last_disconnect - start) * 1000))
                    start = None
                m = re.match(r"connect -> token (\d+)", text)
                if m:
                    latest_connect = int(m.group(1))
                m = re.match(r"event drop, token (\d+)", text)
                if m and int(m.group(1)) < latest_connect and k == "reopen 0 ms":
                    saw_late_drop = True
                if k == "first read 0 ms" and text.startswith("read failed: unreachable"):
                    if latest_connect and any(
                        x.startswith("connect ->") and tt >= (last_disconnect or 0) for tt, x in events[:i]
                    ):
                        saw_late_read = True
            late_drop0 += saw_late_drop
            late_read0 += saw_late_read
            if k == "cut 80 ms" and answered_before_cut:
                starts = [tt for tt, x in events if x.startswith("write start")]
                ok_times = [tt for tt, x in events if x == "write ok"]
                if starts and ok_times:
                    first_answer80.append((ok_times[0] - starts[0]) * 1000)
                fate = "reached" if "reached the bulb" in result else "lost" if "lost" in result else "?"
                if cut80:
                    cut80[-1] = (cut80[-1], fate)

    for k in sorted(runs):
        print(f"{k:24} {runs[k]['pass']}/{runs[k]['n']} passed")
    print(f"answered writes: {len(answered)}, median {statistics.median(answered):.0f} ms, "
          f"range {min(answered):.0f}-{max(answered):.0f} ms")
    print(f"80 ms case, first write answered in: " + ", ".join(f"{x:.0f}" for x in first_answer80) + " ms")
    print(f"80 ms case, queued write cut this many ms after it went out, and its fate: {cut80}")
    reached = sum(1 for _, fate in cut80 if fate == "reached")
    print(f"80 ms case: cut write reached the bulb in {reached} of {len(cut80)}")
    print(f"cut writes: {len(cut_gap)}, each failed within {max(cut_gap):.0f} ms of the disconnect")
    print(f"cut writes whose failure came after a new connect began: {reconnect_before_failure}")
    print(f"reopen 0 ms: old drop read after the new connect began in {late_drop0} of {runs['reopen 0 ms']['n']}")
    print(f"first read 0 ms: old read failure read after the new connect began in {late_read0} of "
          f"{runs['first read 0 ms']['n']}")


if __name__ == "__main__":
    main(sys.argv[1:])
