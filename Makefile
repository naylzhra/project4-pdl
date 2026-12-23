PSQL = docker compose exec -T db psql -U pdl -d netflix_temporal -v ON_ERROR_STOP=1 -X
PY   = python3
IMDB = data/raw/imdb
IMDB_URL = https://datasets.imdbws.com
TOP10_URL = https://www.netflix.com/tudum/top10/data/all-weeks-countries.tsv
TOP10_RAW ?= data/raw/popularity/us_films_2024_2026.tsv
TOP10_FROM ?= 2024-01-01
TOP10_TO ?= 2026-12-20

.PHONY: up down reset psql setup schema test-dml test \
        imdb-data availability preprocess-availability load-availability test-preprocess-availability \
        popularity-data popularity preprocess-popularity load-popularity test-preprocess-popularity \
        test-popularity demo-popularity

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

schema: setup
	$(PSQL) -f /workspace/sql/01_availability/01_table.sql
	$(PSQL) -f /workspace/sql/03_popularity/01_table.sql
	$(PSQL) -f /workspace/sql/03_popularity/03_operations.sql

test-dml: schema
	$(PSQL) -f /workspace/sql/tests/test_temporal_dml.sql

test: test-preprocess-availability test-preprocess-popularity test-dml test-popularity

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
