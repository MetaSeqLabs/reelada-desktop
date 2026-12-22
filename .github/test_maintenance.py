import unittest
from maintenance import eligible, retry

bot = dict(id=49699333, login="dependabot[bot]", type="Bot")
pr = dict(user=bot, draft=False, state="open", commits=1, changed_files=1,
          head=dict(ref="dependabot/github_actions/actions/checkout-7.1.0",
                    repo=dict(id=1), sha="abc"), base=dict(ref="main", repo=dict(id=1)))
msg = """Bump actions/checkout from 7.0.1 to 7.1.0

---
updated-dependencies:
- dependency-name: actions/checkout
  dependency-version: 7.1.0
  dependency-type: direct:production
  update-type: version-update:semver-minor
...

Signed-off-by: dependabot[bot] <support@github.com>"""
commit = dict(sha="abc", author=bot, committer=dict(login="web-flow"),
              commit=dict(verification=dict(verified=True), message=msg))
patch = ("-      - uses: actions/checkout@" + "a"*40 + " # v7.0.1\n"
         "+      - uses: actions/checkout@" + "b"*40 + " # v7.1.0")
file = dict(filename=".github/workflows/ci.yml", status="modified", patch=patch,
            additions=1, deletions=1)
run = dict(run_attempt=1, conclusion="failure")
job = dict(conclusion="cancelled", steps=[], runner_name="")
notes = ["The job was not acquired by Runner of type hosted even after multiple attempts"]


class Policy(unittest.TestCase):
    def test_minor_only_from_verified_bot(self):
        self.assertTrue(eligible(pr, commit, [file]))
        for change in [dict(user={}), dict(draft=True), dict(commits=2),
                       dict(head={**pr["head"], "repo": {"id": 2}})]:
            self.assertFalse(eligible({**pr, **change}, commit, [file]))
        for change in [dict(sha="other"), dict(author={}),
                       dict(commit=dict(verification=dict(verified=False), message=msg))]:
            self.assertFalse(eligible(pr, {**commit, **change}, [file]))

    def test_major_or_extra_changes_are_manual(self):
        for change in [dict(filename="other"), dict(additions=2),
                       dict(patch=patch.replace("checkout@", "another@")),
                       dict(patch=patch + "\n+      - run: extra")]:
            self.assertFalse(eligible(pr, commit, [{**file, **change}]))
        for value in [msg.replace("minor", "major"), msg.replace("7.1.0", "8.0.0"), ""]:
            self.assertFalse(eligible(pr, {**commit, "commit": {**commit["commit"], "message": value}}, [file]))

    def test_npm_security_patch_still_needs_safe_scope(self):
        npm = {**pr, "head": {**pr["head"], "ref": "dependabot/npm_and_yarn/express-5.2.2"}}
        value = msg.replace("actions/checkout", "express").replace("7.0.1", "5.2.1").replace("7.1.0", "5.2.2").replace("minor", "patch")
        c = {**commit, "commit": {**commit["commit"], "message": value}}
        lock = {**file, "filename": "package-lock.json"}
        self.assertTrue(eligible(npm, c, [lock]))
        self.assertFalse(eligible(npm, c, [file]))
        self.assertFalse(eligible(npm, c, [lock, file]))

    def test_only_two_infrastructure_retries(self):
        for attempt, want in [(1, True), (2, True), (3, False)]:
            self.assertEqual(retry(dict(run, run_attempt=attempt), job, notes), want)
        self.assertFalse(retry(run, job, []))
        self.assertFalse(retry(run, dict(job, steps=[{}]), notes))
        self.assertFalse(retry(run, dict(job, runner_name="mac"), notes))
        self.assertFalse(retry(dict(run, conclusion="cancelled"), job, notes))
        self.assertFalse(retry(run, dict(job, conclusion="failure"), ["swift test failed"]))


class Integration(unittest.TestCase):
    def test_never_merge_failed_or_stale_checks(self):
        from unittest.mock import patch
        import maintenance as m
        for outcome, state, want in [("success", "clean", True),
                                     ("failure", "clean", False),
                                     ("success", "behind", False),
                                     ("success", "dirty", False)]:
            p = dict(pr, number=5, labels=[], mergeable_state=state, auto_merge=None)
            runs = [dict(id=1, event="pull_request", conclusion="success"),
                    dict(id=2, event="push", conclusion=outcome)]
            jobs = [dict(name=n, conclusion="success") for n in ("regression", "hygiene")]
            calls = []

            def github(path, method="GET", **body):
                if method != "GET":
                    calls.append((method, path, body))
                    return {"merged": True, "sha": "merged"}
                if path.endswith("/jobs"):
                    return dict(jobs=jobs)
                if path.startswith("actions/workflows/ci.yml/runs?"):
                    return dict(total_count=2, workflow_runs=runs)
                return {"pulls?state=open&base=main&per_page=100": [p], "pulls/5": p,
                        "pulls/5/commits": [commit], "pulls/5/files": [file],
                        "commits/main": {"sha": "merged"}}[path]

            with patch.object(m, "api", github):
                m.merge_ready(True)
                self.assertEqual(calls, [])
                m.merge_ready(False)
                self.assertEqual(calls, [
                    ("PUT", "pulls/5/merge", dict(sha="abc", merge_method="squash")),
                    ("POST", "actions/workflows/ci.yml/dispatches", dict(ref="main"))
                ] if want else [])

    def test_capacity_retry_does_not_mask_other_failure(self):
        from unittest.mock import patch
        import maintenance as m
        for other, count in [("success", 1), ("failure", 0)]:
            writes = []

            def github(path, method="GET"):
                if method == "POST":
                    writes.append(path)
                elif path.endswith("/jobs"):
                    return dict(jobs=[dict(job, id=2), dict(job, id=3, conclusion=other, steps=[{}])])
                elif path.endswith("/annotations"):
                    return [dict(message=notes[0])]
                else:
                    return run

            with patch.object(m, "api", github):
                m.recover(dict(run, id=42), False)
                self.assertEqual(writes, ["actions/runs/42/rerun-failed-jobs"] * count)
