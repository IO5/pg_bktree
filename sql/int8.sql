-- Larger int8 values (data/int8.data) plus small integers (data/incr.data).

CREATE TABLE int8tmp_2 (a int8);

\copy int8tmp_2 from 'data/int8.data'

-- Before the index exists: plain operator results.
SELECT count(*) FROM int8tmp_2 WHERE a <  464571291354841;
SELECT count(*) FROM int8tmp_2 WHERE a <= 464571291354841;
SELECT count(*) FROM int8tmp_2 WHERE a  = 464571291354841;
SELECT count(*) FROM int8tmp_2 WHERE a >= 464571291354841;
SELECT count(*) FROM int8tmp_2 WHERE a >  464571291354841;
SELECT a, a <-> 464571291354841 FROM int8tmp_2 WHERE a <@ (464571291354841, 4) ORDER BY a;

\copy int8tmp_2 from 'data/incr.data'

CREATE INDEX int8idx_2 ON int8tmp_2 USING spgist ( a bktree_ops );
VACUUM ANALYZE int8tmp_2;

-- Not in the opclass: full index scan with a filter.
SELECT * FROM bktree_check('SELECT a FROM int8tmp_2 WHERE a <  464571291354841::int8');
SELECT * FROM bktree_check('SELECT a FROM int8tmp_2 WHERE a <= 464571291354841::int8');
SELECT * FROM bktree_check('SELECT a FROM int8tmp_2 WHERE a >= 464571291354841::int8');
SELECT * FROM bktree_check('SELECT a FROM int8tmp_2 WHERE a >  464571291354841::int8');

-- Equality and area searches use the index.
SELECT * FROM bktree_check('SELECT a FROM int8tmp_2 WHERE a = 464571291354841::int8');
SELECT * FROM bktree_check('SELECT a, a <-> 464571291354841 FROM int8tmp_2 WHERE a <@ (464571291354841, 4)');

-- Area searches through the index, listed in a fixed order.
SET enable_seqscan = off;
SELECT a, a <->  10, a <@ ( 10, 4), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ ( 10, 4) ORDER BY a <->  10 ASC, a ASC;
SELECT a, a <-> 100, a <@ (100, 4), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ (100, 4) ORDER BY a <-> 100 ASC, a ASC;
SELECT a, a <->   2, a <@ (  2, 4), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ (  2, 4) ORDER BY a <->   2 ASC, a ASC;

SELECT a, a <->  10, a <@ ( 10, 1), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ ( 10, 1) ORDER BY a <->  10 ASC, a ASC;
SELECT a, a <-> 100, a <@ (100, 1), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ (100, 1) ORDER BY a <-> 100 ASC, a ASC;
SELECT a, a <->   2, a <@ (  2, 1), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ (  2, 1) ORDER BY a <->   2 ASC, a ASC;

SELECT a, a <->  10, a <@ ( 10, 2), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ ( 10, 2) ORDER BY a <->  10 ASC, a ASC;
SELECT a, a <-> 100, a <@ (100, 2), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ (100, 2) ORDER BY a <-> 100 ASC, a ASC;
SELECT a, a <->   2, a <@ (  2, 2), int64_to_bitstring(a) FROM int8tmp_2 WHERE a <@ (  2, 2) ORDER BY a <->   2 ASC, a ASC;
RESET enable_seqscan;

-- Unordered searches around a sample of stored values: sets must match.
SELECT count(*) AS probes, count(*) FILTER (WHERE c.same) AS matching,
       count(*) FILTER (WHERE c.index_use = 'index condition') AS used_index
FROM (SELECT DISTINCT a FROM int8tmp_2 WHERE a % 25 IN (0, 7)) s(center),
     (VALUES (0), (1), (3), (8), (20)) v(r),
     bktree_check(format('SELECT a FROM int8tmp_2 WHERE a <@ (%s, %s)', center, r)) c;
