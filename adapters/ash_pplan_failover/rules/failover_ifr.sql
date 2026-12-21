-- Canonical table contract:
-- rdf_quads(g TEXT, s TEXT, p TEXT, o TEXT, dt TEXT)
-- Zero floating-point casts (0xE896). Returns 0 rows on PASS.

WITH
policies AS (
    SELECT DISTINCT s AS policy_iri
    FROM rdf_quads
    WHERE p = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
      AND o = 'http://www.w3.org/ns/odrl/2/Set'
),
required_operands AS (
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.1'  AS operand_oid UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.2'  UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.3'  UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.4'  UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.8'  UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.9'  UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.12' UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.13' UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.18' UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.19' UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.20' UNION ALL
    SELECT 'urn:oid:1.3.6.1.4.1.0.20.4.21'
),
policy_constraints AS (
    SELECT
        pol.s AS policy_iri,
        rule.p AS rule_kind,
        lo.o  AS operand_oid,
        ro.o  AS val,
        ro.dt AS datatype_iri
    FROM rdf_quads pol
    JOIN rdf_quads rule
      ON rule.s = pol.s
     AND rule.p IN (
         'http://www.w3.org/ns/odrl/2/permission',
         'http://www.w3.org/ns/odrl/2/duty',
         'http://www.w3.org/ns/odrl/2/prohibition'
     )
    JOIN rdf_quads c_link
      ON c_link.s = rule.o
     AND c_link.p = 'http://www.w3.org/ns/odrl/2/constraint'
    JOIN rdf_quads lo
      ON lo.s = c_link.o
     AND lo.p = 'http://www.w3.org/ns/odrl/2/leftOperand'
    JOIN rdf_quads ro
      ON ro.s = c_link.o
     AND ro.p = 'http://www.w3.org/ns/odrl/2/rightOperand'
    WHERE pol.p = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
      AND pol.o = 'http://www.w3.org/ns/odrl/2/Set'
),
checks AS (
    -- 1. Zero blank nodes in graph, subject, or object (0xE880)
    SELECT '0xE880' AS refusal_code, 'blank_node_count' AS metric, COUNT(*) AS bad_count
    FROM rdf_quads
    WHERE g LIKE '_:%' OR s LIKE '_:%' OR o LIKE '_:%'

    UNION ALL
    -- 1b. Require at least one odrl:Set policy (fail closed on empty graph, 0xE812)
    SELECT '0xE812', 'missing_policy_fault', CASE WHEN (SELECT COUNT(*) FROM policies) = 0 THEN 1 ELSE 0 END

    UNION ALL
    -- 1c. Every required operand must be present once per policy (0xE812)
    SELECT '0xE812', 'missing_operand_fault', COUNT(*)
    FROM (
        SELECT pol.policy_iri, req.operand_oid
        FROM policies pol
        CROSS JOIN required_operands req
        LEFT JOIN policy_constraints pc
          ON pc.policy_iri = pol.policy_iri
         AND pc.operand_oid = req.operand_oid
        GROUP BY pol.policy_iri, req.operand_oid
        HAVING COUNT(DISTINCT pc.val) <> 1
    ) miss

    UNION ALL
    -- 2. Zero DCAT references or non-canonical/private HTTP(S) predicate IRIs (0xE881)
    SELECT '0xE881', 'forbidden_iri_count', COUNT(*)
    FROM rdf_quads
    WHERE LOWER(COALESCE(g, '') || ' ' || s || ' ' || p || ' ' || o || ' ' || COALESCE(dt, '')) LIKE '%w3.org/ns/dcat%'
       OR (
            (LOWER(p) LIKE 'http://%' OR LOWER(p) LIKE 'https://%')
            AND LOWER(p) NOT LIKE 'http://www.w3.org/%'
            AND LOWER(p) NOT LIKE 'http://purl.org/dc/terms/%'
            AND LOWER(p) NOT LIKE 'http://purl.org/net/p-plan#%'
            AND LOWER(p) NOT LIKE 'http://spdx.org/rdf/terms#%'
            AND LOWER(p) NOT LIKE 'http://qudt.org/vocab/unit/%'
       )

    UNION ALL
    -- 3. Strict integer lexical + datatype check on numeric bounds (0xE896)
    SELECT '0xE896', 'float_or_non_integer_fault', COUNT(*)
    FROM policy_constraints
    WHERE operand_oid IN (
        'urn:oid:1.3.6.1.4.1.0.20.4.2',
        'urn:oid:1.3.6.1.4.1.0.20.4.3',
        'urn:oid:1.3.6.1.4.1.0.20.4.4',
        'urn:oid:1.3.6.1.4.1.0.20.4.8',
        'urn:oid:1.3.6.1.4.1.0.20.4.12'
    )
      AND (
            COALESCE(datatype_iri, '') <> 'http://www.w3.org/2001/XMLSchema#integer'
            OR val = ''
            OR val GLOB '*[^0-9]*'
      )

    UNION ALL
    -- 4. Exactly one allowed crypto_profile_oid per policy (0xE824)
    SELECT '0xE824', 'profile_cardinality_fault', COUNT(*)
    FROM (
        SELECT policy_iri
        FROM policy_constraints
        WHERE operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.9'
        GROUP BY policy_iri
        HAVING COUNT(DISTINCT val) <> 1
    ) t

    UNION ALL
    SELECT '0xE824', 'unknown_profile_fault', COUNT(*)
    FROM policy_constraints
    WHERE operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.9'
      AND val NOT IN ('urn:oid:1.3.6.1.4.1.0.20.1', 'urn:oid:1.3.6.1.4.1.0.20.2')

    UNION ALL
    -- 5. Exact integer RPO/RTO bounds per allowed mode (0xE812)
    SELECT '0xE812', 'rpo_rto_bound_fault', COUNT(*)
    FROM (
        SELECT
            m.policy_iri,
            m.val AS mode,
            CAST(rpo.val AS BIGINT) AS rpo_ms,
            CAST(rto.val AS BIGINT) AS rto_ms
        FROM policy_constraints m
        JOIN policy_constraints rpo
          ON rpo.policy_iri = m.policy_iri
         AND rpo.operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.2'
        JOIN policy_constraints rto
          ON rto.policy_iri = m.policy_iri
         AND rto.operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.3'
        WHERE m.operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.1'
    ) b
    WHERE b.mode NOT IN ('MODE_A_SYNC_WITNESS', 'MODE_B_ASYNC_WORM', 'MODE_C_WARM_STANDBY')
       OR (b.mode = 'MODE_A_SYNC_WITNESS' AND (b.rpo_ms <> 0 OR b.rto_ms <= 0 OR b.rto_ms > 30000))
       OR (b.mode = 'MODE_B_ASYNC_WORM'   AND (b.rpo_ms < 0 OR b.rpo_ms > 60000 OR b.rto_ms <= 0 OR b.rto_ms > 300000))
       OR (b.mode = 'MODE_C_WARM_STANDBY' AND (b.rpo_ms < 0 OR b.rto_ms <= 0))

    UNION ALL
    -- 6a. Retention >= 365 days (0xE812)
    SELECT '0xE812', 'retention_bound_fault', COUNT(*)
    FROM policy_constraints
    WHERE operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.4'
      AND CAST(val AS BIGINT) < 365

    UNION ALL
    -- 6b. WAL tail cap within 1..67108864 bytes (0xE507)
    SELECT '0xE507', 'wal_tail_bound_fault', COUNT(*)
    FROM policy_constraints
    WHERE operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.8'
      AND (CAST(val AS BIGINT) <= 0 OR CAST(val AS BIGINT) > 67108864)

    UNION ALL
    -- 7. Dual-auth delete duty requires >= 2 signers (0xE550)
    SELECT '0xE550', 'dual_auth_signer_fault', COUNT(*)
    FROM policy_constraints
    WHERE rule_kind = 'http://www.w3.org/ns/odrl/2/duty'
      AND operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.12'
      AND CAST(val AS BIGINT) < 2

    UNION ALL
    -- 8. Grill decision #4: mandatory real AoQ QUIC + ML-KEM-1024 transport (0xE820)
    SELECT '0xE820', 'transport_profile_fault', COUNT(*)
    FROM policy_constraints
    WHERE operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.19'
      AND val <> 'AOQ_QUIC_MLKEM1024'

    UNION ALL
    -- 9. Grill decisions #2/#5: witness, Store.Wal+AOD2 mirror, volatile claim_undo (0xE812)
    SELECT '0xE812', 'witness_or_wal_seam_fault', COUNT(*)
    FROM policy_constraints
    WHERE (operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.18' AND val <> 'CONDITIONAL_PUT_WORM')
       OR (operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.20' AND val <> 'STORE_WAL_AOD2_MIRROR')
       OR (operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.21' AND val <> 'true')

    UNION ALL
    -- 10. Grill decision #6: 0.20.1 cannot pair with PHASE0_WORKSTATION (0xE548)
    SELECT '0xE548', 'profile_custody_fault', COUNT(*)
    FROM policy_constraints p
    JOIN policy_constraints k
      ON k.policy_iri = p.policy_iri
     AND k.operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.13'
    WHERE p.operand_oid = 'urn:oid:1.3.6.1.4.1.0.20.4.9'
      AND p.val = 'urn:oid:1.3.6.1.4.1.0.20.1'
      AND k.val = 'PHASE0_WORKSTATION'
)
SELECT refusal_code, metric, bad_count
FROM checks
WHERE bad_count > 0;

-- Companion standing summary
SELECT
    COALESCE(SUM(CASE WHEN o = 'http://www.w3.org/ns/earl#passed'   THEN 1 ELSE 0 END), 0) AS earl_passed,
    COALESCE(SUM(CASE WHEN o = 'http://www.w3.org/ns/earl#failed'   THEN 1 ELSE 0 END), 0) AS earl_failed,
    COALESCE(SUM(CASE WHEN o = 'http://www.w3.org/ns/earl#untested' THEN 1 ELSE 0 END), 0) AS earl_untested
FROM rdf_quads
WHERE p = 'http://www.w3.org/ns/earl#outcome';
