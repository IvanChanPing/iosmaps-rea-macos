#!/usr/bin/env python3
"""Purpose: retain one identifiable xctrace attempt and export every recorded table.
Invocation: record STEM UDID TEMPLATE MIN_SECONDS; ready STEM; finish STEM; export TRACE OUT.
Contract: native xctrace owns recording. Actual stdout gates readiness; finish requests SIGINT
only after the workload and minimum ready duration. No automatic retry/deletion. Atomic receipts
belong to STEM.control; XML and per-table status survive failures. Priority tables precede kdebug.
Verification: Linux can check syntax, receipt gates and old TOCs; native recording runs in CI.
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import selectors
import signal
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

PRIORITY = """metal-gpu-intervals metal-application-command-buffer-submissions
metal-command-buffer-completed metal-driver-intervals metal-application-intervals
display-vsyncs-interval displayed-surfaces-interval display-surface-swap
ca-client-present-request ca-client-presented-handler ca-client-buffer-wait-interval
metal-current-allocated-size metal-resource-allocations metal-gpu-state-intervals
graphics-compiler-activity-intervals gpu-performance-state-intervals potential-hangs
hang-risks time-profile time-sample os-signpost thread-info process-info""".split()
START_TIMEOUT = 120
# Live env TRACE_MAX_SECONDS (default 900). Run 48047917112: one trace for ALL tests needs ~60 min (user 2026-12-08).
MAX_RECORD_SECONDS = int(os.environ.get("TRACE_MAX_SECONDS", "900"))
# TRACE_INLINE_EXPORT=0 (run 48047917112 fix): save only; tables are exported later by trace-export.yml on another
# Mac. Inline export of a 6.6 min Metal trace took >40 min and its wait ended the UI test.
INLINE_EXPORT = os.environ.get("TRACE_INLINE_EXPORT", "1") != "0"
# TRACE_EXPORT_PART/TRACE_EXPORT_PARTS: export only tables whose sorted position % PARTS == PART (parallel export jobs).
EXPORT_PART = int(os.environ.get("TRACE_EXPORT_PART", "0"))
EXPORT_PARTS = max(1, int(os.environ.get("TRACE_EXPORT_PARTS", "1")))
# Saving is distinct from recording. Metal System Trace in run 47982549461 was still "Stopping recording" at 180 s;
# Apple Instruments help: deferred mode analyses after Stop and "the delay ... can be significant" for long traces.
# So allow a long natural save (live env TRACE_SAVE_TIMEOUT, default 900 s) and record the measured save_seconds.
SAVE_TIMEOUT = int(os.environ.get("TRACE_SAVE_TIMEOUT", "900"))
EXPORT_TIMEOUT = 300


def receipt(path, data):
    """Publish a complete receipt after its contents are written; never expose partial JSON."""
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def native(args, log, timeout):
    with log.open("w") as f:
        try:
            return subprocess.run(["xcrun", "xctrace", *args], stdout=f,
                                  stderr=subprocess.STDOUT, timeout=timeout).returncode
        except subprocess.TimeoutExpired:
            return 124


def xml_rows(path):
    rows = 0
    for _, node in ET.iterparse(path, events=("end",)):
        rows += node.tag == "row"
        node.clear()
    return rows


def export(trace, out):
    """Purpose/Invocation: shared exporter for both workflows, export TRACE OUT.
    Contract: retain TOC, all runs/tables, process/image metadata, per-table rc/rows/bytes/hash;
    a failed or malformed table fails the manifest, while later tables still get a chance.
    Verification: inventories can be reconciled against the saved TOC on Linux.
    """
    out.mkdir(parents=True, exist_ok=True)
    toc = out / "toc.xml"
    rc = native(["export", "--input", str(trace), "--toc", "--output", str(toc)],
                out / "toc.log", EXPORT_TIMEOUT)
    result = {"trace": str(trace), "toc_rc": rc, "tables": [], "complete": False}
    manifest = out / "manifest.json"
    if rc:
        receipt(manifest, result)
        return 1
    try:
        root = ET.parse(toc).getroot()
    except (ET.ParseError, OSError) as exc:
        result["error"] = str(exc)
        receipt(manifest, result)
        return 1
    jobs = []
    for run in root.findall("run"):
        number = run.attrib["number"]
        summary = run.find("info/summary")
        result.setdefault("runs", []).append({"number": number, **{
            name: summary.findtext(name) if summary is not None else None
            for name in ["start-date", "end-date", "duration", "end-reason"]}})
        # Whole run export retains IDs, process/image UUIDs and the metadata needed to resolve refs.
        meta = out / f"run-{number}-metadata.xml"
        meta_rc = native(["export", "--input", str(trace), "--xpath",
                          f'/trace-toc/run[@number="{number}"]/processes', "--output", str(meta)],
                         meta.with_suffix(".log"), EXPORT_TIMEOUT)
        result.setdefault("metadata", []).append({"run": number, "rc": meta_rc})
        for i, table in enumerate(run.findall("data/table"), 1):
            schema = table.attrib.get("schema", "unknown")
            rank = PRIORITY.index(schema) if schema in PRIORITY else len(PRIORITY) + (schema == "kdebug")
            jobs.append((rank, number, i, schema))
    result["total_tables"] = len(jobs)  # whole TOC; a part may legitimately get none (Codex review P3)
    jobs = [j for k, j in enumerate(sorted(jobs)) if k % EXPORT_PARTS == EXPORT_PART]
    result["part"] = [EXPORT_PART, EXPORT_PARTS]
    for _, number, i, schema in jobs:
        path = out / f"r{number}-{i:03d}-{schema}.xml"
        rc = native(["export", "--input", str(trace), "--xpath",
                     f'/trace-toc/run[@number="{number}"]/data/table[{i}]', "--output", str(path)],
                    path.with_suffix(".log"), EXPORT_TIMEOUT)
        item = {"run": number, "index": i, "schema": schema, "rc": rc,
                "file": path.name, "bytes": path.stat().st_size if path.exists() else 0}
        if not rc:
            try:
                item["rows"] = xml_rows(path)
                digest = hashlib.sha256()
                with path.open("rb") as f:
                    for chunk in iter(lambda: f.read(1024 * 1024), b""):
                        digest.update(chunk)
                item["sha256"] = digest.hexdigest()
            except (ET.ParseError, OSError) as exc:
                item["rc"] = 1
                item["error"] = str(exc)
        result["tables"].append(item)
        print(json.dumps(item), flush=True)
        receipt(manifest, result)
    result["expected_tables"] = len(jobs)
    result["complete"] = (result["total_tables"] > 0 and all(t["rc"] == 0 for t in result["tables"])
                          and all(m["rc"] == 0 for m in result.get("metadata", [])))
    receipt(manifest, result)
    return 0 if result["complete"] else 1


def record(stem, udid, template, minimum):
    ctl = Path(str(stem) + ".control")
    ctl.mkdir()  # a sequence identifies exactly one attempt; existing evidence cannot be replaced
    state = {"seq": stem.name, "template": template, "udid": udid,
             "started_epoch": time.time(), "minimum_seconds": minimum}
    trace = Path(str(stem) + ".trace")
    command = ["xcrun", "xctrace", "record", "--no-prompt", "--device", udid,
               "--template", template, "--attach", "Maps", "--time-limit",
               f"{MAX_RECORD_SECONDS}s", "--output", str(trace)]
    p = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         start_new_session=True)
    state["pid"] = p.pid
    receipt(ctl / "started.json", state)
    sel = selectors.DefaultSelector()
    sel.register(p.stdout, selectors.EVENT_READ)
    started = time.monotonic()
    ready = None
    stop = None
    pending = b""
    while p.poll() is None or sel.get_map():
        for key, _ in sel.select(0.25):
            data = os.read(key.fd, 65536)
            if not data:
                sel.unregister(key.fileobj)
                continue
            pending += data
            while b"\n" in pending:
                line, pending = pending.split(b"\n", 1)
                text = line.decode(errors="replace").rstrip("\r")
                print(text, flush=True)
                # This is xctrace's own stdout, not a grep of shell xtrace/echo commands.
                if text == "Ctrl-C to stop the recording" and ready is None:
                    ready = time.monotonic()
                    state.update(ready_epoch=time.time(), ready_monotonic=ready)
                    receipt(ctl / "ready.json", state)
                    print("CAPTURE_READY " + json.dumps(state), flush=True)
        elapsed = time.monotonic() - started
        if stop is None and p.poll() is None:
            if ready is None and elapsed >= START_TIMEOUT:
                state["failure"] = "no recording readiness within 120 seconds"
                p.send_signal(signal.SIGINT)
                stop = time.monotonic()
            elif ready is not None and (ctl / "stop").exists() and time.monotonic() - ready >= minimum:
                state["stop_epoch"] = time.time()
                state["ready_seconds"] = time.monotonic() - ready
                p.send_signal(signal.SIGINT)
                stop = time.monotonic()
            elif ready is not None and (ctl / "abort").exists():
                # Workflow teardown (Codex review P1): save NOW, before upload/runner cleanup, even inside the
                # minimum window; a short recording is still marked failed below but its bundle is complete.
                state["stop_epoch"] = time.time()
                state["ready_seconds"] = time.monotonic() - ready
                state["stop_reason"] = "teardown abort"
                p.send_signal(signal.SIGINT)
                stop = time.monotonic()
        if stop is not None and p.poll() is None and time.monotonic() - stop > SAVE_TIMEOUT:
            state["failure"] = "save exceeded %d seconds; partial bundle retained" % SAVE_TIMEOUT
            os.killpg(p.pid, signal.SIGTERM)
            try:
                p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(p.pid, signal.SIGKILL)
        if elapsed > MAX_RECORD_SECONDS + START_TIMEOUT + SAVE_TIMEOUT + 30:
            state["failure"] = "recording exceeded hard deadline; partial bundle retained"
            os.killpg(p.pid, signal.SIGKILL)
    if pending:
        print(pending.decode(errors="replace"), flush=True)
    rc = p.wait()
    state.update(record_rc=rc, end_epoch=time.time())
    if stop is not None: state["save_seconds"] = round(time.monotonic() - stop, 1)
    # Codex review P2: native --time-limit ends the recording itself (no stop request). A clean exit near the cap
    # is a saved recording; cap_reached tells the controller that later tests are NOT in this trace.
    if (stop is None and ready is not None and rc == 0 and "failure" not in state
            and time.monotonic() - ready >= MAX_RECORD_SECONDS - 60):
        state.update(cap_reached=True, stop_epoch=state["end_epoch"], ready_seconds=time.monotonic() - ready)
    if ready is None or "stop_epoch" not in state or state.get("ready_seconds", 0) < minimum:
        state.setdefault("failure", "recording did not cover the acknowledged workload and minimum window")
    receipt(ctl / "recorded.json", state)
    if not INLINE_EXPORT:
        # Deferred: done.json reports the save only; tables come from trace-export.yml after the job.
        state["export_rc"] = "deferred"
        state["trace_exists"] = trace.is_dir()
        state["ok"] = rc == 0 and trace.is_dir() and "failure" not in state
        receipt(ctl / "done.json", state)
        return 0 if state["ok"] else 1
    exported = export(trace, Path(str(stem) + "-tables")) if trace.is_dir() else 1
    state["export_rc"] = exported
    # Purpose: validate the native trace clock too, not only the controller's stop-request clock.
    # Contract: one run per recording; retain TOC dates and require >=120 recorded seconds after ready.
    # Verification: previous 61-second trace is rejected by this coverage test; new capture checked in CI.
    if exported == 0 and ready is not None:
        manifest = json.loads(Path(str(stem) + "-tables/manifest.json").read_text())
        state["toc_runs"] = manifest["runs"]
        end = datetime.datetime.fromisoformat(manifest["runs"][0]["end-date"].replace("Z", "+00:00")).timestamp()
        state["recorded_after_ready_seconds"] = end - state["ready_epoch"]
        if state["recorded_after_ready_seconds"] < min(120, minimum):
            state["failure"] = "TOC end does not include the minimum recording window after readiness"
    state["ok"] = rc == 0 and exported == 0 and "failure" not in state
    receipt(ctl / "done.json", state)
    return 0 if state["ok"] else 1


def wait(stem, finish, limit=None):
    ctl = Path(str(stem) + ".control")
    if finish:
        if not (ctl / "ready.json").exists():
            return 1
        (ctl / "stop").touch()
    deadline = time.monotonic() + (limit if limit is not None else
                                   (SAVE_TIMEOUT + 1500 if finish else START_TIMEOUT + 10))   # save + all-table export
    while time.monotonic() < deadline:
        done = ctl / "done.json"
        ready = ctl / "ready.json"
        recorded = ctl / "recorded.json"
        target = done if finish else ready
        if not finish and recorded.exists():
            print(recorded.read_text())
            return 1
        if target.exists():
            state = json.loads(target.read_text())
            if not finish:
                try:
                    os.kill(state["pid"], 0)
                except ProcessLookupError:
                    return 1
            print(json.dumps(state), flush=True)
            return 0 if not finish or state["ok"] else 1
        if done.exists():
            print(done.read_text())
            return 1
        # Wait is control-plane only; no target/UI queries or screenshots.
        with selectors.DefaultSelector() as timer:
            timer.select(0.25)
    print("capture control deadline exceeded", flush=True)
    return 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["record", "ready", "finish", "stop", "export"])
    parser.add_argument("path", type=Path)
    parser.add_argument("args", nargs="*")
    a = parser.parse_args()
    if a.action == "record":
        seconds = max(120, int(a.args[2]))
        sys.exit(record(a.path, a.args[0], a.args[1], seconds))
    if a.action == "export":
        sys.exit(export(a.path, Path(a.args[0])))
    if a.action == "stop":
        # Stop-only finish: SIGINT via the stop file, wait for done.json (= save when export is deferred).
        sys.exit(wait(a.path, True, SAVE_TIMEOUT + 120))
    sys.exit(wait(a.path, a.action == "finish"))
