#!/usr/bin/env python3
"""Download dated IMDb title.ratings snapshots and keep the project's films.

IMDb publishes only the current ratings, so past values come from the copies of
https://datasets.imdbws.com/title.ratings.tsv.gz archived by the Wayback Machine:
the first usable capture of every month plus the most recent one.

Output in --out:
  snapshots/<timestamp>.tsv.gz  full dumps (gitignored, reused on the next run)
  rating_snapshots.csv     snapshot_date,movie_id,rating,num_votes for project films
  source.json              origin and checksum of every snapshot

Standard library only.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import json
import re
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from pathlib import Path

SOURCE = "https://datasets.imdbws.com/title.ratings.tsv.gz"
CDX = "https://web.archive.org/cdx/search/cdx"


def get(url, attempts=5):
    for attempt in range(1, attempts + 1):
        try:
            with urllib.request.urlopen(url, timeout=180) as response:
                return response.read(), response.geturl()
        except (urllib.error.URLError, OSError) as error:
            if attempt == attempts:
                raise
            print(f"  attempt {attempt} failed ({error}); retrying")
            time.sleep(15 * attempt)


def plan_captures(timestamps, first, last):
    """Candidate captures per wanted snapshot, in order of preference.

    One list per month (earliest first) plus one for the most recent capture
    (latest first). At most one capture per day is considered.
    """
    by_date = {}
    for ts in sorted(timestamps):
        day = capture_date(ts)
        if first <= day <= last:
            by_date.setdefault(day, ts)
    months = {}
    for day, ts in sorted(by_date.items()):
        months.setdefault((day.year, day.month), []).append(ts)
    plan = list(months.values())
    if plan:
        plan.append(plan[-1][::-1])
    return plan


def capture_date(ts):
    return date(int(ts[:4]), int(ts[4:6]), int(ts[6:8]))


def list_captures(first, last):
    body, _ = get(f"{CDX}?url={SOURCE}&from={first:%Y%m%d}&to={last:%Y%m%d}"
                  "&filter=statuscode:200&fl=timestamp")
    return body.decode().split()


def download(ts, target):
    """Store one capture; False if the archive serves another day's copy instead."""
    body, final_url = get(f"https://web.archive.org/web/{ts}id_/{SOURCE}")
    served = re.search(r"/web/(\d{14})", final_url)
    if not served or served.group(1)[:8] != ts[:8]:
        return False
    gzip.decompress(body)  # raises on a truncated or non-gzip file
    part = target.with_suffix(f".{ts}.part")
    part.write_bytes(body)
    part.replace(target)
    return True


def obtain(candidates, cache):
    """Timestamp of the first candidate that is cached or can be downloaded."""
    for ts in candidates:
        if (cache / f"{ts}.tsv.gz").exists():
            return ts
    for ts in candidates:
        if download(ts, cache / f"{ts}.tsv.gz"):
            print(f"{capture_date(ts)}: downloaded", flush=True)
            return ts
        print(f"{capture_date(ts)}: archive redirects elsewhere, trying next capture", flush=True)
    raise ValueError(f"No usable capture among {candidates[0]}..{candidates[-1]}")


def read_ids(paths):
    ids = set()
    for path in paths:
        with path.open(encoding="utf-8-sig", newline="") as handle:
            ids.update(row["movie_id"] for row in csv.DictReader(handle))
    return ids


def extract(path, ids):
    with gzip.open(path, "rt", encoding="utf-8") as handle:
        header = next(handle).rstrip("\n")
        if header != "tconst\taverageRating\tnumVotes":
            raise ValueError(f"Unexpected header in {path}: {header}")
        return sorted(tuple(line.rstrip("\n").split("\t")) for line in handle
                      if line.partition("\t")[0] in ids)


def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--movies", type=Path, nargs="+", required=True,
                   help="movies.csv files listing the films to keep")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--from", dest="first", type=date.fromisoformat, default=date(2018, 1, 1))
    p.add_argument("--to", dest="last", type=date.fromisoformat, default=date(2026, 12, 24))
    args = p.parse_args()

    ids = read_ids(args.movies)
    plan = plan_captures(list_captures(args.first, args.last), args.first, args.last)
    if not ids or not plan:
        p.exit(1, "No films or no archived captures in the requested range\n")
    cache = args.out / "snapshots"
    cache.mkdir(parents=True, exist_ok=True)

    # The newest capture is resolved first: a cached early capture of that month
    # must not stand in for it.
    *monthly, newest = plan
    if not (cache / f"{newest[0]}.tsv.gz").exists():
        newest = [ts for ts in newest if not (cache / f"{ts}.tsv.gz").exists()] or newest
    with ThreadPoolExecutor(max_workers=3) as pool:  # keep the load on the archive low
        chosen = set(pool.map(lambda candidates: obtain(candidates, cache), [*monthly, newest]))

    rows, sources = [], []
    for ts in sorted(chosen):
        day, target = capture_date(ts), cache / f"{ts}.tsv.gz"
        found = extract(target, ids)
        if not found:
            p.exit(1, f"{day}: none of the films has a rating; refusing to continue\n")
        rows.extend((day, *row) for row in found)
        sources.append({"snapshot_date": day.isoformat(), "wayback_timestamp": ts,
                        "sha256": hashlib.sha256(target.read_bytes()).hexdigest(),
                        "films_rated": len(found)})
        print(f"{day}: {len(found)} of {len(ids)} films rated", flush=True)

    with (args.out / "rating_snapshots.csv").open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle, lineterminator="\n")
        writer.writerow(["snapshot_date", "movie_id", "rating", "num_votes"])
        writer.writerows(rows)
    (args.out / "source.json").write_text(json.dumps({
        "source": SOURCE,
        "archive_url_pattern": f"https://web.archive.org/web/<wayback_timestamp>id_/{SOURCE}",
        "films_requested": len(ids), "snapshots": sources}, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
