-- Regression tests for bugs found during the audit. Each check compares
-- index scans against a sequential scan with bktree_check() (see init.sql).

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

--
-- Bug 1: an index scan without any <@ / = scan key (full index scan,
-- IS NOT NULL) used to return no rows at all.
--
SELECT * FROM bktree_check('SELECT id FROM reg_hashes WHERE a IS NOT NULL');
SELECT * FROM bktree_check('SELECT id FROM reg_hashes WHERE a IS NULL');
SELECT * FROM bktree_check('SELECT a FROM reg_hashes');
-- int4 literal: int8 = int4 is not in the opclass, so this is a full
-- index scan with a filter.
SELECT * FROM bktree_check('SELECT a FROM reg_hashes WHERE a = 777');

--
-- Bug 2: with several scan keys, inner_consistent appended each key's
-- child nodes to one list instead of intersecting them. Children were
-- visited twice (duplicate rows: 6000 instead of 3000 here), the 65-entry
-- nodeNumbers array could overflow, and the shared loop counter could
-- make the loop run forever (backend crash with SIGSEGV).
--
SELECT * FROM bktree_check(
  'SELECT id FROM reg_hashes WHERE a <@ (777, 0) AND a <@ (777, 1) AND a <@ (777, 64)');
-- Used to crash the server.
SELECT * FROM bktree_check(
  'SELECT id FROM reg_hashes WHERE a <@ (777, 0) AND a <@ (777, 1) AND a <@ (777, 0)');
-- Keys narrowing each other, around a sample of stored values.
SELECT count(*) AS probes, count(*) FILTER (WHERE c.same) AS matching,
       count(*) FILTER (WHERE c.index_use = 'index condition') AS used_index
FROM (SELECT a FROM reg_hashes WHERE id % 100 = 0) p(center),
     (VALUES (0), (1), (3), (8), (64)) v1(r1),
     (VALUES (0), (2), (5), (64)) v2(r2),
     bktree_check(format(
       'SELECT id FROM reg_hashes WHERE a <@ (%s, %s) AND a <@ (%s, %s)',
       center, r1, center # 3, r2)) c;
SELECT count(*) AS probes, count(*) FILTER (WHERE c.same) AS matching,
       count(*) FILTER (WHERE c.index_use = 'index condition') AS used_index
FROM (SELECT a FROM reg_hashes WHERE id % 100 = 0) p(center),
     (VALUES (0), (1), (3), (8), (64)) v1(r1),
     bktree_check(format(
       'SELECT id FROM reg_hashes WHERE a <@ (%s, %s) AND a = %s::int8',
       center, r1, center)) c;

--
-- Bug 3: distance + radius overflowed int64 for huge radii, so the index
-- skipped most of the tree (radius 9223372036854775807 returned 0 rows
-- instead of all of them).
--
SELECT r, c.*
FROM (VALUES (-9223372036854775808), (-1), (0), (64), (65),
             (9223372036854775806), (9223372036854775807)) v(r),
     bktree_check(format('SELECT id FROM reg_hashes WHERE a <@ (12345, %s)', r)) c
ORDER BY r;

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
SELECT * FROM bktree_check('SELECT id FROM reg_hashes WHERE a <@ (NULL, 64)');
SELECT * FROM bktree_check('SELECT id FROM reg_hashes WHERE a <@ (777, NULL)');
SELECT * FROM bktree_check('SELECT id FROM reg_hashes WHERE a <@ (777, 0) AND a <@ (NULL, 64)');
