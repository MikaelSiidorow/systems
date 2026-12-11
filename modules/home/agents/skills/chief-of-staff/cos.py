"""Verified pull request news for the chief-of-staff skill.

  cos scan [--all]    what changed for me since the last ack, as JSON
  cos ack RUN         make that scan the baseline; RUN is the scan's `run`
  cos dismiss PR [--days 7] [--reason TEXT]    skip a PR; --days 0 lifts it
  cos orphans [--min-age 60] [--new] [--kill PID...]   agent processes left running

Works on the current checkout's GitHub repo, or `cos --repo OWNER/NAME ...`,
with no setup. GitHub is read through `gh`. State is one file per repo holding
numbers, SHAs, digests, states and timestamps, plus the reason given for a
dismissal: $XDG_STATE_HOME/chief-of-staff (~/.local/state).

`orphans` lists, on macOS and Linux, processes an agent's command started that
outlived it: their parent is gone, they carry an agent's environment and are
older than --min-age minutes. --new lists only those not listed by an earlier
--new, remembering their PIDs in orphans.json there. --kill stops leftovers and
their children. It needs no root, but must run outside the agent sandbox, which
hides the rest.
"""

import argparse
import fcntl
import hashlib
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, suppress
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import TYPE_CHECKING, Any, Literal, NotRequired, Protocol, TypedDict, cast

if TYPE_CHECKING:
    from collections.abc import Collection, Generator, Iterable

# A thread marked running that has said nothing for this long counts as dead.
SILENT = timedelta(minutes=45)
OPINIONS = ("APPROVED", "CHANGES_REQUESTED")
RED = ("FAILURE", "ERROR")
COMPARE_LIMIT = 300  # the compare API stops there, so the rest is unseen

REVIEWER = "requestedReviewer { ... on User { login } ... on Team { slug } }"

PRS = """
query($owner: String!, $name: String!, $me: String!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(states: OPEN, first: 30, after: $cursor) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number title url isDraft createdAt additions deletions
        baseRefName baseRefOid headRefName headRefOid isCrossRepository reviewDecision
        baseRef { target { oid } }
        author { kind: __typename login }
        reviewRequests(first: 100) { nodes { REVIEWER } }
        mine: reviews(author: $me, last: 1,
            states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED]) {
          nodes { submittedAt commit { oid } }
        }
        latestOpinionatedReviews(first: 100) {
          nodes { state author { kind: __typename login } }
        }
        commits(last: 1) { nodes { commit { committedDate } } }
        timelineItems(last: 30,
            itemTypes: [REVIEW_REQUESTED_EVENT, READY_FOR_REVIEW_EVENT]) {
          nodes {
            kind: __typename
            ... on ReadyForReviewEvent { createdAt }
            ... on ReviewRequestedEvent { createdAt REVIEWER }
          }
        }
      }
    }
  }
}
""".replace("REVIEWER", REVIEWER)

# Asked only for my own PRs: mergeability and check rollups are slow to compute.
MINE = """
    pNUMBER: pullRequest(number: NUMBER) {
      mergeable mergeStateStatus
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
      reviewThreads(first: 100) { totalCount nodes { isResolved } }
    }
"""

# Asked only for a PR I approved that changed since: did it just answer review threads?
THREADS = """
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: NUMBER) {
      reviewThreads(first: 100) {
        totalCount
        nodes { path comments(first: 100) { totalCount nodes { author { login } createdAt } } }
      }
    }
  }
}
"""


@dataclass(frozen=True)
class PullRequest:
    """One open PR, read from GitHub's answer once so the rest stays typed."""

    number: int
    title: str
    url: str
    author: str
    human: bool
    draft: bool
    additions: int
    deletions: int
    base: str  # the base branch's tip now
    stacked: bool  # based on another open PR's branch: a stack's upper layer
    head: str
    review_decision: str | None
    requested: tuple[str, ...]  # logins and team slugs asked to review right now
    teams: tuple[str, ...]  # the team slugs among them
    requested_of_me: bool
    reviewed: str | None  # the commit my last review was on
    reviewed_at: datetime | None
    reviews: dict[str, str]  # each human reviewer's standing verdict
    pushed_at: datetime
    ready_at: datetime
    asked_at: datetime | None
    asked_me_at: datetime | None


@dataclass(frozen=True)
class Checks:
    state: str | None  # None when the PR has no checks
    failing: tuple[str, ...] = ()
    gates: tuple[str, ...] = ()  # checks waiting on a person, not on CI


@dataclass(frozen=True)
class Thread:
    path: str
    comments: tuple[tuple[str, datetime], ...]  # (author, when), oldest first


@dataclass(frozen=True)
class Detail:
    """What only my own PRs are asked for."""

    mergeable: str
    merge_state: str
    unresolved: int
    checks: Checks


class Seen(TypedDict):
    """What the state file remembers about one PR: states and digests, no content."""

    kind: Literal["review", "mine"]
    fp: str
    group: str
    reasons: list[str]
    verdicts: list[str]  # one digest per standing review, so no reviewer is named
    unresolved: int
    conflict: bool
    behind: bool


class ReviewRow(TypedDict):
    kind: Literal["review"]
    number: int
    title: str
    url: str
    author: str
    size: str
    wait: str
    why: str


class Was(TypedDict):
    group: str
    reasons: list[str]


class MineRow(TypedDict):
    kind: Literal["mine"]
    number: int
    title: str
    url: str
    group: str
    reasons: list[str]
    checks: str | None
    failing: list[str]
    gates: list[str]
    behind: bool
    reviews: dict[str, str]
    unresolved: int
    requested: list[str]
    wait: str
    was: NotRequired[Was]
    new_reviews: NotRequired[list[str]]


type Row = ReviewRow | MineRow


class Snapshot(TypedDict):
    run: str
    at: str
    items: dict[str, Seen]


class Dismissal(TypedDict):
    until: str
    reason: str


class State(TypedDict, total=False):
    latest: str  # the newest scan's run: only it may leave a snapshot to ack
    baseline: Snapshot
    pending: Snapshot | None
    last_ok: str
    missed: int
    dismissed: dict[str, Dismissal]


class Gap(TypedDict):
    last_ok: str
    runs_not_acked: int


class Silent(TypedDict):
    after: str | None
    before: str


class Report(TypedDict):
    run: str
    repo: str
    since: str | None
    silent: Silent
    events: list[Row]
    gap: NotRequired[Gap]
    first_run: NotRequired[bool]
    reviews: NotRequired[list[Row]]
    mine: NotRequired[list[Row]]
    dismissed: NotRequired[dict[str, Dismissal]]


class Lookup(Protocol):
    """Follow-up questions to GitHub, asked only for the PRs that need them."""

    def diff(self, pr: PullRequest, sha: str) -> str | None: ...

    def files(self, pr: PullRequest, sha: str) -> dict[str, str] | None: ...

    def threads(self, pr: PullRequest) -> list[Thread] | None: ...

    def in_team(self, team: str) -> bool: ...


@dataclass(frozen=True)
class Context:
    me: str
    old: dict[str, Seen]
    live: Lookup
    now: datetime


class GhError(Exception):
    """`gh` failed; the message is what it printed."""


def gh(*args: str) -> str:
    run = subprocess.run(["gh", *args], capture_output=True, text=True, check=False)
    if run.returncode:
        raise GhError(run.stderr.strip() or run.stdout.strip())
    return run.stdout


def graphql(query: str, **variables: str | None) -> dict[str, Any]:
    args = ["api", "graphql", "-f", f"query={query}"]
    for key, value in variables.items():
        if value is not None:
            args += ["-f", f"{key}={value}"]
    data: dict[str, Any] = json.loads(gh(*args))["data"]
    return data


def parse_pr(node: dict[str, Any], me: str, heads: Collection[str]) -> PullRequest:
    def is_me(reviewer: dict[str, str] | None) -> bool:
        return (reviewer or {}).get("login") == me

    author = node["author"] or {"kind": "Ghost", "login": "ghost"}
    requests = [n["requestedReviewer"] or {} for n in node["reviewRequests"]["nodes"]]
    timeline = node["timelineItems"]["nodes"]
    asked = [e for e in timeline if e["kind"] == "ReviewRequestedEvent"]
    ready = [when(e["createdAt"]) for e in timeline if e["kind"] == "ReadyForReviewEvent"]
    mine = node["mine"]["nodes"]
    return PullRequest(
        number=node["number"],
        title=node["title"],
        url=node["url"],
        author=author["login"],
        human=author["kind"] == "User",
        draft=node["isDraft"],
        additions=node["additions"],
        deletions=node["deletions"],
        base=node["baseRef"]["target"]["oid"] if node["baseRef"] else node["baseRefOid"],
        stacked=node["baseRefName"] in heads,
        head=node["headRefOid"],
        review_decision=node["reviewDecision"],
        requested=tuple(name for r in requests if (name := r.get("login") or r.get("slug"))),
        teams=tuple(r["slug"] for r in requests if "slug" in r),
        requested_of_me=any(is_me(r) for r in requests),
        reviewed=(mine[0]["commit"] or {}).get("oid") if mine else None,
        reviewed_at=when(mine[0]["submittedAt"]) if mine else None,
        reviews={
            r["author"]["login"]: r["state"]
            for r in node["latestOpinionatedReviews"]["nodes"]
            if r["author"] and r["author"]["kind"] == "User" and r["state"] in OPINIONS
        },
        pushed_at=when(node["commits"]["nodes"][0]["commit"]["committedDate"]),
        ready_at=max(ready, default=when(node["createdAt"])),
        asked_at=max((when(e["createdAt"]) for e in asked), default=None),
        asked_me_at=max(
            (when(e["createdAt"]) for e in asked if is_me(e["requestedReviewer"])), default=None
        ),
    )


def fetch_prs(repo: str, me: str) -> list[PullRequest]:
    owner, name = repo.split("/")
    nodes: list[dict[str, Any]] = []
    cursor: str | None = None
    while True:
        page = graphql(PRS, owner=owner, name=name, me=me, cursor=cursor)["repository"]
        nodes += page["pullRequests"]["nodes"]
        if not page["pullRequests"]["pageInfo"]["hasNextPage"]:
            break
        cursor = page["pullRequests"]["pageInfo"]["endCursor"]
    # A fork's branch names are its own, so only this repo's PRs can be a stack's base.
    heads = {n["headRefName"] for n in nodes if not n["isCrossRepository"]}
    return [parse_pr(node, me, heads) for node in nodes]


def waits_on_a_person(row: dict[str, str]) -> bool:
    """Tell an approval gate from CI.

    An app check that wants a human (`ACTION_REQUIRED`), a deployment waiting
    for approval, or a commit status left pending (such as `team-approval`)
    stays that way until someone acts, so it says nothing about the code.
    """
    return row["state"] in ("ACTION_REQUIRED", "WAITING") or (
        row["state"] == "PENDING" and not row["workflow"]
    )


def check_verdict(repo: str, number: int, rollup: str | None) -> Checks:
    """Name the checks that really failed, and those waiting on a person.

    A rollup that is not green is only a lead: it also counts cancelled reruns
    and approval gates. `gh pr checks` keeps each check's latest run, so a
    cancelled one left there was never replaced, and the PR cannot merge.
    """
    if rollup in (None, "SUCCESS"):
        return Checks(rollup)
    # Exits non-zero while anything fails or runs, with the rows still on stdout.
    run = subprocess.run(
        ["gh", "pr", "checks", str(number), "-R", repo, "--json", "name,bucket,state,workflow"],
        capture_output=True,
        text=True,
        check=False,
    )
    try:
        rows: list[dict[str, str]] = json.loads(run.stdout)
    except ValueError:
        raise GhError(run.stderr.strip()) from None
    gates = tuple(sorted({r["name"] for r in rows if waits_on_a_person(r)}))
    ci = [r for r in rows if not waits_on_a_person(r)]
    failing = tuple(sorted({r["name"] for r in ci if r["bucket"] in ("fail", "cancel")}))
    if failing:
        return Checks("FAILURE", failing, gates)
    running = any(r["bucket"] == "pending" for r in ci)
    return Checks("PENDING" if running else "SUCCESS", (), gates)


def fetch_details(repo: str, numbers: list[int]) -> dict[int, Detail]:
    if not numbers:
        return {}
    owner, name = repo.split("/")
    query = (
        "query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {"
        + "".join(MINE.replace("NUMBER", str(n)) for n in numbers)
        + "} }"
    )
    found = graphql(query, owner=owner, name=name)["repository"]

    def detail(number: int) -> Detail:
        node = found[f"p{number}"]
        rollup = node["commits"]["nodes"][0]["commit"]["statusCheckRollup"]
        return Detail(
            mergeable=node["mergeable"],
            merge_state=node["mergeStateStatus"],
            unresolved=unresolved_threads(node["reviewThreads"]),
            checks=check_verdict(repo, number, rollup and rollup["state"]),
        )

    with ThreadPoolExecutor(max_workers=6) as pool:
        return dict(zip(numbers, pool.map(detail, numbers), strict=True))


def unresolved_threads(threads: dict[str, Any]) -> int:
    """Count threads past the first page as unresolved: unseen is not resolved."""
    seen = threads["nodes"]
    return sum(not t["isResolved"] for t in seen) + threads["totalCount"] - len(seen)


def digest(*parts: object) -> str:
    """Stand in for content the state file should not hold."""
    return hashlib.sha256(json.dumps(parts).encode()).hexdigest()[:16]


def file_entries(files: list[dict[str, Any]]) -> dict[str, tuple[str, str, str, str]] | None:
    """Key each file of a PR's own diff by name, or None when the API did not return all of it.

    Only added and removed lines count, so a patch that moved, or whose context
    lines changed upstream, compares equal. A file with no patch (binary, or too
    large) is told apart by its blob.
    """
    if len(files) >= COMPARE_LIMIT:
        return None
    entries: dict[str, tuple[str, str, str, str]] = {}
    for f in files:
        if "patch" in f:
            lines = f["patch"].splitlines()
            content = "\n".join(line for line in lines if line.startswith(("+", "-")))
        elif f.get("sha"):
            content = f["sha"]
        else:
            return None
        entries[f["filename"]] = (
            f["filename"],
            f.get("previous_filename", ""),
            f["status"],
            content,
        )
    return entries


def diff_identity(files: list[dict[str, Any]]) -> str | None:
    """Digest a PR's own diff, or None when the API did not return all of it."""
    entries = file_entries(files)
    return None if entries is None else digest(sorted(entries.values()))


class Live:
    """The real `Lookup`."""

    def __init__(self, repo: str, me: str) -> None:
        self.repo = repo
        self.me = me
        self.teams: dict[str, bool] = {}
        self.compared: dict[tuple[str, str], list[dict[str, Any]] | None] = {}

    def compare(self, pr: PullRequest, sha: str) -> list[dict[str, Any]] | None:
        """List the PR's own files at `sha`, or None if they cannot be known.

        The diff is taken against the merge base with the base branch's tip, so a
        merge from that branch or a clean rebase moves the head without changing it.
        """
        if (pr.base, sha) not in self.compared:
            try:
                found = json.loads(gh("api", f"repos/{self.repo}/compare/{pr.base}...{sha}"))
                self.compared[pr.base, sha] = found["files"]
            except GhError:
                self.compared[pr.base, sha] = None  # as when a force-push took the commit away
        return self.compared[pr.base, sha]

    def diff(self, pr: PullRequest, sha: str) -> str | None:
        files = self.compare(pr, sha)
        return None if files is None else diff_identity(files)

    def files(self, pr: PullRequest, sha: str) -> dict[str, str] | None:
        files = self.compare(pr, sha)
        entries = None if files is None else file_entries(files)
        return None if entries is None else {n: digest(e) for n, e in entries.items()}

    def threads(self, pr: PullRequest) -> list[Thread] | None:
        """Read the PR's review threads, or None when GitHub does not give them all."""
        owner, name = self.repo.split("/")
        try:
            found = graphql(THREADS.replace("NUMBER", str(pr.number)), owner=owner, name=name)
        except GhError:
            return None
        page = found["repository"]["pullRequest"]["reviewThreads"]
        pages = [page, *(t["comments"] for t in page["nodes"])]
        if any(p["totalCount"] > len(p["nodes"]) for p in pages):
            return None
        return [
            Thread(
                t["path"],
                tuple(
                    ((c["author"] or {}).get("login", "ghost"), when(c["createdAt"]))
                    for c in t["comments"]["nodes"]
                ),
            )
            for t in page["nodes"]
        ]

    def in_team(self, team: str) -> bool:
        """Say whether I am in the repo owner's team, asking GitHub once per scan.

        An answer it withholds (a 403 without `read:org`) counts as no.
        """
        if team not in self.teams:
            owner = self.repo.split("/")[0]
            try:
                state = gh(
                    "api", f"orgs/{owner}/teams/{team}/memberships/{self.me}", "-q", ".state"
                )
            except GhError:
                state = ""
            self.teams[team] = state.strip() == "active"
        return self.teams[team]


def when(stamp: str) -> datetime:
    return datetime.fromisoformat(stamp)


def iso(moment: datetime) -> str:
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def ago(then: datetime, now: datetime) -> str:
    hour, day = 60, 24 * 60
    minutes = int((now - then).total_seconds() // 60)
    if minutes < hour:
        return f"{minutes}m"
    if minutes < 2 * day:
        return f"{minutes // hour}h"
    return f"{minutes // day}d"


def awaits_review(pr: PullRequest) -> bool:
    """Say whether a PR still needs a reviewer's verdict, not its author's next push."""
    if pr.review_decision is None:  # the repo requires no review: any verdict counts
        return not pr.reviews
    return pr.review_decision == "REVIEW_REQUIRED"


def asked_others(pr: PullRequest, ctx: Context) -> bool:
    """Say whether someone else is asked to review: a person, or a team I am not in."""
    users = [name for name in pr.requested if name not in pr.teams]
    return any(name != ctx.me for name in users) or not all(map(ctx.live.in_team, pr.teams))


def changed_since_review(pr: PullRequest, ctx: Context) -> str | None:
    """Identify the PR's diff if it changed since my last review, else None.

    The identity is the diff's digest, or the head SHA when the diff cannot be
    known: an unknown diff counts as changed.
    """
    if not pr.reviewed or pr.reviewed == pr.head:
        return None
    before, after = ctx.live.diff(pr, pr.reviewed), ctx.live.diff(pr, pr.head)
    if before and before == after:
        return None
    return after or pr.head


def tested(path: str) -> str:
    """Name the file a test tests, or return the path when it is no test.

    `a/b.test.ts`, `a/b.spec.ts`, `a/b_test.go` and `a/test_b.py` test `a/b.ts`,
    `a/b.go` and `a/b.py`; `a/b.css` is just itself.
    """
    head, sep, name = path.rpartition("/")
    stem, dot, ext = name.rpartition(".")
    source = re.sub(r"^test_|(?:[._]test|\.spec)$", "", stem)
    return f"{head}{sep}{source}{dot}{ext}" if stem and source != stem else path


def suggestions_applied(pr: PullRequest, ctx: Context) -> bool:
    """Say whether the pushes since my approval only answer review threads.

    Each thread someone else started that has news since my review needs the
    author's reply since then, and each file changed since needs one of those
    threads on it or on the file it tests.
    """
    since = pr.reviewed_at
    if pr.reviews.get(ctx.me) != "APPROVED" or not pr.reviewed or not since:
        return False
    threads = ctx.live.threads(pr)
    before, after = ctx.live.files(pr, pr.reviewed), ctx.live.files(pr, pr.head)
    if threads is None or before is None or after is None:
        return False
    active = [
        t
        for t in threads
        if t.comments and t.comments[0][0] != pr.author and any(at > since for _, at in t.comments)
    ]
    if not all(any(who == pr.author and at > since for who, at in t.comments) for t in active):
        return False
    changed = {n for n in before.keys() | after.keys() if before.get(n) != after.get(n)}
    paths = {t.path for t in active}
    return all(n in paths or tested(n) in paths for n in changed)


def review_item(pr: PullRequest, ctx: Context) -> tuple[Seen, ReviewRow] | None:
    """Say what someone else's PR wants from me, if anything, checked live."""
    if pr.requested_of_me:
        # A new request, and each change since my last review, is news again.
        asked = iso(pr.asked_me_at) if pr.asked_me_at else ""
        fp = f"requested:{asked}:{changed_since_review(pr, ctx) or ''}"
        why, since = "requested", pr.asked_me_at or pr.ready_at
    elif pr.draft:
        return None
    elif pr.reviewed:
        changed = changed_since_review(pr, ctx)
        if not changed or suggestions_applied(pr, ctx):  # then it waits on its author
            return None
        fp = f"updated:{pr.reviewed}:{changed}"
        why, since = "updated since your review", pr.pushed_at
    elif pr.human and not pr.stacked and awaits_review(pr) and not asked_others(pr, ctx):
        # A stack is reviewed as one, so it shows once, through its bottom PR.
        why, fp, since = "awaiting review", "awaiting", pr.ready_at
    else:
        return None
    seen: Seen = {
        "kind": "review",
        "fp": fp,
        "group": "",
        "reasons": [],
        "verdicts": [],
        "unresolved": 0,
        "conflict": False,
        "behind": False,
    }
    row: ReviewRow = {
        "kind": "review",
        "number": pr.number,
        "title": pr.title,
        "url": pr.url,
        "author": pr.author,
        "size": f"+{pr.additions} -{pr.deletions}",
        "wait": ago(since, ctx.now),
        "why": why,
    }
    return seen, row


def mine_item(
    pr: PullRequest, detail: Detail, was: Seen | None, now: datetime
) -> tuple[Seen, MineRow]:
    """Sort my own PR into ready, waiting, attention or wip."""
    # GitHub answers UNKNOWN while it recomputes: keep the last answer.
    known = {"CONFLICTING": True, "MERGEABLE": False}
    conflict = known.get(detail.mergeable, bool(was and was["conflict"]))
    behind = (
        bool(was and was["behind"])
        if detail.merge_state == "UNKNOWN"
        else detail.merge_state == "BEHIND"
    )
    checks = detail.checks
    # A repo that requires no review has no decision: the verdicts stand alone.
    objected = pr.review_decision == "CHANGES_REQUESTED" or (
        pr.review_decision is None and "CHANGES_REQUESTED" in pr.reviews.values()
    )
    flags = (
        (conflict, "conflicts"),
        (checks.state in RED, "checks failing"),
        (objected, "changes requested"),
        (detail.unresolved > 0, "unresolved threads"),
    )
    reasons = [reason for flag, reason in flags if flag]
    approved = pr.review_decision == "APPROVED" or (pr.review_decision is None and not pr.requested)
    green = checks.state in ("SUCCESS", None)
    if pr.draft and not green:
        # Its agent's watch wakes it when CI ends. Past that, nothing will:
        # nobody reviews a draft, so it waits on me or its agent.
        group, reasons = "wip", ["draft"]
    elif pr.draft:
        group, reasons = "attention", ["draft", *reasons] if reasons else ["draft looks done"]
    elif reasons:
        group = "attention"
    elif approved and green and not checks.gates:
        group = "ready"
    else:
        group = "waiting"

    verdicts = sorted(digest(who, state) for who, state in pr.reviews.items())
    stale = ["behind"] if group == "ready" and behind else []  # cannot merge until updated
    seen: Seen = {
        "kind": "mine",
        "fp": "|".join([group, *reasons, *checks.failing, *stale, *verdicts]),
        "group": group,
        "reasons": reasons,
        "verdicts": verdicts,
        "unresolved": detail.unresolved,
        "conflict": conflict,
        "behind": behind,
    }
    row: MineRow = {
        "kind": "mine",
        "number": pr.number,
        "title": pr.title,
        "url": pr.url,
        "group": group,
        "reasons": reasons,
        "checks": checks.state,
        "failing": list(checks.failing),
        "gates": list(checks.gates),
        "behind": behind,
        "reviews": pr.reviews,
        "unresolved": detail.unresolved,
        "requested": list(pr.requested),
        "wait": ago(pr.asked_at or pr.ready_at, now),
    }
    return seen, row


def build(
    prs: Iterable[PullRequest],
    details: dict[int, Detail],
    dismissed: Collection[str],
    ctx: Context,
) -> tuple[dict[str, Seen], dict[str, Row]]:
    """Pick out every PR that concerns me: what to remember and what to show."""
    items: dict[str, Seen] = {}
    rows: dict[str, Row] = {}
    for pr in prs:
        number = str(pr.number)
        if number in dismissed:
            continue
        was = ctx.old.get(number)
        if pr.author == ctx.me:
            items[number], rows[number] = mine_item(pr, details[pr.number], was, ctx.now)
        elif found := review_item(pr, ctx):
            items[number], rows[number] = found
    return items, rows


# A PR of mine I have not seen before is news only if it is past plain waiting.
UNSEEN_MINE: Seen = {
    "kind": "mine",
    "fp": "waiting",
    "group": "waiting",
    "reasons": [],
    "verdicts": [],
    "unresolved": 0,
    "conflict": False,
    "behind": False,
}


def events(old: dict[str, Seen], items: dict[str, Seen], rows: dict[str, Row]) -> list[Row]:
    out: list[Row] = []
    for number, item in items.items():
        row, was = rows[number], old.get(number)
        if row["kind"] == "review":
            if not was or was["fp"] != item["fp"]:
                out.append(row)
            continue
        was = was or UNSEEN_MINE
        more_threads = item["unresolved"] > was["unresolved"]
        if item["group"] != "wip" and (item["fp"] != was["fp"] or more_threads):
            new_reviews = [
                f"{who}: {state}"
                for who, state in row["reviews"].items()
                if digest(who, state) not in was["verdicts"]
            ]
            changed: MineRow = {
                **row,
                "was": {"group": was["group"], "reasons": was["reasons"]},
                "new_reviews": new_reviews,
            }
            out.append(changed)
    return out


def live_dismissals(state: State, now: datetime) -> dict[str, Dismissal]:
    return {
        number: entry
        for number, entry in state.get("dismissed", {}).items()
        if when(entry["until"]) > now
    }


def begin(repo: str, state: State, now: datetime) -> Report:
    """Count this run before it fetches, so a run that dies still shows as a gap."""
    last_ok, missed = state.get("last_ok"), state.get("missed", 0)
    report: Report = {
        "run": secrets.token_hex(4),
        "repo": repo,
        "since": last_ok,
        "silent": {
            "after": iso(when(last_ok) - SILENT) if last_ok else None,
            "before": iso(now - SILENT),
        },
        "events": [],
    }
    if missed and last_ok:
        report["gap"] = {"last_ok": last_ok, "runs_not_acked": missed}
    if "baseline" not in state:
        report["first_run"] = True
    # An earlier scan's snapshot must not be what this run ends up acknowledging.
    state.update(missed=missed + 1, pending=None, latest=report["run"])
    return report


def ack(state: State, run: str) -> None:
    """Make the scan called `run` the baseline, if it is still the last one."""
    pending = state.get("pending")
    if not pending or pending["run"] != run:
        sys.exit(f"cos: {run} is not the last finished scan, so nothing was acknowledged")
    state.update(baseline=pending, last_ok=pending["at"], missed=0, pending=None)


def dismiss(state: State, number: int, days: int, reason: str, now: datetime) -> None:
    dismissed = state.setdefault("dismissed", {})
    key = str(number)
    if days <= 0:
        dismissed.pop(key, None)
        return
    dismissed[key] = {"until": iso(now + timedelta(days=days)), "reason": reason}
    # Forget what was reported, so the PR comes back as news when this ends.
    for snapshot in (state.get("baseline"), state.get("pending")):
        if snapshot:
            snapshot["items"].pop(key, None)


def home(variable: str, default: str) -> Path:
    return Path(os.environ.get(variable) or Path.home() / default) / "chief-of-staff"


@contextmanager
def locked(path: Path) -> Generator[State]:
    """Load the state, let the caller change it and save it, one `cos` at a time.

    Nothing is saved when the caller raises or exits.
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.with_suffix(".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state: State = {}
        if path.exists():
            state = cast("State", json.loads(path.read_text()))
        yield state
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state, indent=1, sort_keys=True))
        tmp.replace(path)


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=False).stdout


def origin_repo() -> str | None:
    """Read OWNER/NAME from the origin remote, so ack and dismiss need no network."""
    found = re.search(
        r"[:/]([^/:]+/[^/]+?)(?:\.git)?/?$", git("remote", "get-url", "origin").strip()
    )
    return found.group(1) if found else None


def scan(repo: str, path: Path, now: datetime, *, show_all: bool) -> Report:
    """Fetch without holding the state, so a slow scan never blocks or undoes a dismiss."""
    with locked(path) as state:
        report = begin(repo, state, now)
        old = state.get("baseline")
        dismissed = live_dismissals(state, now)
    me = gh("api", "user", "-q", ".login").strip()
    prs = fetch_prs(repo, me)
    details = fetch_details(repo, [pr.number for pr in prs if pr.author == me])
    ctx = Context(me=me, old=old["items"] if old else {}, live=Live(repo, me), now=now)
    items, rows = build(prs, details, dismissed, ctx)
    with locked(path) as state:
        dismissed = live_dismissals(state, now)  # with any made while this scan fetched
        items = {number: item for number, item in items.items() if number not in dismissed}
        if state.get("latest") == report["run"]:  # else a newer scan started meanwhile
            state["pending"] = {"run": report["run"], "at": iso(now), "items": items}
    rows = {number: row for number, row in rows.items() if number in items}
    if old:
        report["events"] = events(old["items"], items, rows)
    if show_all:
        report["reviews"] = [row for row in rows.values() if row["kind"] == "review"]
        report["mine"] = [row for row in rows.values() if row["kind"] == "mine"]
        report["dismissed"] = dismissed
    return report


# Leftovers: processes an agent's command detached, which outlived it. Every
# agent command runs with one of these set, and its children inherit it.
AGENT_ENV = ("T3CODE_THREAD_ID", "CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID")
# An orphan's new parent: PID 1, or on Linux the user's systemd, a subreaper.
REAPERS = ("launchd", "systemd", "init")
STOP_GRACE = 5.0  # seconds from SIGTERM to SIGKILL
SHOWN = 4  # command lines per leftover, shortest first
SHOWN_WIDTH = 160
# Daemons built to outlive the command that started them, in an argument.
DAEMONS = ("fsmonitor--daemon",)  # git's file watcher, one per worktree
# macOS's own tools, not a ps from PATH that may lack `-E`; Linux uses procps.
PS = "/bin/ps" if sys.platform == "darwin" else "ps"
LSOF = "/usr/sbin/lsof"
HIDDEN = "cos: other processes are hidden here; run `cos orphans` outside the sandbox"


@dataclass(frozen=True)
class Process:
    pid: int
    ppid: int
    uid: int
    age: int  # seconds
    args: str

    @property
    def name(self) -> str:
        return Path(self.args.split(maxsplit=1)[0]).name if self.args else "?"


class Leftover(TypedDict):
    thread: str | None
    session: str | None
    cwd: str | None
    name: str
    pids: list[int]
    age: str
    commands: list[str]  # its processes' and their children's, shortest first


def seconds(etime: str) -> int:
    """`ps` elapsed time, [[dd-]hh:]mm:ss, in seconds."""
    days, _, clock = etime.rpartition("-")
    hours, minutes, secs = ([0, 0] + [int(part) for part in clock.split(":")])[-3:]
    return ((int(days or 0) * 24 + hours) * 60 + minutes) * 60 + secs


def processes() -> dict[int, Process]:
    out = subprocess.run(
        [PS, "-A", "-ww", "-o", "pid=,ppid=,uid=,etime=,args="],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    table: dict[int, Process] = {}
    for line in out.splitlines():
        pid, ppid, uid, etime, *args = line.split(maxsplit=4)
        table[int(pid)] = Process(int(pid), int(ppid), int(uid), seconds(etime), "".join(args))
    return table


def hidden(table: dict[int, Process], uid: int) -> bool:
    """Inside a sandbox: macOS shows my other processes as `(name)`, bwrap hides them."""
    mine = [proc for proc in table.values() if proc.uid == uid]
    masked = sum(proc.args.startswith("(") for proc in mine)
    init = table.get(1)
    return 2 * masked > len(mine) or (init is not None and init.name == "bwrap")


def orphaned(proc: Process, table: dict[int, Process]) -> bool:
    parent = table.get(proc.ppid)
    return proc.ppid == 1 or (parent is not None and parent.name in REAPERS)


def agent_env(pids: list[int], table: dict[int, Process]) -> dict[int, dict[str, str]]:
    found: dict[int, dict[str, str]] = {}
    if sys.platform == "linux":
        for pid in pids:
            try:
                raw = Path(f"/proc/{pid}/environ").read_bytes()
            except OSError:
                continue
            pairs = (entry.decode(errors="replace").partition("=") for entry in raw.split(b"\0"))
            found[pid] = {key: value for key, _, value in pairs if key in AGENT_ENV}
        return found
    # macOS: `ps -E` appends the environment to the command line.
    out = subprocess.run(
        [PS, "-E", "-ww", "-o", "pid=,command=", "-p", ",".join(map(str, pids))],
        capture_output=True,
        text=True,
        check=False,
    ).stdout
    for line in out.splitlines():
        pid, _, rest = line.strip().partition(" ")
        args = table[int(pid)].args if int(pid) in table else ""
        env = rest.removeprefix(args)  # match the environment, not an argument
        found[int(pid)] = {
            key: match.group(1)
            for key in AGENT_ENV
            if (match := re.search(rf"(?:^|\s){key}=(\S+)", env))
        }
    return found


def cwds(pids: list[int]) -> dict[int, str]:
    if sys.platform == "linux":
        found: dict[int, str] = {}
        for pid in pids:
            try:
                found[pid] = str(Path(f"/proc/{pid}/cwd").readlink())
            except OSError:
                continue
        return found
    out = subprocess.run(
        [LSOF, "-a", "-d", "cwd", "-Fpn", "-p", ",".join(map(str, pids))],
        capture_output=True,
        text=True,
        check=False,
    ).stdout
    found, pid = {}, 0
    for line in out.splitlines():
        if line.startswith("p"):
            pid = int(line[1:])
        elif line.startswith("n"):
            found[pid] = line[1:]
    return found


def leftovers(
    table: dict[int, Process],
    envs: dict[int, dict[str, str]],
    dirs: dict[int, str],
    now: datetime,
) -> list[Leftover]:
    """Group agent-started orphans by owner, directory and program, oldest first.

    A group's age is its newest process's, so one that just crossed min-age shows
    even beside older ones.
    """
    groups: dict[tuple[str | None, str | None, str | None, str], list[Process]] = {}
    for pid, env in envs.items():
        if env and pid in table:
            thread = env.get("T3CODE_THREAD_ID")
            session = env.get("CLAUDE_CODE_SESSION_ID") or env.get("CODEX_THREAD_ID")
            key = (thread, session, dirs.get(pid), table[pid].name)
            groups.setdefault(key, []).append(table[pid])
    found = [
        Leftover(
            thread=thread,
            session=session,
            cwd=cwd,
            name=name,
            pids=sorted(proc.pid for proc in procs),
            age=ago(now - timedelta(seconds=min(proc.age for proc in procs)), now),
            commands=sorted(
                {table[pid].args[:SHOWN_WIDTH] for pid in descendants(procs, table)},
                key=lambda command: (len(command), command),
            )[:SHOWN],
        )
        for (thread, session, cwd, name), procs in groups.items()
    ]
    oldest = {pid: proc.age for pid, proc in table.items()}
    return sorted(found, key=lambda left: -max(oldest[pid] for pid in left["pids"]))


def candidates(table: dict[int, Process], uid: int, min_age: timedelta) -> list[int]:
    return sorted(
        pid
        for pid, proc in table.items()
        if proc.uid == uid
        and pid != 1
        and not any(daemon in proc.args for daemon in DAEMONS)
        and proc.age >= min_age.total_seconds()
        and orphaned(proc, table)
    )


def descendants(roots: Iterable[int | Process], table: dict[int, Process]) -> list[int]:
    children: dict[int, list[int]] = {}
    for proc in table.values():
        children.setdefault(proc.ppid, []).append(proc.pid)
    found, todo = [], [root if isinstance(root, int) else root.pid for root in roots]
    while todo:
        pid = todo.pop()
        found.append(pid)
        todo.extend(children.get(pid, []))
    return found


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def signal_all(pids: list[int], sig: int) -> None:
    for pid in pids:
        with suppress(ProcessLookupError, PermissionError):
            os.kill(pid, sig)


def stop(pids: list[int]) -> dict[str, list[int]]:
    """SIGTERM, then SIGKILL what is left after the grace period."""
    signal_all(pids, signal.SIGTERM)
    deadline = time.monotonic() + STOP_GRACE
    while any(map(alive, pids)) and time.monotonic() < deadline:
        time.sleep(0.2)
    signal_all([pid for pid in pids if alive(pid)], signal.SIGKILL)
    time.sleep(0.2)
    survived = [pid for pid in pids if alive(pid)]
    return {"stopped": [pid for pid in pids if pid not in survived], "survived": survived}


def unseen(found: list[Leftover], path: Path) -> list[Leftover]:
    """Leftovers with a PID the last call did not see; remember the current PIDs."""
    seen: set[int] = set()
    with suppress(OSError, ValueError):
        seen = set(json.loads(path.read_text()))
    current = sorted(pid for left in found for pid in left["pids"])
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(current))
    return [left for left in found if not set(left["pids"]) <= seen]


def orphans(
    min_age: timedelta, kill: list[int] | None, now: datetime, seen: Path | None = None
) -> dict[str, Any]:
    if sys.platform not in ("darwin", "linux"):
        sys.exit(f"cos: orphans supports macOS and Linux, not {sys.platform}")
    try:
        table, uid = processes(), os.getuid()
    except OSError:  # the macOS sandbox may refuse to run ps at all
        sys.exit(HIDDEN)
    if hidden(table, uid):
        sys.exit(HIDDEN)
    # --kill checks orphan and environment only, whatever --min-age listed it.
    pids = candidates(table, uid, timedelta(0) if kill else min_age)
    envs = agent_env(pids, table) if pids else {}
    agents = [pid for pid, env in envs.items() if env]
    found = leftovers(table, envs, cwds(agents) if agents else {}, now)
    if kill is None:
        return {"leftovers": unseen(found, seen) if seen else found}
    listed = {pid for left in found for pid in left["pids"]}
    gone = sorted(set(kill) - set(table))  # exited since they were listed
    if unknown := sorted(set(kill) - listed - set(gone)):
        sys.exit(f"cos: not a leftover agent process, so left alone: {unknown}")
    return stop(descendants([pid for pid in kill if pid in table], table)) | {"gone": gone}


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        prog="cos", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--repo", help="OWNER/NAME; default: the current checkout's")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("scan").add_argument("--all", action="store_true")
    commands.add_parser("ack").add_argument("run")
    skip = commands.add_parser("dismiss")
    skip.add_argument("pr", type=int)
    skip.add_argument("--days", type=int, default=7)
    skip.add_argument("--reason", default="")
    left = commands.add_parser("orphans")
    left.add_argument("--min-age", type=int, default=60, metavar="MINUTES")
    left.add_argument("--new", action="store_true", help="only those not listed before")
    left.add_argument("--kill", type=int, nargs="+", metavar="PID")
    args = parser.parse_args(argv)

    now = datetime.now(UTC).replace(microsecond=0)
    if args.command == "orphans":
        seen = home("XDG_STATE_HOME", ".local/state") / "orphans.json" if args.new else None
        print(json.dumps(orphans(timedelta(minutes=args.min_age), args.kill, now, seen), indent=1))
        return
    repo: str | None = args.repo or origin_repo()
    if not repo:
        sys.exit("cos: no origin remote here; pass --repo OWNER/NAME")
    path = home("XDG_STATE_HOME", ".local/state") / (repo.replace("/", "__") + ".json")
    if args.command == "scan":
        try:
            print(json.dumps(scan(repo, path, now, show_all=args.all), indent=1))
        except GhError as error:
            sys.exit(f"cos: gh failed: {error}")
        return
    with locked(path) as state:
        if args.command == "ack":
            ack(state, args.run)
        else:
            dismiss(state, args.pr, args.days, args.reason, now)


if __name__ == "__main__":
    main()
