# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
