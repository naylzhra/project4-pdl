import argparse
import csv
import gzip
from pathlib import Path


def movie_ids(paths: list[Path]) -> set[str]:
    ids: set[str] = set()
    for path in paths:
        with path.open(encoding="utf-8", newline="") as handle:
            ids.update(row["movie_id"] for row in csv.DictReader(handle))
    return ids


def build(imdb_basics: Path, movies: list[Path], out: Path) -> int:
    wanted = movie_ids(movies)
    rows: set[tuple[str, str]] = set()

    with gzip.open(imdb_basics, "rt", encoding="utf-8", newline="") as handle:
        reader = csv.DictReader(handle, delimiter="\t", quoting=csv.QUOTE_NONE)
        for row in reader:
            movie_id = row["tconst"]
            if movie_id not in wanted:
                continue
            for genre in row["genres"].split(","):
                if genre and genre != "\\N":
                    rows.add((movie_id, genre))

    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(["movie_id", "genre"])
        writer.writerows(sorted(rows))
    return len(rows)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--imdb-basics", type=Path, required=True)
    parser.add_argument("--movies", type=Path, nargs="+", required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    print(f"Wrote {build(args.imdb_basics, args.movies, args.out)} genre mappings")


if __name__ == "__main__":
    main()
