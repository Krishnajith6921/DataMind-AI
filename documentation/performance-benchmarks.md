# Performance benchmark — 100,000 customers

Measured on 2026-12-09. One file of 100,000 synthetic customers through the whole pipeline: import → validate → detect duplicates → load to the customer master.

## Result

| Step | Rows | Time | Throughput |
|---|---:|---:|---:|
| Import (JSON → staging, `JSON_TABLE`) | 100,000 | 7.4 s | ~13,500 rows/s |
| Validate (10 rules, set-based dynamic SQL) | 100,000 | 8.9 s | ~11,300 rows/s |
| Detect duplicates (in batch + against 322 existing customers) | 100,000 | 27.9 s | ~3,600 rows/s |
| Load to master (`BULK COLLECT` + `FORALL … SAVE EXCEPTIONS`, 5,000-row chunks) | 81,478 | 5.4 s | ~15,200 rows/s |
| **Whole pipeline** | **100,000** | **≈ 50 s** | |

Step times are the database-side durations recorded in `DM_BATCH_DETAILS`.

**Outcome:** 81,478 loaded (81.5%), 13,859 rejected by rules, 4,663 held as possible duplicates, 0 failed to load.

## Accuracy at 100k

The file was generated with planted problems and an answer key (`customers_100k_issues.csv`).

| Check | Planted | Found | Missed | False |
|---|---:|---:|---:|---:|
| Rule problems (missing values, bad email/phone/type/dates, reused codes) | 16,784 | 16,784 | 0 | 0 |
| Copies (exact and near duplicates), each in the right group | 6,878 | 6,878 | 0 | 0 |

A further 782 rows were grouped that the answer key did not plant. Every one of them has the **same name and the same valid email** as an earlier row: at this size the generator produced some identical people by chance (e.g. two *Karthik Joshi* rows with `karthik.joshi994@mail.in`). Flagging them is correct.

## What the benchmark found and fixed

The first run (same file) grouped **1,643** unplanted rows. 861 of them matched on **invalid placeholder values** shared by unrelated people with a common name, for example the email `asha.nair@` or the phone `999999999999999`. The 200-row sample was too small to show this.

**Fix:** duplicate matching now compares only emails and phones that pass `VALIDATE_EMAIL_FN` / `VALIDATE_PHONE_FN`; invalid values count as unknown. The cleaned values are also computed once per row (`MATERIALIZE` hint) instead of once per use. Two regression tests were added to `test_pkg_dm_duplicate.sql`.

| | Run 1 (before) | Run 2 (after) |
|---|---:|---:|
| Unplanted rows grouped | 1,643 | 782 |
| of which matched on invalid values | 861 | 0 |
| Duplicate step time | 44.7 s | 27.9 s |
| Duplicate step share of total | 50% | 56% |

Run 1 was the first, cold run; the import and validation steps, which did not change, were also about twice as fast in run 2 because Oracle had the data cached. So the absolute times are not a clean before/after comparison; the accuracy figures are.

## Environment

| | |
|---|---|
| Database | Oracle AI Database 26ai Free 23.26, pluggable database `FREEPDB1`, default settings |
| Machine | Windows 11 laptop, Intel CPU (8 logical cores), 7.7 GB RAM, database and client on the same machine |
| Client | Python 3.10, `python-oracledb` 26.2 (thin mode), `tools/run_pipeline.py` |
| Data | `generate_customers.py --count 100000 --seed 2026 --first-code 100001` (18.8 MB JSON), 322 customers already in the master |
| Runs | Two runs, each on a new batch; figures above are from the second |

These are single measurements on a development laptop, not a tuned server: treat them as orders of magnitude.

## Where the time goes, and what to try next

Duplicate detection is the slowest step. The normalisation functions still run for every staged row and every existing customer on each run, and the pairs are assigned to groups in a PL/SQL loop. Ideas to measure next:

- store normalised email and phone in staging at import time, with an index, so matching becomes a plain indexed join;
- keep normalised columns on `DM_CUSTOMER_MASTER` instead of recomputing them for every batch;
- compare against existing customers only through those indexed columns.

## Reproduce

```
python sample-data/generate_customers.py --count 100000 --seed 2026 --first-code 100001 --out-dir sample-data/large --prefix customers_100k
.venv/Scripts/python tools/run_pipeline.py sample-data/large/customers_100k.json --batch-name "BENCHMARK 100k customers"
```
