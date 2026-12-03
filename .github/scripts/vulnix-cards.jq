# Collapse the per-host vulnix JSON files into one entry per package name, for
# the Hermes-T `ops` kanban feed. Run as:
#   jq -n --argjson min 9 -f .github/scripts/vulnix-cards.jq vulnix-results/*.json
# Only names, versions, scores, CVE ids and hosts are passed on: CVE
# descriptions are third-party text and the cards are read by an LLM sweep.
[ inputs as $doc
  | (input_filename | split("/") | last | rtrimstr(".json")) as $host
  | $doc[]
  | . as $p
  | [ .affected_by[]
      | { id: ., score: ($p.cvssv3_basescore[.] // 0) }
      | select(.score >= $min) ] as $hits
  | select($hits | length > 0)
  | { pname: $p.pname, version: $p.version, host: $host, hits: $hits }
]
| group_by(.pname)
| map({
    pname: .[0].pname,
    max_score: ([ .[].hits[].score ] | max),
    versions: ([ .[].version ] | unique),
    hosts: ([ .[].host ] | unique),
    cves: ([ .[].hits[] ] | unique_by(.id) | sort_by(-.score) | map(.id))
  })
| sort_by(-.max_score)
