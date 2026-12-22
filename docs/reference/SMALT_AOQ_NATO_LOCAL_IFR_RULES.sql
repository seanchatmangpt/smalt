-- SMALT AoQ v26.12.21 — NATO Local IFR Rules (SQL-RDF Aggregation Checks)
-- Standing: PARTIAL_ALIVE | ga_eligible = FALSE | dcat_enabled = FALSE
-- Crypto:   SHA-512-CHAIN-PHASE0 | ABI v2 (*_sha512, 128 lowercase hex)
-- Ontology: Public W3C/IEEE IRIs + URN identifiers only (zero private HTTP IRIs, zero DCAT).
-- Source table contract:
--   rdf_triples(subject TEXT NOT NULL, predicate TEXT NOT NULL, object TEXT NOT NULL, graph TEXT NOT NULL)

-- ---------------------------------------------------------------------------
-- 1. Per-Subject Local IFR & Telemetry Rule Aggregation
--    Checks:
--      - aoq_drain_b_per_op <= 128.0
--      - effective_tick_ns <= 0.1
--      - rho_max <= 0.80 (0xE210 Kingman utilization guard)
--      - blocking_anti_cheat_findings = 0
--      - legacy_digest_tree_entries = 0 (0xE820 digest purity)
--      - dcat_enabled = FALSE
-- ---------------------------------------------------------------------------
WITH subject_metrics AS (
    SELECT
        t.graph,
        t.subject,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:metric#aoq_drain_b_per_op'
                 THEN CAST(t.object AS DOUBLE PRECISION) END) AS aoq_drain_b_per_op,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:metric#effective_tick_ns'
                 THEN CAST(t.object AS DOUBLE PRECISION) END) AS effective_tick_ns,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:metric#rho_max'
                 THEN CAST(t.object AS DOUBLE PRECISION) END) AS rho_max,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:gate#blocking_anti_cheat_findings'
                 THEN CAST(t.object AS BIGINT) END) AS blocking_anti_cheat_findings,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:gate#legacy_digest_tree_entries'
                 THEN CAST(t.object AS BIGINT) END) AS legacy_digest_tree_entries,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:ontology#dcat_enabled'
                 THEN LOWER(TRIM(t.object)) END) AS dcat_enabled_raw,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:standing#ga_eligible'
                 THEN LOWER(TRIM(t.object)) END) AS ga_eligible_raw
    FROM rdf_triples AS t
    WHERE t.predicate IN (
        'urn:smalt:aoq:metric#aoq_drain_b_per_op',
        'urn:smalt:aoq:metric#effective_tick_ns',
        'urn:smalt:aoq:metric#rho_max',
        'urn:smalt:aoq:gate#blocking_anti_cheat_findings',
        'urn:smalt:aoq:gate#legacy_digest_tree_entries',
        'urn:smalt:aoq:ontology#dcat_enabled',
        'urn:smalt:aoq:standing#ga_eligible'
    )
    GROUP BY t.graph, t.subject
),
external_gates AS (
    SELECT
        t.graph,
        t.subject,
        COUNT(DISTINCT CASE
            WHEN t.predicate IN (
                'urn:smalt:aoq:ext_gate#phys_3az_netem',
                'urn:smalt:aoq:ext_gate#fips_140_3_hsm',
                'urn:smalt:aoq:ext_gate#bis_ccats',
                'urn:smalt:aoq:ext_gate#eleven_n_evidence'
            ) AND LOWER(TRIM(t.object)) = 'true'
            THEN t.predicate
        END) AS verified_external_gate_count
    FROM rdf_triples AS t
    GROUP BY t.graph, t.subject
)
SELECT
    m.graph,
    m.subject,
    m.aoq_drain_b_per_op,
    m.effective_tick_ns,
    m.rho_max,
    m.blocking_anti_cheat_findings,
    m.legacy_digest_tree_entries,
    (m.dcat_enabled_raw = 'false') AS dcat_enabled_is_false,
    (m.ga_eligible_raw = 'false') AS ga_eligible_is_false,
    (4 - COALESCE(g.verified_external_gate_count, 0)) AS missing_external_gates,
    (
        m.aoq_drain_b_per_op IS NOT NULL AND m.aoq_drain_b_per_op <= 128.0
        AND m.effective_tick_ns IS NOT NULL AND m.effective_tick_ns <= 0.1
        AND m.rho_max IS NOT NULL AND m.rho_max <= 0.80
        AND m.blocking_anti_cheat_findings IS NOT NULL AND m.blocking_anti_cheat_findings = 0
        AND m.legacy_digest_tree_entries IS NOT NULL AND m.legacy_digest_tree_entries = 0
        AND m.dcat_enabled_raw = 'false'
        AND m.ga_eligible_raw IN ('true', 'false')
        AND (
            COALESCE(g.verified_external_gate_count, 0) = 4
            OR m.ga_eligible_raw = 'false'
        )
    ) AS local_ifr_pass
FROM subject_metrics AS m
LEFT JOIN external_gates AS g
    ON g.graph = m.graph AND g.subject = m.subject
ORDER BY m.graph, m.subject;

-- ---------------------------------------------------------------------------
-- 2. Fail-Closed Graph-Wide Compliance Rollup
--    Returns non-zero violation counts if any subject breaks an IFR ceiling,
--    sets dcat_enabled != FALSE, or claims ga_eligible = TRUE without all 4
--    external physical gates (3-AZ Linux netem, FIPS 140-3 HSM, BIS CCATS, 11n).
-- ---------------------------------------------------------------------------
WITH per_subject AS (
    SELECT
        t.graph,
        t.subject,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:metric#aoq_drain_b_per_op'
                 THEN CAST(t.object AS DOUBLE PRECISION) END) AS aoq_drain_b_per_op,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:metric#effective_tick_ns'
                 THEN CAST(t.object AS DOUBLE PRECISION) END) AS effective_tick_ns,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:metric#rho_max'
                 THEN CAST(t.object AS DOUBLE PRECISION) END) AS rho_max,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:gate#blocking_anti_cheat_findings'
                 THEN CAST(t.object AS BIGINT) END) AS blocking_anti_cheat_findings,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:gate#legacy_digest_tree_entries'
                 THEN CAST(t.object AS BIGINT) END) AS legacy_digest_tree_entries,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:ontology#dcat_enabled'
                 THEN LOWER(TRIM(t.object)) END) AS dcat_enabled_raw,
        MAX(CASE WHEN t.predicate = 'urn:smalt:aoq:standing#ga_eligible'
                 THEN LOWER(TRIM(t.object)) END) AS ga_eligible_raw,
        COUNT(DISTINCT CASE
            WHEN t.predicate IN (
                'urn:smalt:aoq:ext_gate#phys_3az_netem',
                'urn:smalt:aoq:ext_gate#fips_140_3_hsm',
                'urn:smalt:aoq:ext_gate#bis_ccats',
                'urn:smalt:aoq:ext_gate#eleven_n_evidence'
            ) AND LOWER(TRIM(t.object)) = 'true'
            THEN t.predicate
        END) AS verified_external_gate_count
    FROM rdf_triples AS t
    GROUP BY t.graph, t.subject
    HAVING COUNT(CASE WHEN t.predicate LIKE 'urn:smalt:aoq:%' THEN 1 END) > 0
)
SELECT
    COUNT(*) AS evaluated_subjects,
    SUM(CASE WHEN aoq_drain_b_per_op IS NULL OR aoq_drain_b_per_op > 128.0 THEN 1 ELSE 0 END) AS drain_b_per_op_violations,
    SUM(CASE WHEN effective_tick_ns IS NULL OR effective_tick_ns > 0.1 THEN 1 ELSE 0 END) AS tick_ns_violations,
    SUM(CASE WHEN rho_max IS NULL OR rho_max > 0.80 THEN 1 ELSE 0 END) AS rho_max_violations,
    SUM(CASE WHEN blocking_anti_cheat_findings IS NULL OR blocking_anti_cheat_findings <> 0 THEN 1 ELSE 0 END) AS anti_cheat_violations,
    SUM(CASE WHEN legacy_digest_tree_entries IS NULL OR legacy_digest_tree_entries <> 0 THEN 1 ELSE 0 END) AS legacy_digest_violations,
    SUM(CASE WHEN dcat_enabled_raw IS NULL OR dcat_enabled_raw <> 'false' THEN 1 ELSE 0 END) AS dcat_violations,
    SUM(CASE WHEN ga_eligible_raw IS NULL OR ga_eligible_raw NOT IN ('true', 'false') OR (verified_external_gate_count < 4 AND ga_eligible_raw <> 'false') THEN 1 ELSE 0 END) AS ga_standing_violations,
    (
        COUNT(*) > 0
        AND SUM(CASE
            WHEN aoq_drain_b_per_op IS NULL OR aoq_drain_b_per_op > 128.0
              OR effective_tick_ns IS NULL OR effective_tick_ns > 0.1
              OR rho_max IS NULL OR rho_max > 0.80
              OR blocking_anti_cheat_findings IS NULL OR blocking_anti_cheat_findings <> 0
              OR legacy_digest_tree_entries IS NULL OR legacy_digest_tree_entries <> 0
              OR dcat_enabled_raw IS NULL OR dcat_enabled_raw <> 'false'
              OR ga_eligible_raw IS NULL OR ga_eligible_raw NOT IN ('true', 'false')
              OR (verified_external_gate_count < 4 AND ga_eligible_raw <> 'false')
            THEN 1 ELSE 0
        END) = 0
    ) AS all_rules_pass
FROM per_subject;
