#!/usr/bin/env bash
# ADR-0007 extension (ticket 09, real-estate epic): sunset proximity as a
# signal source, same shape as demonstrator.sh's CVE signal -- noise
# reduction (a time window, not every day) -> a business decision framed
# per SPEC.md §3, opened as a GitHub issue against fleet. On the date
# itself, opens a machine-authored retirement PR removing that array
# element -- never merges it. "Scheduled proposals, never scheduled
# application" (ADR-0010) made concrete.
#
# Enforcement, honestly stated (unlike demonstrator.sh's issues-only write
# surface, this script's task genuinely needs pull-requests:write +
# contents:write on fleet to open a PR -- there is no GitHub permission
# granularity for "open PRs but never merge them", so the invariant here is
# NOT a hard 403 the way demonstrator.sh's is). What actually holds it:
# (1) this script's code has no call to `gh pr merge` anywhere, same
# never-calls-the-forbidden-thing pattern; (2) fleet has
# allow_auto_merge:false org-wide (ADR-0010), so even a scheduled/deferred
# auto-merge is unavailable as an escape hatch; (3) the require-pr-gate
# ruleset still runs on this PR like any other. A token that also carried
# merge rights *could* still call the merge endpoint directly -- that
# residual is real and is why "never automerged" (not "cannot be merged by
# anything") is the invariant ADR-0010 actually states.
set -euo pipefail
FLEET_REPO="${FLEET_REPO:-policy-as-versioned-flux/fleet}"
ESCALATION_WINDOW_DAYS="${ESCALATION_WINDOW_DAYS:-30}"
LABEL="agent-governance-review"
DRY_RUN="${DRY_RUN:-false}"
TODAY="${SUNSET_TODAY_OVERRIDE:-$(date -u +%Y-%m-%d)}"

if [ "$DRY_RUN" != "true" ]; then
  gh label create "$LABEL" --repo "$FLEET_REPO" --color 5319e7 \
    --description "Opened by the governance-agent sunset escalator (ADR-0007/ADR-0010, ticket 09)" \
    >/dev/null 2>&1 || true
fi

echo "== signal: sunset: dates in $FLEET_REPO's clusters/cluster1/policy-versions.yaml (today: $TODAY) =="
raw=$(gh api "repos/$FLEET_REPO/contents/clusters/cluster1/policy-versions.yaml" --jq '.content' | base64 -d)
entries=$(yq -o=json '.spec.inputs[0].versions' <<<"$raw")
count=$(jq 'length' <<<"$entries")

for i in $(seq 0 $((count - 1))); do
  entry=$(jq ".[$i]" <<<"$entries")
  version=$(jq -r '.version' <<<"$entry")
  sunset=$(jq -r '.sunset // empty' <<<"$entry")
  [ -z "$sunset" ] && { echo "  $version: no sunset date, skipped"; continue; }

  days_until=$(( ($(date -u -j -f "%Y-%m-%d" "$sunset" +%s 2>/dev/null || date -u -d "$sunset" +%s) - $(date -u -j -f "%Y-%m-%d" "$TODAY" +%s 2>/dev/null || date -u -d "$TODAY" +%s)) / 86400 ))

  if [ "$days_until" -le 0 ]; then
    echo "  $version: sunset $sunset has arrived ($days_until days) -- retirement PR"
    branch="sunset-retire-$version"
    title="Sunset: retire policy $version (scheduled $sunset)"
    existing=$(gh pr list --repo "$FLEET_REPO" --head "$branch" --state open --json number --jq '.[0].number // empty')
    if [ -n "$existing" ]; then
      echo "    [dedup] retirement PR already open: #$existing"
      continue
    fi
    if [ "$DRY_RUN" = "true" ]; then
      echo "    [dry-run] would open retirement PR removing version $version"
      continue
    fi
    WORK=$(mktemp -d)
    git clone -q "https://github.com/$FLEET_REPO" "$WORK/fleet"
    git -C "$WORK/fleet" checkout -q -b "$branch"
    yq -i "del(.spec.inputs[0].versions[] | select(.version == \"$version\"))" "$WORK/fleet/clusters/cluster1/policy-versions.yaml"
    git -C "$WORK/fleet" add clusters/cluster1/policy-versions.yaml
    git -C "$WORK/fleet" commit -q -m "Sunset: retire policy $version (scheduled $sunset)

Machine-opened per its sunset date (ADR-0010) -- a proposal, not an
application. Requires a human merge; if nobody merges, nothing changes.
Retiring this array element does not evict any running workload pinned
to $version -- see the fleet README's admission-only semantics section.
This PR was opened by the governance-agent's sunset-escalator
(ticket 09, real-estate epic); the same script never calls \`gh pr merge\`."
    git -C "$WORK/fleet" push -q origin "$branch"
    gh pr create --repo "$FLEET_REPO" --head "$branch" \
      --title "$title" \
      --body "Scheduled retirement of policy version \`$version\`, sunset date \`$sunset\` (ADR-0010: scheduled proposals, never scheduled application). **This PR is a proposal only** -- merging it is a human decision. If nobody merges, nothing changes; the version stays installed. Opened by the governance-agent's sunset-escalator, which has no code path that calls \`gh pr merge\`."
    rm -rf "$WORK"
    echo "    opened retirement PR for $version"
  elif [ "$days_until" -le "$ESCALATION_WINDOW_DAYS" ]; then
    echo "  $version: sunset $sunset in $days_until days -- escalation issue"
    title="Sunset approaching: policy $version retires $sunset ($days_until days)"
    open_titles=$(gh issue list --repo "$FLEET_REPO" --label "$LABEL" --state open --json title --jq '.[].title')
    if grep -qF "Sunset approaching: policy $version retires" <<<"$open_titles"; then
      echo "    [dedup] escalation issue already open for $version"
      continue
    fi
    if [ "$DRY_RUN" = "true" ]; then
      echo "    [dry-run] would open: \"$title\""
      continue
    fi
    body="Policy version \`$version\` is scheduled to retire on \`$sunset\` ($days_until days from now) -- \
a machine-opened retirement PR will appear on that date, proposing to remove it from this fleet's array. \
Nothing changes automatically; a human must merge that PR for retirement to take effect.

Do teams still on \`$version\` need more time?
- [ ] No -- retirement can proceed as scheduled
- [ ] Yes -- pushing the \`sunset:\` date back is a reviewed PR, same as any other array change
- [ ] Not sure -- needs discussion

---
Opened by the governance-agent's sunset-escalator (ticket 09, real-estate epic), extending the
ADR-0007 contract with sunset proximity as a signal source alongside CVEs. See ADR-0010 for the
scheduled-proposals-never-scheduled-application invariant this mechanism implements."
    gh issue create --repo "$FLEET_REPO" --title "$title" --body "$body" --label "$LABEL"
  else
    echo "  $version: sunset $sunset in $days_until days -- outside the ${ESCALATION_WINDOW_DAYS}d window, no signal yet"
  fi
done
