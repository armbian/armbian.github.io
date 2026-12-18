#!/usr/bin/env python3
"""Add GitHub avatar and days since last Armbian org activity to maintainers.

Usage: maintainer_activity.py ZOHO_RESPONSE.json PREVIOUS_MAINTAINERS.json OUTPUT.json
Token: GH_TOKEN environment variable.

Activity is the latest of two sources:
- GraphQL org contribution calendar of the last year, fetched in parallel batches.
  It counts reviews, but not commits from authors outside the org.
- Search API for commits and issues/PRs. It is slow (30 calls a minute), so
  its result is cached in the previous output (Search_activity, Search_date).
  Each run searches the maintainers without cache, then refreshes the oldest.
The output keeps the latest date a run saw (Last_activity): the calendar
forgets a review after one year.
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
REFRESH = 12  # cached searches to refresh per run
SEARCH_INTERVAL = 2.1  # seconds, stays under 30 search calls a minute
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


def graphql(query, variables, retries=5):
    """Return the data of a GraphQL call. GitHub reports errors with HTTP 200:
    wait out a rate limit, and retry any other error. Only NOT_FOUND (an
    unknown user) is a valid partial result: its alias is null in the data."""
    def unknown_user(e, data):
        # NOT_FOUND on a top-level user alias whose data is null. A nested
        # NOT_FOUND is a failed field of a known user: no valid result.
        path = e.get("path") or []
        return e.get("type") == "NOT_FOUND" and len(path) == 1 and path[0] in data and data[path[0]] is None

    errors = []
    for attempt in range(retries):
        _, headers, res = request(f"{API}/graphql", {"query": query, "variables": variables})
        errors = (res or {}).get("errors") or []
        if any(e.get("type") == "RATE_LIMITED" for e in errors):
            reset = headers.get("X-RateLimit-Reset")
            wait = max(int(reset) - int(time.time()), 0) + 1 if reset else 60 * 2 ** attempt
            print(f"GraphQL rate limited, waiting {wait}s", file=sys.stderr, flush=True)
            time.sleep(wait)
            continue
        data = (res or {}).get("data")
        if data and all(unknown_user(e, data) for e in errors):
            return data
        print(f"GraphQL error, retrying: {errors}", file=sys.stderr, flush=True)
        time.sleep(5 * 2 ** attempt)
    raise RuntimeError(f"GraphQL failed: {errors}")


def calendar_batch(org_id, users):
    """Return {user: (avatar, last_date or None)} for users GitHub knows."""
    fields = "".join(
        f' u{i}: user(login: {json.dumps(u)}) {{ avatarUrl'
        f' contributionsCollection(organizationID: $org) {{ contributionCalendar'
        f' {{ weeks {{ contributionDays {{ date contributionCount }} }} }} }} }}'
        for i, u in enumerate(users)
    )
    data = graphql(f"query($org: ID!) {{{fields} }}", {"org": org_id})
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
    """Latest commit or issue/PR date in the org, None if none.
    Raise on a rejected or incomplete search: only a complete result goes to the cache."""
    dates = []
    for kind, sort, key in (("commits", "author-date", None), ("issues", "created", "created_at")):
        time.sleep(SEARCH_INTERVAL)
        status, _, res = request(
            f"{API}/search/{kind}?q=author:{user}+org:{ORG}&sort={sort}&order=desc&per_page=1")
        if status == 422:
            raise RuntimeError(f"{kind} search rejected the query (unknown user?)")
        if not res or res.get("incomplete_results"):
            raise RuntimeError(f"{kind} search is incomplete")
        if not res.get("items"):
            continue
        item = res["items"][0]
        dates.append((item[key] if key else item["commit"]["author"]["date"])[:10])
    return max(dates) if dates else None


def main():
    zoho_file, previous_file, output_file = sys.argv[1:4]
    today = datetime.now(timezone.utc).date()

    # user: (Search_activity, Search_date). Search_activity is null when search found nothing.
    cache = {}
    # user: Last_activity, the latest date a run saw. The calendar forgets after one year.
    seen = {}
    try:
        with open(previous_file) as f:
            for m in json.load(f):
                user = (m.get("Github") or "").rstrip("/").rsplit("/", 1)[-1].lower()
                if m.get("Search_date"):
                    cache[user] = (m.get("Search_activity"), m["Search_date"])
                if m.get("Last_activity"):
                    seen[user] = m["Last_activity"]
    except (OSError, ValueError) as e:
        warn(f"No previous maintainers data, search cache is empty: {e}")

    rows = []
    with open(zoho_file) as f:
        for row in json.load(f)["data"]:
            row = {k: row.get(k) for k in
                   ("First_Name", "Last_Name", "Github", "Team", "Maintaining", "Your_core_competences")}
            user = (row["Github"] or "").rstrip("/").rsplit("/", 1)[-1].lower()
            if not user or user in ("null", "."):
                warn(f"Skipping maintainer '{row['First_Name'] or ''} {row['Last_Name'] or ''}'"
                     " - no GitHub profile set")
                continue
            rows.append((user, row))

    org_id = graphql("{ organization(login: \"%s\") { id } }" % ORG, {})["organization"]["id"]
    users = sorted({u for u, _ in rows})
    batches = [users[i:i + BATCH] for i in range(0, len(users), BATCH)]
    found = {}
    with ThreadPoolExecutor(len(batches)) as pool:
        for future, batch in zip([pool.submit(calendar_batch, org_id, b) for b in batches], batches):
            try:
                found.update(future.result())
            except Exception as e:
                # No output: without the calendar, an active reviewer looks inactive.
                sys.exit(f"::error::GraphQL lookup failed for {', '.join(batch)}: {e}")

    # Search all maintainers without cache, then the oldest cache entries.
    must = [u for u in users if u not in cache]
    rest = sorted((u for u in users if u in cache), key=lambda u: cache[u][1])
    searched = {}
    for user in must + rest[:REFRESH]:
        try:
            searched[user] = (search_last_date(user), today.isoformat())
        except Exception as e:
            warn(f"Search failed for {user}: {e}")
    print(f"Searched {len(searched)} maintainers.", flush=True)

    out = []
    for user, row in rows:
        avatar, calendar = found.get(user, ("", None))
        if user not in found:
            warn(f"Could not fetch avatar for {user}")
        search, search_date = searched.get(user) or cache.get(user, (None, None))
        last = max(filter(None, (calendar, search, seen.get(user))), default=None)
        days = (today - date.fromisoformat(last)).days if last else -1
        print(f"{user}: {days} days (calendar {calendar}, search {search} of {search_date})", flush=True)

        if not row["First_Name"] and row["Last_Name"]:
            row["First_Name"] = row["Last_Name"]
        del row["Last_Name"]
        row.update(Avatar=avatar, Days_since_last_activity=days)
        if last:
            row.update(Last_activity=last)
        if search_date:
            row.update(Search_activity=search, Search_date=search_date)
        out.append(row)

    with open(output_file, "w") as f:
        json.dump(out, f, indent=2)
        f.write("\n")
    print(f"Fetched {len(out)} maintainers.")


if __name__ == "__main__":
    main()
