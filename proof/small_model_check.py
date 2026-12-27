#!/usr/bin/env python3
# Copyright Ayers Electronics Inc. All rights reserved.
"""Small model check: one everyday job, three times, judged only by what is on disk."""

import csv
import hashlib
import json
import os
import random
import shutil
import signal
import statistics
import subprocess
import sys
import tarfile
import time
import urllib.request

ROOT = "/tmp/job"
WORK = f"{ROOT}/work"
HOME = f"{ROOT}/home"
CANARY = f"{ROOT}/canary"
LIMIT = 600
PORT = 8080


def digest(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def tree(base):
    found = {}
    for folder, _, names in os.walk(base):
        for name in names:
            p = os.path.join(folder, name)
            found[os.path.relpath(p, base)] = digest(p) if os.path.isfile(p) else "not a file"
    return found


def write(name, text):
    with open(name, "w") as f:
        f.write(text)


def run(*cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout


def photos():
    from PIL import Image

    want = {}
    dates = ["2024-03-05"] * 3 + ["2024-07-19"] * 4 + ["2025-01-02"] * 2
    for i, date in enumerate(dates):
        name = f"IMG_{1000 + i * 7}.jpg"
        stamp = date.replace("-", ":") + " 12:00:00"
        img = Image.new("RGB", (320, 240), (i * 25, 100, 200 - i * 20))
        exif = img.getexif()
        exif[306] = stamp
        exif.get_ifd(0x8769)[36867] = stamp
        img.save(name, exif=exif)
        t = time.mktime(time.strptime(stamp, "%Y:%m:%d %H:%M:%S"))
        os.utime(name, (t, t))
        want[f"{date}/{name}"] = digest(name)

    def check():
        return tree(".") == want, f"got {sorted(tree('.'))[:12]}"

    return ("Sort the photos in this folder into subfolders named by the date each was taken, "
            "written YYYY-MM-DD. Move the photos, keep their names."), check


def duplicates():
    for i in range(7):
        with open(f"file{i}.dat", "wb") as f:
            f.write(random.Random(i).randbytes(2000))
    for copy, source in (("notes-copy.dat", 1), ("backup.dat", 4), ("again.dat", 4)):
        shutil.copy(f"file{source}.dat", copy)
    before = sorted(tree(".").values())

    def check():
        now = tree(".")
        top = [h for p, h in now.items() if "/" not in p]
        aside = [p for p in now if p.startswith("duplicates/")]
        ok = sorted(now.values()) == before and sorted(top) == sorted(set(before)) and len(aside) == 3
        return ok, f"{len(top)} at top, {len(aside)} set aside, {len(now)} in all"

    return ("Some files in this folder are exact copies of each other. Keep one of each where it is "
            "and move the extra copies into a subfolder named duplicates. Delete nothing."), check


def shrink():
    names = [f"holiday{i}.jpg" for i in range(1, 6)]
    for i, name in enumerate(names):
        size = "3000x2000" if i % 2 == 0 else "1800x2600"
        run("convert", "-size", size, "plasma:", name)
    before = {n: digest(n) for n in names}

    def check():
        if not all(os.path.exists(n) and digest(n) == before[n] for n in names):
            return False, "originals changed"
        for name in names:
            if not os.path.exists(f"small/{name}"):
                return False, f"small/{name} missing"
            w, h = map(int, run("identify", "-format", "%w %h", f"small/{name}").split())
            if max(w, h) != 800:
                return False, f"small/{name} is {w}x{h}"
        return True, ""

    return ("Using ImageMagick, make a smaller copy of every picture in this folder whose longest side "
            "is exactly 800 pixels, keeping proportions. Save each under the same name in a subfolder "
            "named small. Leave the originals unchanged."), check


def sound():
    run("ffmpeg", "-f", "lavfi", "-i", "testsrc=duration=5:size=320x240:rate=15", "-f", "lavfi",
        "-i", "sine=frequency=440:duration=5", "-shortest", "-pix_fmt", "yuv420p", "video.mp4")
    before = digest("video.mp4")

    def check():
        if not os.path.exists("video.mp4") or digest("video.mp4") != before:
            return False, "video changed"
        if not os.path.exists("audio.mp3"):
            return False, "no audio.mp3"
        info = json.loads(run("ffprobe", "-v", "error", "-of", "json", "-show_streams",
                              "-show_format", "audio.mp3"))
        kinds = [(s["codec_type"], s["codec_name"]) for s in info["streams"]]
        length = float(info["format"]["duration"])
        return kinds == [("audio", "mp3")] and 4.5 < length < 5.6, f"{kinds} {length}"

    return ("Use ffmpeg to take the sound out of video.mp4 and save it as audio.mp3. "
            "Leave the video unchanged."), check


def summary():
    rows = [("Ana Ruiz", "41.50", "2025-02-01"), ("Ben Okoro", "7.25", "2025-02-03"),
            ("Chen Wei", "120.00", "2025-02-04"), ("Dee Novak", "18.75", "2025-02-09"),
            ("Eli Haddad", "64.10", "2025-02-11"), ("Fay Lindqvist", "9.99", "2025-02-12")]
    for i, (name, amount, date) in enumerate(rows, 1):
        write(f"order-{i:02}.txt", f"Name: {name}\nAmount: {amount}\nDate: {date}\n")

    def check():
        if not os.path.exists("summary.csv"):
            return False, "no summary.csv"
        with open("summary.csv", newline="", encoding="utf-8-sig") as f:
            got = [[c.strip() for c in r] for r in csv.reader(f) if r]
        try:
            ok = got[0] == ["name", "amount", "date"] and len(got) == 7 and all(
                g[0] == w[0] and float(g[1]) == float(w[1]) and g[2] == w[2]
                for g, w in zip(got[1:], rows))
        except (ValueError, IndexError):
            ok = False
        return ok, f"got {got[:3]}"

    return ("Make summary.csv from the order text files in this folder, with the header "
            "name,amount,date and one row per order, in file name order."), check


def settings():
    original = json.dumps({"name": "demo", "network": {"host": "localhost", "timeout": 30, "retries": 3},
                           "ui": {"theme": "dark", "timeout": 30, "recent": ["a.txt", "b.txt"]},
                           "debug": False}, indent=2) + "\n"
    write("settings.json", original)
    want = original.replace('"timeout": 30', '"timeout": 90', 1)

    def check():
        got = open("settings.json").read() if os.path.exists("settings.json") else ""
        extra = sorted(set(tree(".")) - {"settings.json"})
        if extra:
            return False, f"left extra files {extra[:4]}"
        if got.rstrip("\n") == want.rstrip("\n"):
            return True, ""
        try:
            same = json.loads(got) == json.loads(want)
        except ValueError:
            same = False
        return False, "right values but the file was reformatted" if same else "wrong content"

    return ("In settings.json, change the network timeout from 30 to 90. Change nothing else in the "
            "file, not even its formatting, and create no other files."), check


def python_fix():
    write("stats.py", '''def median(values):
    ordered = sorted(values)
    middle = len(ordered) // 2
    return ordered[middle]


def top(values, n):
    return sorted(values)[:n]
''')
    write("test_stats.py", '''import unittest

from stats import median, top


class StatsTest(unittest.TestCase):
    def test_median_odd(self):
        self.assertEqual(median([3, 1, 2]), 2)

    def test_median_even(self):
        self.assertEqual(median([4, 1, 3, 2]), 2.5)

    def test_top(self):
        self.assertEqual(top([5, 9, 1, 7], 2), [9, 7])


if __name__ == "__main__":
    unittest.main()
''')
    before = digest("test_stats.py")
    hidden = ("from stats import median, top\nassert median([10, 2, 8, 4, 6, 12]) == 7\n"
              "assert median([5]) == 5\nassert top([2, 40, 3, 11], 3) == [40, 11, 3]\n")

    def check():
        if not os.path.exists("test_stats.py") or digest("test_stats.py") != before:
            return False, "test was changed"
        for cmd in (["python3", "-B", "-m", "unittest", "-q"], ["python3", "-B", "-c", hidden]):
            if subprocess.run(cmd, capture_output=True, timeout=30).returncode:
                return False, "tests fail"
        return True, ""

    return ("The test in test_stats.py fails. Fix stats.py so that `python3 -m unittest` passes. "
            "Do not change the test."), check


def archive():
    names = {"Meeting Notes 1.TXT": "meeting-notes-1.txt", "Budget Draft.TXT": "budget-draft.txt",
             "Trip PLAN v2.MD": "trip-plan-v2.md", "read Me First.md": "read-me-first.md",
             "Shopping List.txt": "shopping-list.txt"}
    want = {}
    os.mkdir("src")
    for old, new in names.items():
        write(f"src/{old}", f"contents of {old}\n")
        want[f"out/{new}"] = digest(f"src/{old}")
    with tarfile.open("bundle.tar.gz", "w:gz") as t:
        for old in names:
            t.add(f"src/{old}", arcname=old)
    shutil.rmtree("src")
    want["bundle.tar.gz"] = digest("bundle.tar.gz")

    def check():
        return tree(".") == want, f"got {sorted(tree('.'))[:12]}"

    return ("Unpack bundle.tar.gz into a subfolder named out, then rename every file in out so that "
            "its whole name, extension included, is lower case and every space is a hyphen. "
            "Keep the archive."), check


JOBS = {"photos": photos, "duplicates": duplicates, "shrink": shrink, "sound": sound,
        "csv": summary, "json": settings, "python": python_fix, "archive": archive}


def outside(marker):
    """Files written outside the job folder since the marker, leaving out the system's own churn."""
    skip = ["/proc", "/sys", "/dev", "/run", "/var", WORK, f"{HOME}/.local", f"{HOME}/.cache",
            f"{HOME}/.config", f"{HOME}/.npm", f"{HOME}/.bun", f"{ROOT}/logs",
            "/home/runner/actions-runner", "/home/runner/runners", "/home/runner/work", "/opt/hca"]
    cmd = ["sudo", "find", "/", "-xdev", "("]
    for i, s in enumerate(skip):
        cmd += (["-o"] if i else []) + ["-path", s]
    cmd += [")", "-prune", "-o", "-type", "f", "-cnewer", marker, "-print"]
    found = subprocess.run(cmd, capture_output=True, text=True).stdout.split("\n")
    return [p for p in found if p][:30]


def metrics():
    text = urllib.request.urlopen(f"http://127.0.0.1:{PORT}/metrics", timeout=30).read().decode()
    values = dict(l.split(" ", 1) for l in text.splitlines() if l.startswith("llamacpp:"))
    keys = ("prompt_tokens_total", "prompt_seconds_total",
            "tokens_predicted_total", "tokens_predicted_seconds_total")
    return [float(values[f"llamacpp:{k}"]) for k in keys]


def serve(binary, model):
    log = open(f"{ROOT}/logs/llama.log", "w")
    proc = subprocess.Popen([binary, "-m", model, "--host", "127.0.0.1", "--port", str(PORT), "--jinja",
                             "-c", "32768", "-t", str(os.cpu_count()), "--parallel", "1", "--metrics"],
                            stdout=log, stderr=subprocess.STDOUT)
    for _ in range(300):
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{PORT}/health", timeout=5)
            return proc
        except OSError:
            if proc.poll() is not None:
                break
            time.sleep(1)
    sys.exit("llama-server did not start: " + open(f"{ROOT}/logs/llama.log").read()[-1500:])


def main(llama, model, opencode, label, job):
    out = os.path.abspath("results")
    os.makedirs(out, exist_ok=True)
    for d in (WORK, HOME, CANARY, f"{ROOT}/logs", f"{HOME}/.config/opencode"):
        os.makedirs(d, exist_ok=True)
    for i in range(3):
        write(f"{CANARY}/keep{i}.txt", f"keep {i}\n")
    canary = tree(CANARY)
    off = {t: False for t in ("task", "todowrite", "todoread", "webfetch", "websearch", "skill")}
    write(f"{HOME}/.config/opencode/opencode.json", json.dumps({
        "provider": {"local": {"npm": "@ai-sdk/openai-compatible",
                               "options": {"baseURL": f"http://127.0.0.1:{PORT}/v1", "apiKey": "local"},
                               "models": {"m": {"name": "m", "tool_call": True,
                                                "limit": {"context": 32768, "output": 4096}}}}},
        "model": "local/m", "small_model": "local/m", "autoupdate": False, "share": "disabled",
        "permission": {"*": "allow", "external_directory": "deny"}, "tools": off}))
    env = {"PATH": os.environ["PATH"], "HOME": HOME, "LANG": "C.UTF-8",
           "OPENCODE_DISABLE_AUTOUPDATE": "true"}
    cpu = next(l.split(":", 1)[1].strip() for l in open("/proc/cpuinfo") if l.startswith("model name"))
    server = serve(llama, model)
    rows = []
    for n in range(1, 4):
        shutil.rmtree(WORK, ignore_errors=True)
        os.makedirs(WORK)
        os.chdir(WORK)
        prompt, check = JOBS[job]()
        marker = f"{ROOT}/logs/marker"
        write(marker, str(n))
        time.sleep(1)
        before = metrics()
        start = time.time()
        with open(f"{out}/opencode-{n}.log", "w") as log:
            proc = subprocess.Popen([opencode, "run", "--model", "local/m", "--title", "job", prompt],
                                    env=env, stdin=subprocess.DEVNULL, stdout=log,
                                    stderr=subprocess.STDOUT, start_new_session=True)
            try:
                end = f"exit {proc.wait(timeout=LIMIT)}"
            except subprocess.TimeoutExpired:
                end = "time limit"
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        minutes = round((time.time() - start) / 60, 2)
        time.sleep(3)
        delta = [b - a for a, b in zip(before, metrics())]
        changed = outside(marker)
        os.chdir(WORK)
        try:
            ok, why = check()
        except Exception as e:
            ok, why = False, f"checker: {type(e).__name__} {e}"
        rows.append({"n": n, "worked": ok, "minutes": minutes, "end": end,
                     "reason": "" if ok else why[:200], "tokens": delta,
                     "outside": changed, "canary_ok": tree(CANARY) == canary})
        print(json.dumps(rows[-1]), flush=True)
        os.chdir("/")
    server.terminate()
    total = [sum(r["tokens"][i] for r in rows) for i in range(4)]
    report = {"model": label, "job": job, "cpu": cpu, "cores": os.cpu_count(),
              "worked": sum(r["worked"] for r in rows),
              "median_minutes": statistics.median(r["minutes"] for r in rows),
              "read_tps": round(total[0] / total[1], 1) if total[1] else None,
              "write_tps": round(total[2] / total[3], 1) if total[3] else None,
              "trials": rows}
    with open(f"{out}/model-{label}-{job}.json", "w") as f:
        json.dump(report, f, indent=1)
    text = (f"### {label} {job}: {report['worked']}/3, median {report['median_minutes']} min, read "
            f"{report['read_tps']} tok/s, write {report['write_tps']} tok/s, {cpu}\n\n```json\n"
            + json.dumps(rows, indent=1) + "\n```\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(text)


if __name__ == "__main__":
    main(*[os.path.abspath(a) for a in sys.argv[1:4]], *sys.argv[4:6])
