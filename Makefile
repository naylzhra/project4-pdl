PSQL = docker compose exec -T db psql -U pdl -d netflix_temporal -v ON_ERROR_STOP=1 -X
PY   = python3
IMDB = data/raw/imdb
IMDB_URL = https://datasets.imdbws.com
TOP10_URL = https://www.netflix.com/tudum/top10/data/all-weeks-countries.tsv
TOP10_RAW ?= data/raw/popularity/us_films_2024_2026.tsv
TOP10_FROM ?= 2024-01-01
TOP10_TO ?= 2026-12-20
FILMS = data/processed/availability/movies.csv data/processed/popularity/movies.csv
RATING_FROM ?= 2018-01-01
RATING_TO ?= 2026-12-24

.PHONY: up down reset psql setup schema test-dml test test-integration \
        imdb-data availability preprocess-availability load-availability test-preprocess-availability \
        test-availability demo-availability archive-pages \
        popularity-data popularity preprocess-popularity load-popularity test-preprocess-popularity \
        test-popularity demo-popularity \
        rating-data rating preprocess-rating load-rating test-preprocess-rating test-rating \
        generate-genres load-genres demo-integration

up:
	docker compose up -d --wait

down:
	docker compose down

reset:
	docker compose down -v
	docker compose up -d --wait

psql:
	docker compose exec db psql -U pdl -d netflix_temporal

setup: up
	$(PSQL) -f /workspace/sql/00_setup/00_extensions.sql
	$(PSQL) -f /workspace/sql/00_setup/01_movies.sql
	$(PSQL) -f /workspace/sql/00_setup/02_temporal_dml.sql
	$(PSQL) -f /workspace/sql/00_setup/03_allen.sql

schema: setup
	$(PSQL) -f /workspace/sql/04_integration/01_genres.sql
	$(PSQL) -f /workspace/sql/01_availability/01_table.sql
	$(PSQL) -f /workspace/sql/01_availability/03_operations.sql
	$(PSQL) -f /workspace/sql/02_rating/01_table.sql
	$(PSQL) -f /workspace/sql/02_rating/03_operations.sql
	$(PSQL) -f /workspace/sql/03_popularity/01_table.sql
	$(PSQL) -f /workspace/sql/03_popularity/03_operations.sql
	$(PSQL) -f /workspace/sql/04_integration/03_operations.sql

test-dml: schema
	$(PSQL) -f /workspace/sql/tests/test_temporal_dml.sql

test: test-preprocess-availability test-preprocess-rating test-preprocess-popularity test-dml test-availability test-rating test-popularity test-integration

imdb-data: $(IMDB)/title.basics.tsv.gz $(IMDB)/title.ratings.tsv.gz

$(IMDB)/%.tsv.gz:
	mkdir -p $(IMDB)
	curl -fL --progress-bar -o $@.part $(IMDB_URL)/$*.tsv.gz && mv $@.part $@

availability: preprocess-availability load-availability

preprocess-availability: imdb-data
	$(PY) preprocessing/availability/preprocess_availability.py \
	    --raw data/raw/availability --imdb-basics $(IMDB)/title.basics.tsv.gz \
	    --imdb-ratings $(IMDB)/title.ratings.tsv.gz --out data/processed/availability

load-availability: schema
	$(PSQL) -f /workspace/sql/01_availability/02_load.sql

test-preprocess-availability:
	$(PY) -m unittest discover -s preprocessing/availability -p 'test_*.py' -v

test-availability: schema
	$(PSQL) -f /workspace/sql/tests/test_availability.sql

archive-pages:
	$(PY) preprocessing/availability/save_archive.py --from $(ARCHIVE_FROM) --to $(ARCHIVE_TO) \
	    $(if $(BROWSER),--browser "$(BROWSER)")

demo-availability: load-availability
	$(PSQL) -f /workspace/sql/01_availability/04_queries.sql

rating-data:
	$(PY) preprocessing/rating/fetch_snapshots.py --movies $(FILMS) --out data/raw/rating \
	    --from "$(RATING_FROM)" --to "$(RATING_TO)"

preprocess-rating:
	$(PY) preprocessing/rating/preprocess_rating.py --raw data/raw/rating/rating_snapshots.csv \
	    --movies $(FILMS) --out data/processed/rating

rating: preprocess-rating
	$(MAKE) load-rating

load-rating: schema
	$(PSQL) -f /workspace/sql/02_rating/02_load.sql

test-preprocess-rating:
	$(PY) -m unittest discover -s preprocessing/rating -p 'test_*.py' -v

test-rating: schema
	$(PSQL) -f /workspace/sql/tests/test_rating.sql

popularity-data:
	mkdir -p data/raw/popularity
	curl -fL --progress-bar -o data/raw/popularity/all-weeks-countries.tsv.part $(TOP10_URL) && mv data/raw/popularity/all-weeks-countries.tsv.part data/raw/popularity/all-weeks-countries.tsv

preprocess-popularity: imdb-data
	$(PY) preprocessing/popularity/preprocess_popularity.py \
	    --raw "$(TOP10_RAW)" --imdb-basics $(IMDB)/title.basics.tsv.gz \
	    --imdb-ratings $(IMDB)/title.ratings.tsv.gz --out data/processed/popularity \
	    --from "$(TOP10_FROM)" --to "$(TOP10_TO)"

popularity: preprocess-popularity
	$(MAKE) load-popularity

load-popularity: schema
	$(PSQL) -f /workspace/sql/03_popularity/02_load.sql

test-preprocess-popularity:
	$(PY) -m unittest discover -s preprocessing/popularity -p 'test_*.py' -v

test-popularity: schema
	$(PSQL) -f /workspace/sql/tests/test_popularity.sql

demo-popularity: load-popularity
	$(PSQL) -f /workspace/sql/03_popularity/04_queries.sql

test-integration: schema
	$(PSQL) -f /workspace/sql/tests/test_integration.sql

generate-genres: $(IMDB)/title.basics.tsv.gz
	$(PY) preprocessing/integration/build_genres.py \
	    --imdb-basics $(IMDB)/title.basics.tsv.gz \
	    --movies data/processed/availability/movies.csv \
	             data/processed/rating/movies.csv \
	             data/processed/popularity/movies.csv \
	    --out data/processed/integration/movie_genres.csv

load-genres: schema
	$(PSQL) -f /workspace/sql/04_integration/02_load_genres.sql

demo-integration: load-availability load-rating load-popularity load-genres
	$(PSQL) -f /workspace/sql/04_integration/04_queries.sql

