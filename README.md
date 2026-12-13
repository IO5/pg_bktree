pg_bktree hamming
=================

Extension Was Fixed To Build With Postgresql 15

HOW TO BUILD

``` bash
apt-get update
apt-get install -y git make build-essential postgresql-server-dev-15
git clone git@github.com:evirma/pg_bktree.git /usr/local/src/bktree
cd /usr/local/src/bktree
make USE_PGXS=1 && make USE_PGXS=1 install
apt-get remove -y git make build-essential postgresql-server-dev-15
apt-get purge
apt-get clean
```

With several PostgreSQL versions installed, pick one explicitly, e.g.
`make USE_PGXS=1 PG_CONFIG=/usr/lib/postgresql/17/bin/pg_config`.
Run the tests against a running server with `make USE_PGXS=1 installcheck`.

psql -c "CREATE EXTENSION bktree" -d your_database

USAGE

``` sql
CREATE INDEX images_hash_idx ON images USING spgist (hash bktree_ops);

-- Hashes within Hamming distance 4 of a given hash
SELECT * FROM images WHERE hash <@ (-1082248198841010942, 4);

-- The 20 nearest hashes (version 1.1+); the index returns them in order
SELECT * FROM images ORDER BY hash <-> -1082248198841010942 LIMIT 20;

-- Both: the 20 nearest, but none further away than 10
SELECT * FROM images
WHERE hash <@ (-1082248198841010942, 10)
ORDER BY hash <-> -1082248198841010942 LIMIT 20;
```

The indexed column must be on the left of `<@` and `<->` for the index to
be used. `hash <@ (x, r)` with a NULL center or radius matches nothing.

UPGRADING

After installing a new build, update the extension in each database that
uses it. Indexes do not need to be rebuilt.

``` sql
ALTER EXTENSION bktree UPDATE;
```

Version 1.1 adds nearest-neighbour ordering (`ORDER BY hash <-> x`), marks
the functions parallel safe, and drops an unused `=` operator.

This repository contains two SP-GiST index extensions.

Principally, they detail my progress while implementing a [BK-Tree][1] as a native
C PostgreSQL indexing extension. This is extremely useful for certain types of 
searches, primarily related to fuzzy-image searching.

The subdirectories are as follows:

 It implements a BK-tree index across a 64-bit
 p-hash data type. Basically, it results in a 65-ary tree, where the child
 nodes are distributed by the edit-distance from the intermediate node.

 This is (basically) a re-implementation of my pure-C++ BK-tree implementation
 that is located [here][2]. There are minor changes due to the requirements 
 of the SP-GiST system (normally, this would be a 64-ary tree, but because
 SP-GiST inner tuples cannot store data, you need a additional branch for 
 the matching case (e.g. edit distance of 0), whereas my C++ implementation 
 can store the matching data directly in the inner tuple, so the matching 
 case does not need an additional branch).

 As a side-benefit of having a robust and well-tested C++ implementation 
 of a BK-tree, I can make stronger garantees about the correctness of the 
 SP-GiST index implementation, simply by porting the tests for the C++ 
 version to use the PG version. That was done, and the resulting tests
 are [here][3] (see all the `Test_db_BKTree*.py` files).

Anyways, in benchmarking, the PostgreSQL implementation of a BK-tree is approximately 
33% - 50% as fast as the C++ implementation, presumably due to the additional 
overhead of the PG tuple, SP-GiST and GiST mechanisms. While this is annoying, it's 
not a significant-enough performance loss to motivate me to continue using 
the C++ version, due to the significant implementation complexity of maintaining 
an out-of-database additional index. Adding more RAM to the PostgreSQL host may also help
here. My test system has 32 GB of ram, and the C++ BK-Tree implementation alone requires 
~18 GB to contain the entire dataset.

[1] : http://blog.notdot.net/2007/4/Damn-Cool-Algorithms-Part-1-BK-Trees  
[2] : https://github.com/fake-name/IntraArchiveDeduplicator/blob/92da07a75928b803a23d0e2940c40013da8ea115/deduplicator/bktree.hpp  
[3] : https://github.com/fake-name/IntraArchiveDeduplicator/tree/master/Tests  
