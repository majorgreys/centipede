#!/usr/bin/python3 -I
"""Edit the demo's Cap project for scripts/record-demo.sh: trim the wait
before the first click, put the popover on a gradient with a shadow, and zoom
in on the clicks.

    demo-edit.py <cap-cli> <project.cap>

Every setting is replaced on each run, so it can be run again after a change.
"""
import json
import subprocess
import sys

LEAD_IN = 3.0      # seconds kept before the first click
TAIL = 2.5         # seconds kept after the last click
ZOOM = 1.2
ZOOM_BEFORE = 0.9  # a zoom starts this long before its first click
ZOOM_AFTER = 1.8   # and ends this long after its last
ZOOM_GAP = 6.0     # clicks closer together than this share one zoom


def cap(cli, *args, stdin=None):
    out = subprocess.run([cli, *args], input=stdin, capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"demo-edit: cap {' '.join(args[:2])} failed: {out.stderr.strip() or out.stdout.strip()}")
    return out.stdout


def main():
    cli, project = sys.argv[1], sys.argv[2]
    # Restore the whole recording first: `activity` only lists the clicks
    # on the current (perhaps already trimmed) timeline.
    length = json.loads(cap(cli, "project", "inspect", project, "--json"))["sources"][0]["durationSeconds"]
    whole = {"set": {"timeline": {"segments": [{"recordingSegment": 0, "start": 0, "end": length, "timescale": 1}],
                                  "zoomSegments": []}}}
    cap(cli, "project", "edit", project, "--stdin", "--json", stdin=json.dumps(whole))
    activity = json.loads(cap(cli, "project", "activity", project, "--json"))
    clicks = [c["sourceTime"] for c in activity["clicks"]]
    if not clicks:
        sys.exit("demo-edit: the recording has no clicks")
    start = max(0.0, clicks[0] - LEAD_IN)
    end = min(length, clicks[-1] + TAIL)

    groups = [[clicks[0]]]
    for t in clicks[1:]:
        if t - groups[-1][-1] <= ZOOM_GAP:
            groups[-1].append(t)
        else:
            groups.append([t])
    zooms = [
        {
            "start": max(0.0, g[0] - start - ZOOM_BEFORE),
            "end": min(end - start, g[-1] - start + ZOOM_AFTER),
            "amount": ZOOM,
            "mode": "auto",
        }
        for g in groups
    ]

    changes = {
        "set": {
            "timeline": {
                "segments": [{"recordingSegment": 0, "start": start, "end": end, "timescale": 1}],
                "zoomSegments": zooms,
            },
            "background": {
                "source": {"type": "gradient", "from": [38, 43, 78], "to": [108, 62, 120], "angle": 135},
                "padding": 14,
                "rounding": 9,
                "roundingType": "rounded",
                "shadow": 70,
            },
            "cursor": {"size": 130, "motionBlur": 0.5},
        }
    }
    cap(cli, "project", "edit", project, "--stdin", "--json", stdin=json.dumps(changes))


main()
