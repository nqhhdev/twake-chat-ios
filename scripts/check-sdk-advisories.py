#!/usr/bin/env python3
import datetime
import json
import os
import re
import subprocess
import sys

SDK = "matrix-org/matrix-rust-sdk"
PIN = "Packages/MatrixData/matrix-rust-sdk.json"
MANIFEST = "Packages/MatrixData/Package.swift"
RESOLVED = "Packages/MatrixData/Package.resolved"
PACKAGE = "matrix-rust-components-swift"
LABELS = "area:sdk,area:security"
DEADLINE_DAYS = {"critical": 7, "high": 7, "medium": 30, "low": 30}
START = "<!-- sdk-advisory:{} -->"
END = "<!-- /sdk-advisory -->"
UPDATE_STEPS = (
    f"Steps: in {PIN} set components to the pinned version, sdk_commit to the matrix-rust-sdk commit named in "
    f"https://github.com/matrix-org/{PACKAGE}/releases for that version, and sdk_release to the newest "
    f"matrix-sdk-X.Y.Z tag that commit contains (`gh api repos/{SDK}/compare/matrix-sdk-X.Y.Z...<commit> "
    "--jq .behind_by` prints 0). Then run scripts/check-sdk-advisories.py --dry-run"
)


class Undecided(Exception):
    pass


def version(text):
    if not re.fullmatch(r"\d+(\.\d+){0,2}", text):
        raise Undecided("unreadable version")
    parts = [int(part) for part in text.split(".")]
    return tuple(parts + [0] * (3 - len(parts)))


def in_range(release, text):
    matches = True
    starts_later = False
    for constraint in text.split(","):
        found = re.fullmatch(r"\s*(<=|>=|<|>|=)?\s*([0-9.]+)\s*", constraint)
        if not found:
            raise Undecided("unreadable version range")
        operator, bound = found.group(1) or "=", version(found.group(2))
        matches &= {
            "<": release < bound,
            "<=": release <= bound,
            ">": release > bound,
            ">=": release >= bound,
            "=": release == bound,
        }[operator]
        starts_later |= (
            (operator == ">" and release <= bound) or (operator in (">=", "=") and release < bound)
        )
    if starts_later:
        raise Undecided(
            "has a range that starts above sdk_release, and the pinned commit can already hold that code: "
            "check the commit by hand"
        )
    return matches


def read(root, path):
    with open(os.path.join(root, path), encoding="utf-8") as file:
        return file.read()


def load_pin(root):
    try:
        pin = json.loads(read(root, PIN))
        manifest = re.search(PACKAGE + r'",\s*exact:\s*"([^"]+)"', read(root, MANIFEST))
        resolved = [
            entry["state"].get("version")
            for entry in json.loads(read(root, RESOLVED))["pins"]
            if entry["identity"] == PACKAGE
        ]
        if not manifest or resolved != [manifest.group(1)]:
            raise Undecided(f"{MANIFEST} and {RESOLVED} do not pin the same exact version")
        if pin["components"] != manifest.group(1):
            raise Undecided(
                f"{PIN} describes components {pin['components']}, but the pinned package is {manifest.group(1)}. "
                + UPDATE_STEPS
            )
        if not re.fullmatch(r"[0-9a-f]{40}", pin["sdk_commit"]) or not pin["crates"]:
            raise Undecided(f"{PIN} needs a full sdk_commit and a list of crates")
        pin["release"] = version(pin["sdk_release"])
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise Undecided(f"cannot read the pin: {error!r}")
    return pin


def gh(*arguments):
    result = subprocess.run(["gh", *arguments], capture_output=True, text=True)
    if result.returncode != 0:
        raise Undecided(f"gh {arguments[0]} failed: {result.stderr.strip()[:300]}")
    return result.stdout


def api_list(path):
    try:
        pages = json.loads(gh("api", "--paginate", "--slurp", path))
        return [item for page in pages for item in page]
    except (ValueError, TypeError):
        raise Undecided("GitHub did not answer with a list")


def assess(advisory, pin):
    ghsa = advisory.get("ghsa_id")
    if not isinstance(ghsa, str) or not re.fullmatch(r"GHSA(-[0-9a-z]{4}){3}", ghsa):
        raise Undecided("an advisory has no readable GHSA id")
    if advisory.get("withdrawn_at"):
        return None
    crates, problems = [], []
    for entry in advisory.get("vulnerabilities") or []:
        try:
            name = entry["package"]["name"].strip()
            if name not in pin["crates"]:
                raise Undecided(f"names a crate that is not listed in {PIN}")
            if in_range(pin["release"], entry["vulnerable_version_range"]):
                crates.append(name)
        except (KeyError, TypeError, AttributeError):
            problems.append("has an unreadable vulnerability entry")
        except Undecided as error:
            problems.append(str(error))
    if not crates:
        if problems or not advisory.get("vulnerabilities"):
            raise Undecided(f"{ghsa}: {problems[0] if problems else 'lists no vulnerable crate'}")
        return None
    found = {"ghsa": ghsa, "crates": sorted(set(crates)), "doubt": None}
    severity = advisory.get("severity")
    if severity not in list(DEADLINE_DAYS):
        severity = "unknown"
        found["doubt"] = f"{ghsa}: affects the pin, but its severity is unreadable"
    try:
        published = datetime.datetime.strptime(advisory["published_at"], "%Y-%m-%dT%H:%M:%SZ").date()
        due = published + datetime.timedelta(days=DEADLINE_DAYS.get(severity, min(DEADLINE_DAYS.values())))
    except (KeyError, TypeError, ValueError):
        published = due = "unknown"
        found["doubt"] = f"{ghsa}: affects the pin, but its publication date is unreadable"
    return {**found, "severity": severity, "published": published, "due": due}


def title(found):
    return f"SDK advisory {found['ghsa']} affects the pinned matrix-rust-sdk"


def section(found, pin):
    return "\n".join(
        [
            START.format(found["ghsa"]),
            f"Advisory: https://github.com/{SDK}/security/advisories/{found['ghsa']}",
            "",
            f"- Severity: {found['severity']}",
            f"- Published: {found['published']}",
            f"- Fix merged by: {found['due']} (ADR 0045)",
            f"- Affected crates: {', '.join(found['crates'])}",
            f"- Pinned: {PACKAGE} {pin['components']}, matrix-rust-sdk {pin['sdk_release']} "
            f"(commit {pin['sdk_commit'][:8]})",
            "",
            "If no Swift release carries the fix in time, record the exposure here; the owner decides.",
            END,
        ]
    )


def report(found, pin, repository):
    issues = api_list(f"repos/{repository}/issues?state=all&creator=github-actions%5Bbot%5D&per_page=100")
    marker = START.format(found["ghsa"])
    wanted = section(found, pin)
    for issue in issues:
        body = (issue.get("body") or "").replace("\r\n", "\n")
        if "pull_request" in issue or marker not in body:
            continue
        before, _, rest = body.partition(marker)
        _, ended, after = rest.partition(END)
        updated = before + wanted + (after if ended else "\n" + rest)
        if updated == body:
            print(f"{found['ghsa']}: issue #{issue['number']} is up to date")
        else:
            gh("issue", "edit", str(issue["number"]), "--repo", repository, "--body", updated)
            print(f"{found['ghsa']}: updated issue #{issue['number']}")
        return
    gh(
        "issue", "create", "--repo", repository,
        "--title", title(found), "--body", wanted, "--label", LABELS,
    )
    print(f"{found['ghsa']}: opened an issue")


def main(arguments):
    dry_run = "--dry-run" in arguments
    rest = [argument for argument in arguments if argument != "--dry-run"]
    if len(rest) > 1:
        print("usage: check-sdk-advisories.py [--dry-run] [ROOT]", file=sys.stderr)
        return 2
    root = rest[0] if rest else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    problems = []
    try:
        repository = os.environ.get("GITHUB_REPOSITORY", "")
        if not dry_run and not repository:
            raise Undecided("GITHUB_REPOSITORY is not set")
        pin = load_pin(root)
        advisories = api_list(f"repos/{SDK}/security-advisories?per_page=100")
        if not advisories:
            raise Undecided("the advisory list is empty")
        affecting = []
        for advisory in advisories:
            try:
                found = assess(advisory, pin)
            except Undecided as error:
                problems.append(str(error))
                continue
            except (AttributeError, KeyError, TypeError):
                problems.append("an advisory is not in the expected shape")
                continue
            if found:
                affecting.append(found)
                if found["doubt"]:
                    problems.append(found["doubt"])
        print(
            f"Read {len(advisories)} advisories against matrix-rust-sdk {pin['sdk_release']} "
            f"({PACKAGE} {pin['components']}): {len(affecting)} affect the pin."
        )
        for found in affecting:
            print(f"{found['ghsa']}: {found['severity']}, fix by {found['due']}")
            if not dry_run:
                try:
                    report(found, pin, repository)
                except Undecided as error:
                    problems.append(f"{found['ghsa']}: {error}")
    except Undecided as error:
        problems.append(str(error))
    for problem in problems:
        print(f"SDK advisory watch (ADR 0045): cannot decide: {problem}", file=sys.stderr)
    return 2 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
