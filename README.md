# idd-route

Data-driven agent routing for [IDD methodology](https://github.com/PsychQuant/issue-driven-development).

## What is this?

Given a new GitHub issue diagnosed by `idd-diagnose`, recommends the best agent to delegate implementation to:

- `codex-xhigh` — OpenAI Codex CLI at xhigh reasoning effort
- `claude-<model>` — a Claude model, for example `claude-opus-5.5`; `claude` alone when the model is not known (`backfill`)

The caller passes the candidates; the `issue-driven-dev` plugin takes them from the recorded agents.

Recommendation is based on **observed track record** per `(agent, complexity, scope_class)` bucket with exponential decay (recent decisions weight more). Merge rates count finalized outcomes only (`merged` / `abandoned` / `reverted`), and a candidate is scored only once it has at least 5 finalized outcomes in the bucket (`--min-data-points`); `in_review` records do not count toward that. `recommend` falls back to a static heuristic rubric when no candidate can be scored (no records at all, which is a cold start, or too few finalized outcomes) or when every score is 0 (no merged outcome). With `--global-stats-file`, a per-repo fallback is tried again against the global mirror.

The CLI is invoked from inside the `issue-driven-dev` plugin's skills:

- `idd-verify` calls `idd-route record` to log a verify outcome
- `idd-close` calls `idd-route update-outcome` to finalize merge/abandon
- `idd-diagnose` calls `idd-route recommend` to surface routing recommendation in the diagnosis comment

End-users typically invoke `/idd-route:recommend`, `/idd-route:stats`, `/idd-route:backfill` via the `idd-route` plugin (see [PsychQuant/issue-driven-development](https://github.com/PsychQuant/issue-driven-development)).

## Why Swift

Python on macOS is fragmented (system / Homebrew / pyenv / venv version drift). Swift binaries built with Xcode CLI tools are stable and self-contained. Distribution is a single universal binary via GitHub Release, auto-downloaded by the plugin wrapper script.

## Commands (v0.1.0)

```bash
idd-route record \
  --stats-file <path>/.claude/.idd/routing-stats.jsonl \
  --issue 111 --issue-repo owner/repo \
  --agent codex-xhigh --complexity Simple \
  --scope-files 2 --scope-loc 279 \
  --signals explicit_acceptance,single_handler \
  --round-trips 1 \
  --verify-blocking 0 --verify-medium 1 --verify-low 7 \
  --followups 8 --outcome in_review \
  --recorded-by idd-verify-2.38.0

idd-route stats --stats-file <path>
idd-route summarize --stats-file <path> --decay-half-life-days 30
```

`recommend`, `update-outcome`, `backfill` ship in v0.2.0 / v0.3.0.

## Schema

`routing-stats.jsonl` is append-only, one JSON object per line:

```json
{
  "ts": "2026-05-02T08:54:00Z",
  "issue_number": 111,
  "issue_repo": "PsychQuant/che-word-mcp",
  "agent": "codex-gpt-5.5-xhigh",
  "complexity": "Simple",
  "scope_files": 2,
  "scope_loc": 279,
  "scope_signals": ["explicit_acceptance", "single_handler"],
  "round_trips": 1,
  "verify_blocking": 0,
  "verify_medium": 1,
  "verify_low": 7,
  "followups_spawned": 8,
  "outcome": "merged",
  "outcome_ts": "2026-05-02T01:30:00Z",
  "recorded_by": "idd-verify-2.38.0"
}
```

Fields are forward-compatible — adding new optional fields doesn't break older records.

## Build

```bash
swift build -c release --arch arm64 --arch x86_64
# Universal binary at .build/apple/Products/Release/IDDRoute
```

## Test

```bash
swift test
```

## License

MIT
