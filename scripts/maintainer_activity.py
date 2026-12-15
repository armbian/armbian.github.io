#!/usr/bin/env python3
"""Add GitHub avatar and days since last Armbian org activity to maintainers.

Usage: maintainer_activity.py ZOHO_RESPONSE.json PREVIOUS_MAINTAINERS.json OUTPUT.json
Token: GH_TOKEN environment variable.

GraphQL contribution calendars give activity of the last year for all
maintainers in parallel batches. Older activity comes from the
Last_activity date in the previous output. Search API is the fallback
for maintainers without that date.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timezone

API = "https://api.github.com"
ORG = "armbian"
BATCH = 10
TOKEN = os.environ["GH_TOKEN"]


def warn(msg):
    print(f"::warning::{msg}", flush=True)


def request(url, body=None, retries=5):
    """Return (status, headers, json). Wait out rate limits and retry 5xx."""
    headers = {
        "Authorization": f"Bearer {TOKEN}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "armbian-maintainer-activity",
        "X-Github-Next-Global-ID": "1",
    }
    data = json.dumps(body).encode() if body is not None else None
    for attempt in range(retries):
        req = urllib.request.Request(url, data=data, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.status, r.headers, json.load(r)
        except urllib.error.HTTPError as e:
            if e.code in (403, 429):
                if e.headers.get("Retry-After"):
                    wait = int(e.headers["Retry-After"])
                elif e.headers.get("X-RateLimit-Remaining") == "0":
                    wait = max(int(e.headers["X-RateLimit-Reset"]) - int(time.time()), 0) + 1
                else:
                    wait = 10 * 2 ** attempt
                print(f"Rate limited, waiting {wait}s", file=sys.stderr, flush=True)
                time.sleep(wait)
                continue
            if e.code == 422:
                return e.code, e.headers, None
            if e.code < 500:
                raise
        except (urllib.error.URLError, TimeoutError) as e:
            print(f"Request failed: {e}", file=sys.stderr, flush=True)
        time.sleep(5 * 2 ** attempt)
    raise RuntimeError(f"Retries exhausted: {url}")


def graphql(query, variables):
    _, _, res = request(f"{API}/graphql", {"query": query, "variables": variables})
    return res


def calendar_batch(org_id, users):
    """Return {user: (avatar, last_date or None)} for users GitHub knows."""
    fields = "".join(
        f' u{i}: user(login: {json.dumps(u)}) {{ avatarUrl'
        f' contributionsCollection(organizationID: $org) {{ contributionCalendar'
        f' {{ weeks {{ contributionDays {{ date contributionCount }} }} }} }} }}'
        for i, u in enumerate(users)
    )
    res = graphql(f"query($org: ID!) {{{fields} }}", {"org": org_id})
    data = res.get("data") or {}
    out = {}
    for i, u in enumerate(users):
        node = data.get(f"u{i}")
        if not node:
            continue
        days = [d["date"] for w in node["contributionsCollection"]["contributionCalendar"]["weeks"]
                for d in w["contributionDays"] if d["contributionCount"] > 0]
        out[u] = (node["avatarUrl"], max(days) if days else None)
    return out


def search_last_date(user):
    """Latest commit or issue/PR date in the org, None if none. Slow: Search API."""
    dates = []
    for kind, sort, key in (("commits", "author-date", None), ("issues", "created", "created_at")):
        status, _, res = request(
            f"{API}/search/{kind}?q=author:{user}+org:{ORG}&sort={sort}&order=desc&per_page=1")
        if status == 422 or not res or not res.get("items"):
            continue
        item = res["items"][0]
        dates.append((item[key] if key else item["commit"]["author"]["date"])[:10])
    return max(dates) if dates else None


def main():
    zoho_file, previous_file, output_file = sys.argv[1:4]
    today = datetime.now(timezone.utc).date()

    # Last_activity: "YYYY-MM-DD", or null when search found no activity at all.
    cache = {}
    try:
        with open(previous_file) as f:
            for m in json.load(f):
                if "Last_activity" in m:
                    cache[(m.get("Github") or "").rstrip("/").rsplit("/", 1)[-1]] = m["Last_activity"]
    except (OSError, ValueError) as e:
        warn(f"No previous maintainers data, activity cache is empty: {e}")

    rows = []
    with open(zoho_file) as f:
        for row in json.load(f)["data"]:
            row = {k: row.get(k) for k in
                   ("First_Name", "Last_Name", "Github", "Team", "Maintaining", "Your_core_competences")}
            user = (row["Github"] or "").rstrip("/").rsplit("/", 1)[-1]
            if not user or user in ("null", "."):
                warn(f"Skipping maintainer '{row['First_Name'] or ''} {row['Last_Name'] or ''}'"
                     " - no GitHub profile set")
                continue
            rows.append((user, row))

    org_id = graphql("{ organization(login: \"%s\") { id } }" % ORG, {})["data"]["organization"]["id"]
    users = sorted({u for u, _ in rows})
    batches = [users[i:i + BATCH] for i in range(0, len(users), BATCH)]
    found = {}
    with ThreadPoolExecutor(len(batches)) as pool:
        for future, batch in zip([pool.submit(calendar_batch, org_id, b) for b in batches], batches):
            try:
                found.update(future.result())
            except Exception as e:
                warn(f"GraphQL lookup failed for {', '.join(batch)}: {e}")

    out = []
    for user, row in rows:
        avatar, last = found.get(user, ("", None))
        if user not in found:
            warn(f"Could not fetch avatar for {user}")
        source = "calendar"
        if last is None and user in cache:
            last, source = cache[user], "cache"
        elif last is None:
            try:
                last, source = search_last_date(user), "search"
            except Exception as e:
                warn(f"Lookup failed for {user}, skipping activity data: {e}")
                source = None
        days = (today - date.fromisoformat(last)).days if last else -1
        print(f"{user}: {days} days ({source})", flush=True)

        if not row["First_Name"] and row["Last_Name"]:
            row["First_Name"] = row["Last_Name"]
        del row["Last_Name"]
        row.update(Avatar=avatar, Days_since_last_activity=days)
        if source:
            row["Last_activity"] = last
        out.append(row)

    with open(output_file, "w") as f:
        json.dump(out, f, indent=2)
        f.write("\n")
    print(f"Fetched {len(out)} maintainers.")


if __name__ == "__main__":
    main()
