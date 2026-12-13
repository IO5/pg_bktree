-- Objects belonging to the extension, and parallel safety of functions.
-- Array types are left out: PostgreSQL 17 records bktree_area[] as an
-- extension member, older versions do not.
CREATE VIEW bktree_objects AS
SELECT pg_describe_object(d.classid, d.objid, 0) AS object,
       p.proparallel AS parallel
FROM pg_depend d
LEFT JOIN pg_proc p ON d.classid = 'pg_proc'::regclass AND p.oid = d.objid
LEFT JOIN pg_type t ON d.classid = 'pg_type'::regclass AND t.oid = d.objid
WHERE d.refclassid = 'pg_extension'::regclass
  AND d.refobjid = (SELECT oid FROM pg_extension WHERE extname = 'bktree')
  AND d.deptype = 'e'
  AND t.typcategory IS DISTINCT FROM 'A'
ORDER BY 1;

-- Fresh install of the default version.
CREATE EXTENSION bktree;
SELECT extversion FROM pg_extension WHERE extname = 'bktree';
CREATE TEMP TABLE fresh_objects AS SELECT * FROM bktree_objects;
DROP EXTENSION bktree;

-- Install 1.0, then update: must end up with the same objects.
CREATE EXTENSION bktree VERSION '1.0';
SELECT * FROM bktree_objects;
ALTER EXTENSION bktree UPDATE;
SELECT extversion FROM pg_extension WHERE extname = 'bktree';
SELECT * FROM bktree_objects;
SELECT count(*) AS differences
FROM ((TABLE fresh_objects EXCEPT TABLE bktree_objects)
      UNION ALL (TABLE bktree_objects EXCEPT TABLE fresh_objects)) d;

-- Check whether any of our opclasses fail amvalidate
SELECT amname, opcname
FROM pg_opclass opc LEFT JOIN pg_am am ON am.oid = opcmethod
WHERE opc.oid >= 16384 AND NOT amvalidate(opc.oid);

--
-- Test helper used by the other test files.
--
-- bktree_check(query, ordered) runs `query` three times: as a plain index
-- scan, as a bitmap index scan and as a sequential scan, and compares the
-- results. Rows are compared as a multiset (order ignored), or in result
-- order when `ordered` is true (bitmap scans cannot return ordered results,
-- so they are skipped then).
--
-- index_use says how the plain index-scan plan used an index, from
-- EXPLAIN (FORMAT JSON) so the output does not depend on how a PostgreSQL
-- version prints plans:
--   'index condition'          the conditions were passed to the index
--   'index order by'           the index returned rows in ORDER BY order
--   'index condition, order by' both
--   'full index scan'          the index was scanned without conditions
--   'no index'                 the planner did not use an index at all
--
CREATE FUNCTION bktree_check(query text, ordered boolean DEFAULT false,
                             OUT index_use text, OUT index_rows bigint,
                             OUT bitmap_rows bigint, OUT seq_rows bigint,
                             OUT same boolean)
LANGUAGE plpgsql AS $fn$
DECLARE
    gucs text[] := ARRAY['enable_seqscan', 'enable_indexscan',
                         'enable_indexonlyscan', 'enable_bitmapscan'];
    saved text[];
    plan jsonb;
    has_cond boolean;
    has_order boolean;
    wrapped text;
    r_index text[];
    r_bitmap text[];
    r_seq text[];
    i int;
BEGIN
    FOR i IN 1 .. 4 LOOP
        saved[i] := current_setting(gucs[i]);
    END LOOP;

    IF ordered THEN
        wrapped := format('SELECT ARRAY(SELECT t::text FROM (%s) t)', query);
    ELSE
        wrapped := format('SELECT ARRAY(SELECT t::text FROM (%s) t ORDER BY 1)', query);
    END IF;

    -- Plain index scan (or index-only scan).
    PERFORM set_config('enable_seqscan', 'off', true),
            set_config('enable_indexscan', 'on', true),
            set_config('enable_indexonlyscan', 'on', true),
            set_config('enable_bitmapscan', 'off', true);
    EXECUTE 'EXPLAIN (FORMAT JSON, COSTS OFF) ' || query INTO plan;
    has_cond := jsonb_path_exists(plan,
        'lax $.** ? (exists(@."Index Name") && exists(@."Index Cond"))');
    has_order := jsonb_path_exists(plan,
        'lax $.** ? (exists(@."Index Name") && exists(@."Order By"))');
    index_use := CASE
        WHEN has_cond AND has_order THEN 'index condition, order by'
        WHEN has_order THEN 'index order by'
        WHEN has_cond THEN 'index condition'
        WHEN jsonb_path_exists(plan, 'lax $.** ? (exists(@."Index Name"))')
            THEN 'full index scan'
        ELSE 'no index'
    END;
    EXECUTE wrapped INTO r_index;

    -- Bitmap index scan. Plain index scans are the stricter test (they
    -- return duplicates as-is), bitmap scans exercise the other code path.
    IF NOT ordered THEN
        PERFORM set_config('enable_seqscan', 'off', true),
                set_config('enable_indexscan', 'off', true),
                set_config('enable_indexonlyscan', 'off', true),
                set_config('enable_bitmapscan', 'on', true);
        EXECUTE wrapped INTO r_bitmap;
    END IF;

    -- Sequential scan: the reference result.
    PERFORM set_config('enable_seqscan', 'on', true),
            set_config('enable_indexscan', 'off', true),
            set_config('enable_indexonlyscan', 'off', true),
            set_config('enable_bitmapscan', 'off', true);
    EXECUTE wrapped INTO r_seq;

    FOR i IN 1 .. 4 LOOP
        PERFORM set_config(gucs[i], saved[i], true);
    END LOOP;

    index_rows := cardinality(r_index);
    bitmap_rows := cardinality(r_bitmap);
    seq_rows := cardinality(r_seq);
    same := r_index = r_seq AND (ordered OR r_bitmap = r_seq);
END
$fn$;
