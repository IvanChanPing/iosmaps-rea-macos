"""Purpose: connect capture to official Mac2 and documented native cliclick UI events.
Invocation: imovie-macos workflow, with a unique CAPTURE_CHANNEL and original IMOVIE_APP.
Contract: native UI only, original iMovie unchanged, local WebDriver server, sequential
commands; no remote shell/AppleScript, permissions edits or automatic session restart.
Cliclick receives only validated coordinates or a small documented key allowlist.
Verification: parse locally; actual UI and native video are established only by CI captures.
Visual: lossless full-display images include menus; each action retains before/after
images, accessibility source, timestamps and the corresponding native video identity.
"""

import asyncio
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import time

from appium import webdriver
from appium.options.mac import Mac2Options
from appium.webdriver.appium_service import AppiumService


OUT = Path("out")
UPLOAD = "https://204-168-163-118.sslip.io/trace-upload/upload/"
# Purpose: route only the existing capture host directly after real runner curl6.
# Contract: per-request address override; keep the HTTPS hostname, SNI and normal
# certificate verification. No system resolver/hosts changes or insecure TLS flags.
# Verification: actual GET remote IP204.168.163.118, TLS result0, receipt SHA/length.
CAPTURE_ROUTE = ["--resolve", "204-168-163-118.sslip.io:443:204.168.163.118"]
# Native input probe47615940106 showed visible changes in later captures rather
# than the immediate event acknowledgement. Record the transition for two seconds
# before the after image; command-channel settleMs can tune this without a rebuild.
UI_SETTLE_DEFAULT_MS = 2000
# Thirty consecutive completed polls tolerate a temporary outage; successful reads
# reset this per-channel budget. A single failed request never terminates capture.
POLL_FAILURE_LIMIT = 30
POLL_FAILURES = {}
UI_METHODS = {
    "macos: click", "macos: doubleClick", "macos: rightClick", "macos: hover",
    "macos: scroll", "macos: clickAndDrag", "macos: clickAndDragAndHold",
    "macos: adjustWindow", "macos: queryAppState",
}


def deliver(name, data):
    """Purpose: preserve and auto-upload exact evidence bytes.
    Invocation: snapshots, video segments and status reports.
    Contract: reuse the raw-body receiver and require exact length/hash receipts.
    Every delivery failure preserves bytes in out/ for the always-run artifact step
    and records pending delivery without aborting capture or its error handler.
    Curl owns two bounded retries; file-backed responses avoid partial stdout replay.
    A failed destination suspends further uploads for this run, including HTTP 507;
    the receiver's reserve remains enforced. Local persistence failures still raise.
    The known capture server uses CAPTURE_ROUTE to avoid the observed DNS failure;
    its HTTPS hostname and certificate verification remain unchanged.
    Verification: actual receiver 507, retained-byte hashes, GitHub artifact retrieval
    and byte comparison; pending artifact retention is never reported as an upload.
    """
    path = OUT / name
    path.write_bytes(data)
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    media = {"file": name, "sha256": digest, "bytes": len(data)}
    retention = OUT / "artifact-retention.json"
    if retention.exists():
        media["delivery"] = "github-artifact-pending"
        (OUT / (name + ".delivery.json")).write_text(json.dumps(media))
        print(json.dumps(media), flush=True)
        return media
    response_path = OUT / "upload-response.json"
    try:
        result = subprocess.run(
            ["curl", *CAPTURE_ROUTE, "--fail-with-body", "--silent", "--show-error",
             "--connect-timeout", "10", "--max-time", "120", "--retry", "2",
             "--retry-all-errors", "--retry-delay", "1", "--retry-max-time", "60",
             "--output", str(response_path), "--write-out", "%{http_code}",
             "-H", f"X-Upload-Id: {name}-{digest[:12]}", "-H", f"X-Sha256: {digest}",
             "--data-binary", f"@{path}", UPLOAD + name],
            check=False, capture_output=True, text=True, timeout=190,
        )
        result.check_returncode()
        receipt = json.loads(response_path.read_text())
        if (receipt.get("name"), receipt.get("sha256"), receipt.get("bytes")) != (name, digest, len(data)):
            raise ValueError(f"Upload receipt mismatch for {name}: {receipt!r}")
    except (subprocess.SubprocessError, OSError, ValueError, AttributeError) as error:
        retention.write_text(json.dumps({"error": f"{type(error).__name__}: {error}",
                                        "delivery": "github-artifact-pending", "time": time.time()}))
        media["delivery"] = "github-artifact-pending"
        (OUT / (name + ".delivery.json")).write_text(json.dumps(media))
        print(json.dumps(media), flush=True)
        return media
    print(json.dumps({"file": name, "sha256": digest, "upload": receipt}), flush=True)
    return media


def document(name, value):
    """Purpose: persist a machine-readable capture note beside its media.
    Invocation: each session/action/recording boundary.
    Contract: JSON preserves the real driver result and timestamps, never invented frames.
    Encoded bytes are persisted before any network request; failed uploads remain
    explicitly pending in the always-run artifact, including error-path documents.
    Verification: deliver reads back exact bytes and validates upload receipts.
    """
    return deliver(name, json.dumps(value, indent=2).encode())


def snapshot(driver, prefix, sequence, phase, include_tree=False):
    """Purpose: capture every available display, with optional accessibility source.
    Invocation: session readiness and before/after each declared action.
    Contract: Mac2 5.3 returns a dictionary keyed by display ID (despite the docs'
    array wording). Keep every key, require matching item IDs and reject empty sets.
    A11y source is optional: actual Intel run47610584324 captured the real iMovie
    welcome UI but XML retrieval failed. Auxiliary XML must not abort valid pixels/video.
    Verification: original response plus PNG/hash checks; real pixels require inspection.
    """
    screens = driver.execute_script("macos: screenshots", {})
    if not isinstance(screens, dict) or not screens:
        raise RuntimeError(f"Invalid native screenshot collection: {type(screens).__name__}")
    media = []
    for display_id, screen in screens.items():
        if str(screen["id"]) != display_id:
            raise RuntimeError(f"Display identity mismatch: {display_id}")
        data = base64.b64decode(screen["payload"], validate=True)
        if not data.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Native screenshot is not PNG")
        name = f"{prefix}-{sequence:05d}-{phase}-display-{screen['id']}.png"
        media.append(deliver(name, data))
    tree = None
    tree_error = None
    if include_tree:
        try:
            tree = deliver(f"{prefix}-{sequence:05d}-{phase}.xml", driver.page_source.encode())
        except Exception as error:
            tree_error = document(f"{prefix}-{sequence:05d}-{phase}-source-error.json",
                                  {"error": f"{type(error).__name__}: {error}"})
    return {"time": time.time(), "display_ids": list(screens), "expected_displays": len(screens),
            "retrieved_displays": len(media), "screenshots": media, "tree": tree,
            "tree_requested": include_tree, "tree_error": tree_error}


def begin_video(driver, prefix, ordinal):
    """Purpose: use XCTest's native video recorder without ffmpeg or a new recorder.
    Invocation: initial readiness and after each finalized recording segment.
    Contract: raw start metadata identifies the actual display, fps, UUID and start time.
    Verification: metadata is retained now; a finalized playable MP4 must be inspected.
    """
    info = driver.execute_script("macos: startNativeScreenRecording", {"fps": 60, "codec": 0})
    name = f"{prefix}-video-{ordinal:04d}"
    document(name + "-start.json", info)
    return {"name": name, "info": info, "monotonic": time.monotonic()}


def end_video(driver, video):
    """Purpose: retrieve native MP4 bytes and publish their exact recording identity.
    Invocation: segment boundary or explicitly requested session stop.
    Contract: SDK stops/finalizes the recording; no recording is claimed if payload is empty.
    Verification: bytes, hash and timing note are uploaded for real playback inspection.
    """
    payload = driver.execute_script("macos: stopNativeScreenRecording", {})
    if not isinstance(payload, str) or not payload:
        raise RuntimeError("Native video stopped without a payload")
    media = deliver(video["name"] + ".mp4", base64.b64decode(payload, validate=True))
    document(video["name"] + "-end.json", {"start": video["info"], "stoppedAt": time.time(), "media": media})


async def tick(delay_seconds=2):
    """Purpose: schedule command transport work without blocking the native UI.
    Invocation: the relay's two-second poll or the live command's UI settle window.
    Contract: one future per completed cycle; no overlapping driver commands or busy polling.
    Verification: asyncio event-loop scheduling, not a process-wait sleep loop.
    """
    loop = asyncio.get_running_loop()
    future = loop.create_future()
    handle = loop.call_later(delay_seconds, future.set_result, None)
    try:
        await future
    finally:
        handle.cancel()


def read_commands(url):
    """Purpose: retrieve the existing transport's session-specific command file.
    Invocation: the timer; the box owns the static file and its increasing sequence IDs.
    Contract: HTTPS GET only, no execution of code/paths received from the channel.
    Reuse curl's per-request CAPTURE_ROUTE so command reads and evidence uploads
    share the verified server address without changing host DNS or TLS checks.
    Failed GETs, timeouts and incomplete JSON return no commands, preserve the last
    executed sequence and count toward thirty consecutive failures per channel.
    A successful read resets the budget. The latest status is retained locally and
    printed into the GitHub job log without depending on the failed upload network.
    Verification: real curl connection failure and live command-channel recovery.
    """
    try:
        response = subprocess.run(
            ["curl", *CAPTURE_ROUTE, "--fail", "--silent", "--show-error", "--max-time", "15",
             url + f"?t={time.time_ns()}"], check=True, capture_output=True, text=True, timeout=20,
        )
        commands = [json.loads(line) for line in response.stdout.splitlines() if line.strip()]
    except (subprocess.SubprocessError, OSError, ValueError) as error:
        failures = POLL_FAILURES.get(url, 0) + 1
        POLL_FAILURES[url] = failures
        status = {"url": url, "consecutiveFailures": failures, "limit": POLL_FAILURE_LIMIT,
                  "error": f"{type(error).__name__}: {error}", "time": time.time()}
        (OUT / "command-poll-status.json").write_text(json.dumps(status))
        print(json.dumps(status), flush=True)
        if failures >= POLL_FAILURE_LIMIT:
            raise RuntimeError("Command transport exhausted consecutive-failure budget") from error
        return []
    if POLL_FAILURES.pop(url, 0):
        status = {"url": url, "consecutiveFailures": 0, "recovered": True, "time": time.time()}
        (OUT / "command-poll-status.json").write_text(json.dumps(status))
        print(json.dumps(status), flush=True)
    return commands


async def run(driver, prefix, channel, minutes):
    """Purpose: keep one native iMovie session available for direct UI exploration.
    Invocation: main after the official SDK has admitted the original application.
    Contract: ordered actions and real before/after media; failed actions are preserved
    without retry, target reset, or hiding the failure. No action runs between videos.
    Cliclick posts actual mouse/key events without requiring an application AX snapshot;
    its exit status and warning output are retained, and success requires pixel inspection.
    Keyboard shortcuts use validated cliclick kd/t/ku events, never Mac2 keys.
    Optional modifiers are allowlisted and always released after a failed invocation;
    key is one lowercase letter or an existing named key. No shell text is executed.
    Every state-changing input uses the same named settle window before the after image,
    while native video records the actual transition. Read-only snapshots do not wait.
    Verification: readiness screenshot, command receipts and finalized videos on the box.
    """
    url = f"https://204-168-163-118.sslip.io/trackers/static/imoviecmd-{channel}.jsonl"
    initial = snapshot(driver, prefix, 0, "ready")
    ordinal = 1
    video = begin_video(driver, prefix, ordinal)
    document(prefix + "-ready.json", {"sessionId": driver.session_id, "capture": initial, "video": video, "commands": url})
    deadline = time.monotonic() + minutes * 60
    last = 0
    try:
        while time.monotonic() < deadline:
            commands = await asyncio.to_thread(read_commands, url)
            for command in commands:
                seq = command["seq"]
                if type(seq) is not int or seq <= last:
                    continue
                method = command["method"]
                if method == "stop":
                    return
                before = snapshot(driver, prefix, seq, "before")
                note = {"command": command, "before": before, "video": video["name"], "startedAt": time.time()}
                changes_ui = method != "macos: queryAppState" and (
                    method in UI_METHODS or method in {"cliclick: click", "cliclick: key"}
                )
                settle_ms = command.get("settleMs", UI_SETTLE_DEFAULT_MS) if changes_ui else 0
                try:
                    if type(settle_ms) is not int or settle_ms < 0:
                        raise ValueError("settleMs must be a nonnegative integer")
                    if method == "snapshot":
                        note["result"] = "snapshot only"
                    elif method in UI_METHODS:
                        note["result"] = driver.execute_script(method, command.get("args", {}))
                    elif method in {"cliclick: click", "cliclick: key"}:
                        arguments = command.get("args", {})
                        if method == "cliclick: click":
                            if set(arguments) != {"x", "y"} or any(
                                type(arguments[key]) is not int or arguments[key] < 0 for key in ("x", "y")
                            ):
                                raise ValueError("Cliclick requires nonnegative integer main-display x/y")
                            events = [f"c:{arguments['x']},{arguments['y']}"]
                            modifiers = []
                        else:
                            key = arguments.get("key")
                            modifiers = arguments.get("modifiers", [])
                            if (set(arguments) - {"key", "modifiers"} or not isinstance(key, str)
                                    or not isinstance(modifiers, list)
                                    or any(not isinstance(item, str) or item not in {"cmd", "shift", "alt", "ctrl", "fn"}
                                           for item in modifiers)
                                    or len(set(modifiers)) != len(modifiers)):
                                raise ValueError("Unsupported cliclick shortcut")
                            if re.fullmatch("[a-z]", key):
                                event = "t:" + key
                            elif key in {"esc", "return", "enter", "tab", "space"}:
                                event = "kp:" + key
                            else:
                                raise ValueError("Unsupported cliclick key")
                            events = (["kd:" + ",".join(modifiers)] if modifiers else []) + [event]
                            if modifiers:
                                events.append("ku:" + ",".join(modifiers))
                        try:
                            result = await asyncio.to_thread(
                                subprocess.run, ["cliclick", "-m", "verbose", *events],
                                capture_output=True, text=True, timeout=15,
                            )
                        finally:
                            if modifiers:
                                release = await asyncio.to_thread(
                                    subprocess.run, ["cliclick", "ku:" + ",".join(modifiers)],
                                    capture_output=True, text=True, timeout=15,
                                )
                                note["modifierRelease"] = {"exitCode": release.returncode,
                                                           "stderr": release.stderr}
                        note["result"] = {"stdout": result.stdout, "stderr": result.stderr, "exitCode": result.returncode}
                        result.check_returncode()
                    else:
                        raise ValueError(f"Unsupported native action: {method}")
                    note["outcome"] = "completed"
                except Exception as error:
                    note.update(outcome="failed", error=f"{type(error).__name__}: {error}")
                note["finishedAt"] = time.time()
                if type(settle_ms) is int and settle_ms > 0:
                    await tick(settle_ms / 1000)
                note["settleMs"] = settle_ms
                note["settledAt"] = time.time()
                note["after"] = snapshot(driver, prefix, seq, "after")
                document(f"{prefix}-{seq:05d}-note.json", note)
                last = seq
            if time.monotonic() - video["monotonic"] >= 30:
                completed_video, video = video, None
                end_video(driver, completed_video)
                ordinal += 1
                video = begin_video(driver, prefix, ordinal)
                document(f"{prefix}-heartbeat-{ordinal:04d}.json", {"lastSequence": last, "time": time.time(), "video": video})
            await tick()
    finally:
        if video is not None:
            end_video(driver, video)


def main():
    """Purpose: start the official native service and admit iMovie or its Finder input probe.
    Invocation: workflow entry point; validated environment selects channel/app/duration.
    Contract: loopback-only server; keep original app alive, preserve errors and logs;
    no permissions, signature, app binary or account-setting modifications. Finder is
    selected only by the input-probe workflow; normal capture defaults remain iMovie.
    Capture accepts 1..360 minutes within the hosted job's six-hour limit; a stop
    command finalizes native video earlier. This is not a full-inventory deadline.
    Verification: real SDK admission and emitted screenshot/video readiness evidence.
    """
    OUT.mkdir(exist_ok=True)
    channel = os.environ["CAPTURE_CHANNEL"]
    if not re.fullmatch(r"[a-z0-9-]{1,80}", channel):
        raise ValueError("Invalid capture channel")
    minutes = int(os.environ["SESSION_MINUTES"])
    if not 1 <= minutes <= 360:
        raise ValueError("Capture duration must be 1..360 minutes")
    prefix = "imovie-" + os.environ["GITHUB_RUN_ID"]
    bundle_id = os.environ.get("UI_BUNDLE_ID", "com.apple.iMovieApp")
    if bundle_id not in {"com.apple.iMovieApp", "com.apple.finder"}:
        raise ValueError("Unsupported capture target")
    service = AppiumService()
    log = (OUT / "appium.log").open("w")
    driver = None
    try:
        service.start(args=["--address", "127.0.0.1", "--port", "4723", "--log-no-colors", "--log-level", "info"],
                      stdout=log, stderr=log, timeout_ms=60000)
        options = Mac2Options().load_capabilities({
            "platformName": "mac", "appium:automationName": "mac2",
            "appium:bundleId": bundle_id, "appium:appPath": os.environ["IMOVIE_APP"],
            "appium:noReset": True, "appium:skipAppKill": True,
            "appium:showServerLogs": True, "appium:serverStartupTimeout": 240000,
            "appium:newCommandTimeout": 10000,
        })
        driver = webdriver.Remote("http://127.0.0.1:4723", options=options)
        asyncio.run(run(driver, prefix, channel, minutes))
    except Exception as error:
        document(prefix + "-error.json", {"type": type(error).__name__, "error": str(error), "time": time.time()})
        raise
    finally:
        try:
            if driver is not None:
                driver.quit()
        finally:
            service.stop()
            log.close()


if __name__ == "__main__":
    main()
