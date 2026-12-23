---
title: One scheme per build tree, or every package recompiles when schemes alternate
date: 2026-12-23
category: performance
module: build
problem_type: performance_issue
component: xcodebuild
severity: medium
applies_when:
  - Adding a scheme or a test target
  - An incremental build takes 15 to 20 seconds with no source change
  - Changing how Scripts/test.sh or Scripts/install-local.sh call xcodebuild
tags:
  - xcodebuild
  - schemes
  - derived-data
  - incremental-build
---

# One scheme per build tree

## Problem

The CLI tests had a scheme of their own, and `Scripts/test.sh` built it and
then the `iMCP` scheme into the same DerivedData. With Xcode 27.3 each switch
from one scheme to the other recompiled every Swift package (MCP, Crypto,
Collections, and the rest) with no source change: 15 to 20 s and about a CPU
minute per switch, twice in every full test run. Building either scheme again
without a switch took 3 to 4 s.

## Solution

Both test bundles are testables of the `iMCP` scheme, which is also the one
`Scripts/install-local.sh` builds. `Scripts/test.sh` picks suites with
`-only-testing:` instead of picking a scheme. `build` and `build-for-testing`
of one scheme do not invalidate each other.

## Recognition

Run the build without `-quiet` and count the work:
`grep -c '^SwiftCompile' .build/test.log`. After a build with no source change
it should be 0.
