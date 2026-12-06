"""Purpose: execute the user's CPU-first, startup-bypass-second trials on GitHub.
Invocation: imovie-macos workflow's no-gpu experiment on the standard runner.
Contract: retain the authenticated original; modify only an APFS-cloned analysis copy.
Reuse session.py for all real UI media and exact receipt-checked automatic uploads.
Verification: original/slice hashes, SDK compilation, native renderer report, real
screens/XML/video and explicit trial outcomes. Startup is not effects/export parity.
Visual: captures the actual iMovie window, including any graphics alert or editor.
"""

import asyncio
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from appium import webdriver
from appium.options.mac import Mac2Options
from appium.webdriver.appium_service import AppiumService

from session import OUT, begin_video, deliver, document, end_video, run, snapshot, tick


ORIGINAL_SLICE_SHA = "46c5c959a4c3106a74d087531b92b8a34fab5a1fb527b98d740aa441581d6fac"
PATCH_OFFSET = 0xE5421
BEFORE = bytes.fromhex("0f857a010000")
AFTER = bytes.fromhex("e97b01000090")


def prepare_executable(path, original, bypass):
    """Purpose: restore the verified original slice before each independent trial.
    Invocation: CPU trial (unchanged instructions), then startup-check trial if needed.
    Contract: verify all original bytes; bypass only the proven six-byte conditional span.
    Verification: exact readback, digest and full-byte differences; no original bundle edits.
    """
    if hashlib.sha256(original).hexdigest() != ORIGINAL_SLICE_SHA:
        raise ValueError("Original x86-64 slice identity mismatch")
    if original[PATCH_OFFSET:PATCH_OFFSET + len(BEFORE)] != BEFORE:
        raise ValueError("Startup conditional does not match the inspected original")
    candidate = bytearray(original)
    if bypass:
        candidate[PATCH_OFFSET:PATCH_OFFSET + len(BEFORE)] = AFTER
    path.write_bytes(candidate)
    path.chmod(0o755)
    actual = path.read_bytes()
    if actual != bytes(candidate):
        raise RuntimeError("Trial executable readback mismatch")
    differences = [i for i, pair in enumerate(zip(original, actual)) if pair[0] != pair[1]]
    if any(not PATCH_OFFSET <= i < PATCH_OFFSET + len(BEFORE) for i in differences):
        raise RuntimeError("Mutation outside the inspected startup branch")
    return {"sha256BeforeSigning": hashlib.sha256(actual).hexdigest(),
            "bypass": bypass, "changedOffsets": differences}


def command(args, log):
    """Purpose: retain actual compiler/signing/probe output instead of guessing success.
    Invocation: sequential runner preparation, never remote arbitrary command input.
    Contract: a failed command preserves stdout/stderr and stops preparation.
    Verification: workflow automatically uploads the log even after a failure.
    """
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    with log.open("ab") as stream:
        stream.write(result.stdout)
        stream.write(result.stderr)
    result.check_returncode()
    return result.stdout


async def trial(driver, prefix, stage):
    """Purpose: observe the real startup after a named settlement window.
    Invocation: each trial after the official native driver launches the analysis copy.
    Contract: wait ten seconds from admission before final classification; record actual
    screenshots and media. UI classification requires actual image inspection; no
    missing accessibility tree is interpreted as an app or rendering failure.
    Verification: initial/final PNG/XML and finalized native video where available.
    """
    video = None
    recording_error = None
    try:
        try:
            video = begin_video(driver, prefix + "-" + stage, 1)
        except Exception as error:
            recording_error = f"{type(error).__name__}: {error}"
        initial = snapshot(driver, prefix + "-" + stage, 0, "initial")
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            await tick()
        final = snapshot(driver, prefix + "-" + stage, 1, "settled")
        note = {"stage": stage, "initial": initial, "settled": final,
                "graphicsAlertPresent": None, "recordingError": recording_error,
                "video": video, "uiClassification": "inspect original screenshots",
                "effectsAndExportVerified": False}
        document(prefix + "-" + stage + "-outcome.json", note)
    finally:
        if video is not None:
            end_video(driver, video)


def launch_failure_evidence(prefix, stage, started_at):
    """Purpose: observe the real desktop when target-app session creation fails.
    Invocation: CPU/bypass admission exception, before the next independent trial.
    Contract: retain only recent iMovie crash reports; use the supported Finder target
    without quitting Finder or changing settings. This observation is not app admission.
    Verification: real full-display PNG/XML and available actual OS reports in the artifact.
    Visual: desktop or system launch alert visible after the failed iMovie attempt;
    no editor or transition is invented when the target never became controllable.
    """
    reports = Path.home() / "Library/Logs/DiagnosticReports"
    for path in reports.glob("iMovie*"):
        if path.is_file() and path.stat().st_mtime >= started_at:
            deliver(prefix + "-" + stage + "-" + path.name, path.read_bytes())
    observer = None
    try:
        options = Mac2Options().load_capabilities({
            "platformName": "mac", "appium:automationName": "mac2",
            "appium:bundleId": "com.apple.finder", "appium:noReset": True,
            "appium:skipAppKill": True, "appium:serverStartupTimeout": 240000,
        })
        observer = webdriver.Remote("http://127.0.0.1:4723", options=options)
        capture = snapshot(observer, prefix + "-" + stage, 2, "launch-failure-desktop")
        document(prefix + "-" + stage + "-launch-observation.json",
                 {"capture": capture, "targetSessionCreated": False,
                  "video": None, "reason": "Target admission failed before recording"})
    finally:
        if observer is not None:
            observer.quit()


def compile_tools():
    """Purpose: admit both native helpers before acquiring the original application.
    Invocation: the workflow's capture-tool step with --compile-only.
    Contract: use this runner's actual SDK and pinned adjacent Apple header; preserve
    native diagnostics and bind successful outputs to exact source/header hashes.
    Verification: clang exit statuses and the cpu-tools.json digest readback in main.
    """
    OUT.mkdir(exist_ok=True)
    log = OUT / "nogpu-preparation.log"
    source = Path(__file__).with_name("cpu-renderer.m")
    header = source.with_name("dyld-interposing.h")
    dylib = (OUT / "cpu-renderer.dylib").resolve()
    probe = (OUT / "cpu-platform-probe").resolve()
    compiler = ["clang", "-arch", "x86_64", "-fobjc-arc", "-Wno-deprecated-declarations",
                "-framework", "Cocoa", "-framework", "CoreImage", "-framework", "OpenGL"]
    command(compiler + ["-dynamiclib", str(source), "-o", str(dylib)], log)
    command(compiler + ["-DPROBE_EXECUTABLE", "-framework", "AVFoundation", "-framework",
                       "CoreMedia", "-framework", "ImageIO", "-framework", "Metal",
                       str(source), "-o", str(probe)], log)
    identity = {str(path): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in (source, header, dylib, probe)}
    manifest = OUT / "cpu-tools.json"
    manifest.write_text(json.dumps(identity, indent=2))
    if json.loads(manifest.read_text()) != identity:
        raise RuntimeError("Native helper identity readback mismatch")


def main():
    """Purpose: prepare immutable-reference trials and run them in the required order.
    Invocation: GitHub no-gpu experiment, using existing archive/capture infrastructure.
    Contract: no paid runner, host preferences or TCC edits. Complete CPU observation,
    then restore original bytes and test the startup bypass independently. Official session
    deletion owns termination between trials. Phase-specific command channels and video
    prefixes preserve both recordings. Auxiliary AX failure never prevents image capture.
    Verification: compile/probe/signature receipts, hook-load evidence and native UI outcomes.
    Visual: stage the original News.mov on Desktop for direct Import Selected. Its
    source and copied bytes must match before a success identity receipt is uploaded.
    Preparation failures use the same automatic delivery; no existing destination is
    overwritten. Import/effects still need real UI use.
    """
    OUT.mkdir(exist_ok=True)
    prefix = "imovie-" + os.environ["GITHUB_RUN_ID"]
    log = OUT / "nogpu-preparation.log"
    original_app = Path(os.environ["IMOVIE_APP"])
    working = Path(os.environ["RUNNER_TEMP"]) / "imovie-nogpu.app"
    command(["arch", "-x86_64", "/usr/bin/true"], log)
    command(["cp", "-cR", str(original_app), str(working)], log)
    executable = working / "Contents/MacOS/iMovie"
    slice_path = OUT / "original-x86_64"
    command(["lipo", str(executable), "-thin", "x86_64", "-output", str(slice_path)], log)
    original = slice_path.read_bytes()
    dylib = (OUT / "cpu-renderer.dylib").resolve()
    probe = (OUT / "cpu-platform-probe").resolve()
    identity = json.loads((OUT / "cpu-tools.json").read_text())
    for path, digest in identity.items():
        if hashlib.sha256(Path(path).read_bytes()).hexdigest() != digest:
            raise RuntimeError("Compiled native helper/source identity changed")
    report = command([str(probe), str(original_app / "Contents/Resources/News.mov"),
                      str((OUT / "cpu-platform-frame.png").resolve())], log)
    deliver(prefix + "-cpu-platform.json", report)
    frame = OUT / "cpu-platform-frame.png"
    if frame.exists():
        deliver(prefix + "-cpu-platform-frame.png", frame.read_bytes())
    # Purpose: use the documented Desktop import flow after GoToFolder95 stalled.
    # Contract: prepare genuine reference input, without modifying the app or its settings.
    # Verification: pinned movie identity, exact copy readback and automatic box receipt.
    source_media = original_app / "Contents/Resources/News.mov"
    fixture = Path.home() / "Desktop/News.mov"
    media_receipt = {"source": str(source_media), "fixture": str(fixture),
                     "copyReadbackEqual": False}
    try:
        media_bytes = source_media.read_bytes()
        media_sha = hashlib.sha256(media_bytes).hexdigest()
        media_receipt.update(bytes=len(media_bytes), sha256=media_sha)
        if len(media_bytes) != 5855803 or media_sha != "065688c0114fcc72e1be356db8fb0ce97b78ca9357155cd0451e9ad204d222a4":
            raise ValueError("Original reference movie identity mismatch")
        if not fixture.parent.is_dir() or fixture.exists() or fixture.is_symlink():
            raise RuntimeError("Reference movie requires an existing Desktop and absent destination")
        fixture.write_bytes(media_bytes)
        if fixture.read_bytes() != media_bytes:
            raise RuntimeError("Desktop reference movie copy readback mismatch")
        media_receipt["copyReadbackEqual"] = True
    except Exception as error:
        media_receipt["error"] = f"{type(error).__name__}: {error}"
        document(prefix + "-media-fixture-error.json", media_receipt)
        raise
    document(prefix + "-media-fixture.json", media_receipt)
    service = AppiumService()
    appium_log = (OUT / "appium.log").open("w")
    try:
        service.start(args=["--address", "127.0.0.1", "--port", "4723", "--log-no-colors",
                            "--log-level", "info"], stdout=appium_log, stderr=appium_log,
                      timeout_ms=60000)
        for stage in ("cpu", "bypass"):
            started_at = time.time()
            mutation = prepare_executable(executable, original, stage == "bypass")
            command(["codesign", "--force", "--sign", "-", "--options", "0",
                     "--timestamp=none", str(working)], log)
            command(["codesign", "--verify", "--deep", "--strict", str(working)], log)
            environment = {}
            hook_log = (OUT / "cpu-hook.log").resolve()
            if stage == "cpu":
                environment = {"DYLD_INSERT_LIBRARIES": str(dylib),
                               "IMOVIE_PROBE_LOG": str(hook_log)}
            document(prefix + "-" + stage + "-identity.json", mutation)
            options = Mac2Options().load_capabilities({
                "platformName": "mac", "appium:automationName": "mac2",
                "appium:bundleId": "com.apple.iMovieApp", "appium:appPath": str(working),
                "appium:noReset": False, "appium:skipAppKill": False,
                "appium:environment": environment, "appium:showServerLogs": True,
                "appium:serverStartupTimeout": 240000, "appium:newCommandTimeout": 10000,
            })
            driver = None
            try:
                driver = webdriver.Remote("http://127.0.0.1:4723", options=options)
                asyncio.run(trial(driver, prefix, stage))
                if stage == "cpu":
                    trace = hook_log.read_bytes() if hook_log.exists() else b""
                    deliver(prefix + "-cpu-hook.log", trace)
                    if b"cpu-renderer-dylib-loaded 1" not in trace:
                        document(prefix + "-cpu-injection.json", {"loaded": False})
                        raise RuntimeError("CPU renderer injection was not observed")
                asyncio.run(run(driver, prefix + "-" + stage + "-interactive",
                                os.environ["CAPTURE_CHANNEL"] + "-" + stage,
                                int(os.environ["SESSION_MINUTES"])))
            except Exception as error:
                document(prefix + "-" + stage + "-error.json",
                         {"error": f"{type(error).__name__}: {error}", "time": time.time()})
                try:
                    if driver is None:
                        launch_failure_evidence(prefix, stage, started_at)
                    else:
                        capture = snapshot(driver, prefix + "-" + stage, 3, "capture-error-desktop")
                        document(prefix + "-" + stage + "-capture-observation.json", {"capture": capture})
                except Exception as observation_error:
                    document(prefix + "-" + stage + "-observation-error.json",
                             {"error": f"{type(observation_error).__name__}: {observation_error}"})
                if stage == "bypass":
                    raise
            finally:
                if driver is not None:
                    driver.quit()
    finally:
        service.stop()
        appium_log.close()


if __name__ == "__main__":
    if sys.argv[1:] == ["--compile-only"]:
        compile_tools()
    else:
        main()
