-- complain if script is sourced in psql, rather than via ALTER EXTENSION
\echo Use "ALTER EXTENSION bktree UPDATE TO '1.1'" to load this file. \quit

-- The extension's own = (int8, int8) operator was never used: CREATE
-- OPERATOR CLASS bound the built-in int8 equality, which does the same.
-- Drop it and its function. The names are qualified with the extension's
-- schema because an unqualified = (int8, int8) would find pg_catalog's.
DO $$
DECLARE
    nsp name := (SELECT n.nspname
                 FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
                 WHERE e.extname = 'bktree');
BEGIN
    EXECUTE format('DROP OPERATOR %I.= (int8, int8)', nsp);
    EXECUTE format('DROP FUNCTION %I.bktree_eq_match(int8, int8)', nsp);
END
$$;

-- These functions have no side effects and can run in parallel workers,
-- so queries using <@ or <-> without the index can use parallel plans.
ALTER FUNCTION bktree_area_match(int8, bktree_area) PARALLEL SAFE;
ALTER FUNCTION bktree_get_distance(int8, int8) PARALLEL SAFE;
ALTER FUNCTION int64_to_bitstring(int8) PARALLEL SAFE;
ALTER FUNCTION bitstring_to_int64(cstring) PARALLEL SAFE;

-- Nearest-neighbour search: let the index return rows ordered by
-- distance, so ORDER BY a <-> x LIMIT k reads only as much as it needs.
ALTER OPERATOR FAMILY bktree_ops USING spgist ADD
    OPERATOR 3 <-> (int8, int8) FOR ORDER BY pg_catalog.integer_ops;
