#!/usr/bin/env python3
"""Measure macOS section navigation through the opt-in ComicViewer debug bridge.

Requires a Debug or PERFORMANCE_DIAGNOSTICS app with --debug-bridge and Accessibility access for
osascript. Switches sections without opening comics or changing reading progress.
Command acknowledgement includes native event dispatch, main-thread work, and the
bridge's 200 ms polling interval; it is not a display frame-time measurement.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import subprocess
import time


def process_usage(pid):
    fields = subprocess.check_output(
        ["ps", "-p", str(pid), "-o", "time=,rss="], text=True
    ).split()
    components = fields[0].split(":")
    seconds = float(components[-1]) + int(components[-2]) * 60
    if len(components) > 2:
        seconds += int(components[-3]) * 3600
    return seconds, int(fields[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--label", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--native-menu", action="store_true", help="Invoke native menu actions instead of synthesized keystrokes")
    args = parser.parse_args()
    specification = importlib.util.spec_from_file_location(
        "comic_bridge", Path(__file__).with_name("comic-viewer-mcp.py")
    )
    bridge = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(bridge)
    pid = bridge.inspect("get_state")["pid"]
    process_id = int(subprocess.check_output(
        ["osascript", "-e", 'tell application "System Events" to get id of first '
         f"application process whose unix id is {pid}"], text=True
    ).strip())
    measurements = []
    for section, key in [("collections", "k"), ("local", "l"), ("library", "1"),
                         ("local", "l"), ("library", "1")]:
        started = time.perf_counter()
        script = (
            'tell application "System Events"\n'
            f"set frontmost of application process id {process_id} to true\n"
            f'if (unix id of first application process whose frontmost is true) is not {pid} then error "ComicViewer could not take focus; stop UI measurement."\n'
            f'tell application process id {process_id} to keystroke "{key}" using command down\n'
            "end tell"
        )
        if args.native_menu:
            label = {"collections": "Collections", "local": "Library", "library": "Home"}[section]
            menu_script = ('tell application "System Events"\n'
                f'set frontmost of application process id {process_id} to true\n'
                f'tell application process id {process_id} to click menu item "{label}" of menu 1 of menu bar item "File" of menu bar 1\n'
                'end tell')
            subprocess.run(["osascript", "-e", menu_script], check=True, capture_output=True)
        else:
            subprocess.run(["osascript", "-e", script], check=True, capture_output=True)
        while bridge.inspect("get_state", timeout=30)["route"] != section:
            if time.perf_counter() - started > 45:
                raise TimeoutError(f"Navigation to {section} timed out")
        acknowledged_ms = (time.perf_counter() - started) * 1000
        time.sleep(1)
        cpu_start, _ = process_usage(pid)
        sample_start = time.perf_counter()
        round_trips = []
        for _ in range(8):
            requested = time.perf_counter()
            bridge.inspect("get_state", timeout=30)
            round_trips.append(round((time.perf_counter() - requested) * 1000, 1))
            time.sleep(0.25)
        cpu_end, rss = process_usage(pid)
        duration = time.perf_counter() - sample_start
        row = {
            "section": section,
            "command_ack_ms": round(acknowledged_ms, 1),
            "sample_seconds": round(duration, 2),
            "cpu_percent_one_core": round((cpu_end - cpu_start) / duration * 100, 1),
            "rss_mib": round(rss / 1024, 1),
            "bridge_rtt_ms": round_trips,
        }
        measurements.append(row)
        print(json.dumps(row), flush=True)
        # Preserve completed measurements if a later event is missed or the app stops.
        args.output.write_text(json.dumps({"label": args.label, "pid": pid,
            "complete": False, "measurements": measurements}, indent=2) + "\n")
    args.output.write_text(json.dumps(
        {"label": args.label, "pid": pid, "complete": True, "measurements": measurements}, indent=2
    ) + "\n")


if __name__ == "__main__":
    main()
