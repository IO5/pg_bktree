-- Nearest-neighbour ordering: ORDER BY a <-> x served by the index.
-- Many rows share a distance, so results are compared as the sequence of
-- distances (which is fully determined), not as row ids.

CREATE TABLE knn_hashes (id serial, a int8);
-- Random 64-bit hashes ...
INSERT INTO knn_hashes (a)
SELECT ('x' || substr(md5('knn' || g), 1, 16))::bit(64)::int8
FROM generate_series(1, 3000) g;
-- ... clusters of near duplicates (1-3 bits flipped) ...
INSERT INTO knn_hashes (a)
SELECT c.a # (1::int8 << (k % 64)) # (CASE WHEN k % 3 = 0 THEN 1::int8 << ((k * 7) % 64) ELSE 0 END)
FROM (SELECT a FROM knn_hashes WHERE id <= 100) c, generate_series(1, 20) k;
-- ... exact duplicates and NULLs.
INSERT INTO knn_hashes (a) SELECT a FROM knn_hashes WHERE id % 500 = 0;
INSERT INTO knn_hashes (a) SELECT 0 FROM generate_series(1, 50);
INSERT INTO knn_hashes (a) VALUES (NULL), (NULL), (NULL);
CREATE INDEX knn_hashes_idx ON knn_hashes USING spgist (a bktree_ops);
VACUUM ANALYZE knn_hashes;

-- The five nearest neighbours of a stored hash (id 1), ties broken by value.
SELECT a <-> -1082248198841010942 AS distance, a
FROM knn_hashes
ORDER BY a <-> -1082248198841010942, a
LIMIT 5;

-- The index returns rows in distance order (index order by).
SELECT * FROM bktree_check(
  'SELECT a <-> -1082248198841010942 FROM knn_hashes ORDER BY a <-> -1082248198841010942 LIMIT 10', true);
-- Combined with a radius condition.
SELECT * FROM bktree_check(
  'SELECT a <-> -1082248198841010942 FROM knn_hashes WHERE a <@ (-1082248198841010942, 12)
   ORDER BY a <-> -1082248198841010942 LIMIT 10', true);
-- Without LIMIT: every row, NULLs last.
SELECT * FROM bktree_check(
  'SELECT a <-> 12345 FROM knn_hashes ORDER BY a <-> 12345', true);
-- Ordering by distance to a different point than the radius center.
SELECT * FROM bktree_check(
  'SELECT a <-> 0 FROM knn_hashes WHERE a <@ (3, 8) ORDER BY a <-> 0 LIMIT 30', true);
-- Two ordering keys.
SELECT * FROM bktree_check(
  'SELECT a <-> 0, a <-> -1 FROM knn_hashes ORDER BY a <-> 0, a <-> -1 LIMIT 40', true);
-- NULL query value: every distance is NULL.
SELECT * FROM bktree_check(
  'SELECT a <-> NULL::int8 FROM knn_hashes ORDER BY a <-> NULL::int8 LIMIT 10', true);

-- Many queries: stored hashes, hashes with a few bits flipped, and hashes
-- not near anything, for several LIMITs. Expect every probe to match and
-- to be served in index order.
SELECT count(*) AS probes, count(*) FILTER (WHERE c.same) AS matching,
       count(*) FILTER (WHERE c.index_use = 'index order by') AS index_ordered
FROM (SELECT a FROM knn_hashes WHERE id % 97 = 0
      UNION ALL
      SELECT a # 1 # (1::int8 << 40) FROM knn_hashes WHERE id % 211 = 0
      UNION ALL
      SELECT ('x' || substr(md5('probe' || g), 1, 16))::bit(64)::int8
      FROM generate_series(1, 20) g) q(x),
     (VALUES (1), (10), (100), (1000)) l(k),
     bktree_check(format(
       'SELECT a <-> %s FROM knn_hashes ORDER BY a <-> %s LIMIT %s', x, x, k), true) c;
