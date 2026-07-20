# Agent governance layer: architecture

Full architecture for ADR-0007's agent layer. Spec only — the thin demonstrator (issue 24) is a
separate, deliberately narrow implementation of one path through this.

## Contract (from ADR-0007, restated precisely)

- **Inputs:** versioned policy + its embedded rationale/risk/ethos ([`ADVISORY-METADATA.md`](https://github.com/policy-as-versioned-flux/policy/blob/main/ADVISORY-METADATA.md)) + external signals.
- **Output:** noise-reduced business decisions, surfaced as review issues against the `policy` repo.
- **Boundary:** never edits enforcement, never mutates policy state. Prompts the human editorial
  decision defined in [`EDITORIAL-REVIEW.md`](https://github.com/policy-as-versioned-flux/policy/blob/main/EDITORIAL-REVIEW.md)
  — it does not replace it.

## 1. Signal ingestion

Three signal classes, each with a genuinely different ingestion shape — this isn't one polling
loop, it's three:

| Signal | Source | Cadence | Automatable? |
|---|---|---|---|
| **CVEs / security advisories** | GitHub Security Advisories API (or OSV.dev), scoped to a small `watched-dependencies.yaml` manifest (Kyverno, gitsign, Flux, the Crossplane AWS provider-family) — these are already this project's own governed dependencies (ADR-0003: "the engine itself is a governed dependency") | Polled (e.g. daily) | Yes, fully |
| **Cloud/regulatory change** | AWS "What's New" / service changelogs; NIST SP 800-53 catalogue revisions (the same OSCAL catalogue harvested in issue 17, `cloud` repo) | Polled (e.g. weekly) | Partially — detecting *that* something changed is automatable; judging *relevance* to a specific policy is not (see §2) |
| **Wardley climatic movement** (a control's underlying tech commoditised, or shifted from product to commodity) | A small, human-curated `climatic-signals.yaml` in this repo | Whenever a human adds an entry, via PR | **Not automatable** — Wardley mapping is a qualitative strategic technique, there is no API for "this technology just commoditised." Modelled as a manually-curated input specifically so the spec doesn't pretend otherwise; the agent still *processes* these entries through the same noise-reduction/decision-framing pipeline as automated signals once a human has logged one. |

## 2. Noise reduction

Four stages, in order — a raw signal only becomes a surfaced decision if it survives all four:

1. **Relevance match.** A signal only proceeds if it traces to a *specific* policy via that
   policy's own `rationale.md` provenance (e.g. "harvested from collie", "targets
   `rds.aws.m.upbound.io`") or its watched-dependency (e.g. a Kyverno CVE is relevant to *every*
   policy, since all depend on the engine; an `aws-sdk` CVE is relevant only to cloud-plane
   policies whose provider uses it). No traceable link → dropped, not surfaced.
2. **Severity/materiality threshold.** CVEs below a floor (e.g. CVSS < 7.0) are logged but not
   surfaced — the point is *reducing* noise, not routing all of it. Cloud/regulatory changes need
   an explicit "why this matters" clause (see §3's template) or they're dropped, not summarised
   generically.
3. **Deduplication.** Before opening an issue, check for an existing open one referencing the same
   `(policy, signal-id)` pair. A CVE that's already prompted a review doesn't prompt it twice while
   that issue is open.
4. **Batching.** One issue per `(policy, signal)` pair, not one per raw event — if a CVE affects
   three policies via the same dependency, that's up to three issues (one per policy, since the
   human decision is genuinely per-policy), never three issues for the *same* policy from
   near-duplicate advisory updates.

## 3. Decision framing

Every surfaced issue uses one fixed template — noise reduction's real payoff is that a human
never has to parse a raw CVE feed, they read one sentence and decide:

```
This policy's rationale may be stale because <signal-specific fact, e.g.
"CVE-2026-XXXXX (CVSS 8.1) affects Kyverno's CEL validation subsystem">.

Consequence if unaddressed: <concrete, e.g. "a workload could bypass this
gate's check until Kyverno is patched">.

Do you still defend this policy as written?
  - [ ] Yes — closing with a note in rationale.md (bump last-reviewed)
  - [ ] No — opening a PR to change it
  - [ ] Not sure — needs discussion

Links: rationale.md · the signal (CVE/advisory URL) · this policy's tests
```

This is the same "yes/no/not sure, one sentence, three links" shape regardless of which signal
class triggered it — the framing is uniform even though ingestion (§1) isn't.

## 4. Surfacing mechanism

**GitHub issues, not PRs**, opened directly against the `policy` repo, labelled
`agent-governance-review`. Issues, not PRs, because the agent has no policy-content edits to
propose — see §5, it structurally can't. The issue *is* the prompt; the human's response (if
"No") is a real PR through the normal `EDITORIAL-REVIEW.md` process, opened by the human, reviewed
like any other change.

## 5. The never-edits-enforcement invariant

**Stated:** the agent never edits `workloads/kyverno/`, `cloud/`, `rationale/`, or any tagged
release content, directly or indirectly, under any circumstance.

**Enforcement mechanism (not just a promise) — corrected 2026-07-18, wave-1 audit:** this section
originally described the mechanism as a scoped GitHub App token (`issues: write`, `contents: read`
only, GitHub API-enforced 403 on any write attempt). No such App or scoped token was ever actually
set up anywhere in this estate — every write here runs on the same full-access personal `gh` auth
used throughout the org, which genuinely *could* push a commit or open a PR against `policy` if
the code asked it to. The real, verified guarantee is narrower and code-level, not a permission
boundary: the demonstrator's only writes are `gh issue create` and `gh label create` (repo
metadata, not enforcement content) — grep-verified, no `git`/`gh pr` call exists in the script at
all, so there is no code path that could touch enforcement content even if it tried. (Earlier
drafts said "the only write is `gh issue create`", overlooking the `gh label create` on line 24;
corrected 2026-07-20. The load-bearing claim — nothing writes enforcement content — is unaffected:
a label is not enforcement content.) This is the same never-calls-the-forbidden-thing pattern
`sunset-escalator.sh`'s own header states honestly for its narrower "never automerged" invariant
(that script genuinely needs `contents:write`+`pull-requests:write` to open a PR at all, so its
guarantee rests on the code never calling `gh pr merge`, not on a permission it doesn't have). A
token that also carried write access could still call those endpoints directly — that residual is
real, for both scripts, and should have been stated as such from the start rather than claimed as
a hard permission boundary that doesn't exist.

## 6. Bounded demonstrator scope (issue 24)

**One signal source: GitHub Security Advisories for `kyverno/kyverno`.** Chosen because:

- Kyverno is already this project's own governed dependency (ADR-0003) — no new trust
  relationship to establish.
- It's traceable to *every* policy (all depend on the engine), giving the demonstrator obvious,
  checkable relevance without needing a sophisticated matcher.
- The GitHub Security Advisories API needs no additional credentials beyond what this org's `gh`
  auth already has.

Explicitly out of scope for the demonstrator: cloud/regulatory-change ingestion, Wardley climatic
signals, and CVE monitoring for any dependency other than Kyverno itself. The demonstrator proves
the *contract* (signal in, noise-reduced decision out, issue opened, zero write access to policy
content) end-to-end for one real, live signal source — not full coverage of §1's three classes.
