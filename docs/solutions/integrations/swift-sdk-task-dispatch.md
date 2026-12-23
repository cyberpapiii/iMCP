---
title: Restrict Swift SDK task dispatch to eligible connections
date: 2026-12-19
category: integrations
module: app
problem_type: performance_issue
component: swift-sdk
severity: medium
tags: [mcp, tasks, latency, benchmarks]
---

In Swift MCP 1.0.0, installing a task manager makes the SDK look up
execution support via the custom tools/list handler during ordinary tool
calls. See Server.taskRuntime and listToolInfoTyped in the SDK. Caching the
list avoids rebuilding it but still leaves lookup and request decoding.

Use the task manager only when Shortcuts is enabled at connection setup.
For handshake clients also require a tasks capability in initialize. Inspect
the first frame inside the setup deadline and deliver it once to the SDK.
Stateless clients can change capabilities per request, so retain task support
for those connections. Reject an unsupported task request before execution.
A later enablement makes the tool available inline. Expose task metadata only
on task-capable connections. Keep task state per connection. Do not restart
clients to change that negotiation.

Run `TEST_RUNNER_IMCP_BENCHMARK=1 Scripts/test.sh --isolated --only iMCPTests/AgentWorkloadTests`.
Compare the same synthetic utility with Shortcuts off, listed for inline calls,
and listed with tasks negotiated. Routing the benchmark through the Shortcuts service instead
measures its four-call safety limit and can produce busy replies. The benchmark
asserts the content and counts all failures so those do not appear as speedups.

The optional path is still materially slower. Revisit SDK registry dispatch
or an upstream fast path before expanding task coverage. Preserve the
per-request authorization check and dynamic service changes.

## CI compatibility

The Swift SDK and swift-log manifests require Swift tools 6.2.3. The previous
Xcode 26.2 runner rejected package resolution in both Debug and Release on PR
7, even though the newer local Xcode built both configurations. Run both
pinned jobs when changing these dependencies.

Xcode propagates command-line CODE_SIGN_ENTITLEMENTS into Swift package
resource bundles. The swift-crypto bundle then looked for the CI entitlement
file under its checkout. Override IMCP_APP_ENTITLEMENTS instead. Only the app
target references it, with the normal Debug and Release files as defaults.

## Universal releases

The 1.0 SDK also brings Yams into the proxy build. On Xcode 27 the
generic macOS archive lost CYaml even when a native Release build passed.
Use a known package checkout directory and expose Yams' module map through
the archive's Swift include path. Disabling explicit modules alone failed.

Keep SKIP_INSTALL enabled on the watchdog and CLI. Both are embedded in
the app. A second watchdog under Products/usr/local/bin made Xcode treat the
archive as generic and report an empty set of distribution methods during
Developer ID export.
