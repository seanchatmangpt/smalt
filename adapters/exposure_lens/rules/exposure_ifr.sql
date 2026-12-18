-- SQL-RDF invariants over rdf_quads (zero binary floats, 0xE896)
-- adapters/exposure_lens — local graphlaw CLI parity is GAP-APPL-12 (earl:untested).

-- 0xE896: Forbid binary float datatypes anywhere in source graph
SELECT subject, predicate, object
FROM rdf_quads
WHERE object_datatype IN (
    'http://www.w3.org/2001/XMLSchema#float',
    'http://www.w3.org/2001/XMLSchema#double'
);

-- 0xE881: Forbid private HTTP/HTTPS ontology IRIs in subject, predicate, or object
SELECT subject, predicate, object
FROM rdf_quads
WHERE (
    (subject LIKE 'http://%' OR subject LIKE 'https://%')
    AND subject NOT LIKE 'http://www.w3.org/%'
    AND subject NOT LIKE 'http://purl.org/%'
    AND subject NOT LIKE 'http://spdx.org/%'
    AND subject NOT LIKE 'http://qudt.org/%'
) OR (
    (predicate LIKE 'http://%' OR predicate LIKE 'https://%')
    AND predicate NOT LIKE 'http://www.w3.org/%'
    AND predicate NOT LIKE 'http://purl.org/%'
    AND predicate NOT LIKE 'http://spdx.org/%'
    AND predicate NOT LIKE 'http://qudt.org/%'
) OR (
    (object LIKE 'http://%' OR object LIKE 'https://%')
    AND object NOT LIKE 'http://www.w3.org/%'
    AND object NOT LIKE 'http://purl.org/%'
    AND object NOT LIKE 'http://spdx.org/%'
    AND object NOT LIKE 'http://qudt.org/%'
);

-- 0xE896: Maturity conservation check (short_12m + long_gt12m = total)
SELECT dossier_id, short_12m_minor, long_gt12m_minor, total_minor
FROM exposure_disclosures
WHERE short_12m_minor + long_gt12m_minor <> total_minor;

-- 0xEA07: Single canonical source_graph_sha512 across all disclosure channels
SELECT dossier_id, COUNT(DISTINCT source_graph_sha512) AS distinct_digests
FROM exposure_channel_seals
GROUP BY dossier_id
HAVING COUNT(DISTINCT source_graph_sha512) > 1;

-- 0xEA10: GA certification requires control_inheritance_gap_count = 0
SELECT dossier_id, control_inheritance_gap_count
FROM exposure_commitments
WHERE ga_eligible = TRUE AND control_inheritance_gap_count > 0;

-- 0xEA14: Isolated dry run requires egress_canary_leak_count = 0
SELECT dossier_id, egress_canary_leak_count
FROM exposure_canary_runs
WHERE egress_canary_leak_count > 0;
