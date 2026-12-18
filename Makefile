PSQL = docker compose exec -T db psql -U pdl -d netflix_temporal -v ON_ERROR_STOP=1 -X
PY   = python3
IMDB = data/raw/imdb
IMDB_URL = https://datasets.imdbws.com

.PHONY: up down reset psql setup schema test-dml test \
        imdb-data availability preprocess-availability load-availability test-preprocess-availability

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

test-dml: schema
	$(PSQL) -f /workspace/sql/tests/test_temporal_dml.sql

test: test-preprocess-availability test-dml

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
