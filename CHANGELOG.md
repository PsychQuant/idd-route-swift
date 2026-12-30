# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed
- `recommend` no longer fails with `EncodingError.invalidValue: nan` (path `confidence`) when no scored candidate has a merged outcome, for example when every record in a candidate's bucket is still `in_review` (#1). `RecommendationEngine` now falls back to the static heuristic (confidence 0.5, `fallback_used: true`, exit code 3) whenever the score total is not above 0, instead of dividing by it. The reasoning then says why (every scored candidate has a merge rate of 0, or no candidate has enough finalized outcomes, with the counts of records seen, finalized and still `in_review`) instead of calling it a cold start.
- `recommend` no longer fails with a NaN when a record is dated far in the future (#1). Its decay weight was infinite and `inf / inf` gave NaN; a record dated in the future now weighs as a new one (weight 1).
- Reading a stats file no longer fails on a line that is not valid UTF-8 (#1); that line becomes a warning like any other malformed line (`recommend` skips such lines without printing anything, as before). Files with CRLF line ends are read line by line; they were read as a single line, so every record was lost.
- `backfill` no longer stops for good at an issue whose comments are more than about 64 KB (#4). It waited for `gh` to end before it read what `gh` printed, and `gh` waited for it to read.

### Changed
- Merge rate counts finalized outcomes only (`merged` / `abandoned` / `reverted`); `in_review` records are left out of it. A candidate whose bucket has enough records but no finalized outcome is reported as `insufficient_data` with no merge rate, rather than as a 0% merge rate. Average round trips and blocking findings still use every record. Because `update-outcome` keeps the original `in_review` row next to the finalized copy, each merged issue previously also counted once as not merged, pulling its candidate's merge rate down to roughly half. The `stats` command's merge-rate columns and the `merge_rate` of `summarize` still divide by all records.
- `min_data_points` (`--min-data-points`) counts finalized records only, the records the merge rate is computed from, and a candidate needs at least one whatever its value (#1). Before, 1 `merged` and 10 `in_review` records counted as 11 data points, enough to be scored, and the `in_review` records counted as not merged (a merge rate of about 9%). The `recommend` reasoning now states how many of the records are finalized, for example `has 10 prior similar-bucket decisions (6 finalized)`, and a fallback with records says what they hold (records seen, finalized, still `in_review`) instead of calling it a cold start.
- Tied scores go to the first candidate in `--candidates` order, as its help says (#1). Scores within a relative 1e-9 of each other count as tied, since weighted averages of equal values can differ in the last bit. The pick went to whichever candidate `Dictionary` iterated first, which changed from run to run; with merge rates over finalized outcomes, ties became common.
- When the per-repo run falls back and the `--global-stats-file` run falls back as well, `recommend` keeps the per-repo result if the repo has any record of a candidate or the global file has no record in the bucket (a missing or empty mirror, for example), and otherwise reports the global run (marked `(from global mirror)`) instead of always the per-repo one (#1). With an empty per-repo file and a global file with fewer than `--min-data-points` records per candidate, it said `cold start` with `n: 0`. A fallback whose bucket has records, none of them for a candidate, is no longer called a cold start.
- `recommend` rejects `--decay-half-life-days` below 1 (#1). With a half-life of 0 every weight was 0, and the weighted averages then divided 0 by 0, giving NaN.
- `StaticHeuristic.pick` takes an optional `fallbackReason` (default `"cold start"`), shown in the reasoning as `Static heuristic (<reason>):`.
- `backfill` no longer writes a model it does not know (PsychQuant/issue-driven-development#950). A branch name does not say which Claude model did the work, so those records get the agent `claude` instead of `claude-opus-4.7`. Codex branches get `codex-xhigh`, the name the plugins use, instead of `codex-gpt-5.5-xhigh`. Records already written are not changed.

## [0.3.0] - 2026-05-02

### Added
- `update-outcome` command — append a follow-up record copying latest matching `(issue_number, issue_repo)` record's fields, overriding `outcome` + `outcome_ts`. Append-only — original `in_review` record stays for audit. Returns exit 1 if no matching record (called before `record`). Auto-mirrors to global jsonl unless `--no-global`.
- `backfill` command — one-shot seed from past GitHub verify-comment history. Uses `gh` CLI under the hood (avoids reimplementing GitHub auth + URLSession + rate-limit handling). Idempotent — skips issues already in jsonl. Reports `backfilled` / `skipped_existing` / `skipped_no_verify` / `skipped_unparseable` counts. Supports `--since YYYY-MM-DD` filter and `--dry-run` for preview.
- `BackfillParser` — extracts `(blocking, medium, low, followups_spawned)` counts from IDD verify comment markdown. Handles both PR-mode (`## Verify Report — PR #PPP`) and issue-mode (`## Verify: #NNN`) headers. Skips non-verify comments by header heuristic.
- `BackfillParser.inferAgent(branchName:)` — convention-based agent identification: `codex/*` or `*-codex-*` branches → `codex-gpt-5.5-xhigh`; other → `claude-opus-4.7` default.
- Unit tests for BackfillParser covering: non-verify comment returns nil, PR mode parses correctly (P1/P2/P3 + Follow-up Action column), issue mode parses correctly, agent inference for branch prefixes.

### Changed
- IDDRoute CLI version bumped 0.2.0 → 0.3.0.
- Added `UpdateOutcome` + `Backfill` to top-level subcommand list.

### Notes
- Backfill assumes default complexity = Simple (parser sees only verify comment, doesn't fetch diagnosis comment for Complexity tier). Pass `--default-complexity Plan` if your repo's history is mostly Plan-tier.
- Backfill assumes `round_trips=1` for all backfilled records — heuristic since deriving round trips requires correlating verify comments with implement commits, deferred.

## [0.2.0] - 2026-05-02

### Added
- `recommend` command — picks best agent from candidate list based on observed track record per `(complexity, scope_class)` bucket. Returns full JSON with confidence, expected metrics, per-candidate stats, and reasoning string. Exit code 3 signals fallback was used.
- `RecommendationEngine` — exponential decay weighting (`weight = 0.5 ^ (age_days / half_life)`), score function `merge_rate / (avg_round_trips × (1 + avg_blocking))`, candidate ranking by score descending.
- `StaticHeuristic` — cold-start fallback rubric. Per-signal scoring (`explicit_acceptance` / `single_handler` / `test_extension` / `mechanical_fix` favor Codex; `design_negotiation` / `redesign` / `cross_repo` / `sibling_sweep_needed` / `requires_changelog` / `breaking_change` / `public_api` / `hot_context` favor Claude). Plus complexity baseline: Simple → +1 Codex, Spectra → +2 Claude. Tie → Codex (cheaper default).
- `ExponentialDecay` — pure helper for time-based weighting.
- Family rollup: by default `codex-gpt-5.5-xhigh` and `codex-gpt-5.4-xhigh` aggregate as `codex-gpt-5.x-xhigh`. Use `--strict-version` to opt out.
- Per-repo + global mirror logic in `recommend`: per-repo wins if it has enough data; falls back to `--global-stats-file` if provided; falls back to static heuristic otherwise.
- Unit tests covering: cold start, single-agent dominance, insufficient-data status reporting, bucket isolation (different complexity), decay weighting (recent dominates old), family rollup helper.

### Changed
- IDDRoute CLI version bumped 0.1.0 → 0.2.0.
- Added `Recommend` subcommand to top-level configuration.

## [0.1.0] - 2026-05-02

### Added
- Swift package skeleton with `@main struct IDDRoute: AsyncParsableCommand` (matches `MacDocCLI` ArgumentParser pattern).
- `RoutingDecision` Codable schema — append-only JSONL record with 17 fields capturing one IDD verify outcome (issue / agent / complexity / scope / round trips / blocking findings / outcome / etc).
- `Complexity` enum — Simple / Plan / Spectra (matches `idd-diagnose` v2.36.0+ tiers).
- `Outcome` enum — in_review / merged / abandoned / reverted (in_review = initial state at idd-verify time; later finalized by idd-close).
- `JSONLStore` — append-only file store with line-by-line streaming reader, blank line tolerance, malformed-line warnings (doesn't crash on a corrupted line).
- `ScopeClassifier` — bucketize raw LOC into small (< 100) / medium (100-499) / large (>= 500) for recommendation aggregation.
- `record` command — append a verify outcome to per-repo jsonl, mirror to `~/.cache/idd-route/stats.jsonl` unless `--no-global`.
- `stats` command — human-readable markdown summary (by-agent + by-bucket tables).
- `summarize` command — machine-readable JSON aggregates by `(agent, complexity, scope_class)` with exponential decay weighting.
- `Recommendation` + `AgentStats` Codable structs — output schema for `recommend` (lands in v0.2.0).
- Unit tests covering JSONLStore (round-trip, malformed lines, blank lines, ordering) and ScopeClassifier (boundaries).

### Notes
- Build target: macOS 14+ universal binary (arm64 + x86_64) via `swift build -c release --arch arm64 --arch x86_64`.
- Swift language mode 6, swift-tools-version 6.3.
- Single external dep: `apple/swift-argument-parser` >= 1.5.0.
- v0.2.0 will add `recommend` + `RecommendationEngine` + `StaticHeuristic` fallback.
- v0.3.0 will add `update-outcome` + `backfill` (GitHub API for cold-start seeding).
