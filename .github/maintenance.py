"""Run only from trusted main. Never load code or artifacts from a PR."""
import json
import os
import re
import subprocess
import time


def bot(user):
    return bool(user and user.get("id") == 49699333 and
                user.get("login") == "dependabot[bot]" and user.get("type") == "Bot")


def eligible(pr, commit, files):
    head, base = pr["head"], pr["base"]
    if not (bot(pr["user"]) and pr["state"] == "open" and not pr["draft"]
            and head["repo"]["id"] == base["repo"]["id"] and base["ref"] == "main"
            and pr["commits"] == 1 and pr["changed_files"] == len(files) and files
            and all(f["status"] == "modified" for f in files)
            and commit["sha"] == head["sha"] and bot(commit["author"])
            and (commit.get("committer") or {}).get("login") == "web-flow"
            and commit["commit"]["verification"]["verified"]):
        return False

    # Use the signed commit, not a mutable PR title, body or label.
    msg = commit["commit"]["message"]
    bump = re.match(r"Bump (\S+) from (\d+\.\d+\.\d+) to (\d+\.\d+\.\d+)\n", msg)
    if not bump or msg.count("- dependency-name:") != 1:
        return False
    name, old, new = bump.groups()
    a, b = (tuple(map(int, v.split("."))) for v in (old, new))
    level = "minor" if b[1] > a[1] else "patch"
    if not (a < b and a[0] == b[0] and "\n- dependency-name: " + name + "\n" in msg
            and "\n  dependency-version: " + new + "\n" in msg
            and "\n  update-type: version-update:semver-" + level + "\n" in msg):
        return False

    if head["ref"].startswith("dependabot/npm_and_yarn/"):
        return {f["filename"] for f in files} <= {"package.json", "package-lock.json"}

    if not (head["ref"].startswith("dependabot/github_actions/") and
            name in ("actions/checkout", "actions/setup-node") and
            len(files) == 1 and files[0]["filename"] == ".github/workflows/ci.yml"):
        return False
    f = files[0]
    for sign, version in [("-", old), ("+", new)]:
        lines = [s[1:] for s in f.get("patch", "").splitlines() if s.startswith(sign)]
        pattern = r"      - uses: " + re.escape(name) + r"@[0-9a-f]{40} # v" + re.escape(version)
        if not (len(lines) == f["additions"] == f["deletions"] > 0
                and all(re.fullmatch(pattern, s) for s in lines)):
            return False
    return True


def retry(run, job, notes):
    return (run["conclusion"] == "failure" and run["run_attempt"] in (1, 2)
            and job["conclusion"] in ("failure", "cancelled")
            and not job["steps"] and not job["runner_name"]
            and any(s.startswith(("The job was not acquired by Runner of type hosted",
                                  "Due to capacity constraints, jobs targeting")) for s in notes))


REPO = os.environ.get("GITHUB_REPOSITORY", "")
CI = ".github/workflows/ci.yml"


def api(path, method="GET", **data):
    args = ["gh", "api", "repos/" + REPO + "/" + path, "-X", method]
    if data:
        args += ["--input", "-"]
    result = subprocess.run(args, input=json.dumps(data), text=True,
                            stdout=subprocess.PIPE, check=True)
    return json.loads(result.stdout) if result.stdout.strip() else None


def recover(run, preview):
    if run["conclusion"] != "failure" or run["run_attempt"] >= 3:
        return
    path = f'actions/runs/{run["id"]}'
    jobs = api(path + f'/attempts/{run["run_attempt"]}/jobs')["jobs"]
    failed = [j for j in jobs if j["conclusion"] != "success"]
    for job in failed:
        notes = api(f'check-runs/{job["id"]}/annotations')
        if not retry(run, job, [n["message"] for n in notes]):
            print("Not a runner acquisition failure; manual review.")
            return
    if failed:
        print("Capacity retry eligible:", run["id"], run["run_attempt"])
        if not preview and api(path)["run_attempt"] == run["run_attempt"]:
            api(path + "/rerun-failed-jobs", "POST")
        return True


def green(sha):
    runs = api(f"actions/workflows/ci.yml/runs?head_sha={sha}&per_page=100")
    if runs["total_count"] > 100:
        return False
    # Require both push and PR checks; never rely on a similarly named check.
    for event in ("push", "pull_request"):
        current = next((r for r in runs["workflow_runs"] if r["event"] == event), None)
        if not current or current["conclusion"] != "success":
            return False
        jobs = api(f'actions/runs/{current["id"]}/jobs')["jobs"]
        if not {"hygiene", "regression"} <= {j["name"] for j in jobs} or any(
                j["conclusion"] != "success" for j in jobs):
            return False
    return True


def allowed(pr):
    path = f'pulls/{pr["number"]}'
    if pr["commits"] != 1 or not pr["head"]["repo"]:
        return False
    if pr["head"]["ref"].startswith("dependabot/npm_and_yarn/") and not REPO.endswith("/reelada-web"):
        return False
    commits = api(path + "/commits")
    return len(commits) == 1 and eligible(pr, commits[0], api(path + "/files"))


def merge_ready(preview):
    pulls = api("pulls?state=open&base=main&per_page=100")
    def priority(p):
        security = any(l["name"].lower() == "security" for l in p["labels"])
        return (not security, p["number"])

    for item in sorted(pulls, key=priority):
        if not bot(item["user"]) or not item["head"]["repo"]:
            continue
        path = f'pulls/{item["number"]}'
        pr = api(path)
        sha = pr["head"]["sha"]
        if not allowed(pr) or not green(sha):
            print("Manual or waiting for checks:", item["number"])
            continue
        for _ in range(4):
            if pr["mergeable_state"] != "unknown":
                break
            time.sleep(2)
            pr = api(path)
        if (pr["mergeable_state"] != "clean" or pr["head"]["sha"] != sha
                or pr["auto_merge"] or pr["draft"] or pr["state"] != "open"):
            continue
        print("Eligible:", item["number"], sha)
        if preview:
            continue
        # Protected main enforces strict checks, even on a concurrent base update.
        result = api(path + "/merge", "PUT", sha=sha, merge_method="squash")
        if not result["merged"]:
            raise RuntimeError("Merge refused")
        print("Merged:", result["sha"])
        # GITHUB_TOKEN pushes may not emit another Actions run.
        api("actions/workflows/ci.yml/dispatches", "POST", ref="main")
        if api("commits/main")["sha"] != result["sha"]:
            raise RuntimeError("main moved; verify the dispatched run manually")
        break


def main():
    with open(os.environ["GITHUB_EVENT_PATH"]) as f:
        event = json.load(f)
    if os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        # Read-only replay of the original capacity incident and major upgrade.
        if REPO.endswith("/reelada-desktop"):
            assert recover(api("actions/runs/51010567021/attempts/1"), True)
        sample = api("pulls/1")
        sample["state"] = "open"
        assert not allowed(sample)
        print("Historical checks OK; dry run only.")
        merge_ready(True)
        return

    run = event["workflow_run"]
    if (run["path"] != CI or run["head_repository"]["full_name"] != REPO or
            run["event"] not in ("pull_request", "push", "workflow_dispatch")):
        return
    if run["conclusion"] == "failure":
        recover(run, False)
    elif run["conclusion"] == "success":
        merge_ready(False)


if __name__ == "__main__":
    main()
