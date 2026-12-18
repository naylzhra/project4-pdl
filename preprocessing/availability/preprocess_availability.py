#!/usr/bin/env python3
from __future__ import annotations

import argparse
import csv
import gzip
import html
import json
import math
import re
import sys
import unicodedata
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import date, datetime
from pathlib import Path

INFINITY = "infinity"
PAGE_SIZE = 120
VOTES_DOMINANCE = 10
FILM_TYPES = {"movie", "tvMovie"}
SERIES_TYPES = {"tvSeries", "tvMiniSeries", "tvSpecial"}
MONTHS = {m: i for i, m in enumerate(
    ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"], start=1)}
CATALOG_LETTERS = ["#0-9"] + [chr(c) for c in range(ord("A"), ord("Z") + 1)]

ARCHIVE_NAME_RE = re.compile(r"^(\d{1,2})[:/_\-. ](\d{2})[-_ ](\d+)$")
SNAPSHOT_DIR_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
MONTH_HEADER_RE = re.compile(r"<h3>([A-Z][a-z]{2}) '(\d\d)</h3>")
COUNT_RE = re.compile(r"\[(\d+) titles[^\]]*\]\s*-\s*Showing (\d+) to (\d+)")
LETTER_RE = re.compile(r"Currently displaying titles beginning with\s+(\S+?)\s*\.")
ARTICLE_RE = re.compile(r'<article class="oldpost">(.*?)</article>', re.S)
ENTRY_RE = re.compile(r'<h5><a class="infopop" href="/info/(\d+)"(?: title="([^"]*)")?>(.*?)</a></h5>', re.S)
SPAN_RE = re.compile(r'<span title="(\d\d/\d\d/\d\d|Unknown) - (\d\d/\d\d/\d\d|Unknown)">')
FILTER_RE = re.compile(r'href="/catalog/a2z/([a-z_]+)/[a-z]"')
INFO_LINK_RE = re.compile(r'<a class="infopop" href="/info/(\d+)"[^>]*>(.*?)</a>', re.S)
IMG_TITLE_RE = re.compile(r'<img [^>]*?title="([^"]*)"')
INFOPOP_IMG_RE = re.compile(r'<a class="infopop" href="/info/\d+"[^>]*>\s*<img [^>]*?title="([^"]*)"')
TITLE_YEAR_RE = re.compile(r"^(.*?)\s*\((\d{4})\)$")
ALT_TITLE_RE = re.compile(r"^(.*\S)\s*\(([^()]+)\)$")


@dataclass(frozen=True)
class Stint:
    netflix_id: int
    title: str
    year: int | None
    start: date
    end: object
    source: str
    streaming_again: bool = False
    alt_titles: tuple = ()
    netflix_type: str | None = None


@dataclass
class Report:
    stats: Counter = field(default_factory=Counter)
    errors: list = field(default_factory=list)
    warnings: list = field(default_factory=list)
    rejected: list = field(default_factory=list)
    coverage: dict = field(default_factory=dict)

    def reject(self, source, title, reason):
        self.rejected.append({"source": source, "title": title, "reason": reason})


def upper(v):
    return date.max if v == INFINITY else v


def plain_text(fragment: str) -> str:
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", fragment))).strip()


def split_title(text: str) -> tuple[str, int | None]:
    m = TITLE_YEAR_RE.match(text)
    return (m.group(1), int(m.group(2))) if m else (text, None)


def normalize_title(title: str) -> str:
    t = unicodedata.normalize("NFKD", title or "")
    t = "".join(c for c in t if not unicodedata.combining(c)).lower()
    t = t.replace("&", " and ")
    t = re.sub(r"(?<=\d),(?=\d{3})", "", t)
    t = re.sub(r"(?<!\d)\.|\.(?!\d)|['’]", "", t)
    t = re.sub(r"[^a-z0-9]+", " ", t).strip()
    t = re.sub(r"^(the|a|an) ", "", t)
    return t


def html_files(folder: Path) -> list[Path]:
    return sorted(p for p in folder.iterdir() if p.is_file() and p.suffix.lower() in (".html", ".htm"))


def archive_file_key(path: Path):
    m = ARCHIVE_NAME_RE.match(path.stem)
    if not m:
        return None
    month, yy, page = int(m.group(1)), int(m.group(2)), int(m.group(3))
    if not 1 <= month <= 12 or page < 1:
        return None
    return 2000 + yy, month, page


def month_label(year: int, month: int) -> str:
    return f"{month:02d}-{year % 100:02d}"


def check_page_count(text: str, found: int, name: str, report: Report, page: int | None = None):
    m = COUNT_RE.search(plain_text(text))
    if not m:
        report.warnings.append(f"{name}: no '[N titles] - Showing A to B' header found; cannot verify completeness")
        return None
    total, first, last = map(int, m.groups())
    if found != last - first + 1:
        report.warnings.append(f"{name}: page says it shows {last - first + 1} titles ({first}-{last}) but {found} were parsed")
    actual_page = (first - 1) // PAGE_SIZE + 1
    if page is not None and actual_page != page:
        report.warnings.append(f"{name}: page shows titles {first}-{last}, which is page {actual_page}, not page {page}")
    return total, actual_page


def missing_pages(titles: int | None, pages: set) -> list[int]:
    if titles is None:
        return []
    return sorted(set(range(1, math.ceil(titles / PAGE_SIZE) + 1)) - pages)


def read_archive(folder: Path, report: Report) -> list[Stint]:
    if not folder.is_dir():
        report.warnings.append(f"{folder}: archive folder not found")
        return []
    months: dict = defaultdict(lambda: {"titles": None, "pages": set()})
    stints, seen = [], set()
    for path in html_files(folder):
        name = f"archive/{path.name}"
        key = archive_file_key(path)
        if key is None:
            report.errors.append(f"{name}: name must be MM-YY-PAGE.html (e.g. 11-26-1.html); skipped")
            continue
        year, month, page = key
        text = path.read_text(encoding="utf-8", errors="replace")
        header = MONTH_HEADER_RE.search(text)
        shown = (2000 + int(header.group(2)), MONTHS.get(header.group(1))) if header else None
        if shown != (year, month):
            what = f"{header.group(1)} '{header.group(2)}" if header else "no archive month header"
            report.errors.append(f"{name}: page shows {what} but the name says {month_label(year, month)}; skipped")
            continue
        report.stats["archive_files"] += 1
        blocks = ARTICLE_RE.findall(text)
        counted = check_page_count(text, len(blocks), name, report, page)
        info = months[(year, month)]
        if counted:
            info["titles"], actual_page = counted
            info["pages"].add(actual_page)
        for n, block in enumerate(blocks, start=1):
            report.stats["archive_entries_read"] += 1
            src = f"{name}#{n}"
            entry, span = ENTRY_RE.search(block), SPAN_RE.search(block)
            if not entry or not span:
                report.stats["archive_entries_rejected"] += 1
                report.reject(src, "", "entry layout not recognised")
                continue
            img = INFOPOP_IMG_RE.search(block)
            heading = plain_text(entry.group(3))
            title, title_year = split_title(plain_text(img.group(1)) if img else heading)
            heading_title = split_title(heading)[0]
            alts = (heading_title,) if heading_title != title and "…" not in heading else ()
            if "Unknown" in (span.group(1), span.group(2)):
                report.stats["archive_entries_unknown_date"] += 1
                report.reject(src, title, f"site does not know the date ({span.group(1)} - {span.group(2)}); not invented")
                continue
            start = datetime.strptime(span.group(1), "%m/%d/%y").date()
            end = datetime.strptime(span.group(2), "%m/%d/%y").date()
            if start >= end:
                report.stats["archive_entries_rejected"] += 1
                report.reject(src, title, f"empty period {span.group(1)} - {span.group(2)}")
                continue
            if (end.year, end.month) != (year, month):
                report.stats["archive_removed_outside_page_month"] += 1
            netflix_id = int(entry.group(1))
            if (netflix_id, start, end) in seen:
                report.stats["archive_duplicate_entries"] += 1
                continue
            seen.add((netflix_id, start, end))
            again = "[Streaming Again]" in html.unescape(entry.group(2) or "")
            stints.append(Stint(netflix_id, title, title_year, start, end, src, again, alts))

    coverage = {}
    for (year, month), info in sorted(months.items()):
        label = month_label(year, month)
        gone = missing_pages(info["titles"], info["pages"])
        if gone:
            report.warnings.append(f"archive {label}: missing page(s) {gone} ({info['titles']} titles removed that month)")
        coverage[label] = {"titles": info["titles"], "pages": sorted(info["pages"])}
    if months:
        (y, m), last, gaps = min(months), max(months), []
        while (y, m) < last:
            if (y, m) not in months:
                gaps.append(month_label(y, m))
            y, m = (y + 1, 1) if m == 12 else (y, m + 1)
        if gaps:
            report.warnings.append(f"archive: no pages for month(s) {', '.join(gaps)}")
    report.coverage["archive"] = coverage
    report.stats["archive_stints"] = len(stints)
    report.stats["archive_streaming_again"] = sum(s.streaming_again for s in stints)
    return stints


def read_catalog(folder: Path, report: Report) -> list[Stint]:
    if not folder.is_dir():
        return []
    for stray in html_files(folder):
        report.errors.append(f"catalog/{stray.name}: catalog pages go in catalog/YYYY-MM-DD/ (the day they were saved); skipped")
    snapshots = sorted(d for d in folder.iterdir() if d.is_dir() and SNAPSHOT_DIR_RE.match(d.name))
    if not snapshots:
        return []
    if len(snapshots) > 1:
        report.warnings.append(f"catalog: several snapshots {[d.name for d in snapshots]}; using the latest, {snapshots[-1].name}")
    snap = snapshots[-1]
    snap_date = date.fromisoformat(snap.name)
    pages: dict = defaultdict(lambda: {"titles": None, "pages": set()})
    titles: dict[int, dict] = {}
    movie_ids: set[int] = set()
    for path in html_files(snap):
        name = f"catalog/{snap.name}/{path.name}"
        report.stats["catalog_files"] += 1
        text = path.read_text(encoding="utf-8", errors="replace")
        filters = Counter(FILTER_RE.findall(text)).most_common(1)
        filt = filters[0][0] if filters else "all"
        found: dict[int, list[str]] = defaultdict(list)
        for m in INFO_LINK_RE.finditer(text):
            img = IMG_TITLE_RE.search(m.group(2))
            label = plain_text(img.group(1) if img else m.group(2))
            netflix_id = int(m.group(1))
            if label and label not in found[netflix_id]:
                found[netflix_id].append(label)
        if not found:
            report.warnings.append(f"{name}: no titles recognised")
        letter_match = LETTER_RE.search(plain_text(text))
        letter = letter_match.group(1) if letter_match else None
        counted = check_page_count(text, len(found), name, report)
        if letter and counted:
            info = pages[(filt, letter)]
            info["titles"], actual_page = counted
            info["pages"].add(actual_page)
        for netflix_id, labels in found.items():
            entry = titles.setdefault(netflix_id, {"labels": [], "source": name, "letter": letter})
            entry["labels"] += [l for l in labels if l not in entry["labels"]]
            if filt == "movies":
                movie_ids.add(netflix_id)

    movie_letters_complete = set()
    for (filt, letter), info in sorted(pages.items()):
        gone = missing_pages(info["titles"], info["pages"])
        if gone:
            report.warnings.append(f"catalog {filt} {letter}: missing page(s) {gone} ({info['titles']} titles)")
        elif filt == "movies" and info["titles"] is not None:
            movie_letters_complete.add(letter)
    covered = {letter for _, letter in pages}
    absent = [l for l in CATALOG_LETTERS if l not in covered]
    if pages and absent:
        report.warnings.append(f"catalog: no pages for {', '.join(absent)}")
    report.coverage["catalog"] = {"snapshot": snap.name,
                                  "pages": {f"{f} {l}": {"titles": i["titles"], "pages": sorted(i["pages"])}
                                            for (f, l), i in sorted(pages.items())}}
    stints = []
    for netflix_id, entry in titles.items():
        labels = entry["labels"]
        primary = next((l for l in labels if TITLE_YEAR_RE.match(l)), labels[0])
        title, title_year = split_title(primary)
        alts = tuple(dict.fromkeys(split_title(l)[0] for l in labels if l != primary and "…" not in l))
        if netflix_id in movie_ids:
            kind = "movie"
        elif entry["letter"] in movie_letters_complete:
            kind = "not_movie"
        else:
            kind = None
        stints.append(Stint(netflix_id, title, title_year, snap_date, INFINITY, entry["source"], False, alts, kind))
    report.stats["catalog_titles"] = len(stints)
    report.stats["catalog_netflix_movies"] = len(movie_ids)
    return stints


def coalesce(periods: list[tuple]) -> list[tuple]:
    result: list[list] = []
    for start, end in sorted(periods, key=lambda p: p[0]):
        if result and start <= upper(result[-1][1]):
            if upper(end) > upper(result[-1][1]):
                result[-1][1] = end
        else:
            result.append([start, end])
    return [tuple(p) for p in result]


def title_variants(title: str) -> list[str]:
    variants = [title]
    m = ALT_TITLE_RE.match(title)
    if m:
        variants += [m.group(1), m.group(2)]
    return list(dict.fromkeys(normalize_title(v) for v in variants if normalize_title(v)))


def load_imdb_index(path: Path) -> dict:
    index: dict = defaultdict(set)
    wanted = FILM_TYPES | SERIES_TYPES
    with gzip.open(path, "rt", encoding="utf-8", newline="") as fh:
        reader = csv.reader(fh, delimiter="\t", quoting=csv.QUOTE_NONE)
        col = {name: i for i, name in enumerate(next(reader))}
        for row in reader:
            kind = row[col["titleType"]]
            year = row[col["startYear"]]
            if kind not in wanted or not year.isdigit():
                continue
            for name in {row[col["primaryTitle"]], row[col["originalTitle"]]}:
                index[(normalize_title(name), int(year))].add((row[col["tconst"]], kind))
    return index


def load_imdb_votes(path: Path) -> dict[str, int]:
    with gzip.open(path, "rt", encoding="utf-8", newline="") as fh:
        reader = csv.reader(fh, delimiter="\t", quoting=csv.QUOTE_NONE)
        col = {name: i for i, name in enumerate(next(reader))}
        return {row[col["tconst"]]: int(row[col["numVotes"]]) for row in reader}


def pick_by_votes(candidates: set, votes: dict | None):
    if not votes:
        return None
    ranked = sorted(candidates, key=lambda c: votes.get(c[0], 0), reverse=True)
    top, second = votes.get(ranked[0][0], 0), votes.get(ranked[1][0], 0)
    return ranked[0] if top > 0 and top >= VOTES_DOMINANCE * max(second, 1) else None


def match_imdb(title: str, year: int | None, index, votes: dict | None = None,
               alt_titles: tuple = (), film_only: bool = False) -> tuple[str | None, str]:
    if year is None:
        return None, "no release year to disambiguate IMDb match"
    names = list(dict.fromkeys(n for t in (title, *alt_titles) for n in title_variants(t)))

    def pool(years):
        found = set().union(*(index.get((n, y), set()) for n in names for y in years))
        return {c for c in found if c[1] in FILM_TYPES} if film_only else found

    candidates = pool([year]) or pool([year - 1, year + 1])
    if not candidates:
        return None, "no IMDb match"
    if len(candidates) > 1:
        chosen = pick_by_votes(candidates, votes)
        if chosen is None:
            return None, f"ambiguous IMDb match {sorted(c for c, _ in candidates)}"
        candidates = {chosen}
    tconst, kind = next(iter(candidates))
    if kind not in FILM_TYPES:
        return None, f"not a film (IMDb {tconst} is {kind})"
    return tconst, ""


def build(stints: list[Stint], index, votes, report: Report):
    by_netflix: dict[int, list[Stint]] = defaultdict(list)
    for s in stints:
        by_netflix[s.netflix_id].append(s)
    report.stats["netflix_titles"] = len(by_netflix)

    movies: dict[str, dict] = {}
    history: dict[str, list[tuple]] = defaultdict(list)
    for netflix_id, ss in by_netflix.items():
        ss.sort(key=lambda s: upper(s.end))
        latest = ss[-1]
        year = next((s.year for s in reversed(ss) if s.year), None)
        open_since = [s.start for s in ss if s.end == INFINITY]
        if open_since and any(s.end != INFINITY and s.end > open_since[0] for s in ss):
            report.stats["archive_removal_after_catalog_snapshot"] += 1
        kinds = {s.netflix_type for s in ss}
        if "movie" not in kinds and "not_movie" in kinds:
            report.stats["dropped_not_a_film"] += 1
            report.reject(latest.source, latest.title, "not a film (not listed under Netflix 'Only Movies')")
            continue
        alts = tuple(dict.fromkeys(t for s in ss for t in (s.title, *s.alt_titles) if t != latest.title))
        tconst, why = match_imdb(latest.title, year, index, votes, alts, film_only="movie" in kinds)
        if tconst is None:
            report.stats["dropped_not_a_film" if why.startswith("not a film") else "unmatched"] += 1
            report.reject(latest.source, latest.title, why)
            continue
        report.stats["matched_to_imdb"] += 1
        m = movies.setdefault(tconst, {"movie_id": tconst, "title": latest.title,
                                       "release_year": year, "netflix_id": netflix_id})
        m["release_year"] = m["release_year"] or year
        history[tconst].extend((s.start, s.end) for s in ss)

    rows = []
    for tconst, periods in history.items():
        merged = coalesce(periods)
        report.stats["periods_merged_by_coalesce"] += len(periods) - len(merged)
        rows += [(tconst, f, t) for f, t in merged]
    rows.sort(key=lambda r: (r[0], r[1]))
    report.stats["films"] = len(movies)
    report.stats["periods"] = len(rows)
    report.stats["periods_still_available"] = sum(1 for r in rows if r[2] == INFINITY)
    return movies, rows


def write_outputs(out: Path, movies, rows, report: Report):
    out.mkdir(parents=True, exist_ok=True)
    with open(out / "movies.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, ["movie_id", "title", "release_year", "netflix_id"])
        w.writeheader()
        w.writerows(sorted(movies.values(), key=lambda m: m["movie_id"]))
    with open(out / "availability_history.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["movie_id", "valid_from", "valid_to"])
        w.writerows((m, f.isoformat(), t if t == INFINITY else t.isoformat()) for m, f, t in rows)
    with open(out / "rejected.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, ["source", "title", "reason"])
        w.writeheader()
        w.writerows(report.rejected)
    with open(out / "summary.json", "w", encoding="utf-8") as fh:
        json.dump({"stats": dict(sorted(report.stats.items())), "coverage": report.coverage,
                   "errors": report.errors, "warnings": report.warnings}, fh, indent=2)


def print_report(report: Report, out: Path):
    for e in report.errors:
        print(f"ERROR    {e}")
    for w in report.warnings:
        print(f"WARNING  {w}")
    width = max(map(len, report.stats), default=0)
    for k, v in sorted(report.stats.items()):
        print(f"  {k:<{width}}  {v}")
    print(f"output: {out}/ (every dropped title and the reason is in rejected.csv)")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Build Netflix USA availability periods from saved New on Netflix archive and catalog pages.")
    ap.add_argument("--raw", type=Path, default=Path("data/raw/availability"),
                    help="folder containing archive/MM-YY-PAGE.html and catalog/YYYY-MM-DD/*.html")
    ap.add_argument("--imdb-basics", type=Path, default=Path("data/raw/imdb/title.basics.tsv.gz"))
    ap.add_argument("--imdb-ratings", type=Path, default=Path("data/raw/imdb/title.ratings.tsv.gz"))
    ap.add_argument("--out", type=Path, default=Path("data/processed/availability"))
    args = ap.parse_args(argv)

    if not args.imdb_basics.is_file():
        print(f"ERROR    {args.imdb_basics} not found (run: make imdb-data)", file=sys.stderr)
        return 2
    report = Report()
    stints = read_archive(args.raw / "archive", report) + read_catalog(args.raw / "catalog", report)
    if not stints:
        report.errors.append(f"no titles found under {args.raw}/archive or {args.raw}/catalog")
    index = load_imdb_index(args.imdb_basics)
    votes = load_imdb_votes(args.imdb_ratings) if args.imdb_ratings.is_file() else None
    movies, rows = build(stints, index, votes, report)
    if stints and not rows:
        report.errors.append("no film could be matched to IMDb; refusing to produce an empty history")
    write_outputs(args.out, movies, rows, report)
    print_report(report, args.out)
    return 1 if report.errors else 0


if __name__ == "__main__":
    sys.exit(main())
