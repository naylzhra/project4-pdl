#!/usr/bin/env python3
"""Convert dated IMDb rating snapshots to valid-time tuples.

A rating observed in one snapshot is taken to hold until the next snapshot:
[snapshot, next snapshot), but for at most --max-hold-days: archived snapshots are
sparse before mid-2022, and a rating is not claimed for long unobserved stretches.
The rating in the newest snapshot is still current, so its period ends at 'infinity'. This is a step-wise assumption: the exact day of a
change between two snapshots is unknown, and nothing is claimed before the first
snapshot. A film missing from a snapshot has no rating during that period.

Standard library only.
"""
from __future__ import annotations

import argparse
import csv
import json
from collections import Counter
from datetime import date, timedelta
from decimal import Decimal, InvalidOperation
from pathlib import Path


def read_csv(path):
    with path.open(encoding="utf-8-sig", newline="") as handle:
        yield from csv.DictReader(handle)


MAX_HOLD_DAYS = 100


def load_movies(paths):
    movies = {}
    for path in paths:
        for row in read_csv(path):
            movies.setdefault(row["movie_id"], (row["title"], row["release_year"]))
    return movies


def load_snapshots(path):
    """Return {snapshot_date: {movie_id: rating}}, validating every row."""
    snapshots = {}
    for row in read_csv(path):
        try:
            day = date.fromisoformat(row["snapshot_date"])
            rating = Decimal(row["rating"])
            valid = (1 <= rating <= 10 and rating == round(rating, 1)
                     and int(row["num_votes"]) > 0)
        except (ValueError, InvalidOperation):
            valid = False
        if not valid:
            raise ValueError(f"Invalid rating observation: {row}")
        films = snapshots.setdefault(day, {})
        if row["movie_id"] in films:
            raise ValueError(f"Duplicate observation: {row}")
        films[row["movie_id"]] = rating
    if not snapshots:
        raise ValueError("No rating observations")
    return snapshots


def to_periods(snapshots, max_hold_days=MAX_HOLD_DAYS):
    """One tuple per observation; equal adjacent ratings are coalesced."""
    days = sorted(snapshots)
    hold = timedelta(days=max_hold_days)
    ends = [min(following, day + hold).isoformat() for day, following in zip(days, days[1:])]
    ends.append("infinity")
    last = {}
    periods = []
    for day, end in zip(days, ends):
        start = day.isoformat()
        for movie_id, rating in snapshots[day].items():
            previous = last.get(movie_id)
            if previous and previous[1] == rating and previous[3] == start:
                previous[3] = end
                continue
            last[movie_id] = [movie_id, rating, start, end]
            periods.append(last[movie_id])
    return sorted(periods, key=lambda r: (r[0], r[2]))


def write_csv(path, header, rows):
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(rows)


def preprocess(raw, movie_files, out, max_hold_days=MAX_HOLD_DAYS):
    movies = load_movies(movie_files)
    # Films dropped from movies.csv since the snapshots were fetched are ignored.
    snapshots = {day: {m: r for m, r in films.items() if m in movies}
                 for day, films in load_snapshots(raw).items()}
    periods = to_periods(snapshots, max_hold_days)
    if not periods:
        raise ValueError("No rating belongs to a known film; previous output kept")
    rated = {row[0] for row in periods}
    unrated = sorted(movies.keys() - rated)
    observations = sum(len(films) for films in snapshots.values())
    per_film = Counter(row[0] for row in periods)
    distinct = Counter(movie_id for movie_id, _ in {(row[0], row[1]) for row in periods})
    days = sorted(snapshots)
    gaps = [[(a + timedelta(days=max_hold_days)).isoformat(), b.isoformat()]
            for a, b in zip(days, days[1:]) if (b - a).days > max_hold_days]

    out.mkdir(parents=True, exist_ok=True)
    write_csv(out / "movies.csv", ["movie_id", "title", "release_year", "netflix_id"],
              ((m, *movies[m], "") for m in sorted(rated)))
    write_csv(out / "rating_history.csv", ["movie_id", "rating", "valid_from", "valid_to"], periods)
    write_csv(out / "rejected.csv", ["movie_id", "title", "release_year", "reason"],
              ((m, *movies[m], "no_rating_in_any_snapshot") for m in unrated))
    summary = {
        "snapshots": len(snapshots),
        "first_snapshot": min(snapshots).isoformat(), "last_snapshot": max(snapshots).isoformat(),
        "max_hold_days": max_hold_days, "unobserved_intervals": gaps,
        "films_requested": len(movies), "films_rated": len(rated), "films_without_rating": len(unrated),
        "observations": observations, "periods": len(periods),
        "observations_merged": observations - len(periods),
        "films_with_rating_change": sum(n > 1 for n in distinct.values()),
        "max_periods_per_film": max(per_film.values()),
        "current_periods": sum(row[3] == "infinity" for row in periods),
        "source": raw.name,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    return summary


def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--raw", type=Path, required=True, help="rating_snapshots.csv")
    p.add_argument("--movies", type=Path, nargs="+", required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--max-hold-days", type=int, default=MAX_HOLD_DAYS,
                   help="longest time a rating is assumed to hold without a new snapshot")
    args = p.parse_args()
    if args.max_hold_days < 1:
        p.error("--max-hold-days must be positive")
    try:
        print(json.dumps(preprocess(args.raw, args.movies, args.out, args.max_hold_days), indent=2))
    except (ValueError, OSError, KeyError) as error:
        p.exit(1, f"Preprocessing failed: {error}\n")


if __name__ == "__main__":
    main()
