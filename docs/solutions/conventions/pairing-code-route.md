---
title: Keep pairing code delivery tied to the resolved endpoint
date: 2026-12-19
module: CLI
problem_type: convention
tags: [pairing, bonjour, loopback]
---

# Keep pairing code delivery tied to the resolved endpoint

Both discovery paths use loopback network parameters. A local socket alone
cannot establish which app owns it. The endpoint file path checks the
publishing process and its signature. A matching Bonjour name gives no such
assurance.

Passing a network address, a separate flag, and a prefiltered code into the
proxy let those decisions disagree during fallback. Pass the resolved route
to each new proxy and let that route decide which code it can send. Keep the
original input available for a later verified connection.

When changing discovery, exercise both routes in `CLIBootstrapTests` with
the same code. A Bonjour attempt must withhold it even after a failed
endpoint-file attempt.
