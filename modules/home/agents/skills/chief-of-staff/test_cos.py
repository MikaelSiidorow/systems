import json
import subprocess
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING, Any

import pytest

import cos

if TYPE_CHECKING:
    from collections.abc import Callable
    from pathlib import Path

NOW = datetime(2026, 1, 2, 12, 0, tzinfo=UTC)


def at(hour: int) -> datetime:
    return NOW.replace(hour=hour)


def pr(**over: Any) -> cos.PullRequest:
    base = cos.PullRequest(
        number=1,
        title="t",
        url="u",
        author="ann",
        human=True,
        draft=False,
        additions=5,
        deletions=2,
        base="main",
        stacked=False,
        head="head",
        review_decision="REVIEW_REQUIRED",
        requested=(),
        teams=(),
        requested_of_me=False,
        reviewed=None,
        reviewed_at=None,
        reviews={},
        pushed_at=at(11),
        ready_at=at(7),
        asked_at=None,
        asked_me_at=None,
    )
    return replace(base, **over)


def detail(
    checks: str | None = "SUCCESS",
    mergeable: str = "MERGEABLE",
    merge_state: str = "CLEAN",
    unresolved: int = 0,
    gates: tuple[str, ...] = (),
) -> cos.Detail:
    failing = ("e2e",) if checks == "FAILURE" else ()
    return cos.Detail(mergeable, merge_state, unresolved, cos.Checks(checks, failing, gates))


class Fake:
    """Stands in for GitHub: each commit's diff, the PR's review threads, the teams I am in."""

    def __init__(
        self,
        diffs: dict[str, str] | None = None,
        teams: tuple[str, ...] = (),
        files: dict[str, dict[str, str]] | None = None,
        threads: tuple[cos.Thread, ...] | None = (),
    ) -> None:
        self.diffs = diffs or {}
        self.teams = teams
        self.file_digests = files or {}
        self.review_threads = threads

    def diff(self, pr: cos.PullRequest, sha: str) -> str | None:  # noqa: ARG002
        return self.diffs.get(sha)

    def files(self, pr: cos.PullRequest, sha: str) -> dict[str, str] | None:  # noqa: ARG002
        return self.file_digests.get(sha)

    def threads(self, pr: cos.PullRequest) -> list[cos.Thread] | None:  # noqa: ARG002
        return None if self.review_threads is None else list(self.review_threads)

    def in_team(self, team: str) -> bool:
        return team in self.teams


def context(old: dict[str, cos.Seen] | None = None, **fake: Any) -> cos.Context:
    return cos.Context(me="me", old=old or {}, live=Fake(**fake), now=NOW)


def review(p: cos.PullRequest, **fake: Any) -> tuple[cos.Seen, cos.ReviewRow] | None:
    return cos.review_item(p, context(**fake))


def found(p: cos.PullRequest, **fake: Any) -> tuple[cos.Seen, cos.ReviewRow]:
    item = review(p, **fake)
    assert item
    return item


def group(p: cos.PullRequest, d: cos.Detail, was: cos.Seen | None = None) -> tuple[str, list[str]]:
    seen, _ = cos.mine_item(p, d, was, NOW)
    return seen["group"], seen["reasons"]


def run_events(
    old: dict[str, cos.Seen], prs: list[cos.PullRequest], details: dict[int, cos.Detail]
) -> tuple[dict[str, cos.Seen], list[cos.Row]]:
    items, rows = cos.build(prs, details, (), context(old))
    return items, cos.events(old, items, rows)


def changed(name: str, patch: str = "", sha: str = "", src: str = "") -> dict[str, str]:
    entry = {"filename": name, "status": "renamed" if src else "modified", "previous_filename": src}
    return entry | ({"patch": patch} if patch else {}) | ({"sha": sha} if sha else {})


def test_diff_identity() -> None:
    moved = cos.diff_identity(
        [changed("a.py", "@@ -1,2 +1,3 @@ def f():\n a = 1\n-c = 3\n+c = 30")]
    )
    # The patch moved, and upstream changed a context line: still the same diff.
    rebased = cos.diff_identity(
        [changed("a.py", "@@ -9,2 +9,3 @@ def g():\n a = 2\n-c = 3\n+c = 30")]
    )
    assert moved == rebased
    assert moved != cos.diff_identity(
        [changed("a.py", "@@ -1,2 +1,3 @@ def f():\n a = 1\n-c = 3\n+c = 4")]
    )
    image = cos.diff_identity([changed("logo.png", sha="b1")])
    assert image
    assert image != cos.diff_identity([changed("logo.png", sha="b2")])
    assert cos.diff_identity([changed("logo.png")]) is None
    renamed = cos.diff_identity([changed("c", sha="b1", src="a")])
    assert renamed != cos.diff_identity([changed("c", sha="b1", src="b")])
    assert cos.diff_identity([changed(f"{n}.py", "+x") for n in range(cos.COMPARE_LIMIT)]) is None


def test_requested_and_updated() -> None:
    asked = pr(requested_of_me=True, asked_me_at=at(9), reviewed="old")
    seen, row = found(asked, diffs={"old": "d1", "head": "d2"})
    assert (row["why"], row["wait"]) == ("requested", "3h")

    def fp(p: cos.PullRequest, **diffs: str) -> str:
        return found(p, diffs={"old": "d1", **diffs})[0]["fp"]

    # News again: a new request, or a push that changes the diff; a merge from main is not.
    assert fp(replace(asked, asked_me_at=at(10)), head="d2") != seen["fp"]
    assert fp(replace(asked, head="new"), new="d3") != seen["fp"]
    assert fp(replace(asked, head="merged"), merged="d2") == seen["fp"]
    # Since my review: my own approval, or a head that moved without the diff, is no update.
    assert review(pr(reviewed="head")) is None
    assert review(pr(reviewed="old"), diffs={"old": "d1", "head": "d1"}) is None
    updated = found(pr(reviewed="old"), diffs={"old": "d1", "head": "d2"})
    assert updated[1]["why"] == "updated since your review"
    assert found(pr(reviewed="gone"), diffs={"head": "d2"})[0]["fp"] == "updated:gone:d2"


def test_suggestions_applied() -> None:
    # I approved at 9:00. The author answered my thread and a bot's, and changed
    # only the file they are on and its test: the PR waits on its author.
    approved = pr(reviewed="old", reviewed_at=at(9), reviews={"me": "APPROVED"})
    threads = (
        cos.Thread("src/a.ts", (("me", at(8)), ("ann", at(10)))),
        cos.Thread("src/a.ts", (("claude", at(7)), ("ann", at(10)))),
    )
    files = {
        "old": {"src/a.ts": "a1", "src/b.ts": "b1"},
        "head": {"src/a.ts": "a2", "src/a.test.ts": "t1", "src/b.ts": "b1"},
    }
    applied = {"diffs": {"old": "d1", "head": "d2"}, "files": files, "threads": threads}
    assert review(approved, **applied) is None

    def why(p: cos.PullRequest = approved, **over: Any) -> str:
        return found(p, **applied | over)[1]["why"]

    updated = "updated since your review"
    assert why(replace(approved, reviews={"me": "CHANGES_REQUESTED"})) == updated
    assert why(replace(approved, requested_of_me=True, asked_me_at=at(11))) == "requested"
    # A file no thread is on, news left unanswered, or threads unknown.
    assert why(files=files | {"head": files["head"] | {"src/b.ts": "b2"}}) == updated
    assert why(files=files | {"head": files["head"] | {"src/a.css": "c1"}}) == updated
    assert why(threads=(*threads, cos.Thread("src/a.ts", (("claude", at(11)),)))) == updated
    assert why(threads=None) == updated
    # The author's own thread answers nothing.
    assert why(threads=(cos.Thread("src/a.ts", (("ann", at(10)),)),)) == updated


def test_review_threads(monkeypatch: pytest.MonkeyPatch) -> None:
    def thread(comments: int) -> dict[str, Any]:
        first = {"author": None, "createdAt": "2026-01-02T10:00:00Z"}
        return {"path": "src/a.ts", "comments": {"totalCount": comments, "nodes": [first]}}

    def answer(*threads: dict[str, Any]) -> None:
        page = {"totalCount": len(threads), "nodes": list(threads)}
        found = {"repository": {"pullRequest": {"reviewThreads": page}}}
        monkeypatch.setattr(cos, "graphql", lambda *_, **__: found)

    live = cos.Live("acme/app", "me")
    answer(thread(1))
    assert live.threads(pr()) == [cos.Thread("src/a.ts", (("ghost", at(10)),))]
    answer(thread(101))  # comments past the first page: unknown
    assert live.threads(pr()) is None


def test_tested() -> None:
    tests = ["src/a.test.ts", "src/a.spec.ts", "pkg/a_test.go", "t/test_a.py", "a.server.test.ts"]
    assert [cos.tested(n) for n in tests] == [
        "src/a.ts",
        "src/a.ts",
        "pkg/a.go",
        "t/a.py",
        "a.server.ts",
    ]
    # Anything else is just itself, so a sibling never rides on its component's thread.
    for n in ["src/a.css", "src/a.server.ts", ".gitignore", "Makefile"]:
        assert cos.tested(n) == n


def test_awaiting_review() -> None:
    seen, row = found(pr())
    assert (row["why"], row["wait"], seen["fp"]) == ("awaiting review", "5h", "awaiting")
    assert review(pr(draft=True)) is None
    assert review(pr(human=False)) is None
    assert review(pr(review_decision="APPROVED")) is None
    assert review(pr(review_decision="CHANGES_REQUESTED")) is None
    # A repo that requires no review: any standing verdict settles it.
    assert review(pr(review_decision=None))
    assert review(pr(review_decision=None, reviews={"bob": "APPROVED"})) is None


def test_someone_else_is_asked() -> None:
    assert review(pr(requested=("bob",))) is None
    team = pr(requested=("reviewers",), teams=("reviewers",))
    assert review(team) is None
    # A team I am in counts as me, unless someone else is asked too.
    assert found(team, teams=("reviewers",))[1]["why"] == "awaiting review"
    both = pr(requested=("bob", "reviewers"), teams=("reviewers",))
    assert review(both, teams=("reviewers",)) is None


def test_team_membership(monkeypatch: pytest.MonkeyPatch) -> None:
    asked: list[str] = []
    answers = {"reviewers": "active\n", "ops": "pending\n"}

    def gh(*args: str) -> str:
        asked.append(args[1])
        team = args[1].split("/")[3]
        if team not in answers:
            raise cos.GhError("HTTP 403: Must have admin rights to Repository.")
        return answers[team]

    monkeypatch.setattr(cos, "gh", gh)
    live = cos.Live("acme/app", "me")
    teams = ("reviewers", "reviewers", "ops", "security")
    assert [live.in_team(t) for t in teams] == [True, True, False, False]
    assert asked == [
        "orgs/acme/teams/reviewers/memberships/me",
        "orgs/acme/teams/ops/memberships/me",
        "orgs/acme/teams/security/memberships/me",
    ]


def test_stack_layers(monkeypatch: pytest.MonkeyPatch) -> None:
    # A layer above the bottom PR is reviewed with its stack, unless I am asked.
    assert review(pr(stacked=True)) is None
    assert found(pr(stacked=True, requested_of_me=True))[1]["why"] == "requested"

    def node(number: int, base: str, head: str, *, fork: bool = False) -> dict[str, Any]:
        return {
            "number": number,
            "title": "t",
            "url": "u",
            "author": {"kind": "User", "login": "ann"},
            "isDraft": False,
            "createdAt": "2026-01-02T07:00:00Z",
            "additions": 1,
            "deletions": 0,
            "baseRef": None,
            "baseRefName": base,
            "baseRefOid": "b",
            "headRefName": head,
            "headRefOid": "h",
            "isCrossRepository": fork,
            "reviewDecision": None,
            "reviewRequests": {"nodes": []},
            "mine": {"nodes": []},
            "latestOpinionatedReviews": {"nodes": []},
            "commits": {"nodes": [{"commit": {"committedDate": "2026-01-02T11:00:00Z"}}]},
            "timelineItems": {"nodes": []},
        }

    nodes = [
        node(1, "main", "feature-a"),
        node(2, "feature-a", "feature-b"),  # on #1
        node(3, "release", "backport"),  # no PR has `release` as its head
        node(4, "main", "main", fork=True),  # a fork's `main` is not this repo's
    ]
    page = {"pullRequests": {"pageInfo": {"hasNextPage": False}, "nodes": nodes}}
    monkeypatch.setattr(cos, "graphql", lambda *_, **__: {"repository": page})
    stacked = {p.number: p.stacked for p in cos.fetch_prs("acme/app", "me")}
    assert stacked == {1: False, 2: True, 3: False, 4: False}


def test_check_verdict(monkeypatch: pytest.MonkeyPatch) -> None:
    def rows(*found: tuple[str, str, str, str]) -> None:
        keys = ("name", "bucket", "state", "workflow")
        out = json.dumps([dict(zip(keys, r, strict=True)) for r in found])
        done = subprocess.CompletedProcess([], 8, out, "")
        monkeypatch.setattr(cos.subprocess, "run", lambda *_, **__: done)

    gates = [
        ("Claude Approvals", "fail", "ACTION_REQUIRED", ""),
        ("team-approval", "pending", "PENDING", ""),
        ("deploy", "pending", "WAITING", "Deploy"),
    ]
    waiting = ("Claude Approvals", "deploy", "team-approval")
    rows(*gates, ("test", "pass", "SUCCESS", "CI"), ("lint", "skipping", "SKIPPED", "CI"))
    assert cos.check_verdict("o/n", 1, "FAILURE") == cos.Checks("SUCCESS", (), waiting)
    rows(*gates, ("test", "pending", "IN_PROGRESS", "CI"), ("queued", "pending", "PENDING", "CI"))
    assert cos.check_verdict("o/n", 1, "PENDING").state == "PENDING"
    rows(*gates, ("lint", "fail", "FAILURE", "CI"), ("e2e", "cancel", "CANCELLED", "CI"))
    assert cos.check_verdict("o/n", 1, "FAILURE") == cos.Checks("FAILURE", ("e2e", "lint"), waiting)
    assert cos.check_verdict("o/n", 1, "SUCCESS") == cos.Checks("SUCCESS")


def test_groups() -> None:
    assert group(pr(review_decision="APPROVED"), detail()) == ("ready", [])
    assert group(pr(review_decision=None), detail(None)) == ("ready", [])
    assert group(pr(review_decision=None, requested=("bob",)), detail())[0] == "waiting"
    assert group(pr(review_decision="APPROVED"), detail("PENDING"))[0] == "waiting"
    assert group(pr(review_decision="APPROVED"), detail(gates=("Snapshots",)))[0] == "waiting"
    red = detail("FAILURE", "CONFLICTING", unresolved=2)
    reasons = ["conflicts", "checks failing", "changes requested", "unresolved threads"]
    assert group(pr(review_decision="CHANGES_REQUESTED"), red) == ("attention", reasons)
    objection = pr(review_decision=None, reviews={"bob": "CHANGES_REQUESTED"})
    assert group(objection, detail()) == ("attention", ["changes requested"])
    # A draft waits on its agent while CI runs or fails, then on me.
    assert group(pr(draft=True), detail("PENDING")) == ("wip", ["draft"])
    assert group(pr(draft=True), detail("FAILURE")) == ("wip", ["draft"])
    done = ("attention", ["draft looks done"])
    assert group(pr(draft=True), detail(gates=("team-approval",))) == done
    assert group(pr(draft=True), detail(mergeable="CONFLICTING")) == (
        "attention",
        ["draft", "conflicts"],
    )
    # GitHub answers UNKNOWN while it recomputes: the last answer stands.
    was, _ = cos.mine_item(pr(), detail(mergeable="CONFLICTING"), None, NOW)
    assert group(pr(), detail(mergeable="UNKNOWN"), was) == ("attention", ["conflicts"])


def test_a_review_is_news_once() -> None:
    wanted = [pr(requested_of_me=True)]
    items, first = run_events({}, wanted, {})
    assert (len(first), run_events(items, wanted, {})[1]) == (1, [])


def test_news_on_my_pr() -> None:
    mine = [pr(author="me")]
    assert run_events({}, mine, {1: detail()})[1] == []  # new, but only waiting
    assert len(run_events({}, mine, {1: detail("FAILURE")})[1]) == 1
    waiting, _ = run_events({}, mine, {1: detail()})
    assert run_events(waiting, mine, {1: detail(merge_state="BEHIND")})[1] == []
    approved = [pr(author="me", review_decision="APPROVED", reviews={"bob": "APPROVED"})]
    ready, out = run_events(waiting, approved, {1: detail()})
    assert out[0]["kind"] == "mine"
    assert (out[0]["was"]["group"], out[0]["new_reviews"]) == ("waiting", ["bob: APPROVED"])
    assert "bob" not in json.dumps(ready)
    assert len(run_events(ready, approved, {1: detail(merge_state="BEHIND")})[1]) == 1
    red = cos.Detail("MERGEABLE", "CLEAN", 1, cos.Checks("FAILURE", ("lint",)))
    flagged, _ = run_events({}, mine, {1: red})
    assert len(run_events(flagged, mine, {1: replace(red, unresolved=2)})[1]) == 1
    redder = replace(red, checks=cos.Checks("FAILURE", ("lint", "tests")))
    assert len(run_events(flagged, mine, {1: redder})[1]) == 1
    draft = [pr(author="me", draft=True)]
    building, _ = run_events({}, draft, {1: detail("PENDING")})
    assert run_events(building, draft, {1: detail("FAILURE")})[1] == []


def snapshot(run: str, items: dict[str, cos.Seen] | None = None) -> cos.Snapshot:
    return {"run": run, "at": cos.iso(NOW), "items": items or {}}


def test_ack_and_gaps() -> None:
    state: cos.State = {}
    first = cos.begin("o/n", state, NOW)
    assert first.get("first_run")
    state["pending"] = snapshot(first["run"])
    cos.ack(state, first["run"])
    assert (state.get("last_ok"), state.get("missed")) == ("2026-01-02T12:00:00Z", 0)
    # A scan's snapshot goes stale once a newer scan starts, even one that fails.
    tick = cos.begin("o/n", state, NOW)
    state["pending"] = snapshot(tick["run"])
    cos.begin("o/n", state, NOW + timedelta(hours=1))
    with pytest.raises(SystemExit):
        cos.ack(state, tick["run"])
    report = cos.begin("o/n", state, NOW + timedelta(hours=2))
    assert report.get("gap") == {"last_ok": "2026-01-02T12:00:00Z", "runs_not_acked": 2}
    assert report["silent"] == {"after": "2026-01-02T11:15:00Z", "before": "2026-01-02T13:15:00Z"}


def test_dismissal_expires() -> None:
    items, _ = run_events({}, [pr(number=7, requested_of_me=True)], {})
    state: cos.State = {"baseline": snapshot("base", items)}
    cos.dismiss(state, 7, 2, "not mine", NOW)
    assert state.get("baseline") == snapshot("base")  # news again once it ends
    assert "7" in cos.live_dismissals(state, NOW + timedelta(days=1))
    assert cos.live_dismissals(state, NOW + timedelta(days=3)) == {}


def fake_scan(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, meanwhile: Callable[[cos.State], object]
) -> tuple[Path, cos.Report]:
    """Scan one requested PR, calling `meanwhile(state)` while it fetches."""
    path = tmp_path / "state.json"

    def fetch_prs(*_: object) -> list[cos.PullRequest]:
        with cos.locked(path) as state:
            meanwhile(state)
        return [pr(requested_of_me=True)]

    monkeypatch.setattr(cos, "gh", lambda *_: "me\n")
    monkeypatch.setattr(cos, "fetch_prs", fetch_prs)
    return path, cos.scan("o/n", path, NOW, show_all=True)


def test_dismiss_during_a_scan(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    path, report = fake_scan(monkeypatch, tmp_path, lambda state: cos.dismiss(state, 1, 1, "", NOW))
    assert (report.get("reviews"), list(report.get("dismissed", {}))) == ([], ["1"])
    with cos.locked(path) as state:
        assert state.get("pending") == snapshot(report["run"])


def test_a_newer_scan_supersedes(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    path, report = fake_scan(monkeypatch, tmp_path, lambda state: cos.begin("o/n", state, NOW))
    with cos.locked(path) as state:
        assert (state.get("latest") != report["run"], state.get("pending")) == (True, None)


ME = 501
HOUR = 3600


def proc(
    pid: int, ppid: int = 1, age: int = 2 * HOUR, args: str = "./fuzz", uid: int = ME
) -> cos.Process:
    return cos.Process(pid=pid, ppid=ppid, uid=uid, age=age, args=args)


def table(*procs: cos.Process) -> dict[int, cos.Process]:
    init = proc(1, ppid=0, args="/sbin/launchd", uid=0)
    shell = proc(10, ppid=5, args="/bin/zsh")  # a terminal's
    return {p.pid: p for p in (init, shell, *procs)}


def test_ps_elapsed_time() -> None:
    assert [cos.seconds(t) for t in ("05:03", "01:02:03", "2-01:00:00")] == [303, 3723, 176400]


def test_sandbox_hides_processes() -> None:
    masked = {pid: replace(p, args=f"({p.name})") for pid, p in table(proc(20), proc(21)).items()}
    bwrap = table(proc(20)) | {1: proc(1, ppid=0, args="bwrap --unshare-pid")}
    assert [cos.hidden(t, ME) for t in (table(proc(20)), masked, bwrap)] == [False, True, True]


def test_candidates_are_old_orphans_of_mine() -> None:
    procs = table(
        proc(20),  # orphaned, old: kept
        proc(21, age=60),  # too young
        proc(22, uid=0),  # not mine
        proc(23, ppid=10),  # its shell still runs
        proc(24, args="git fsmonitor--daemon run --detach"),  # meant to stay
        proc(30, args="/usr/lib/systemd/systemd --user"),
        proc(31, ppid=30),  # Linux: adopted by the user's systemd
    )
    assert cos.candidates(procs, ME, timedelta(hours=1)) == [20, 30, 31]


def test_leftovers_group_by_owner_directory_and_program() -> None:
    procs = table(proc(20, age=3 * HOUR), proc(21, age=HOUR), proc(22), proc(23))
    thread = {"T3CODE_THREAD_ID": "t1", "CLAUDE_CODE_SESSION_ID": "s1"}
    envs = {20: thread, 21: thread, 22: {"CODEX_THREAD_ID": "c1"}, 23: {}}
    dirs = {20: "/w", 21: "/w", 22: "/x"}
    found = cos.leftovers(procs, envs, dirs, NOW)
    assert [(f["thread"], f["session"], f["cwd"], f["pids"], f["age"]) for f in found] == [
        ("t1", "s1", "/w", [20, 21], "1h"),
        (None, "c1", "/x", [22], "2h"),
    ]


def test_leftovers_show_the_work_under_a_shell() -> None:
    wrapper = "bash -c " + "x" * 300
    procs = table(proc(20, args=wrapper), proc(21, ppid=20, args="./fuzz 1 2"))
    [found] = cos.leftovers(procs, {20: {"T3CODE_THREAD_ID": "t"}}, {}, NOW)
    assert found["commands"] == ["./fuzz 1 2", wrapper[: cos.SHOWN_WIDTH]]


def test_descendants() -> None:
    procs = table(proc(20), proc(21, ppid=20), proc(22, ppid=21), proc(23))
    assert sorted(cos.descendants([20], procs)) == [20, 21, 22]


def fake_orphans(monkeypatch: pytest.MonkeyPatch, stopped: list[list[int]]) -> None:
    procs = table(proc(20), proc(21, ppid=20), proc(22))
    monkeypatch.setattr(cos, "processes", lambda: procs)
    monkeypatch.setattr(cos.os, "getuid", lambda: ME)
    monkeypatch.setattr(cos, "agent_env", lambda *_: {20: {"T3CODE_THREAD_ID": "t"}, 22: {}})
    monkeypatch.setattr(cos, "cwds", lambda _: {20: "/w"})
    monkeypatch.setattr(cos, "stop", lambda pids: stopped.append(sorted(pids)) or {"stopped": pids})


def test_kill_stops_leftovers_and_their_children(monkeypatch: pytest.MonkeyPatch) -> None:
    stopped: list[list[int]] = []
    fake_orphans(monkeypatch, stopped)
    assert [f["pids"] for f in cos.orphans(timedelta(hours=1), None, NOW)["leftovers"]] == [[20]]
    assert cos.orphans(timedelta(hours=1), [20, 99], NOW)["gone"] == [99]  # 99 already exited
    assert stopped == [[20, 21]]


def test_new_lists_a_leftover_once(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    fake_orphans(monkeypatch, [])
    seen = tmp_path / "orphans.json"
    runs = [cos.orphans(timedelta(hours=1), None, NOW, seen)["leftovers"] for _ in range(2)]
    assert [[f["pids"] for f in run] for run in runs] == [[[20]], []]


def test_kill_leaves_other_processes_alone(monkeypatch: pytest.MonkeyPatch) -> None:
    stopped: list[list[int]] = []
    fake_orphans(monkeypatch, stopped)
    with pytest.raises(SystemExit, match=r"\[22\]"):
        cos.orphans(timedelta(hours=1), [20, 22], NOW)
    assert stopped == []
