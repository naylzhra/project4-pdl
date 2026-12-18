import contextlib
import csv
import gzip
import io
import json
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import preprocess_availability as pa

INF = pa.INFINITY
IMDB = [
    ["tt9900020", "movie", "Synthetic Night", "Synthetic Night", "0", "2019", "\\N", "90", "Drama"],
    ["tt9900021", "tvSeries", "Synthetic Saga", "Synthetic Saga", "0", "2020", "\\N", "\\N", "Drama"],
    ["tt9900022", "movie", "Café & Co", "Café & Co", "0", "2018", "\\N", "90", "Comedy"],
    ["tt9900023", "movie", "Synthetic Dawn", "Synthetic Dawn", "0", "2021", "\\N", "90", "Drama"],
    ["tt9900024", "tvSeries", "Synthetic Eye", "Synthetic Eye", "0", "2018", "\\N", "\\N", "Drama"],
    ["tt9900025", "movie", "Synthetic Eye", "Mata Sintetis", "0", "2017", "\\N", "90", "Horror"],
    ["tt9900026", "movie", "One Eight Six", "One Eight Six", "0", "1997", "\\N", "90", "Drama"],
    ["tt9900027", "movie", "Synthetic Percent", "Synthetic Percent", "0", "2020", "\\N", "90", "Drama"],
]


def article(netflix_id, text, span, description="A synthetic description.", img_title=None):
    img = f' title="{img_title}"' if img_title else ""
    return (f'<article class="oldpost"><div><span><a class="loginpop" href="#"><img src="e.png" title="Login or Register to Subscribe!"></a></span>'
            f'<a class="infopop" href="/info/{netflix_id}"><img alt="x"{img}></a></div>'
            f'<div><h5><a class="infopop" href="/info/{netflix_id}" title="{description}">{text}</a></h5>'
            f'<span title="{span}">Mon \'20 - Mon \'21<br /><i>Approx 1 months</i></span></div></article>')


def archive_page(month, total, first, entries, last=None):
    last = last or first + len(entries) - 1
    return (f"<html><body><section><h3>{month}</h3><i>[{total} titles removed this month] - "
            f"Showing {first} to {last}</i></section>{''.join(entries)}</body></html>")


def catalog_page(letter, total, first, titles, filt="all"):
    items = "".join(f'<div><a class="infopop" href="/info/{nid}"><img src="x.jpg" title="{t}"></a>'
                    f'<a class="infopop" href="/info/{nid}">{t}</a></div>' for nid, t in titles)
    nav = "".join(f'<a href="/catalog/a2z/{filt}/{c}">{c}</a>' for c in "abc")
    return (f"<html><body>{nav}<p>Currently displaying titles beginning with <b>{letter}</b>.</p>"
            f"<p>[{total} titles] - Showing {first} to {first + len(titles) - 1}</p>{items}</body></html>")


def run(archive=None, catalog=None):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        raw = tmp / "raw"
        (raw / "archive").mkdir(parents=True)
        for name, page in (archive or {}).items():
            (raw / "archive" / name).write_text(page)
        for name, page in (catalog or {}).items():
            path = raw / "catalog" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(page)
        basics = tmp / "title.basics.tsv.gz"
        with gzip.open(basics, "wt") as fh:
            fh.write("tconst\ttitleType\tprimaryTitle\toriginalTitle\tisAdult\tstartYear\tendYear\truntimeMinutes\tgenres\n")
            fh.writelines("\t".join(r) + "\n" for r in IMDB)
        with contextlib.redirect_stdout(io.StringIO()):
            code = pa.main(["--raw", str(raw), "--imdb-basics", str(basics),
                            "--imdb-ratings", str(tmp / "none.tsv.gz"), "--out", str(tmp / "out")])

        def read(name):
            with open(tmp / "out" / name, newline="") as fh:
                return list(csv.DictReader(fh))

        with open(tmp / "out" / "summary.json") as fh:
            summary = json.load(fh)
        periods = [(r["movie_id"], r["valid_from"], r["valid_to"]) for r in read("availability_history.csv")]
        return code, periods, read("movies.csv"), read("rejected.csv"), summary


class UnitTests(unittest.TestCase):
    def test_archive_file_names(self):
        for name in ["11-26-1.html", "11:26-1.html", "11_26_2.html", "1-27-3.htm", "11.26-1.html"]:
            self.assertIsNotNone(pa.archive_file_key(Path(name)), name)
        self.assertEqual(pa.archive_file_key(Path("11-26-2.html")), (2026, 11, 2))
        for name in ["nov-1.html", "13-26-1.html", "11-26-0.html", "The Archive.html", "11-2026-1.html"]:
            self.assertIsNone(pa.archive_file_key(Path(name)), name)

    def test_normalize_title(self):
        self.assertEqual(pa.normalize_title("The Amélie: Part II!"), pa.normalize_title("amelie part ii"))
        self.assertEqual(pa.normalize_title("Fast & Furious"), "fast and furious")
        self.assertEqual(pa.normalize_title("10,000 B.C."), pa.normalize_title("10,000 BC"))
        self.assertEqual(pa.normalize_title("11:11"), pa.normalize_title("11.11"))
        self.assertEqual(pa.normalize_title("Ocean's Eleven"), pa.normalize_title("Oceans Eleven"))
        self.assertNotEqual(pa.normalize_title("Love, Actually"), pa.normalize_title("Loveactually"))

    def test_coalesce(self):
        d = date
        self.assertEqual(pa.coalesce([(d(2020, 1, 1), d(2020, 2, 1)), (d(2020, 2, 1), d(2020, 3, 1))]),
                         [(d(2020, 1, 1), d(2020, 3, 1))])
        self.assertEqual(pa.coalesce([(d(2020, 1, 1), INF), (d(2021, 1, 1), d(2021, 2, 1))]), [(d(2020, 1, 1), INF)])
        self.assertEqual(len(pa.coalesce([(d(2020, 1, 1), d(2020, 2, 1)), (d(2020, 2, 2), d(2020, 3, 1))])), 2)

    def test_vote_count_breaks_ties_only_when_dominant(self):
        index = {("twin", 2012): {("tt1", "movie"), ("tt2", "movie")}}
        self.assertEqual(pa.match_imdb("Twin", 2012, index, {"tt1": 50000, "tt2": 12})[0], "tt1")
        self.assertIsNone(pa.match_imdb("Twin", 2012, index, {"tt1": 500, "tt2": 300})[0])
        self.assertIsNone(pa.match_imdb("Twin", 2012, index, None)[0])


class ArchiveTests(unittest.TestCase):
    def test_entries_become_closed_open_periods(self):
        code, periods, movies, _, summary = run(archive={"11-26-1.html": archive_page("Nov '26", 2, 1, [
            article(81000001, "Synthetic Night (2019)", "11/12/22 - 11/11/26"),
            article(81000003, "Caf&eacute; &amp; Co (2018)", "05/01/26 - 11/01/26")])})
        self.assertEqual(code, 0)
        self.assertEqual(periods, [("tt9900020", "2022-11-12", "2026-11-11"), ("tt9900022", "2026-05-01", "2026-11-01")])
        self.assertEqual({m["netflix_id"] for m in movies}, {"81000001", "81000003"})
        self.assertEqual(summary["warnings"], [])

    def test_series_are_dropped(self):
        _, periods, _, rejected, summary = run(archive={"11-26-1.html": archive_page("Nov '26", 1, 1, [
            article(81000002, "Synthetic Saga (2020)", "01/01/21 - 11/01/26")])})
        self.assertEqual(periods, [])
        self.assertEqual(summary["stats"]["dropped_not_a_film"], 1)
        self.assertIn("tvSeries", rejected[0]["reason"])

    def test_original_title_and_truncated_heading(self):
        _, periods, *_ = run(archive={"11-26-1.html": archive_page("Nov '26", 2, 1, [
            article(81000001, "Synthetic Night (Noche Sintetica) (2019)", "01/01/20 - 11/01/26"),
            article(81000004, "Synthetic Da…", "01/01/22 - 11/02/26", img_title="Synthetic Dawn (2021)")])})
        self.assertEqual(periods, [("tt9900020", "2020-01-01", "2026-11-01"), ("tt9900023", "2022-01-01", "2026-11-02")])

    def test_repeated_stints_and_duplicate_pages(self):
        night = article(81000001, "Synthetic Night (2019)", "01/01/20 - 11/01/26")
        _, periods, _, _, summary = run(archive={
            "11-26-1.html": archive_page("Nov '26", 1, 1, [night]),
            "11-26-1 copy.html": archive_page("Nov '26", 1, 1, [night]),
            "12-26-1.html": archive_page("Dec '26", 1, 1, [
                article(81000001, "Synthetic Night (2019)", "11/20/26 - 12/05/26", "[Streaming Again] Plot.")])})
        self.assertEqual(periods, [("tt9900020", "2020-01-01", "2026-11-01"), ("tt9900020", "2026-11-20", "2026-12-05")])
        self.assertEqual(summary["stats"]["archive_streaming_again"], 1)

    def test_bad_name_and_wrong_month_are_errors(self):
        good = archive_page("Nov '26", 1, 1, [article(81000001, "Synthetic Night (2019)", "01/01/20 - 11/01/26")])
        code, periods, _, _, summary = run(archive={"nov.html": good, "12-26-1.html": good})
        self.assertEqual(code, 1)
        self.assertEqual(periods, [])
        self.assertTrue(any("name must be MM-YY-PAGE" in e for e in summary["errors"]))
        self.assertTrue(any("page shows Nov '26 but the name says 12-26" in e for e in summary["errors"]))

    def test_missing_pages_months_and_wrong_page_number(self):
        night = article(81000001, "Synthetic Night (2019)", "01/01/20 - 09/01/26")
        dawn = article(81000004, "Synthetic Dawn (2021)", "01/01/22 - 11/01/26")
        code, _, _, _, summary = run(archive={
            "09-26-2.html": archive_page("Sep '26", 250, 121, [night], last=240),
            "11-26-2.html": archive_page("Nov '26", 1, 1, [dawn])})
        warnings = " | ".join(summary["warnings"])
        self.assertEqual(code, 0)
        self.assertIn("archive 09-26: missing page(s) [1, 3]", warnings)
        self.assertIn("says it shows 120 titles (121-240) but 1 were parsed", warnings)
        self.assertIn("11-26-2.html: page shows titles 1-1, which is page 1, not page 2", warnings)
        self.assertIn("no pages for month(s) 10-26", warnings)

    def test_heading_title_is_tried_as_variant(self):
        page = archive_page("Nov '26", 1, 1, [article(81000005, "187 (One Eight Six) (1997)", "01/01/20 - 11/01/26")])
        page = page.replace('<img alt="x">', '<img alt="x" title="187 (1997)">')
        _, periods, *_ = run(archive={"11-26-1.html": page})
        self.assertEqual(periods, [("tt9900026", "2020-01-01", "2026-11-01")])

    def test_unknown_added_date_is_dropped_not_invented(self):
        _, periods, _, rejected, summary = run(archive={"10-26-1.html": archive_page("Oct '26", 2, 1, [
            article(81000001, "Synthetic Night (2019)", "Unknown - 10/01/26"),
            article(81000004, "Synthetic Dawn (2021)", "01/01/22 - 10/01/26")])})
        self.assertEqual(periods, [("tt9900023", "2022-01-01", "2026-10-01")])
        self.assertEqual(summary["stats"]["archive_entries_unknown_date"], 1)
        self.assertIn("does not know the date", rejected[0]["reason"])

    def test_unrecognised_or_empty_entries_are_rejected(self):
        _, periods, _, rejected, _ = run(archive={"11-26-1.html": archive_page("Nov '26", 2, 1, [
            '<article class="oldpost"><p>layout changed</p></article>',
            article(81000001, "Synthetic Night (2019)", "06/01/26 - 06/01/26")])})
        self.assertEqual(periods, [])
        self.assertEqual(sorted(r["reason"].split()[0] for r in rejected), ["empty", "entry"])


class CatalogTests(unittest.TestCase):
    def test_catalog_titles_are_open_periods_from_snapshot_date(self):
        code, periods, _, _, summary = run(catalog={"2026-12-19/a-1.html": catalog_page("S", 2, 1, [
            (81000001, "Synthetic Night (2019)"), (81000002, "Synthetic Saga (2020)")])})
        self.assertEqual(code, 0)
        self.assertEqual(periods, [("tt9900020", "2026-12-19", INF)])
        self.assertEqual(summary["stats"]["catalog_titles"], 2)
        self.assertEqual(summary["stats"]["periods_still_available"], 1)

    def test_catalog_and_archive_combine(self):
        _, periods, *_ = run(
            archive={"11-26-1.html": archive_page("Nov '26", 1, 1, [
                article(81000001, "Synthetic Night (2019)", "01/01/20 - 11/01/26")])},
            catalog={"2026-12-19/s-1.html": catalog_page("S", 1, 1, [(81000001, "Synthetic Night (2019)")])})
        self.assertEqual(periods, [("tt9900020", "2020-01-01", "2026-11-01"), ("tt9900020", "2026-12-19", INF)])

    def test_netflix_movies_filter_decides_film_or_not(self):
        saga, eye, night = (81000002, "Synthetic Percent (2020)"), (81000006, "Synthetic Eye (2018)"), (81000001, "Synthetic Night (2019)")
        code, periods, _, rejected, summary = run(catalog={
            "2026-12-19/all-s.html": catalog_page("S", 3, 1, [saga, eye, night]),
            "2026-12-19/movies-s.html": catalog_page("S", 2, 1, [eye, night], filt="movies")})
        self.assertEqual(code, 0)
        self.assertEqual(periods, [("tt9900020", "2026-12-19", INF), ("tt9900025", "2026-12-19", INF)])
        self.assertEqual(summary["stats"]["catalog_netflix_movies"], 2)
        self.assertTrue(any("Only Movies" in r["reason"] for r in rejected))

    def test_incomplete_movies_filter_does_not_drop_titles(self):
        _, periods, _, _, summary = run(catalog={
            "2026-12-19/all-s.html": catalog_page("S", 1, 1, [(81000001, "Synthetic Night (2019)")]),
            "2026-12-19/movies-s-2.html": catalog_page("S", 130, 121, [(81000006, "Synthetic Eye (2018)")], filt="movies")})
        self.assertIn(("tt9900020", "2026-12-19", INF), periods)
        self.assertTrue(any("catalog movies S: missing page(s) [1]" in w for w in summary["warnings"]))

    def test_catalog_completeness_and_placement(self):
        code, _, _, _, summary = run(catalog={
            "2026-12-19/s-2.html": catalog_page("S", 130, 121, [(81000001, "Synthetic Night (2019)")]),
            "2026-11-01/s-1.html": catalog_page("S", 1, 1, [(81000004, "Synthetic Dawn (2021)")]),
            "loose.html": catalog_page("S", 1, 1, [])})
        text = " | ".join(summary["warnings"] + summary["errors"])
        self.assertEqual(code, 1)
        self.assertIn("catalog pages go in catalog/YYYY-MM-DD/", text)
        self.assertIn("using the latest, 2026-12-19", text)
        self.assertIn("catalog all S: missing page(s) [1]", text)
        self.assertIn("no pages for #0-9, A, B", text)


if __name__ == "__main__":
    unittest.main()
