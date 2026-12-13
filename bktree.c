#include "postgres.h"

#include "access/spgist.h"
#include "access/htup.h"
#include "executor/executor.h"
#include "catalog/pg_type.h"

#include "bk_tree_debug_func.h"

PG_MODULE_MAGIC;

PG_FUNCTION_INFO_V1(bktree_config);
PG_FUNCTION_INFO_V1(bktree_eq_match);
PG_FUNCTION_INFO_V1(bktree_choose);
PG_FUNCTION_INFO_V1(bktree_picksplit);
PG_FUNCTION_INFO_V1(bktree_inner_consistent);
PG_FUNCTION_INFO_V1(bktree_leaf_consistent);
PG_FUNCTION_INFO_V1(bktree_area_match);
PG_FUNCTION_INFO_V1(bktree_get_distance);

Datum bktree_config(PG_FUNCTION_ARGS);
Datum bktree_choose(PG_FUNCTION_ARGS);
Datum bktree_picksplit(PG_FUNCTION_ARGS);
Datum bktree_inner_consistent(PG_FUNCTION_ARGS);
Datum bktree_leaf_consistent(PG_FUNCTION_ARGS);
Datum bktree_area_match(PG_FUNCTION_ARGS);
Datum bktree_eq_match(PG_FUNCTION_ARGS);

Datum bktree_get_distance(PG_FUNCTION_ARGS);


/* Strategy numbers, as declared in CREATE OPERATOR CLASS bktree_ops. */
#define BKTREE_AREA_STRATEGY	1	/* int8 <@ bktree_area */
#define BKTREE_EQUAL_STRATEGY	2	/* int8 = int8 */

#define int_min(a, b) (((a) < (b)) ? (a) : (b))
#define int_max(a, b) (((a) > (b)) ? (a) : (b))

/* Hamming distance: the number of bits that differ between a and b (0-64). */
static int64_t
f_hamming(int64_t a_int, int64_t b_int)
{
	uint64_t x = (a_int ^ b_int);

	return __builtin_popcountll(x);
}

/*
 * Read the center and radius of a bktree_area. Returns false if either
 * field is NULL; the area then matches nothing (the <@ operator returns
 * NULL, as any comparison with NULL does).
 */
static bool
get_area(HeapTupleHeader area, int64_t *center, int64_t *radius)
{
	bool	centerIsNull;
	bool	radiusIsNull;
	Datum	centerDatum = GetAttributeByNum(area, 1, &centerIsNull);
	Datum	radiusDatum = GetAttributeByNum(area, 2, &radiusIsNull);

	if (centerIsNull || radiusIsNull)
		return false;

	*center = DatumGetInt64(centerDatum);
	*radius = DatumGetInt64(radiusDatum);
	return true;
}


Datum
bktree_config(PG_FUNCTION_ARGS)
{
	/* spgConfigIn *cfgin = (spgConfigIn *) PG_GETARG_POINTER(0); */
	spgConfigOut *cfg = (spgConfigOut *) PG_GETARG_POINTER(1);

	cfg->prefixType    = INT8OID;
	/*
	 * Node labels are not used: picksplit leaves them NULL and child nodes
	 * are addressed by position (node N holds distance N). The label type
	 * is left as it always was so existing indexes keep the same layout.
	 */
	cfg->labelType     = INT8OID;
	cfg->canReturnData = true;
	cfg->longValuesOK  = false;
	PG_RETURN_VOID();
}

Datum
bktree_choose(PG_FUNCTION_ARGS)
{
	spgChooseIn   *in = (spgChooseIn *) PG_GETARG_POINTER(0);
	spgChooseOut *out = (spgChooseOut *) PG_GETARG_POINTER(1);
	int64_t distance;

	out->resultType = spgMatchNode;
	out->result.matchNode.levelAdd  = 0;
	out->result.matchNode.restDatum = in->datum;

	if (in->allTheSame)
	{
		/* nodeN will be set by core */
		PG_RETURN_VOID();
	}

	Assert(in->nNodes == 65);
	Assert(in->hasPrefix);

	distance = f_hamming(DatumGetInt64(in->prefixDatum), DatumGetInt64(in->datum));
	Assert(distance >= 0);
	Assert(distance <= 64);

	// The new node gets slotted into the child with the appropriate distance
	out->result.matchNode.nodeN = distance;

	PG_RETURN_VOID();
}


Datum
bktree_picksplit(PG_FUNCTION_ARGS)
{
	spgPickSplitIn *in = (spgPickSplitIn *) PG_GETARG_POINTER(0);
	spgPickSplitOut *out = (spgPickSplitOut *) PG_GETARG_POINTER(1);
	int i;

	// Since the concept of "best" isn't really a thing with BK-trees,
	// we just pick the middle input tuple as the node hash, against which
	// the child items are sorted by distance.
	//
	// TODO: Rewrite this to chose the input datum
	//       that produces the most child-node branches.
	int bestIndex = in->nTuples / 2;
	int64_t this_node_hash = DatumGetInt64(in->datums[bestIndex]);

	fprintf_to_ereport("bktree_picksplit across %d tuples, with child-node count of %d (bestindex %d), on value %016x", in->nTuples, in->nTuples, bestIndex, this_node_hash);

	out->hasPrefix = true;
	out->prefixDatum = in->datums[bestIndex];
	fprintf_to_ereport("Get data value: %ld, %ld", DatumGetInt64(in->datums[bestIndex]), out->prefixDatum);

	out->mapTuplesToNodes = palloc(sizeof(int)   * in->nTuples);
	out->leafTupleDatums  = palloc(sizeof(Datum) * in->nTuples);
	out->nodeLabels       = NULL;

	// Allow edit distances of 0 - 64 inclusive
	// since SP-GiST cannot store items on inner tuples, we
	// have to allow an edit-distance of zero for the pointer
	// to the leaf node containing the hash the inner tuple is
	// labeled with.
	out->nNodes = 65;

	for (i = 0; i < in->nTuples; i++)
	{
		Datum current = in->datums[i];
		int64_t datum_hash = DatumGetInt64(current);
		int distance = f_hamming(datum_hash, this_node_hash);

		Assert(distance >= 0);
		Assert(distance <= 64);

		out->leafTupleDatums[i]  = in->datums[i];
		out->mapTuplesToNodes[i] = distance;
	}

	fprintf_to_ereport("out->nNodes %d", out->nNodes);
	PG_RETURN_VOID();
}

Datum
bktree_inner_consistent(PG_FUNCTION_ARGS)
{
	spgInnerConsistentIn *in = (spgInnerConsistentIn *) PG_GETARG_POINTER(0);
	spgInnerConsistentOut *out = (spgInnerConsistentOut *) PG_GETARG_POINTER(1);
	int64_t queryTargetValue;
	int64_t queryDistance;
	int64_t distance;
	int		i;
	int		node;

	/*
	 * Range of child nodes (= distances from this node's prefix) that can
	 * hold matches. Every scan key narrows it: a value must satisfy all
	 * keys, so the children to visit are the intersection over all keys.
	 */
	int64_t minDistance = 0;
	int64_t maxDistance = 64;

	fprintf_to_ereport("bktree_inner_consistent");

	out->nodeNumbers = (int *) palloc(sizeof(int) * in->nNodes);
	out->nNodes = 0;

	/*
	 * Visit every child if the inner tuple is allTheSame (its prefix says
	 * nothing about the children), or if there are no scan keys (full index
	 * scan, e.g. for IS NOT NULL or an index-only scan with a filter).
	 */
	if (in->allTheSame || in->nkeys == 0)
	{
		fprintf_to_ereport("in->allTheSame is true or no scan keys");
		/* Report that all nodes should be visited */
		out->nNodes = in->nNodes;
		for (i = 0; i < in->nNodes; i++)
			out->nodeNumbers[i] = i;
		PG_RETURN_VOID();
	}

	Assert(in->hasPrefix);
	Assert(in->nNodes == 65);

	for (i = 0; i < in->nkeys && minDistance <= maxDistance; i++)
	{
		switch (in->scankeys[i].sk_strategy)
		{
			case BKTREE_AREA_STRATEGY:
				// The argument is a instance of bktree_area
				if (!get_area(DatumGetHeapTupleHeader(in->scankeys[i].sk_argument),
							  &queryTargetValue, &queryDistance))
				{
					// NULL center or radius: nothing can match.
					minDistance = 1;
					maxDistance = 0;
					break;
				}

				// Clamp the radius so the arithmetic below cannot overflow:
				// any negative radius matches nothing, and any radius >= 64
				// matches everything.
				queryDistance = int_max(int_min(queryDistance, 64), -1);

				distance = f_hamming(DatumGetInt64(in->prefixDatum), queryTargetValue);

				fprintf_to_ereport("RTLeftStrategyNumber search for %ld with distance of %ld", queryTargetValue, queryDistance);

				// By the triangle inequality, matches can only be in child nodes at
				// distances hamming(search_hash, node_hash) - search distance ->
				// hamming(search_hash, node_hash) + search distance from this node.

				Assert(distance >= 0);
				Assert(distance <= 64);

				minDistance = int_max(minDistance, distance - queryDistance);
				maxDistance = int_min(maxDistance, distance + queryDistance);
				break;

			case BKTREE_EQUAL_STRATEGY:
				// Equality: only the child at exactly the prefix->value distance.
				fprintf_to_ereport("bktree_inner_consistent RTEqualStrategyNumber");
				distance = f_hamming(DatumGetInt64(in->prefixDatum), DatumGetInt64(in->scankeys[i].sk_argument));

				minDistance = int_max(minDistance, distance);
				maxDistance = int_min(maxDistance, distance);
				break;

			default:
				elog(ERROR, "unrecognized strategy number: %d", in->scankeys[i].sk_strategy);
				break;
		}
	}

	for (node = minDistance; node <= maxDistance; node++)
	{
		fprintf_to_ereport("Out Nodes: %d, inserting node number %d", out->nNodes, node);
		out->nodeNumbers[out->nNodes] = node;
		out->nNodes++;
	}
	PG_RETURN_VOID();
}


Datum
bktree_leaf_consistent(PG_FUNCTION_ARGS)
{
	spgLeafConsistentIn *in = (spgLeafConsistentIn *) PG_GETARG_POINTER(0);
	spgLeafConsistentOut *out = (spgLeafConsistentOut *) PG_GETARG_POINTER(1);
	int64_t distance;
	bool		res;
	int			i;

	/* With no scan keys (full index scan) every leaf matches. */
	res = true;
	out->recheck = false;
	out->leafValue = in->leafDatum;

	fprintf_to_ereport("bktree_leaf_consistent with %d keys", in->nkeys);

	for (i = 0; i < in->nkeys; i++)
	{
		switch (in->scankeys[i].sk_strategy)
		{
			case BKTREE_AREA_STRATEGY:
				// For the contained parameter, we check if the distance between the target and the current
				// value is within the scope dictated by the filtering parameter
				{

					int64_t queryHash;
					int64_t queryDistance;

					// The argument is a instance of bktree_area
					if (!get_area(DatumGetHeapTupleHeader(in->scankeys[i].sk_argument),
								  &queryHash, &queryDistance))
					{
						res = false;
						break;
					}

					distance = f_hamming(DatumGetInt64(in->leafDatum), queryHash);

					fprintf_to_ereport("bktree_leaf_consistent RTContainedByStrategyNumber");
					fprintf_to_ereport("Searching for %ld with distance %ld, current node %ld, distance %d", queryHash, queryDistance, DatumGetInt64(in->leafDatum), distance);

					res = (distance <= queryDistance);
				}
				break;

			case BKTREE_EQUAL_STRATEGY:
				// For the equal operator, the two parameters are both int8,
				// so we just get the distance, and check if it's zero

				fprintf_to_ereport("bktree_leaf_consistent RTEqualStrategyNumber");
				distance = f_hamming(DatumGetInt64(in->leafDatum), DatumGetInt64(in->scankeys[i].sk_argument));
				res = (distance == 0);
				break;

			default:
				elog(ERROR, "unrecognized strategy number: %d", in->scankeys[i].sk_strategy);
				break;
		}

		if (!res)
		{
			break;
		}
	}
	PG_RETURN_BOOL(res);
}

Datum
bktree_area_match(PG_FUNCTION_ARGS)
{
	int64_t value = PG_GETARG_INT64(0);
	HeapTupleHeader query = PG_GETARG_HEAPTUPLEHEADER(1);
	int64_t queryHash;
	int64_t queryDistance;
	int64_t distance;

	if (!get_area(query, &queryHash, &queryDistance))
		PG_RETURN_NULL();

	distance = f_hamming(value, queryHash);

	if (distance <= queryDistance)
		PG_RETURN_BOOL(true);
	else
		PG_RETURN_BOOL(false);
}

/*
 * Not used by the operator class: CREATE OPERATOR CLASS resolved "=" to the
 * built-in int8eq, which does the same. Kept because the 1.0 install script
 * still declares the SQL function and operator that reference it.
 */
Datum
bktree_eq_match(PG_FUNCTION_ARGS)
{
	int64_t value_1 = PG_GETARG_INT64(0);
	int64_t value_2 = PG_GETARG_INT64(1);
	if (value_1 == value_2)
		PG_RETURN_BOOL(true);
	else
		PG_RETURN_BOOL(false);
}

Datum
bktree_get_distance(PG_FUNCTION_ARGS)
{

	int64_t value_1 = PG_GETARG_INT64(0);
	int64_t value_2 = PG_GETARG_INT64(1);

	PG_RETURN_INT64(f_hamming(value_1, value_2));
}
