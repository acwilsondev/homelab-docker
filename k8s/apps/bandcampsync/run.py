"""Run BandcampSync once and report the result to an Uptime Kuma push monitor.

Argo CD puts this file in a ConfigMap (see application.yaml). It does three
things BandcampSync does not:

- refuses to run until the skip list exists, so it cannot download the whole
  collection by accident;
- fails when single items failed, or when it was stopped, though BandcampSync
  exits 0 for both;
- reports to Uptime Kuma, so an expired cookie is noticed.

With DRY_RUN=1 it works on a copy of the skip list and reports nothing.
"""

import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request

# Lines that mean something was not saved, though the exit code is 0.
FAILURES = re.compile(
    r"Sync completed with \d+ error\(s\):|to the ignores\.txt file:"
)
# What BandcampSync itself reads as true. They must agree: a dry run here that
# is a real run there would download with an empty skip list.
TRUE = {"1", "true", "yes", "on"}


def log(message):
    print(f"bandcampsync: {message}", flush=True)


def has_ids(path):
    """Whether the skip list names at least one item."""
    try:
        with open(path, encoding="utf-8") as ignores:
            return any(line.partition("#")[0].strip() for line in ignores)
    except FileNotFoundError:
        return False


def sync(command, env):
    """Run the command. Returns why it failed, or None."""
    child = None
    stopped = False

    def stop(signum, frame):
        nonlocal stopped
        stopped = True
        if child:
            child.terminate()

    previous = signal.signal(signal.SIGTERM, stop)
    try:
        failure = None
        child = subprocess.Popen(
            command,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            encoding="utf-8",
            errors="replace",
        )
        if stopped:
            child.terminate()
        with child.stdout:
            for line in child.stdout:
                print(line, end="", flush=True)
                if FAILURES.search(line):
                    failure = "some items were not saved, see the job log"
        code = child.wait()
    finally:
        signal.signal(signal.SIGTERM, previous)
    if stopped:
        return "stopped before it finished"
    if code:
        return f"bandcampsync exited with {code}"
    return failure


def report(env, failure, opener):
    url = env.get("KUMA_URL", "").strip().rstrip("/")
    token = env.get("KUMA_TOKEN", "").strip()
    if not url or not token:
        log("warning: KUMA_URL or KUMA_TOKEN is not set, not reporting")
        return
    query = urllib.parse.urlencode(
        {"status": "down" if failure else "up", "msg": failure or "OK"}
    )
    try:
        opener(f"{url}/api/push/{token}?{query}", timeout=20).close()
    except Exception as error:
        # Only the type: the message can hold the URL, and with it the token.
        log(f"warning: could not report to Uptime Kuma ({type(error).__name__})")


def main(env, command, opener=urllib.request.urlopen):
    os.umask(0o002)
    dry_run = env.get("DRY_RUN", "").strip().lower() in TRUE
    ignores = env.get("IGNORES_FILE", "")
    child_env = {key: value for key, value in env.items() if key != "KUMA_TOKEN"}
    child_env["PYTHONUNBUFFERED"] = "1"

    try:
        if dry_run:
            # BandcampSync creates a missing skip list, even in a dry run.
            with tempfile.TemporaryDirectory() as scratch:
                copy = os.path.join(scratch, "ignores.txt")
                if ignores and os.path.exists(ignores):
                    shutil.copyfile(ignores, copy)
                child_env["IGNORES_FILE"] = copy
                failure = sync(command, child_env)
        elif not ignores or not has_ids(ignores):
            failure = f"refusing to run: no item ids in the skip list {ignores}"
        else:
            failure = sync(command, child_env)
    except Exception as error:
        failure = f"{type(error).__name__}: {error}"

    if failure:
        log(f"FAILED: {failure}")
    if not dry_run:
        report(env, failure, opener)
    return 1 if failure else 0


if __name__ == "__main__":
    sys.exit(main(os.environ, ["bandcampsync-service"]))
