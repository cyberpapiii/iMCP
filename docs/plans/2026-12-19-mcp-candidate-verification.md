# MCP candidate verification

Local candidate based on 929f7c4. No production rollout. The installed application, CLI, login helper, pairing store and agent configuration are outside this exercise.

## Results

One representative Debug run per wave on this Mac. Each of 32 independent loopback clients sends 24 sequential calls, one quarter returning 500 repetitions of synthetic text and the rest one repetition. The timer excludes connection setup, authentication, initialization and listing. The client checks every reply. Use the same fixture workload at 1, 4, 16 and 32 clients to reproduce. These are short runs and percentiles vary with scheduling.

| Wave | Change | p95 ms at 32 | Calls/s | Verification |
|---|---|---:|---:|---|
| 1 | Isolated baseline | 6.408 | 6,153 | CLI and synthetic load. Full baseline blocked on Documents access |
| 2 | Dependency refresh | 6.113 | 6,644 | 42 focused after fixing three fixture identity assumptions |
| 3 | SDK 1.0.0 with handshake | 1.732 | 20,970 | 892 tests |
| 4 | Stateless admission and discovery | 1.702 | 21,609 | 44 focused |
| 5 | Load bounds and audio completion | 1.721 | 21,449 | 896 before final callback refinement, then 47 focused |
| 6 | Argument keys and classified errors | 1.821 | 20,609 | 898 tests |
| 7 | Structured history and paging | 1.849 | 21,163 | 70 focused |
| 8 | Service work limits | 1.931 | 20,787 | 901 tests |
| 9 | Aggregate counters | 2.246 | 19,627 | 70 focused |
| 10 | [Client access design](2026-12-19-client-tool-access.md) | — | — | Design only |
| 11 | Full candidate, Shortcuts off | 1.866 | 20,520 | 823 app and 82 CLI tests |
| 11 | Same utility with Shortcuts listed | 3.549 | 12,745 | Same full run, no real shortcuts executed |

Focused runs before and after the full run measured 1.536 and 1.968 ms inline, and 3.048 and 3.054 ms with task support. Both paths beat the initial baseline, but the optional task path misses a 10% regression budget relative to inline-only dispatch. This is a rollout consideration for agents using Shortcuts. See [SDK dispatch](../solutions/integrations/swift-sdk-task-dispatch.md). The single slower diagnostics pass also exceeded 10% against the previous run. Subsequent runs include those counters. Do not attribute a causal cost to one noisy comparison.

| Full run | 1 client | 4 clients | 16 clients | 32 clients |
|---|---:|---:|---:|---:|
| Inline p95 ms | 0.287 | 0.356 | 1.017 | 1.866 |
| With task support p95 ms | 0.278 | 0.431 | 1.905 | 3.549 |

The history fixture returned 16,831 bytes in full form and 5,131 in compact form in the last run. Fractional timestamp precision varies. A separate deterministic 100-point synthetic example with 0.125 fractional seconds, one track and varying latitude measured 5,300 versus 2,300 tokens in o200k_base using tiktoken 0.14.0. This is a projection omitting identity and accuracy, not lossless compression. No client traffic was sampled.

## Scope and limits

- Use `Scripts/test.sh --isolated` and `Scripts/lint.sh` plus `Scripts/lint.sh --scripts`. Swift formatting, script checks and diff checks passed. The ad-hoc Release build and deep signature verification passed for co.dododo.iMCP.fixture with Xcode 27.3 locally. This does not verify production entitlements or notarization. Pinned CI Xcode 26.2 remains untested here.
- The workload exercises the app through real sockets with in-memory approvals. The CLI has separate tests. No full-stack production benchmark, system authorization, real personal data, microphone, live Shortcut, external conformance runner or Plug cutover was exercised.
- SDK 1.0 supplies task generation and subscriptions. The task manager is connection-local. Closing the connection loses the retrieval handle. Cancellation cannot undo an external action. No resumable cross-client jobs, generic executor or Skills catalog was added.
- The aggregate latency buckets have upper bounds of 1, 10, 100, 1,000 and 10,000 ms, then overflow. Counts cover admitted dispatch attempts including busy returns, and byte counts precede MCP encoding. No per-client series or task payload logging is required for these metrics.
- Tool inputs reject unexpected top-level keys. Existing aliases and bounded-number clamping remain. Output schemas and structured content are piloted on modern location history. Pagination counts matching points after thinning, so later pages scan earlier matches. Use fixed windows. New observations can shift offsets.
- Avoid ship, install, ordinary hosted tests and the installed benchmark on an occupied machine. No in-place app replacement preserves open TCP connections. Keep the current process serving until an explicitly approved handoff can drain every session. Revert the candidate in isolation if gates fail. Nothing needs rolling back on the installed app.

## Live continuity check

The installed app retained PID 1653 throughout the checks. The original CLI
was PID 1719. At the final check it had exited. A Plug process that started at
12:45 EST on December 19 was the parent of a new installed CLI, PID 2796.
The new CLI and original app had matching ends of one established loopback
connection. No lifecycle command was issued against the installed processes.
The reason for the Plug process change and continuity of outstanding agent
requests are unknown. Socket state alone cannot prove MCP request success.
