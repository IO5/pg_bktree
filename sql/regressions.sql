-- Regression tests for bugs found during the audit.
-- Each section compares index results against a sequential scan.

-- Deterministic pseudo-random 64-bit hashes, plus clusters of near
-- duplicates and a large run of exact duplicates (value 777).
CREATE TABLE reg_hashes (id serial, a int8);
INSERT INTO reg_hashes (a)
SELECT ('x' || substr(md5(g::text), 1, 16))::bit(64)::int8
FROM generate_series(1, 2000) g;
INSERT INTO reg_hashes (a)
SELECT c.a # (1::int8 << (k % 64))
FROM (SELECT a FROM reg_hashes WHERE id <= 200) c, generate_series(1, 10) k;
INSERT INTO reg_hashes (a) SELECT 777 FROM generate_series(1, 3000);
INSERT INTO reg_hashes (a) VALUES (NULL), (NULL);
CREATE INDEX reg_hashes_idx ON reg_hashes USING spgist (a bktree_ops);
VACUUM ANALYZE reg_hashes;

-- Reference counts from a sequential scan.
SET enable_indexscan = off;
SET enable_indexonlyscan = off;
SET enable_bitmapscan = off;
SELECT count(*) FROM reg_hashes WHERE a IS NOT NULL;
SELECT count(*) FROM reg_hashes WHERE a IS NULL;
SELECT count(a) FROM reg_hashes;
SELECT count(*) FROM reg_hashes WHERE a = 777;
RESET enable_indexscan;
RESET enable_indexonlyscan;
RESET enable_bitmapscan;

SET enable_seqscan = off;
SET enable_bitmapscan = off;

--
-- Bug 1: an index scan without any <@ / = scan key (full index scan,
-- IS NOT NULL) used to return no rows at all.
--
EXPLAIN (COSTS OFF) SELECT count(*) FROM reg_hashes WHERE a IS NOT NULL;
SELECT count(*) FROM reg_hashes WHERE a IS NOT NULL;
SELECT count(*) FROM reg_hashes WHERE a IS NULL;
EXPLAIN (COSTS OFF) SELECT count(a) FROM reg_hashes;
SELECT count(a) FROM reg_hashes;
-- int4 literal: int8 = int4 is not in the opclass, so this is a full
-- index scan with a filter.
EXPLAIN (COSTS OFF) SELECT count(*) FROM reg_hashes WHERE a = 777;
SELECT count(*) FROM reg_hashes WHERE a = 777;

RESET enable_seqscan;
RESET enable_bitmapscan;
