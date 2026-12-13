-- Small table: the values 0-9 in shuffled order.

CREATE TABLE test1_tmp_table (a int8);

\copy test1_tmp_table from 'data/test_data_1.data'

CREATE INDEX test1_tmp_table_idx ON test1_tmp_table USING spgist ( a bktree_ops );
VACUUM ANALYZE test1_tmp_table;

-- Equality uses the index.
SELECT * FROM bktree_check('SELECT a FROM test1_tmp_table WHERE a = 464571291354841::int8');
SELECT * FROM bktree_check('SELECT a FROM test1_tmp_table WHERE a = 7::int8');

-- The opclass provides no operators for <, >, <= and >=, so these run as
-- a full index scan with a filter and must match a sequential scan.
SELECT * FROM bktree_check('SELECT a FROM test1_tmp_table WHERE a < 7::int8');
SELECT * FROM bktree_check('SELECT a FROM test1_tmp_table WHERE a > 7::int8');
SELECT * FROM bktree_check('SELECT a FROM test1_tmp_table WHERE a <= 7::int8');
SELECT * FROM bktree_check('SELECT a FROM test1_tmp_table WHERE a >= 7::int8');

-- Search value
SELECT int64_to_bitstring(5);

-- The actual searches, through the index, listed in a fixed order.
SET enable_seqscan = off;
SELECT a, a <@ (5, 1), a <-> 5, int64_to_bitstring(a) FROM test1_tmp_table WHERE a <@ (5, 1) ORDER BY a;
SELECT a, a <@ (5, 2), a <-> 5, int64_to_bitstring(a) FROM test1_tmp_table WHERE a <@ (5, 2) ORDER BY a;
SELECT a, a <@ (5, 3), a <-> 5, int64_to_bitstring(a) FROM test1_tmp_table WHERE a <@ (5, 3) ORDER BY a;
SELECT a, a <@ (5, 4), a <-> 5, int64_to_bitstring(a) FROM test1_tmp_table WHERE a <@ (5, 4) ORDER BY a;
RESET enable_seqscan;

-- The same searches without ORDER BY: whatever order the index returns
-- rows in, the set must match a sequential scan.
SELECT r, c.*
FROM generate_series(0, 4) r,
     bktree_check(format('SELECT a FROM test1_tmp_table WHERE a <@ (5, %s)', r)) c
ORDER BY r;
