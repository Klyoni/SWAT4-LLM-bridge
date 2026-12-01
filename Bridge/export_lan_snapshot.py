"""Export a match's bridge log and optional JSONL trace to Markdown."""

import argparse
import json
import re
from pathlib import Path


LOG_LINE = re.compile(r"LAN (snapshot|validation|decision|outcome) participant=(\d+) cycle=(\d+) (.*)$")


def export(run: Path, output: Path, trace: Path | None) -> None:
    rows = {}
    systems = {}
    for line in (run / "Bridge-errors.log").read_text(encoding="utf-8-sig").splitlines():
        match = LOG_LINE.search(line)
        if match:
            kind, bot, cycle, body = match.groups()
            rows.setdefault((int(bot), int(cycle)), {})[kind] = body
    if trace is not None:
        for line in trace.read_text(encoding="utf-8-sig").splitlines():
            item = json.loads(line)
            key = int(item["participant"]), int(item["cycle"])
            systems.setdefault(key[0], item["system"])
            if item["attempt"] == 2:
                rows.setdefault(key, {})["retry reply"] = json.dumps(item["reply"], ensure_ascii=False)

    lines = ["# LAN bridge and Gemma", "", f"Run: {run.name}. Cycles: {len(rows)}.", "",
             f"Trace: {trace.name if trace else 'unavailable'}."]
    previous_bot = None
    for (bot, cycle), row in sorted(rows.items()):
        if bot != previous_bot:
            lines.extend(["", f"## Bot {bot}"])
            if bot in systems:
                lines.extend(["", "### Static context", "", "    " + systems[bot].replace("\n", "\n    ")])
            previous_bot = bot
        lines.extend(["", f"### Cycle {cycle}", ""])
        for kind in ("snapshot", "validation", "retry reply", "decision", "outcome"):
            if kind in row:
                if kind == "snapshot":
                    snapshot = json.loads(row[kind])
                    record = f"Choices: {snapshot['choices']}\nContext:\n{snapshot['observations']}"
                else:
                    record = f"{kind}: {row[kind]}"
                lines.append("    " + record.replace("\n", "\n    "))
    output.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--trace", type=Path)
    args = parser.parse_args()
    traces = sorted(args.run.glob("lan-trace-*.jsonl"))
    if args.trace is None and len(traces) > 1:
        parser.error("More than one trace found. Select one with --trace.")
    export(args.run, args.output, args.trace or next(iter(traces), None))
