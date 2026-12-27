#!/usr/bin/env python3
# Copyright Ayers Electronics Inc. All rights reserved.
"""Driver check. `trials`: macOS, editor window in front, ten repeats. `telemetry`: Linux."""

import json
import os
import re
import signal
import statistics
import subprocess
import sys
import time

OUT = os.path.abspath("results")
LINE = "Proof line 7: the quick brown fox jumps over 12345 lazy dogs."
OFF = {"DO_NOT_TRACK": "1", "CUA_DRIVER_RS_TELEMETRY_ENABLED": "false"}


def sh(cmd, env=None, timeout=60, stdin=None):
    try:
        p = subprocess.run(cmd, env=env, timeout=timeout, input=stdin, capture_output=True, text=True)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timed out"


class Driver:
    def __init__(self, binary, name, embedded):
        self.binary = binary
        self.socket = f"/tmp/drv-{name}.sock"
        self.env = dict(os.environ, **OFF, CUA_DRIVER_RS_UPDATE_CHECK="false")
        args = [binary, "serve", "--socket", self.socket, "--no-permissions-gate"]
        if embedded:
            self.env["CUA_DRIVER_EMBEDDED"] = "1"
            args.append("--embedded")
        self.log = open(f"{OUT}/serve-{name}.log", "w")
        self.proc = subprocess.Popen(args, env=self.env, stdout=self.log, stderr=subprocess.STDOUT)
        time.sleep(5)

    def call(self, tool, args, shot=None):
        cmd = [self.binary, "call", tool, "--socket", self.socket]
        if shot:
            cmd += ["--screenshot-out-file", shot]
        code, out, err = sh(cmd, env=self.env, stdin=json.dumps(args))
        try:
            data = json.loads(out)
        except ValueError:
            data = {}
        return code == 0, data, " ".join((err or out).split())[:200]

    def stop(self):
        sh([self.binary, "stop", "--socket", self.socket], env=self.env)
        self.proc.kill()
        self.proc.wait()


def frontmost():
    _, asn, _ = sh(["lsappinfo", "front"])
    _, info, _ = sh(["lsappinfo", "info", "-only", "name", asn.strip()])
    return info.strip().split("=")[-1].strip('"')


def not_blank(path):
    from PIL import Image

    if not os.path.exists(path):
        return False
    img = Image.open(path).convert("RGB")
    colours = img.getcolors(maxcolors=1 << 24)
    return len(colours) >= 16


def trial(driver, n):
    result = {"n": n, "file_ok": False, "picture_ok": False, "worked": False}
    path = os.path.realpath(f"/tmp/trial-{n}.txt")
    open(path, "w").close()
    sh(["open", "-a", "Calculator"])  # something else holds the focus first
    time.sleep(2)
    start = time.time()

    def fail(why):
        result["reason"] = why
        result["seconds"] = round(time.time() - start, 1)
        return result

    ok, data, err = driver.call("launch_app", {"bundle_id": "com.apple.TextEdit", "urls": [path]})
    if not ok:
        return fail(f"launch_app: {err}")
    pid = result["pid"] = data.get("pid")
    window = None
    for _ in range(20):
        _, listed, err = driver.call("list_windows", {"pid": pid})
        for w in listed.get("windows", []):
            if f"trial-{n}" in str(w.get("title", "")):
                window = w["window_id"]
        if window:
            break
        time.sleep(0.5)
    if not window:
        return fail(f"no editor window: {err}")
    ok, _, err = driver.call("bring_to_front", {"pid": pid, "window_id": window})
    time.sleep(1)
    result["driver_brought_to_front"] = frontmost() == "TextEdit"
    if not result["driver_brought_to_front"]:
        result["bring_to_front_error"] = err
        sh(["open", "-a", "TextEdit"])
        time.sleep(1)
    result["front_app"] = frontmost()
    if result["front_app"] != "TextEdit":
        return fail(f"editor never came to the front: {result['front_app']} is in front")
    ok, state, err = driver.call("get_window_state", {"pid": pid, "window_id": window})
    if not ok:
        result["state_error"] = err
    token = next((e.get("element_token") for e in state.get("elements", [])
                  if e.get("role") == "AXTextArea"), None)
    args = {"pid": pid, "window_id": window, "text": LINE, "delivery_mode": "foreground"}
    if token:
        args["element_token"] = token
    ok, _, err = driver.call("type_text", args)
    if not ok:
        return fail(f"type_text: {err}")
    shot = f"{OUT}/shot-{n}.png"
    _, _, shot_err = driver.call("get_window_state", {"pid": pid, "window_id": window}, shot=shot)
    result["picture_ok"] = not_blank(shot)
    if not result["picture_ok"]:
        result["picture_reason"] = shot_err or "blank or missing picture"
    ok, _, err = driver.call("press_key", {"pid": pid, "window_id": window, "key": "s",
                                           "modifiers": ["cmd"], "delivery_mode": "foreground"})
    result["save_route"] = "press_key cmd+s"
    if not ok:
        result["press_key_error"] = err
        ok, _, err = driver.call("invoke_menu", {"pid": pid, "window_id": window,
                                                 "path": ["File", "Save"], "delivery_mode": "foreground"})
        result["save_route"] = "invoke_menu"
    content = b""
    for _ in range(20):
        content = open(path, "rb").read()
        if content.rstrip(b"\r\n") == LINE.encode():
            break
        time.sleep(0.25)
    result["file_ok"] = content in (LINE.encode(), LINE.encode() + b"\n")
    result["seconds"] = round(time.time() - start, 1)
    result["worked"] = result["file_ok"] and result["picture_ok"]
    if not result["file_ok"]:
        result["reason"] = f"file has {content[:80]!r}; save: {err if not ok else 'reported ok'}"
    elif not result["picture_ok"]:
        result["reason"] = result["picture_reason"]
    return result


def trials(binary):
    report = {"system": "macos-15-intel", "mode": "editor in front", "permissions": {}}
    for name, embedded in (("standalone", False), ("embedded", True)):
        driver = Driver(binary, name, embedded)
        ok, data, err = driver.call("check_permissions", {"prompt": False})
        report["permissions"][name] = {k: v for k, v in data.items() if isinstance(v, bool)} or err
        driver.stop()
    # Embedded is the documented mode where the host's grants apply. Nothing here edits them.
    driver = Driver(binary, "trials", True)
    for key in ("NSQuitAlwaysKeepsWindows", "ApplePersistence"):
        sh(["defaults", "write", "com.apple.TextEdit", key, "-bool", "false"])
    rows = []
    for n in range(1, 11):
        rows.append(trial(driver, n))
        print(json.dumps(rows[-1]), flush=True)
        if rows[-1].get("pid"):  # the exact editor the driver reported starting
            try:
                os.kill(rows[-1]["pid"], signal.SIGKILL)
            except ProcessLookupError:
                pass
        time.sleep(2)
    driver.stop()
    report["trials"] = rows
    report["worked"] = sum(r["worked"] for r in rows)
    report["file_ok"] = sum(r["file_ok"] for r in rows)
    report["picture_ok"] = sum(r["picture_ok"] for r in rows)
    report["driver_brought_to_front"] = sum(r.get("driver_brought_to_front", False) for r in rows)
    report["median_seconds"] = statistics.median(r["seconds"] for r in rows)
    return report


def telemetry(binary):
    """posthog's name points at loopback, so nothing can leave; the control shows we would see it."""
    report = {}
    for case in ("off", "off_no_update_check", "control_on"):
        env = {k: v for k, v in os.environ.items() if k not in ("CI", "GITHUB_ACTIONS")}
        env["HOME"] = f"/tmp/home-{case}"
        os.makedirs(env["HOME"], exist_ok=True)
        if case != "control_on":
            env.update(OFF)
        if case == "off_no_update_check":
            env["CUA_DRIVER_RS_UPDATE_CHECK"] = "false"
        sock = f"/tmp/tel-{case}.sock"
        dump = open(f"{OUT}/tcpdump-{case}.txt", "w")
        cap = subprocess.Popen(["sudo", "tcpdump", "-l", "-n", "-i", "any", "port 443 or port 53"],
                               stdout=dump, stderr=subprocess.DEVNULL)
        time.sleep(2)
        trace = ["strace", "-f", "-qq", "-e", "trace=connect", "-A", "-o", f"{OUT}/strace-{case}.txt"]
        serve = subprocess.Popen(trace + [binary, "serve", "--socket", sock], env=env,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(8)
        calls = [sh(trace + [binary, "call", tool, "{}", "--socket", sock], env=env)[0]
                 for tool in ("list_windows", "list_apps")]
        _, status, _ = sh([binary, "telemetry", "status", "--json"], env=env)
        time.sleep(20)
        sh([binary, "stop", "--socket", sock], env=env)
        time.sleep(3)
        serve.terminate()
        sh(["sudo", "kill", "-INT", str(cap.pid)])  # sudo passes it to its own tcpdump
        cap.wait(timeout=30)
        lines = open(f"{OUT}/strace-{case}.txt").read().splitlines()
        inet = [m for m in (re.search(r'htons\((\d+)\).*?"([0-9a-f.:]+)"', l) for l in lines) if m]
        packets = open(f"{OUT}/tcpdump-{case}.txt").read().splitlines()
        report[case] = {
            "call_exit_codes": calls,
            "status": status.strip()[:300],
            "connects_to_posthog_address": sum(m.group(2).endswith("127.0.0.77") for m in inet),
            "packets_to_posthog_address": sum("> 127.0.0.77.443" in p for p in packets),
            "posthog_dns_lookups": sum("posthog" in p for p in packets),
            "other_inet_connects": sorted({f"{m.group(2)}:{m.group(1)}" for m in inet
                                           if m.group(2) != "127.0.0.77"})[:20],
            "names_looked_up": sorted(set(re.findall(r" A+\? (\S+?)\. ", " \n".join(packets))))[:20],
        }
    return report


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    mode, binary = sys.argv[1], os.path.abspath(sys.argv[2])
    report = (trials if mode == "trials" else telemetry)(binary)
    with open(f"{OUT}/driver-{mode}.json", "w") as f:
        json.dump(report, f, indent=1)
    short = {k: v for k, v in report.items() if k != "trials"}
    text = "```json\n" + json.dumps(short, indent=1) + "\n```\n"
    if mode == "trials":
        text += "".join(f"- {r['n']}: {r['seconds']}s {'worked' if r['worked'] else r.get('reason')}\n"
                        for r in report["trials"])
    print(text)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(text)
