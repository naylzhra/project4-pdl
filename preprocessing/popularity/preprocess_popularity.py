#!/usr/bin/env python3
"""Convert official Netflix country Top 10 weekly film observations to valid-time tuples.

Standard library only. Week is the Sunday ending an observed Monday-Sunday week.
Scope is US Films (same country as availability). No synthetic historical ranks.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import json
import re
import unicodedata
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path


@dataclass(frozen=True)
class Observation:
    title: str
    week: date
    rank: int

    @property
    def valid_from(self):
        return self.week - timedelta(days=6)

    @property
    def valid_to(self):
        return self.week + timedelta(days=1)


@dataclass(frozen=True)
class Film:
    movie_id: str
    title: str
    year: int


def normalize(title):
    value = unicodedata.normalize("NFKD", title.casefold())
    value = "".join(c for c in value if not unicodedata.combining(c))
    value = re.sub(r"['’]", "", value)
    return " ".join(re.sub(r"[^\w]+", " ", value).split())


def read_rows(path, delimiter="\t"):
    opener = gzip.open if str(path).endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8-sig", newline="") as handle:
        yield from csv.DictReader(handle, delimiter=delimiter)


def load_observations(path, first, last):
    """Validate complete weekly charts before title mapping; keep exact rank."""
    by_week_rank = {}
    duplicates = 0
    for row in read_rows(path, "," if path.suffix == ".csv" else "\t"):
        if row["country_iso2"] != "US" or row["category"] != "Films":
            continue
        week = date.fromisoformat(row["week"])
        if not first <= week <= last:
            continue
        title = row["show_title"].strip()
        rank = int(row["weekly_rank"])
        if week.weekday() != 6 or not title or not 1 <= rank <= 10:
            raise ValueError(f"Invalid Netflix observation: {row}")
        obs = Observation(title, week, rank)
        key = (week, rank)
        if key in by_week_rank:
            if by_week_rank[key] != obs:
                raise ValueError(f"Conflicting titles for {week}, rank {rank}")
            duplicates += 1
        by_week_rank[key] = obs
    if not by_week_rank:
        raise ValueError("No US Films observations in requested range")
    charts = defaultdict(list)
    for obs in by_week_rank.values():
        charts[obs.week].append(obs)
    for week, rows in charts.items():
        if {r.rank for r in rows} != set(range(1, 11)):
            raise ValueError(f"Incomplete chart for {week} (expected ranks 1–10)")
        if len({normalize(r.title) for r in rows}) != 10:
            raise ValueError(f"Duplicate title within chart for {week}")
    missing = []
    week = min(charts)
    while week <= max(charts):
        if week not in charts:
            missing.append(week.isoformat())
        week += timedelta(days=7)
    if missing:
        raise ValueError(f"Missing weekly charts: {', '.join(missing)}")
    return sorted(by_week_rank.values(), key=lambda r: (r.week, r.rank)), duplicates


def find_candidates(observations, basics):
    """Scan IMDb once; keep candidates for Netflix labels only."""
    first_year = {}
    for obs in observations:
        k = normalize(obs.title)
        first_year[k] = min(first_year.get(k, 9999), obs.week.year)
    candidates = defaultdict(dict)
    for row in read_rows(basics):
        if row["titleType"] not in {"movie", "tvMovie"}:
            continue
        if not row["startYear"].isdigit():
            continue
        year = int(row["startYear"])
        if not 1870 <= year <= 2100:
            continue
        keys = {normalize(row["primaryTitle"]), normalize(row["originalTitle"])}
        for key in keys & first_year.keys():
            if year <= first_year[key]:
                film = Film(row["tconst"], row["primaryTitle"], year)
                candidates[key][film.movie_id] = film
    return candidates


def load_votes(path, candidates):
    ids = {movie_id for films in candidates.values() for movie_id in films}
    return {r["tconst"]: int(r["numVotes"]) for r in read_rows(path)
            if r["tconst"] in ids}


def match_title(title, candidates, votes):
    films = list(candidates.get(normalize(title), {}).values())
    if not films:
        return None, "no_imdb_film_match", 0
    if len(films) == 1:
        return films[0], "unique_title", 1
    ranked = sorted(films, key=lambda f: (-votes.get(f.movie_id, 0), f.movie_id))
    best, second = ranked[:2]
    top = votes.get(best.movie_id, 0)
    # Same 10x dominance heuristic as the availability pipeline; not proof of identity.
    if top >= 100 and top >= 10 * max(1, votes.get(second.movie_id, 0)):
        return best, "vote_dominance_heuristic", len(films)
    return None, "ambiguous_imdb_title", len(films)


def coalesce(rows):
    """Merge only adjacent equal-rank intervals; preserve rank changes and gaps."""
    merged = []
    for movie_id, rank, start, end in sorted(rows, key=lambda r: (r[0], r[2], r[1])):
        if merged and merged[-1][0] == movie_id:
            prev = merged[-1]
            if start < prev[3]:
                raise ValueError(f"Overlapping observations for {movie_id}")
            if prev[1] == rank and prev[3] == start:
                merged[-1] = (movie_id, rank, prev[2], end)
                continue
        merged.append((movie_id, rank, start, end))
    return merged


def write_csv(path, header, rows):
    with path.open("w", encoding="utf-8", newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(rows)


def preprocess(raw, basics, ratings, out, first, last):
    observations, duplicates = load_observations(raw, first, last)
    candidates = find_candidates(observations, basics)
    votes = load_votes(ratings, candidates)
    matches = {title: match_title(title, candidates, votes)
               for title in sorted({r.title for r in observations})}
    mapped_keys = Counter((r.week, matches[r.title][0].movie_id)
                          for r in observations if matches[r.title][0])
    films = {}
    history = []
    rejected = []
    matched_observations = Counter()
    for obs in observations:
        film, method, count = matches[obs.title]
        if film and mapped_keys[obs.week, film.movie_id] > 1:
            method = "conflicting_imdb_id_in_same_week"
            film = None
        if film is None:
            rejected.append((obs.week, obs.rank, obs.title, method, count))
            continue
        films[film.movie_id] = film
        history.append((film.movie_id, obs.rank, obs.valid_from, obs.valid_to))
        matched_observations[method] += 1
    if not history:
        raise ValueError("No observations matched IMDb; previous output kept")
    intervals = coalesce(history)
    out.mkdir(parents=True, exist_ok=True)
    write_csv(out / "movies.csv", ["movie_id", "title", "release_year", "netflix_id"],
              ((f.movie_id, f.title, f.year, "") for f in sorted(films.values(), key=lambda f: f.movie_id)))
    write_csv(out / "popularity_history.csv", ["movie_id", "rank", "valid_from", "valid_to"], intervals)
    write_csv(out / "rejected.csv", ["week", "rank", "show_title", "reason", "candidate_count"], rejected)
    write_csv(out / "matches.csv", ["show_title", "movie_id", "imdb_title", "release_year", "method", "candidate_count"],
              ((title, film.movie_id if film else "", film.title if film else "",
                film.year if film else "", method, count)
               for title, (film, method, count) in matches.items()))
    summary = {
        "country": "US", "category": "Films",
        "requested_week_end_from": first.isoformat(), "requested_week_end_to": last.isoformat(),
        "first_week": observations[0].week.isoformat(), "last_week": observations[-1].week.isoformat(),
        "weeks": len({r.week for r in observations}), "raw_observations": len(observations),
        "distinct_source_titles": len(matches), "duplicate_rows_removed": duplicates,
        "matched_observations": len(history), "rejected_observations": len(rejected),
        "match_methods": dict(matched_observations),
        "rejection_reasons": dict(Counter(r[3] for r in rejected)),
        "films": len(films), "periods": len(intervals),
        "periods_merged": len(history) - len(intervals),
        "source": raw.name,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    return summary


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--imdb-basics", type=Path, required=True)
    p.add_argument("--imdb-ratings", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--from", dest="first", type=date.fromisoformat, default=date(2024, 1, 1))
    p.add_argument("--to", dest="last", type=date.fromisoformat, default=date(2026, 12, 20))
    args = p.parse_args()
    if args.first > args.last:
        p.error("--from must be <= --to")
    try:
        print(json.dumps(preprocess(args.raw, args.imdb_basics, args.imdb_ratings,
                                    args.out, args.first, args.last), indent=2))
    except (ValueError, OSError, KeyError) as e:
        p.exit(1, f"Preprocessing failed: {e}\n")


if __name__ == "__main__":
    main()
