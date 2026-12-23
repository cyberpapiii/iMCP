# AGENTS.md

iMCP is a macOS menu-bar app plus a bundled `imcp-server` CLI. The app in
`App/` owns the UI, service toggles, and macOS permission access. The CLI in
`CLI/` is an MCP stdio server that proxies requests to the running app. It
prefers a direct `127.0.0.1` loopback connection on the port the app
publishes to a listener-endpoint file, and falls back to Bonjour discovery
(`_mcp._tcp`, `local.`). That order matters. macOS gates Bonjour resolution
behind the Local Network privacy permission, and a background daemon like the
CLI never gets prompted for it. The CLI is inert unless the app is running and
at least one service is enabled.

## Commands

```console
# Build the app and bundled CLI into the tree Scripts/test.sh shares; the
# installed app is left alone
Scripts/install-local.sh build

# With active agents, use only the inert ad-hoc fixture host. No install,
# service pause, key file, live endpoint or app launch is needed.
Scripts/test.sh --isolated
TEST_RUNNER_IMCP_BENCHMARK=1 Scripts/test.sh --isolated --only iMCPTests/AgentWorkloadTests

# Run both test suites (CI runs the same script). It pauses the installed
# app's watchdog and imcp-server processes, stops the app, and restores them
# afterwards; the app suite cannot launch otherwise. A test that runs past
# one minute fails as hung, and the run goes on with the next test.
Scripts/test.sh

# Narrow the run: --app-only, --cli-only, --no-build, or one class or test
Scripts/test.sh --only iMCPTests/VisitInferenceTests
Scripts/test.sh --only imcp-serverTests/StdinRecoveryTests

# Report why a permission or sign-in prompt came back
Scripts/doctor.sh

# Format Swift sources before committing, then run the CI format gate
Scripts/lint.sh --fix

# CI format gate alone; --scripts runs the CI shellcheck/Python/Node checks
Scripts/lint.sh

# Measure installed app latency, startup, memory, loaded CPU, and loopback throughput
Scripts/measure-full-stack-performance.sh
```

`Scripts/test.sh` prints build errors, failed tests, and one count per suite,
so it needs no `grep`; everything xcodebuild said is in `.build/test.log`
(`.build/test-isolated.log` with `--isolated`). It exits nonzero when a test
fails or `--only` matches nothing. Runs take turns through a lock the kernel
releases, so do not add a lock of your own.

In a checkout under `~/Documents`, a test that reads a repo file can hang in
`open()` until someone answers macOS's Documents prompt for the fixture host.
If tests time out that way, run them from a worktree outside `~/Documents`.

Do not run the `iMCP` scheme's test action through `xcodebuild` yourself. The
always-on watchdog relaunches `/Applications/iMCP.app`, and a running installed
app stops the test bundle from launching. Never `launchctl bootout` the
watchdog to work around it; `Scripts/test.sh` pauses and resumes it.

The isolated benchmark covers synthetic authenticated sockets, the SDK,
catalog and tool dispatch. Never infer hardware, stdio or production throughput
from these numbers. Tool listings are cached by protocol and task availability
and invalidated on service changes. Filter the shared listing per signing key
after every lookup. Never cache filtered results across clients. Task support is connection-local.
Keep routine tools inline and test cancellation before opting in a new service.

The full-stack benchmark measures `/Applications/iMCP.app`, not an Xcode build
product. Its `imcp-server` sessions need an approved client key; set
`IMCP_KEY_FILE` to one, or the run stops at the first `initialize`. It
terminates and relaunches the installed app several times, so every MCP client
connected during a run loses its session; do not run it while a client is in
use. Its own MCP requests return no user data. It restores the initial running
state and emits one JSON object. Compare code candidates against a freshly
reinstalled control because enabled services and restored iCloud state can
materially change payload size and resident memory between runs.

CI enforces `Scripts/lint.sh` (`swift format lint --strict --recursive .`).
Run `Scripts/lint.sh --fix` before finishing code changes. The `.swift-format`
configuration uses 4-space indentation, 120-column lines, and disables
`AlwaysUseLowerCamelCase`.

CI (`.github/workflows/ci.yml`) builds and tests Debug through
`Scripts/test.sh` with the pinned Xcode (`XCODE_VERSION`, the one place the
version is written) on macOS 26, compiles Release once, and runs
`Scripts/lint.sh --scripts` (`shellcheck`, `python3 -m py_compile`,
`node --check`, and ship.sh's merge gate against canned results). Those run
on every pull request and again on the push that merges it; only the run on
`main` saves build caches, because a cache saved from a pull request can be
restored by that pull request alone. Twice a week, and when the workflow is
run by hand, it runs the build and tests on GitHub's Xcode 27 preview image
instead; that job is not part of a pull request's checks, and a failure
fails the scheduled run. Its name ends in ` (experimental)`, which is how
`Scripts/ship.sh` would know it may merge without it if it ever ran there.
Every macOS job prepares Xcode through `.github/actions/prepare-xcode`,
which takes the Xcode version as an input and also writes the CI
entitlements from the configuration's own file and the `SIGNING_OVERRIDES`
that sign with them.

The Xcode project treats warnings as errors. SourceKit lies, though. It
reports spurious warnings such as "Cannot find type '____' in scope" or
"No such module '___'". Follow
`.cursor/rules/ignore-sourcekit-warnings.mdc`, and do not install new Swift
packages to chase those editor-only warnings.

## Code map

Before changing a folder, read its entry in [docs/code-map.md](docs/code-map.md)
(`grep -n '^- ' docs/code-map.md` lists them): it says who owns what and which
rules the code keeps. Update the entry in the same change.

| Path | What it is |
| --- | --- |
| `App/App.swift`, `App/AppEnvironment.swift`, `App/ServiceRegistry.swift` | Composition root and the table of services |
| `App/Server/` | Listener, connections, admission, service switches |
| `App/Tools/` | The service contract, tool arguments, tool errors, the catalog |
| `App/Services/` | One file per MCP service |
| `App/Location/` | Location service and window, iCloud sign-in, Find My People |
| `App/Pairing/` | Pairing, paired-client storage, the approval prompt |
| `App/Status/`, `App/Settings/`, `App/Menu/`, `App/UI/` | Status, screens, shared UI |
| `App/Support/` | Keychain queue, SQLite, preferences, clock; depends on nothing in `App/` |
| `Shared/` | Wire contract and primitives compiled into the app, the CLI, and the CLI tests |
| `CLI/`, `AlwaysOnHelper/`, `Packages/SRP/` | `imcp-server`, the watchdog, the sign-in math |
| `iMCPTests/`, `iMCPTests/Support/`, `CLITests/` | Tests; reuse the doubles in `Support/` |
| `Scripts/`, `Scripts/lib/` | Build, test, install, ship; process handling lives in `lib/imcp.sh` |

`App/`, `CLI/`, `Shared/`, `iMCPTests/`, and `CLITests/` are synchronized
folders: a new file there joins its targets with no `project.pbxproj` edit.

## Standing rules

- Make `Scripts/install-local.sh run` the final local-development command
  after tests. It removes its own build product and every other iMCP app
  bundle (Xcode or plain `xcodebuild` products) from Launch Services, and then
  registers only `/Applications/iMCP.app`. It keeps its own product in
  `.build/DerivedData`, so `Scripts/test.sh --no-build` still works after an
  install.
- Find My People is an expert preview. Its routine provider may only read the
  Apple database and WAL; it must never write decrypted SQLite pages or key
  material to disk. Bootstrap is human-gated: agents and app code must not
  enter Recovery, change SIP/AMFI/boot policy, reboot, attach LLDB, or enter a
  password. Safe automation is limited to status, dry-run, fixture, format,
  build, signing, and metadata-only privacy checks. Follow
  `docs/find-my-people-setup.md` and preserve its explicit user-run gates.
- `Scripts/find-my-people-bootstrap.sh` orchestrates only explicit user-run
  bootstrap checkpoints; `verify-find-my-people-security.sh` fails closed on
  incomplete posture evidence; `observe-find-my-people.sh` must remain blind
  to names, coordinates, identifiers, keys, SQL, and absolute user paths.
  `find_my_people_artifacts.py` owns the scripts' side of the artifact
  contract (folder, formats, magic, file names, JSON keys, size limit) and the private-file reader
  and publisher; the LLDB capture and the root verifier both use it.
  `FindMyPeopleArtifactScriptContractTests` fails when it, or the observer's
  database paths, drift from the Swift side.

## Records

Each planning tool writes to its own default home. Keep those homes, so the
tools find their own history, and never delete a record as cleanup; git shows
what shipped.

| Path | Written by | What it is | Lifecycle |
| --- | --- | --- | --- |
| `docs/solutions/` | compound-engineering `ce-compound` | One verified lesson per file, with frontmatter (`module`, `tags`, `problem_type`). The knowledge store planning and review read first. | Update in place. Prune only through `ce-compound-refresh`. |
| `docs/plans/` | compound-engineering `ce-plan`, `ce-brainstorm` | Dated decision record for a feature or fix. | Never edited after execution starts; no status field. Keep. |
| `docs/ideation/` | compound-engineering `ce-ideate` | Ranked idea lists. | Keep. |
| `plans/` | `/improve` | Numbered audit plans, with `plans/README.md` as the status index and rejected-findings list. | Update the index row (`DONE`, `REJECTED`); keep the plan files. `/improve reconcile` maintains it. |
| `.audit/`, `.context/` | pstack `show-me-your-work`, compound-engineering run state | Decision trails and tool state for one run. | Gitignored and local. Commit a trail only when a reviewer needs it. |

`Scripts/ship.sh` refuses a change that deletes files under `plans/`,
`docs/plans/`, or `docs/ideation/` unless it is given `--allow-record-deletes`.

## Finishing a change

Every chunk of work ends the same way, without being asked:

1. Update what the change made stale: `README.md`, this file,
   `docs/code-map.md`, and any
   `docs/solutions/` entry. Delete code, scripts, docs, and tests the change
   left dead rather than marking them deprecated. Records (above) are the
   exception: never delete them as cleanup.
2. Record a non-obvious lesson (a root cause, a trap, a tool quirk) as a
   `docs/solutions/` entry.
3. `git add` new files, then run
   `Scripts/ship.sh -m "<commit message>" -b "<PR body>"`. It formats, lints,
   commits, pushes, opens a PR, builds locally while CI runs both test
   suites, waits for every CI check, merges only when each one passed (an
   experimental check that did not pass is printed as a warning and does not
   block), updates exact `main`, installs and
   relaunches the verified app, and removes the merged branch, the worktree,
   and every other local branch whose PR already merged. If CI fails, fix it
   and re-run the same command; it reuses the open PR. Pass `--local-tests`
   to run `Scripts/test.sh` first when CI alone is not enough. Do not repeat
   these steps by hand.
4. Use `--release <version>` only for a notarized public release; it requires
   the existing `KEYCHAIN_PROFILE` credential.
