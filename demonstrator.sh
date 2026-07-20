#!/usr/bin/env bash
# ADR-0007 thin demonstrator (issue 24, SPEC.md §6): one real, live signal
# source (GitHub Security Advisories for kyverno/kyverno) -> noise reduction
# (severity floor + dedup) -> a business decision framed per SPEC.md §3,
# opened as a GitHub issue against the policy repo.
#
# The only writes this script performs are `gh issue create` and `gh label
# create` (the label the issues get filed under) -- no `git`, no `gh pr`, no
# policy-repo checkout, so no code path touches policy *content* even if it
# tried. That's the enforcement mechanism from SPEC.md §5 made concrete.
# (A label is repo metadata, not enforcement content; earlier drafts said
# "the only write is gh issue create", overlooking the label create -- the
# load-bearing claim is "nothing writes enforcement content", which holds.)
set -euo pipefail
POLICY_REPO="${POLICY_REPO:-policy-as-versioned-flux/policy}"
DEP_REPO="kyverno/kyverno"
SEVERITY_FLOOR="${SEVERITY_FLOOR:-high}"   # critical/high surface; medium/low logged, not surfaced
RECENCY_DAYS="${RECENCY_DAYS:-60}"          # only newly-published advisories are a *new* signal
LABEL="agent-governance-review"
DRY_RUN="${DRY_RUN:-false}"                 # true: print what would be opened, write nothing

declare -A RANK=([low]=0 [medium]=1 [high]=2 [critical]=3)
floor_rank=${RANK[$SEVERITY_FLOOR]}
since=$(date -u -v-"${RECENCY_DAYS}"d +%Y-%m-%d 2>/dev/null || date -u -d "-${RECENCY_DAYS} days" +%Y-%m-%d)

if [ "$DRY_RUN" != "true" ]; then
  gh label create "$LABEL" --repo "$POLICY_REPO" --color 5319e7 \
    --description "Opened by the governance-agent demonstrator (ADR-0007, issue 24)" \
    >/dev/null 2>&1 || true
fi

echo "== signal: GitHub Security Advisories for $DEP_REPO, published since $since =="
advisories=$(gh api "repos/$DEP_REPO/security-advisories" --jq \
  '[.[] | {ghsa_id, cve_id, severity, summary, html_url, published_at}]')
policies=$(gh api "repos/$POLICY_REPO/contents/rationale" --jq '.[].name')

echo "$advisories" | jq -c '.[]' | while read -r adv; do
  ghsa=$(jq -r '.ghsa_id' <<<"$adv")
  sev=$(jq -r '.severity' <<<"$adv")
  pub=$(jq -r '.published_at' <<<"$adv" | cut -c1-10)
  rank=${RANK[$sev]}

  if [[ "$pub" < "$since" ]]; then
    echo "  [filtered, stale] $ghsa ($sev, published $pub) older than ${RECENCY_DAYS}d -- not a new signal"
    continue
  fi
  if [ "$rank" -lt "$floor_rank" ]; then
    echo "  [filtered, noise] $ghsa ($sev) below floor ($SEVERITY_FLOOR) -- not surfaced"
    continue
  fi

  summary=$(jq -r '.summary' <<<"$adv")
  url=$(jq -r '.html_url' <<<"$adv")
  cve=$(jq -r '.cve_id // .ghsa_id' <<<"$adv")
  echo "  [surfaced] $ghsa ($sev): $summary"

  # Dedup by exact title match against the label, fetched once per advisory and
  # matched client-side -- NOT `gh issue list --search "$ghsa in:body"`, which
  # searches loosely across all issues that mention the GHSA id and produced
  # false-positive matches across different policies' issues (all 5 share the
  # same ghsa text in their body, and the search index caught up mid-run).
  open_titles=$(gh issue list --repo "$POLICY_REPO" --label "$LABEL" --state open --json title --jq '.[].title')

  while read -r policy_dir; do
    [ -z "$policy_dir" ] && continue
    title="Rationale review: $policy_dir may be stale ($cve)"
    if grep -qFx "$title" <<<"$open_titles"; then
      echo "    [dedup] $policy_dir already has an open $LABEL issue for $ghsa -- skipped"
      continue
    fi

    body="This policy's rationale may be stale because $cve ($sev) affects Kyverno's
policy engine: $summary

Consequence if unaddressed: this policy's enforcement guarantee depends on
Kyverno's engine behaving as documented in rationale.md -- until Kyverno is
patched, that guarantee may not hold as described.

Do you still defend this policy as written?
- [ ] Yes -- closing with a note in rationale.md (bump last-reviewed)
- [ ] No -- opening a PR to change it
- [ ] Not sure -- needs discussion

Links: [rationale.md](https://github.com/$POLICY_REPO/blob/main/rationale/$policy_dir/rationale.md) . [$ghsa]($url)

---
Opened by the governance-agent demonstrator (issue 24, ADR-0007). This
issue is the entire scope of the agent's action on this repo -- it has no
write access to policy content, see governance-agent/SPEC.md §5."

    if [ "$DRY_RUN" = "true" ]; then
      echo "    [dry-run] would open: \"$title\""
    else
      gh issue create --repo "$POLICY_REPO" --title "$title" --body "$body" --label "$LABEL"
    fi
  done <<<"$policies"
done
