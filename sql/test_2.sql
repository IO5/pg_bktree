-- Table of small consecutive integers (data/incr.data).

CREATE TABLE test2_tmp_table (a int8);

\copy test2_tmp_table from 'data/incr.data'

CREATE INDEX test2_tmp_table_idx ON test2_tmp_table USING spgist ( a bktree_ops );
VACUUM ANALYZE test2_tmp_table;

-- Equality uses the index.
SELECT * FROM bktree_check('SELECT a FROM test2_tmp_table WHERE a = 464571291354841::int8');
SELECT * FROM bktree_check('SELECT a FROM test2_tmp_table WHERE a = 7::int8');

-- The opclass provides no operators for <, >, <= and >=, so these run as
-- a full index scan with a filter and must match a sequential scan.
SELECT * FROM bktree_check('SELECT a FROM test2_tmp_table WHERE a < 7::int8');
SELECT * FROM bktree_check('SELECT a FROM test2_tmp_table WHERE a > 7::int8');
SELECT * FROM bktree_check('SELECT a FROM test2_tmp_table WHERE a <= 7::int8');
SELECT * FROM bktree_check('SELECT a FROM test2_tmp_table WHERE a >= 7::int8');

-- The actual searches, through the index, listed in a fixed order.
SET enable_seqscan = off;
SELECT a, a <@ (0, 1), a <-> 0, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (0, 1) ORDER BY a;
SELECT a, a <@ (0, 2), a <-> 0, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (0, 2) ORDER BY a;
SELECT a, a <@ (0, 3), a <-> 0, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (0, 3) ORDER BY a;
SELECT a, a <@ (0, 4), a <-> 0, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (0, 4) ORDER BY a;

-- Search value
SELECT int64_to_bitstring(1023);
SELECT a, a <@ (1023, 1), a <-> 1023, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (1023, 1) ORDER BY a;
SELECT a, a <@ (1023, 2), a <-> 1023, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (1023, 2) ORDER BY a;
SELECT a, a <@ (1023, 3), a <-> 1023, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (1023, 3) ORDER BY a;
SELECT a, a <@ (1023, 4), a <-> 1023, int64_to_bitstring(a) FROM test2_tmp_table WHERE a <@ (1023, 4) ORDER BY a;
RESET enable_seqscan;

-- Unordered searches: the set of rows must match a sequential scan.
SELECT center, r, c.*
FROM (VALUES (0), (5), (1023)) v(center), generate_series(0, 6) r,
     bktree_check(format('SELECT a FROM test2_tmp_table WHERE a <@ (%s, %s)', center, r)) c
ORDER BY center, r;
