# IF4040 Project IV — Basis Data Temporal Netflix

Pemodelan basis data temporal (valid time) untuk riwayat **ketersediaan**, **rating**, dan
**popularitas** film di Netflix. DBMS: **PostgreSQL 18** (lewat Docker).

| Sumber | Tabel |
|---|---|
| [New on Netflix Archive](https://usa.newonnetflix.info/archive) | `availability_history` |
| [IMDb Non-Commercial Datasets](https://developer.imdb.com/non-commercial-datasets/) | `rating_history` |
| [Netflix Top 10](https://www.netflix.com/tudum/top10) | `popularity_history` |

## Menjalankan

Kebutuhan: Docker Desktop, `make`, Python 3.9+ (hanya standard library).

```bash
make up          # nyalakan PostgreSQL 18 (host port 5433, user/pass/db: pdl/pdl/netflix_temporal)
make setup       # btree_gist, tabel master movies, fungsi temporal DML
make schema      # setup + semua tabel riwayat
make test-dml    # tes INSERT/UPDATE/DELETE temporal (data sintetis, di-rollback)
make test        # semua tes (preprocessing + DML)
make availability  # pipeline availability: IMDb dump, preprocessing, load
make psql        # shell psql interaktif
make reset       # hapus volume database, mulai dari nol
```

Repo di-mount ke container pada `/workspace`, jadi file SQL dijalankan dengan
`psql -f /workspace/sql/...` dan `\copy` membaca dari `/workspace/data/...`.

## Struktur

```
docs/                         spesifikasi tugas
sql/00_setup/                 extension, tabel master movies, fungsi temporal DML (dipakai semua tabel)
sql/01_availability/          tabel availability_history + load data
sql/02_rating/                tabel rating_history
sql/03_popularity/            tabel popularity_history
sql/04_integration/           operasi lintas tabel
sql/tests/                    tes
preprocessing/<sumber>/       script preprocessing + unit test
data/raw/<sumber>/            data mentah (dump IMDb besar di-gitignore)
data/processed/<sumber>/      hasil preprocessing yang di-load
```

## Konvensi

1. **Identitas film**: `movie_id` = IMDb `tconst` (mis. `tt0111161`), kunci di `movies` dan di semua
   tabel riwayat. Netflix id disimpan di `movies.netflix_id`.
2. **Granularitas**: `DATE` (harian).
3. **Interval**: *closed-open* `[valid_from, valid_to)`, `valid_to` **eksklusif**.
   `[a,b)` dan `[b,c)` bersebelahan (*meets*), tidak tumpang tindih.
4. **Periode yang masih berlangsung**: `valid_to = 'infinity'` (bukan `NULL`).
5. **Representasi fisik**: *tuple timestamping*. Setiap tabel riwayat punya kolom
   `valid_from DATE`, `valid_to DATE`, dan kolom generated
   `valid_period DATERANGE GENERATED ALWAYS AS (daterange(valid_from, valid_to, '[)')) STORED`,
   dengan kunci temporal PostgreSQL 18 `PRIMARY KEY (movie_id, valid_period WITHOUT OVERLAPS)`.
6. Tabel riwayat tidak memakai kolom surrogate id (serial/identity): semua kolom selain kunci dan
   waktu dianggap atribut nilai oleh fungsi DML.

## Operasi temporal INSERT / UPDATE / DELETE

PostgreSQL 18 belum mendukung `UPDATE/DELETE ... FOR PORTION OF`, sehingga modifikasi *sequenced*
diimplementasikan sebagai fungsi PL/pgSQL generik di
[`sql/00_setup/02_temporal_dml.sql`](sql/00_setup/02_temporal_dml.sql). Fungsi menerima nama tabel,
kunci (JSON), periode, dan nilai (JSON), sehingga berlaku untuk tabel riwayat mana pun yang
mengikuti konvensi di atas.

| Fungsi | Semantik |
|---|---|
| `vt_insert(tabel, kunci, from, to='infinity', nilai='{}')` | fakta berlaku selama `[from,to)`. Digabung dengan periode bernilai sama yang overlap/bersebelahan; ditolak jika overlap dengan periode bernilai berbeda |
| `vt_update(tabel, kunci, from, to, nilai)` | ubah nilai hanya selama `[from,to)`; periode yang terpotong dipecah, lalu di-coalesce |
| `vt_delete(tabel, kunci, from, to='infinity')` | hapus fakta selama `[from,to)`; periode dipotong atau dipecah dua |
| `vt_coalesce(tabel, kunci)` | gabungkan periode bersebelahan yang nilainya sama |

```sql
SELECT vt_insert('availability_history', '{"movie_id":"tt0111161"}', '2021-01-01');
SELECT vt_delete('availability_history', '{"movie_id":"tt0111161"}', '2021-03-01', '2021-06-01');
SELECT vt_delete('availability_history', '{"movie_id":"tt0111161"}', '2023-01-01');

SELECT vt_insert('rating_history', '{"movie_id":"tt0111161"}', '2024-01-01', 'infinity', '{"rating":9.3}');
SELECT vt_update('rating_history', '{"movie_id":"tt0111161"}', '2025-01-01', 'infinity', '{"rating":9.2}');
```

Tes di [`sql/tests/test_temporal_dml.sql`](sql/tests/test_temporal_dml.sql) mencakup 28 skenario
pada `availability_history` (tanpa atribut nilai) dan tabel demo bernilai `rating`.

## Availability

### Tabel `availability_history`

| Kolom | Tipe | Keterangan |
|---|---|---|
| `movie_id` | `TEXT` FK → `movies` | IMDb tconst |
| `valid_from` | `DATE` | hari pertama tersedia (inklusif) |
| `valid_to` | `DATE` | hari pertama tidak tersedia (eksklusif), `infinity` = masih tersedia |
| `valid_period` | `DATERANGE` (generated) | `[valid_from, valid_to)` |

Constraint: interval tidak kosong; periode satu film tidak boleh overlap (`WITHOUT OVERLAPS`) dan
tidak boleh bersebelahan (`EXCLUDE ... WITH -|-`, deferrable), sehingga tabel selalu
ter-*coalesce*: satu baris = satu periode ketersediaan maksimal.

### Data & preprocessing

Situs New on Netflix memblokir akses otomatis (Cloudflare, HTTP 403), jadi halaman disimpan lewat
browser sebagai HTML (`Cmd+S`, format *Web Page, HTML Only* atau *Complete*). Ada dua sumber:

| Sumber | Isi | Lokasi & nama file |
|---|---|---|
| Archive (`/archive/date/all/YYYY-MM`, halaman berikutnya `?start=120`, `?start=240`, …) | judul yang **sudah dihapus** dari Netflix USA pada bulan tersebut, dengan tanggal ditambahkan dan tanggal dihapus | `data/raw/availability/archive/MM-YY-HALAMAN.html`, mis. `11-26-1.html`, `11-26-2.html` |
| Catalog (`/catalog`, per huruf awal, 120 judul per halaman; disarankan filter **Only Movies**) | judul yang **masih tersedia** saat halaman disimpan (tanpa tanggal) | `data/raw/availability/catalog/YYYY-MM-DD/<bebas>.html`, folder = tanggal penyimpanan |

Nama archive boleh memakai pemisah `-`, `_`, `.`, atau `:` (macOS menyimpan `/` yang diketik di
dialog Save sebagai `:`, jadi `11/26-1` juga diterima).

Pipeline lengkap (unduh dump IMDb bila belum ada → preprocessing → load ke PostgreSQL):

```bash
make availability
```

#### Pemeriksaan otomatis

Setiap file dicek terhadap isi halamannya sendiri; hasilnya dicetak dan disimpan di `summary.json`.

| Kondisi | Akibat |
|---|---|
| nama archive tidak berpola `MM-YY-HALAMAN` | ERROR, file dilewati |
| bulan di header halaman (`Nov '26`) ≠ bulan di nama file | ERROR, file dilewati |
| file catalog tidak berada di folder `catalog/YYYY-MM-DD/` | ERROR, file dilewati |
| jumlah entri ≠ "Showing A to B" di halaman | WARNING |
| nomor halaman di nama ≠ posisi entri (mis. `-2` tapi isinya judul 1–120) | WARNING |
| ada halaman yang hilang dalam satu bulan / satu huruf + filter catalog | WARNING, daftar halaman yang hilang |
| ada bulan yang terlewat di antara bulan pertama dan terakhir | WARNING |
| catalog: huruf yang belum ada sama sekali | WARNING |
| lebih dari satu folder snapshot catalog | WARNING, dipakai yang terbaru |

Jika ada ERROR, script keluar dengan status 1 dan data **tidak** di-load. Load juga menolak file
hasil yang kosong sehingga data lama tidak terhapus.

#### Pemetaan valid time

- Archive: tanggal ditambahkan → `valid_from`; tanggal dihapus → `valid_to` (eksklusif, hari pertama
  judul tidak lagi tersedia). Judul yang kembali tayang (`[Streaming Again]`) muncul sebagai entri
  terpisah per periode.
- Catalog: catalog tidak mencantumkan tanggal ditambahkan, sehingga periode dicatat
  `[tanggal snapshot, infinity)`, artinya "diketahui tersedia sejak tanggal snapshot". Tanggal awal
  sebenarnya tidak dikarang.
- Entri archive dengan tanggal `Unknown` di situs dibuang (tanggal tidak dikarang).
- Periode yang overlap/bersebelahan untuk film yang sama digabung (coalesce), termasuk versi bahasa
  berbeda dari film yang sama (mis. *Game Over* versi Tamil/Telugu/Hindi = satu `tconst`).

#### Film vs serial (pemetaan ke IMDb)

Archive dan catalog tidak membedakan film dan serial, sehingga jenis judul ditentukan dari IMDb
(`title.basics.tsv.gz`, + `title.ratings.tsv.gz` untuk jumlah vote):

1. Judul dinormalisasi (huruf kecil, tanpa aksen/tanda baca/artikel awal) dan dicocokkan dengan
   tahun rilis, toleransi ±1 tahun. Judul berbentuk `Judul (Judul Asli)` dicoba dengan kedua nama.
   Judul lengkap diambil dari atribut `title` gambar karena judul di heading bisa terpotong.
   Judul di heading entri juga dicoba (mis. *187 (One Eight Seven)*).
2. Judul hanya diterima jika cocok dengan tepat satu entri bertipe `movie`/`tvMovie`. Kecocokan ke
   `tvSeries`/`tvMiniSeries`/`tvSpecial` dibuang.
   - Judul yang tercantum di halaman catalog **Only Movies** dianggap film oleh Netflix, sehingga hanya
     dicocokkan ke entri film IMDb (serial bernama sama diabaikan).
   - Jika semua halaman Only Movies untuk satu huruf lengkap, judul dari halaman catalog biasa pada huruf
     itu yang tidak ada di Only Movies dibuang sebagai bukan film.
   - Filter halaman dideteksi otomatis dari tautan `/catalog/a2z/<filter>/…` di halaman.
3. Jika ada beberapa kandidat, dipilih kandidat dengan jumlah vote ≥ 10× kandidat berikutnya; selain
   itu dibuang sebagai ambigu.

#### Output (`data/processed/availability/`)

| File | Isi |
|---|---|
| `movies.csv` | `movie_id,title,release_year,netflix_id` |
| `availability_history.csv` | `movie_id,valid_from,valid_to` |
| `rejected.csv` | setiap judul/entri yang dibuang beserta alasannya |
| `summary.json` | statistik per langkah, cakupan bulan/huruf, error & warning |

Hasil saat ini (archive Jan–Des 2026 lengkap s.d. 18 Des; catalog 19 Des 2026 baru bagian `#0-9`):
1.646 entri archive + 130 judul catalog → **1.270 film, 1.303 periode, 70 masih tersedia**. Dibuang:
183 serial/special/bukan film, 267 tidak cocok/ambigu di IMDb (sebagian besar serial, siaran
olahraga, dan klip pendek), 14 entri archive yang tanggal tambahnya `Unknown` di situs.

Pada huruf `#0-9`, 70 dari 88 judul Only Movies Netflix berhasil dipetakan ke IMDb, tanpa satu pun judul non-film; sisanya
sebagian besar klip pendek yang memang bukan film panjang di IMDb.


## Popularity

Sumber: [Netflix Top 10 — country charts](https://www.netflix.com/tudum/top10/united-states/films)
dan [unduhan TSV resmi](https://www.netflix.com/tudum/top10/data/all-weeks-countries.tsv).
Cakupan: **US, Films**, minggu berakhir 7 Jan 2024–20 Des 2026 (155 minggu).
Data tingkat negara berisi peringkat, bukan jumlah penonton. Setiap minggu Senin–Minggu
direpresentasikan interval `[week - 6 hari, week + 1 hari)`; ini validitas observasi
mingguan, bukan peringkat harian. Riwayat popularitas tidak menggunakan `infinity`.

### Menjalankan modul

```bash
make load-popularity             # langsung load CSV riil yang sudah disertakan
make test-preprocess-popularity  # 10 unit test Python
make test-popularity             # tes SQL (fixture sintetis, rollback)
make demo-popularity             # load dan jalankan 5 contoh query SQL
```

Opsional, ulang preprocessing (dump IMDb akan diunduh bila belum ada):

```bash
make popularity
# atau unduh TSV lengkap terbaru dan gunakan jendela waktu sendiri
make popularity-data
make popularity TOP10_RAW=data/raw/popularity/all-weeks-countries.tsv TOP10_FROM=2024-01-01 TOP10_TO=2026-12-20
```

`data/raw/popularity/us_films_2024_2026.tsv` adalah ekstrak dari unduhan Netflix, bukan
data sintetis. Jika unduhan lengkap ditolak (HTTP 403), unduh melalui tombol download
di Netflix Tudum, simpan sebagai TSV (tab-separated) dengan header yang sama.
Snapshot IMDb dapat berubah pada pengunduhan ulang; CSV yang disertakan adalah hasil tetap
dari sumber yang dicatat di `data/raw/popularity/source.json`.

### Skema dan operasi

`popularity_history(movie_id, rank, valid_from, valid_to, valid_period)` memakai DATE
harian, kunci temporal `(movie_id, valid_period WITHOUT OVERLAPS)`, FK ke `movies`,
dan constraint exclusion tambahan agar satu rank tidak diisi dua film pada waktu sama.
Rank 1–10; interval finite dan non-empty. Tidak ada surrogate ID.

| Operasi | Fungsi |
|---|---|
| Selection | `popularity_selection(from, to, max_rank)`: filter rank dan iriskan interval |
| Projection | `popularity_projection(from, to, max_rank)`: hilangkan rank, gabungkan interval keanggotaan yang bertetangga |
| Timeslice | `popularity_timeslice(date)`: relasi snapshot `(movie_id, rank)` |
| Analisis periode | `popularity_top_period(from, to)`: durasi, rank terbaik, rata-rata tertimbang |

Output preprocessing: `movies.csv`, `popularity_history.csv`, `rejected.csv`,
`matches.csv` (audit pencocokan), dan `summary.json`.
Dari 1.550 observasi, 1.344 berhasil dipetakan ke 626 film, 206 ditolak; 1.220 interval.
Karena data Top 10 tidak menyertakan IMDb ID maupun tahun film, pencocokan judul dan
dominasi vote adalah heuristik; hasil yang ambigu ditolak dan daftar matches untuk audit.
Snapshot timeslice bisa memiliki kurang dari sepuluh peringkat karena pemetaan yang tidak lengkap,
bukan karena Netflix tidak punya daftar Top 10 lengkap.
