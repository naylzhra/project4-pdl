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
make setup       # btree_gist, tabel master movies, fungsi temporal DML, predikat Allen
make schema      # setup + semua tabel riwayat
make test-dml    # tes INSERT/UPDATE/DELETE temporal (data sintetis, di-rollback)
make test        # semua tes (preprocessing + SQL)
make availability  # pipeline availability: IMDb dump, preprocessing, load
make test-availability # tes predikat Allen dan query availability (data sintetis, di-rollback)
make demo-availability # load dan jalankan 5 contoh query availability
make load-rating   # load riwayat rating yang sudah disertakan
make generate-genres # buat pemetaan genre dari IMDb untuk query genre
make psql        # shell psql interaktif
make reset       # hapus volume database, mulai dari nol
```

Repo di-mount ke container pada `/workspace`, jadi file SQL dijalankan dengan
`psql -f /workspace/sql/...` dan `\copy` membaca dari `/workspace/data/...`.

## Struktur

```
docs/                         spesifikasi tugas
sql/00_setup/                 extension, tabel master movies, fungsi temporal DML dan predikat Allen (dipakai semua tabel)
sql/01_availability/          tabel availability_history + load data + query periode
sql/02_rating/                tabel rating_history + load data + pencatatan perubahan + coalesce
sql/03_popularity/            tabel popularity_history
sql/04_integration/           pemetaan genre, operasi temporal, dan query integrasi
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

Hasil saat ini (archive Jan 2014–Des 2026 s.d. 18 Des lengkap, 156 bulan dalam 319 halaman; catalog
Only Movies 29 Des 2026 lengkap `#0-9` dan A–Z, 60 halaman): 27.821 entri archive + 5.608 judul
catalog → **14.061 film, 18.734 periode, 3.850 masih tersedia**, dengan tanggal ditambahkan paling
awal 15 Sep 2014. Dibuang:

| Alasan | Archive | Catalog |
|---|---|---|
| tanggal tambah `Unknown` di situs | 7.130 | – |
| serial/special/bukan film | 1.899 | – |
| tidak cocok di IMDb (sebagian besar serial, siaran olahraga, klip pendek) | 2.876 | 1.572 |
| ambigu di IMDb, atau tanpa tahun rilis untuk memilih kandidat | 223 | 63 |
| periode kosong (tanggal hapus ≤ tanggal tambah) | 3 | – |
| entri duplikat | 2 | – |

Hampir semua tanggal `Unknown` berasal dari archive lama (2014: 921, 2015: 3.570, 2016: 1.670,
2017: 524, 2018: 246, 2019 ke atas: 199), sehingga riwayat 2014–2016 jauh kurang lengkap dibanding
tahun-tahun berikutnya. Ada 167 periode yang digabung saat coalesce, termasuk versi bahasa berbeda
dari film yang sama.

### Allen's 13 Interval Relationships

Predikat di [`sql/00_setup/03_allen.sql`](sql/00_setup/03_allen.sql) menerima dua `daterange`, sehingga
berlaku untuk kolom `valid_period` tabel riwayat mana pun. Dengan interval *closed-open*
`a = [a⁻, a⁺)` dan `b = [b⁻, b⁺)`:

| Predikat | Syarat | Invers |
|---|---|---|
| `allen_before(a, b)` | `a⁺ < b⁻` (ada jeda minimal satu hari) | `allen_after` |
| `allen_meets(a, b)` | `a⁺ = b⁻` (b dimulai tepat pada hari pertama a tidak berlaku) | `allen_met_by` |
| `allen_overlaps(a, b)` | `a⁻ < b⁻ < a⁺ < b⁺` | `allen_overlapped_by` |
| `allen_starts(a, b)` | `a⁻ = b⁻`, `a⁺ < b⁺` | `allen_started_by` |
| `allen_during(a, b)` | `a⁻ > b⁻`, `a⁺ < b⁺` | `allen_contains` |
| `allen_finishes(a, b)` | `a⁻ > b⁻`, `a⁺ = b⁺` | `allen_finished_by` |
| `allen_equals(a, b)` | `a⁻ = b⁻`, `a⁺ = b⁺` | `allen_equals` |

`allen_relation(a, b)` mengembalikan nama satu-satunya relasi yang berlaku, dan `allen_inverse(nama)`
inversnya. `infinity` diperlakukan sebagai nilai batas biasa: dua film yang sama-sama masih tersedia
berelasi `finishes`/`finished_by`/`equals`. Range kosong atau tanpa batas (`NULL`) tidak punya relasi.
Karena `availability_history` selalu ter-*coalesce*, dua periode film yang **sama** tidak pernah
berelasi `meets` atau overlap: periode yang bersambung sudah digabung menjadi satu.

Pemetaan ke operator range PostgreSQL: `<<` = before ∪ meets, `>>` = after ∪ met_by,
`-|-` = meets ∪ met_by, `&&` = 9 relasi yang beririsan, `<@` = starts ∪ during ∪ finishes ∪ equals,
`@>` = inversnya.

### Query periode

| Fungsi | Semantik |
|---|---|
| `availability_on(tanggal)` | film yang tersedia pada satu tanggal |
| `availability_in_period(from, to)` | film yang tersedia minimal satu hari dalam `[from,to)`: periode asli, periode yang dipotong ke jendela, jumlah hari, dan relasi Allen periode terhadap jendela |
| `availability_throughout(from, to)` | film yang tersedia setiap hari dalam `[from,to)` (relasi `equals`, `contains`, `started_by`, `finished_by`) |
| `availability_relations(film_a, film_b)` | relasi Allen setiap pasangan periode dua film |

```sql
SELECT * FROM availability_in_period('2025-12-01', '2026-01-01') WHERE relation = 'overlaps';
SELECT * FROM availability_throughout('2025-12-01', '2026-01-01');
SELECT allen_relation('[2025-01-01,2025-02-01)', '[2025-02-01,2025-03-01)');
```

Tes [`sql/tests/test_availability.sql`](sql/tests/test_availability.sql) memeriksa ke-13 predikat
dengan contoh per relasi, lalu secara exhaustive pada semua pasangan dari 27 interval (termasuk
`infinity`): tepat satu predikat berlaku, semua 13 relasi muncul, `relation(b, a)` adalah invers
`relation(a, b)`, dan hasilnya konsisten dengan operator range PostgreSQL. Query periode diuji pada
film sintetis, termasuk batas *closed-open* dan efek `vt_insert`/`vt_delete`.

Pada data riil, ke-13 relasi muncul di antara 350,9 juta pasangan periode film berbeda, dari
`before`/`after` (138,6 juta per arah) sampai `starts`/`started_by` (180.693 per arah). `equals`
berjumlah 14,9 juta pasangan, sebagian besar karena 3.850 film catalog berbagi periode yang sama
`[2026-12-29, infinity)`.

[`04_queries.sql`](sql/01_availability/04_queries.sql) (`make demo-availability`) berisi 5 query
yang menguji fungsi-fungsi di atas pada data riil:

1. `availability_on`: film yang tersedia pada 1 Januari 2022 (timeslice).
2. `availability_in_period`: film yang tersedia pada Januari–Maret 2019, dikelompokkan menurut relasi
   Allen periode tayangnya terhadap periode itu (jumlah film, rata-rata hari, contoh judul).
3. `availability_throughout`: film yang tersedia tanpa putus sepanjang 2017–2021.
4. `allen_relation`: satu pasangan film nyata untuk setiap relasi dari ke-13 relasi Allen (periode yang
   dimulai pada 2018).
5. `availability_relations`: film dan sekuelnya (judul `X` dan `X 2`) yang pernah tersedia bersamaan,
   dengan relasi Allen antarperiode tayang dan jumlah hari keduanya tersedia bersamaan.

Jumlah film per tanggal paling lengkap pada 2018–2019 (sekitar 2.900 film). Sebelum 2017
jumlahnya lebih kecil karena situs tidak mencatat tanggal ditambahkan untuk banyak judul lama. Mulai
2020 jumlahnya terus menurun (1 Jan 2026: 618 film) karena archive hanya memuat judul yang **sudah
dihapus**. Film yang masih tersedia hanya diketahui dari catalog, yang tidak mencantumkan tanggal
ditambahkan, sehingga periodenya baru tercatat mulai tanggal snapshot (29 Des 2026: 3.850 film).
Periode tayang film-film itu sebelum snapshot tidak tercatat.


## Rating

### Tabel `rating_history`

| Kolom | Tipe | Keterangan |
|---|---|---|
| `movie_id` | `TEXT` FK → `movies` | IMDb tconst |
| `rating` | `NUMERIC(3,1)` | rata-rata rating IMDb, 1–10 |
| `valid_from` | `DATE` | hari pertama nilai berlaku (inklusif) |
| `valid_to` | `DATE` | akhir periode (eksklusif), `infinity` = rating terkini |
| `valid_period` | `DATERANGE` (generated) | `[valid_from, valid_to)` |

Constraint: satu film punya paling banyak satu rating pada satu tanggal (`WITHOUT OVERLAPS`), dan
dua periode bersebelahan tidak boleh bernilai sama (`EXCLUDE ... WITH -|-`, deferrable), sehingga
tabel selalu ter-*coalesce*.

### Data & preprocessing

[IMDb Non-Commercial Datasets](https://developer.imdb.com/non-commercial-datasets/) hanya memuat
rating **saat ini**. Riwayatnya disusun dari salinan `title.ratings.tsv.gz` yang diarsipkan
[Wayback Machine](https://web.archive.org/web/2018*/https://datasets.imdbws.com/title.ratings.tsv.gz):
arsip pertama yang dapat dipakai pada tiap bulan, ditambah arsip terbaru. Film yang diambil adalah
film pada modul availability dan popularity, dicocokkan langsung dengan `tconst`.

```bash
make load-rating             # langsung load CSV yang sudah disertakan
make rating                  # ulang preprocessing dari rating_snapshots.csv, lalu load
make rating-data             # opsional: unduh ulang arsip (sekitar 450 MB; file yang sudah ada dilewati)
make test-preprocess-rating  # 11 unit test Python
make test-rating             # tes SQL (data sintetis, rollback)
```

#### Pemetaan valid time

- Rating pada satu snapshot dianggap berlaku sampai snapshot berikutnya:
  `[snapshot, snapshot berikutnya)`. Tanggal perubahan yang sebenarnya di antara dua snapshot tidak
  diketahui.
- Masa berlaku itu dibatasi **100 hari**. Jika snapshot berikutnya lebih lama dari itu, sisanya
  dibiarkan kosong (rating tidak diketahui), bukan diisi dengan rating lama.
- Rating pada snapshot terbaru dicatat sampai `infinity`.
- Film yang tidak ada pada suatu snapshot tidak punya rating pada periode itu.
- Periode bersebelahan dengan rating sama digabung (coalesce).

#### Cakupan

Arsip dataset ini baru ada sejak 25 Maret 2018, sehingga riwayat sebelum tanggal itu tidak tersedia.

| Tahun | 2018 | 2019 | 2020 | 2021 | 2022 | 2023 | 2024 | 2025 | 2026 |
|---|---|---|---|---|---|---|---|---|---|
| Snapshot | 2 | 0 | 2 | 3 | 9 | 12 | 12 | 12 | 13 |

Periode tanpa data untuk semua film: 8 Okt 2018–2 Apr 2020, 12–16 Jul 2020, 25 Okt 2020–2 Mar 2021,
11 Jun–8 Agu 2021, dan 17 Jan–21 Feb 2022.

#### Output

| File | Isi |
|---|---|
| `data/raw/rating/rating_snapshots.csv` | `snapshot_date,movie_id,rating,num_votes`, ekstrak dari arsip |
| `data/raw/rating/source.json` | timestamp Wayback dan SHA-256 setiap arsip |
| `data/processed/rating/movies.csv` | `movie_id,title,release_year,netflix_id` |
| `data/processed/rating/rating_history.csv` | `movie_id,rating,valid_from,valid_to` |
| `data/processed/rating/rejected.csv` | film tanpa rating di semua snapshot |
| `data/processed/rating/summary.json` | statistik dan periode tanpa data |

Hasil saat ini: 65 snapshot, 820.584 observasi → **13.967 film, 107.906 periode**; 11.956 film pernah
berubah rating, dan 106 film tidak punya rating di snapshot mana pun.

### Operasi

| Fungsi | Semantik |
|---|---|
| `rating_record(movie_id, rating, tanggal)` | catat rating yang teramati mulai `tanggal`: periode lama ditutup jika nilainya berubah, tidak ada baris baru jika sama. Ditolak jika mendahului riwayat yang sudah tercatat; koreksi masa lalu memakai `vt_update` |
| `rating_coalesce(tabel)` | COALESCE: gabungkan periode yang overlap/bersebelahan dengan film dan rating sama, dari tabel atau view mana pun yang berkolom `movie_id, rating, valid_from, valid_to`. Tabel sumber tidak diubah |
| `rating_at_least(min, from, to)` | periode maksimal selama film punya rating ≥ `min`; kolom rating dibuang, lalu hasilnya di-coalesce |

`rating_coalesce` menggabungkan hasil query atau data mentah tanpa mengubahnya, sedangkan
`vt_coalesce` memperbarui tabel riwayat di tempat dan dipakai otomatis oleh `vt_update`.

Tabel `rating_history` sudah ter-coalesce, tetapi hasil proyeksinya belum tentu. Rating 7,0 lalu 7,2
adalah dua baris, padahal sama-sama memenuhi "rating ≥ 7". Tanpa coalesce, lama periodenya terhitung
terlalu pendek:

```sql
SELECT rating_record('tt0111161', 9.3, '2027-01-01');
SELECT * FROM rating_at_least(8, '2022-07-01', '2026-12-25');
```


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

## Temporal Integration

Integrasi menggabungkan `availability_history`, `rating_history`, dan `popularity_history` melalui
`movie_id` (IMDb `tconst`) yang sama dengan tabel `movies`. Fungsi ada di
[`sql/04_integration/03_operations.sql`](sql/04_integration/03_operations.sql); semua periode hasil
dipotong ke jendela `[from,to)`.

| Fungsi | Semantik |
|---|---|
| `integration_temporal_join(from, to, min_rating=1, max_rank=10)` | temporal JOIN: irisan periode ketika film tersedia, berating ≥ `min_rating`, dan berada di rank ≤ `max_rank`, beserta rating dan rank-nya; periode dengan rating dan rank sama di-coalesce |
| `integration_temporal_union(from, to)` | temporal UNION: gabungan cakupan ketiga riwayat per film, dipecah pada setiap batas sumber; kolom `sources` mencatat sumber yang berlaku pada periode itu |
| `integration_set_difference(from, to, min_rating=1, max_rank=10)` | temporal SET DIFFERENCE: periode tersedia dikurangi periode ketika film sekaligus berating ≥ `min_rating` dan masuk rank ≤ `max_rank` |

### Pemetaan genre

Tabel `movie_genres(movie_id, genre)` dibuat dari kolom `genres` IMDb `title.basics` untuk semua film
di `movies.csv` ketiga modul. Hasil saat ini: 32.217 baris, **14.017 film, 26 genre**; 56 film tidak
punya genre di IMDb (`\N`) sehingga tidak masuk pemetaan.

### Query analisis gabungan

[`04_queries.sql`](sql/04_integration/04_queries.sql) menganalisis periode `2024-01-01` sampai
`2026-12-25`:

1. Film rank 1 yang rating-nya lebih rendah daripada film Top 10 lain pada waktu yang sama (JOIN).
2. Film yang kembali masuk Top 10 setelah jeda, selama jeda itu tetap tersedia dan berating ≥ 7.
3. Lonjakan peringkat terbesar pada dua periode Top 10 berurutan, selama film tersedia dan berating.
4. Genre dominan Top 10 pada setiap kuartal, beserta rata-rata rating tertimbang durasi.
5. Genre dengan rating tertinggi tetapi proporsi waktu Top 10 terendah selama tersedia.
6. Film dengan bukti lengkap availability, rating, dan Top 10 (UNION).
7. Film yang tersedia di luar periode berating ≥ 7 dan masuk Top 10 (SET DIFFERENCE).

```bash
make generate-genres     # buat ulang pemetaan genre dari movies.csv ketiga modul
make test-integration    # tes JOIN, UNION, SET DIFFERENCE (fixture sintetis, rollback)
make demo-integration    # load ketiga dataset dan pemetaan genre, lalu jalankan 7 query
```
