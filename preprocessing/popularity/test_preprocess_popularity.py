import csv
import tempfile
import unittest
from collections import Counter
from datetime import date, timedelta
from pathlib import Path

from preprocess_popularity import (
    Film, Observation, coalesce, load_observations, match_title, normalize, preprocess,
)

D = date.fromisoformat
HEAD = ["country_iso2", "category", "week", "weekly_rank", "show_title"]


def write(path, header, rows):
    with path.open("w", newline="", encoding="utf-8") as handle:
        w = csv.writer(handle, delimiter="\t")
        w.writerow(header)
        w.writerows(rows)


def chart(week):
    return [("US", "Films", week, n, f"Movie {n}") for n in range(1, 11)]


class PopularityPreprocessingTest(unittest.TestCase):
    def test_week_mapping(self):
        o = Observation("Example", D("2025-01-12"), 1)
        self.assertEqual(o.valid_from, D("2025-01-06"))
        self.assertEqual(o.valid_to, D("2025-01-13"))

    def test_normalization(self):
        self.assertEqual(normalize("L’Été – Movie!"), "lete movie")

    def test_filter_and_duplicate(self):
        with tempfile.TemporaryDirectory() as tmp:
            raw = Path(tmp) / "source.tsv"
            rows = chart("2025-01-12")
            write(raw, HEAD, rows + [rows[0], ("GB", "Films", "2025-01-12", 1, "Other"),
                                     ("US", "TV", "2025-01-12", 1, "TV")])
            obs, duplicates = load_observations(raw, D("2025-01-01"), D("2025-01-31"))
            self.assertEqual((len(obs), duplicates), (10, 1))

    def test_reject_conflicting_rank(self):
        with tempfile.TemporaryDirectory() as tmp:
            raw = Path(tmp) / "source.tsv"
            write(raw, HEAD, chart("2025-01-12") + [("US", "Films", "2025-01-12", 1, "Different")])
            with self.assertRaisesRegex(ValueError, "Conflicting"):
                load_observations(raw, D("2025-01-01"), D("2025-01-31"))

    def test_incomplete_and_missing_charts(self):
        with tempfile.TemporaryDirectory() as tmp:
            raw = Path(tmp) / "source.tsv"
            for rows, error in [(chart("2025-01-12")[:-1], "Incomplete"),
                                (chart("2025-01-12") + chart("2025-01-26"), "Missing")]:
                write(raw, HEAD, rows)
                with self.assertRaisesRegex(ValueError, error):
                    load_observations(raw, D("2025-01-01"), D("2025-01-31"))

    def test_title_resolution(self):
        a = Film("tt0000001", "A", 2000)
        b = Film("tt0000002", "A", 2001)
        self.assertEqual(match_title("A", {"a": {a.movie_id: a}}, {})[1], "unique_title")
        films = {"a": {a.movie_id: a, b.movie_id: b}}
        self.assertEqual(match_title("A", films, {a.movie_id: 1000, b.movie_id: 200})[1],
                         "ambiguous_imdb_title")
        self.assertEqual(match_title("A", films, {a.movie_id: 1000, b.movie_id: 50})[0], a)
        self.assertIsNone(match_title("Missing", films, {})[0])

    def test_coalesce_keeps_rank_changes_and_gaps(self):
        rows = [("tt1", 1, D("2025-01-06"), D("2025-01-13")),
                ("tt1", 1, D("2025-01-13"), D("2025-01-20")),
                ("tt1", 2, D("2025-01-20"), D("2025-01-27")),
                ("tt1", 2, D("2025-02-03"), D("2025-02-10"))]
        result = coalesce(rows)
        self.assertEqual(len(result), 3)
        self.assertEqual(result[0], ("tt1", 1, D("2025-01-06"), D("2025-01-20")))

    def test_coalesce_rejects_overlap(self):
        with self.assertRaisesRegex(ValueError, "Overlapping"):
            coalesce([("tt1", 1, D("2025-01-06"), D("2025-01-13")),
                      ("tt1", 2, D("2025-01-12"), D("2025-01-20"))])

    def test_end_to_end_sample(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            raw, basics, ratings = (root / f"{s}.tsv" for s in ("source", "basics", "ratings"))
            write(raw, HEAD, chart("2025-01-12") + chart("2025-01-19"))
            write(basics, ["tconst", "titleType", "primaryTitle", "originalTitle", "startYear"],
                  [("tt0000001", "movie", "Movie 1", "Movie 1", "2019"),
                   ("tt0000002", "tvSeries", "Movie 2", "Movie 2", "2020"),
                   ("tt0000003", "movie", "Movie 3", "Movie 3", "2026")])
            write(ratings, ["tconst", "numVotes"], [("tt0000001", 1000)])
            summary = preprocess(raw, basics, ratings, root / "out", D("2025-01-01"), D("2025-01-31"))
            self.assertEqual(summary["matched_observations"], 2)
            self.assertEqual(summary["rejected_observations"], 18)
            self.assertEqual(summary["periods"], 1)
            self.assertEqual(summary["films"], 1)

    def test_shipped_data_integrity(self):
        root = Path(__file__).resolve().parents[2]
        data = root / "data/processed/popularity"
        with (data / "movies.csv").open() as f:
            ids = {r["movie_id"] for r in csv.DictReader(f)}
        with (data / "popularity_history.csv").open() as f:
            rows = list(csv.DictReader(f))
        rank_days, movie_days = Counter(), Counter()
        for r in rows:
            self.assertIn(r["movie_id"], ids)
            rank = int(r["rank"])
            self.assertTrue(1 <= rank <= 10)
            start, end = D(r["valid_from"]), D(r["valid_to"])
            self.assertEqual(start.weekday(), 0)
            self.assertEqual(end.weekday(), 0)
            self.assertLess(start, end)
            for offset in range((end - start).days):
                day = start + timedelta(days=offset)
                rank_days[rank, day] += 1
                movie_days[r["movie_id"], day] += 1
        self.assertTrue(rank_days and max(rank_days.values()) == 1)
        self.assertTrue(movie_days and max(movie_days.values()) == 1)


if __name__ == "__main__":
    unittest.main()
