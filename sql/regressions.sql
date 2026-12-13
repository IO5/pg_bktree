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

--
-- Bug 2: with several scan keys, inner_consistent appended each key's
-- child nodes to one list instead of intersecting them. Children were
-- visited twice (duplicate rows), the 65-entry nodeNumbers array could
-- overflow, and the shared loop counter could make the loop run forever
-- (backend crash with SIGSEGV).
--
-- Duplicate rows: should be 3000 rows, 3000 distinct ids.
SELECT count(*), count(DISTINCT id) FROM reg_hashes
WHERE a <@ (777, 0) AND a <@ (777, 1) AND a <@ (777, 64);
-- Used to crash the server.
SELECT count(*), count(DISTINCT id) FROM reg_hashes
WHERE a <@ (777, 0) AND a <@ (777, 1) AND a <@ (777, 0);
-- Keys narrowing each other, compared with a sequential scan below.
CREATE TEMP TABLE reg_multi_idx AS
SELECT p.id, r1, r2,
       (SELECT count(*) FROM reg_hashes
        WHERE a <@ row(p.a, r1)::bktree_area
          AND a <@ row(p.a # 3, r2)::bktree_area) AS n_area,
       (SELECT count(*) FROM reg_hashes
        WHERE a <@ row(p.a, r1)::bktree_area AND a = p.a) AS n_eq
FROM reg_hashes p, (VALUES (0), (1), (3), (8), (64)) v1(r1),
     (VALUES (0), (2), (5), (64)) v2(r2)
WHERE p.id % 50 = 0;

RESET enable_seqscan;
RESET enable_bitmapscan;
SET enable_indexscan = off;
SET enable_indexonlyscan = off;
SET enable_bitmapscan = off;
CREATE TEMP TABLE reg_multi_seq AS
SELECT p.id, r1, r2,
       (SELECT count(*) FROM reg_hashes
        WHERE a <@ row(p.a, r1)::bktree_area
          AND a <@ row(p.a # 3, r2)::bktree_area) AS n_area,
       (SELECT count(*) FROM reg_hashes
        WHERE a <@ row(p.a, r1)::bktree_area AND a = p.a) AS n_eq
FROM reg_hashes p, (VALUES (0), (1), (3), (8), (64)) v1(r1),
     (VALUES (0), (2), (5), (64)) v2(r2)
WHERE p.id % 50 = 0;
RESET enable_indexscan;
RESET enable_indexonlyscan;
RESET enable_bitmapscan;
-- Expect 0 mismatches.
SELECT count(*) AS probes,
       count(*) FILTER (WHERE i.n_area <> s.n_area OR i.n_eq <> s.n_eq) AS mismatches
FROM reg_multi_idx i JOIN reg_multi_seq s USING (id, r1, r2);

--
-- Bug 3: distance + radius overflowed int64 for huge radii, so the
-- index skipped most of the tree (radius 9223372036854775807 returned a
-- fraction of the rows). Index and sequential scan must agree.
--
CREATE TEMP TABLE reg_radii (r int8);
INSERT INTO reg_radii VALUES (-1), (0), (64), (65),
  (9223372036854775806), (9223372036854775807), (-9223372036854775808);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
CREATE TEMP TABLE reg_radius_idx AS
SELECT r, (SELECT count(*) FROM reg_hashes
           WHERE a <@ row(12345, r)::bktree_area) AS n FROM reg_radii;
RESET enable_seqscan;
SET enable_indexscan = off;
SET enable_indexonlyscan = off;
CREATE TEMP TABLE reg_radius_seq AS
SELECT r, (SELECT count(*) FROM reg_hashes
           WHERE a <@ row(12345, r)::bktree_area) AS n FROM reg_radii;
RESET enable_indexscan;
RESET enable_indexonlyscan;
RESET enable_bitmapscan;
SELECT r, i.n AS index_count, s.n AS seq_count
FROM reg_radius_idx i JOIN reg_radius_seq s USING (r) ORDER BY r;

--
-- Bug 4: NULL fields in bktree_area were read as 0, so 0 <@ (NULL, 0)
-- was true. A NULL center or radius now yields NULL (no match), the
-- same as any other comparison with NULL.
--
SELECT 0::int8 <@ (NULL, 0)::bktree_area AS null_center,
       0::int8 <@ (0, NULL)::bktree_area AS null_radius,
       0::int8 <@ (NULL, NULL)::bktree_area AS both_null,
       0::int8 <@ NULL::bktree_area AS null_area,
       0::int8 <@ (0, 0)::bktree_area AS not_null;
SET enable_seqscan = off;
SET enable_bitmapscan = off;
SELECT count(*) FROM reg_hashes WHERE a <@ (NULL, 64);
SELECT count(*) FROM reg_hashes WHERE a <@ (777, NULL);
SELECT count(*) FROM reg_hashes WHERE a <@ (777, 0) AND a <@ (NULL, 64);
RESET enable_seqscan;
SET enable_indexscan = off;
SET enable_indexonlyscan = off;
SELECT count(*) FROM reg_hashes WHERE a <@ (NULL, 64);
SELECT count(*) FROM reg_hashes WHERE a <@ (777, NULL);
SELECT count(*) FROM reg_hashes WHERE a <@ (777, 0) AND a <@ (NULL, 64);
RESET enable_indexscan;
RESET enable_indexonlyscan;
RESET enable_bitmapscan;
