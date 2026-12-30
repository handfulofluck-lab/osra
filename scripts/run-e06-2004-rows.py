#!/usr/bin/env python3
"""Throwaway branch for #2056: makes the SOS pictures and prints them into the log. Never merged."""
import base64
import pathlib
import subprocess
import sys

rc = subprocess.run(
    ["./gradlew", ":app:connectedPlayDebugAndroidTest", "--console=plain",
     "-Pandroid.testInstrumentationRunnerArguments.class=com.familyshield.agent.escape.SosPicturesTest"],
    check=False,
).returncode
out = pathlib.Path("sos-pictures")
subprocess.run(["adb", "pull", "/sdcard/Download/sos", str(out)], check=False)
for png in sorted(out.rglob("*.png")):
    text = base64.b64encode(png.read_bytes()).decode()
    for start in range(0, len(text), 4000):
        print(f"PICTURE {png.name} {text[start:start + 4000]}", flush=True)
sys.exit(rc)
