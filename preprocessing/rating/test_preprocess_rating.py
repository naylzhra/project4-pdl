import csv
import tempfile
import unittest
from datetime import date
from decimal import Decimal
from pathlib import Path
from unittest import mock

from fetch_snapshots import obtain, plan_captures
from preprocess_rating import load_snapshots, preprocess, to_periods

D = date.fromisoformat
HEAD = "snapshot_date,movie_id,rating,num_votes\n"


def snaps(**films):
    """Monthly snapshots from January 2024; None = film absent from the snapshot."""
    result = {}
    for movie_id, ratings in films.items():
        for month, rating in enumerate(ratings, 1):
            day = result.setdefault(date(2024, month, 1), {})
            if rating is not None:
                day[movie_id] = Decimal(rating)
    return result


def periods(**films):
    return [(m, str(r), a, b) for m, r, a, b in to_periods(snaps(**films))]


class RatingPreprocessingTest(unittest.TestCase):
    def test_equal_ratings_are_coalesced_and_last_is_open(self):
        self.assertEqual(periods(a=["7.0", "7.0", "7.0"]), [("a", "7.0", "2024-01-01", "infinity")])

    def test_change_starts_new_adjacent_period(self):
        self.assertEqual(periods(a=["7.0", "7.0", "7.1"]),
                         [("a", "7.0", "2024-01-01", "2024-03-01"), ("a", "7.1", "2024-03-01", "infinity")])

    def test_returning_value_is_not_merged_across_change(self):
        self.assertEqual(len(periods(a=["7.0", "7.1", "7.0"])), 3)

    def test_missing_snapshot_leaves_gap(self):
        self.assertEqual(periods(a=["7.0", None, "7.0"], b=["5.0"] * 3)[:2],
                         [("a", "7.0", "2024-01-01", "2024-02-01"), ("a", "7.0", "2024-03-01", "infinity")])

    def test_film_absent_from_latest_snapshot_is_closed(self):
        self.assertEqual(periods(a=["7.0", None], b=["5.0", "5.0"])[0],
                         ("a", "7.0", "2024-01-01", "2024-02-01"))

    def test_late_film_is_not_backdated(self):
        self.assertEqual(periods(a=[None, "6.0"], b=["5.0", "5.0"])[0],
                         ("a", "6.0", "2024-02-01", "infinity"))

    def test_long_unobserved_stretch_is_a_gap(self):
        days = {D("2024-01-01"): {"a": Decimal("7.0")}, D("2024-12-01"): {"a": Decimal("7.0")}}
        self.assertEqual([r[2:] for r in to_periods(days, 100)],
                         [["2024-01-01", "2024-04-10"], ["2024-12-01", "infinity"]])
        self.assertEqual([r[2:] for r in to_periods(days, 335)], [["2024-01-01", "infinity"]])

    def test_invalid_rows_are_rejected(self):
        good = "2024-01-01,tt0000001,7.0,10\n"
        for bad in ("2024-01-01,tt0000001,11,10\n", "2024-01-01,tt0000001,7.05,10\n",
                    "2024-01-01,tt0000001,x,10\n", "x,tt0000001,7.0,10\n", good + good, ""):
            with self.subTest(bad=bad), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "raw.csv"
                path.write_text(HEAD + bad, encoding="utf-8")
                with self.assertRaises(ValueError):
                    load_snapshots(path)

    def test_capture_plan(self):
        ts = ["20240105000000", "20240102000000", "20240301000000", "20240309000000", "20240309120000"]
        self.assertEqual(plan_captures(ts, D("2024-01-01"), D("2024-12-31")),
                         [["20240102000000", "20240105000000"], ["20240301000000", "20240309000000"],
                          ["20240309000000", "20240301000000"]])
        self.assertEqual(plan_captures(ts, D("2025-01-01"), D("2025-12-31")), [])

    def test_redirected_capture_falls_through_to_next_day(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch("fetch_snapshots.download", side_effect=[False, True]), mock.patch("builtins.print"):
            self.assertEqual(obtain(["20240301000000", "20240302000000"], Path(tmp)), "20240302000000")

    def test_end_to_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "movies.csv").write_text(
                'movie_id,title,release_year,netflix_id\ntt0000001,"A, B",2020,5\ntt0000002,C,2021,\n',
                encoding="utf-8")
            (tmp / "raw.csv").write_text(
                HEAD + "2024-01-01,tt0000001,7.0,10\n2024-02-01,tt0000001,7.2,20\n"
                       "2024-01-01,tt0000009,5.0,9\n", encoding="utf-8")
            summary = preprocess(tmp / "raw.csv", [tmp / "movies.csv"], tmp / "out")
            self.assertEqual((summary["films_rated"], summary["periods"], summary["films_without_rating"]), (1, 2, 1))
            with (tmp / "out/movies.csv").open(encoding="utf-8", newline="") as handle:
                self.assertEqual(list(csv.reader(handle))[1], ["tt0000001", "A, B", "2020", ""])


if __name__ == "__main__":
    unittest.main()
