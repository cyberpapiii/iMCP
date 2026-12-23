#!/usr/bin/env bash
set -euo pipefail

# Runs both test suites the way they have to be run on this machine: with the
# installed app stopped.
#
# The always-on watchdog relaunches the installed app, and a running installed
# app makes the app suite fail to launch its test bundle with "LaunchServices
# launcher has returned an error" -- a failure that says nothing about the
# code. This pauses everything that would relaunch the app, stops the app, and
# puts both back afterwards, whether the tests passed, failed, or were
# interrupted. On a machine without an install (CI) there is nothing to stop.
#
# xcodebuild prints about 4,500 lines for a passing run. They go to a log file;
# the terminal gets build errors, failed tests, and one count per suite.

# shellcheck source=lib/imcp.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/imcp.sh"

usage() {
  cat <<'EOF'
Usage: Scripts/test.sh [options] [-- xcodebuild arguments...]

Options:
      --isolated         Use a separate inert, ad-hoc test host without touching installed processes
      --app-only         Run only the app suite
      --cli-only         Run only the CLI suite
      --only SPEC        Run one class or test (repeatable). iMCPTests/... is the
                         app suite, imcp-serverTests/... the CLI suite; only
                         the suites named run
      --no-build         Skip build-for-testing and run the existing products
  -v, --verbose          Also print everything xcodebuild prints
  -h, --help             Show help

The full output is always in .build/test.log (.build/test-isolated.log with
--isolated). A second run waits for the first to finish.

xcodebuild arguments (for example build-setting overrides) go to every
xcodebuild call, builds included.
EOF
}

ISOLATED=0
RUN_APP="1"
RUN_CLI="1"
BUILD="1"
VERBOSE="0"
app_specs=()
cli_specs=()
passthrough=()

while (($#)); do
  case "$1" in
    --isolated) ISOLATED=1; shift ;;
    --app-only) RUN_CLI="0"; shift ;;
    --cli-only) RUN_APP="0"; shift ;;
    --only)
      case "${2:?--only needs a test specifier}" in
        iMCPTests|iMCPTests/*) app_specs+=("-only-testing:$2") ;;
        imcp-serverTests|imcp-serverTests/*) cli_specs+=("-only-testing:$2") ;;
        *)
          echo "error: --only takes iMCPTests/<Class>[/<test>] or imcp-serverTests/<Class>[/<test>]: $2" >&2
          exit 2
          ;;
      esac
      shift 2
      ;;
    --no-build) BUILD="0"; shift ;;
    -v|--verbose) VERBOSE="1"; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; passthrough+=("$@"); break ;;
    *) passthrough+=("$1"); shift ;;
  esac
done

if ((${#app_specs[@]} + ${#cli_specs[@]} > 0)); then
  ((${#app_specs[@]} > 0)) || RUN_APP="0"
  ((${#cli_specs[@]} > 0)) || RUN_CLI="0"
fi

if [[ "${RUN_APP}" == "0" && "${RUN_CLI}" == "0" ]]; then
  echo "error: no suite selected; --app-only, --cli-only and --only exclude each other's suites" >&2
  exit 2
fi

cd "${IMCP_ROOT_DIR}"

LOG="${IMCP_ROOT_DIR}/.build/test.log"
LOCK="${TMPDIR:-/tmp}/imcp-test.lock"
if [[ "${ISOLATED}" == 1 ]]; then
  LOG="${IMCP_ROOT_DIR}/.build/test-isolated.log"
  LOCK="${IMCP_ROOT_DIR}/.build/test-isolated.lock"
fi
mkdir -p "${IMCP_ROOT_DIR}/.build"

# Two runs at once would stop each other's app and share one build tree. The
# kernel drops this lock when the script dies, so a killed run cannot leave it
# held. xcodebuild does not inherit it (9>&-), because its build service
# outlives the run.
exec 9>>"${LOCK}"
if ! /usr/bin/lockf -s -t 0 9; then
  echo "Waiting for another Scripts/test.sh run to finish" >&2
  if ! /usr/bin/lockf -s -t 1800 9; then
    echo "error: another Scripts/test.sh run still holds ${LOCK} after 30 minutes" >&2
    exit 1
  fi
fi
: >"${LOG}"

# Runs xcodebuild into the log, and to the terminal too with --verbose.
logged_xcodebuild() {
  if [[ "${VERBOSE}" == "1" ]]; then
    xcodebuild "$@" 2>&1 9>&- | tee -a "${LOG}"
  else
    xcodebuild "$@" >>"${LOG}" 2>&1 9>&-
  fi
}

build_tests() {
  local started="${SECONDS}"
  if ! logged_xcodebuild build-for-testing -scheme iMCP "${common[@]}"; then
    echo "FAILED to build" >&2
    # The errors, or the end of the log when xcodebuild failed without one.
    grep -E '^[^[:space:]].*error:' "${LOG}" | sort -u | head -n 40 >&2 || tail -n 40 "${LOG}" >&2
    echo "Full log: ${LOG}" >&2
    exit 1
  fi
  echo "Built in $((SECONDS - started))s"
}

# Runs the selected tests and prints what failed and how many ran in each
# suite. A selected suite that ran no test fails: xcodebuild calls it a success.
run_tests() {
  local started="${SECONDS}" first_line status=0 output suite counts
  first_line=$(($(wc -l <"${LOG}") + 1))
  logged_xcodebuild test-without-building -scheme iMCP "${common[@]}" "${test_timeouts[@]}" "${selection[@]}" \
    || status=$?
  output="$(tail -n "+${first_line}" "${LOG}")"
  grep -E '^BENCH ' <<<"${output}" || true
  if [[ "${status}" != 0 ]]; then
    # A line that starts with a date is the app's own log, not a test result.
    grep -E "error: |^Test Case .* failed|Restarting after|exceeded execution time" <<<"${output}" \
      | grep -vE '^[0-9]{4}-[0-9]{2}-[0-9]{2} ' | awk '!seen[$0]++' | head -n 60 >&2 || tail -n 40 <<<"${output}" >&2
  fi
  for suite in "${suites[@]}"; do
    # The count is the line after the bundle's own result.
    counts="$(grep -A1 -E "^Test Suite '${suite}\.xctest' (passed|failed)" <<<"${output}" \
      | sed -nE 's/^[[:space:]]*(Executed [0-9]+ tests?, with .*)/\1/p' | tail -n 1 || true)"
    echo "${suite}: ${counts:-no test ran}"
    if [[ -z "${counts}" || "${counts}" == "Executed 0 tests"* ]]; then
      echo "error: no test ran in ${suite}" >&2
      status=1
    fi
  done
  if [[ "${status}" != 0 ]]; then
    echo "FAILED in $((SECONDS - started))s. Full log: ${LOG}" >&2
    exit 1
  fi
  echo "PASSED in $((SECONDS - started))s"
}

app_was_running="0"

restore_app() {
  imcp_resume_relaunchers
  if [[ "${app_was_running}" == "1" ]]; then
    imcp_open_app >/dev/null 2>&1 || true
  fi
}

if [[ "$ISOLATED" == 1 ]]; then
  if ((${#passthrough[@]} > 0)) || [[ "$BUILD" == 0 ]]; then
    echo "Isolated runs require their own build and fixed build settings" >&2
    exit 2
  fi
  grep -Fq "co.dododo.iMCP\$(IMCP_TEST_SUFFIX)" iMCP.xcodeproj/project.pbxproj || exit 2
  IMCP_XCODEBUILD_DEBUG=(-configuration Debug -destination platform=macOS
    -derivedDataPath "$IMCP_ROOT_DIR/.build/Fixtures" IMCP_TEST_SUFFIX=.fixture
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= CODE_SIGN_ENTITLEMENTS=)
elif [[ "${RUN_APP}" == "1" ]]; then
  # Armed before anything is paused. An interrupt between the first SIGSTOP and
  # a later trap would leave the app dead under a frozen watchdog.
  trap restore_app EXIT
  imcp_pause_relaunchers
  if [[ -n "$(imcp_app_pids)" ]]; then
    app_was_running="1"
  fi
  if ! imcp_stop_app; then
    echo "error: the installed app must quit before the app tests" >&2
    exit 1
  fi
fi

# Both suites are in the iMCP scheme, the one install-local.sh builds. A second
# scheme in the same build tree makes Xcode recompile every package each time
# the two alternate.
common=(
  "${IMCP_XCODEBUILD_DEBUG[@]}"
  ${passthrough[@]+"${passthrough[@]}"}
)

# A test that hangs fails after a minute (XCTest counts whole minutes), and
# the run goes on with the next test, instead of the hang using up the CI
# job's timeout. A test cannot ask for more time than the same minute.
test_timeouts=(
  -test-timeouts-enabled YES
  -default-test-execution-time-allowance 60
  -maximum-test-execution-time-allowance 60
)

if [[ "${BUILD}" == "1" ]]; then
  build_tests
fi

if [[ "$ISOLATED" == 1 && "$RUN_APP" == 1 ]]; then
  host="$IMCP_ROOT_DIR/.build/Fixtures/Build/Products/Debug/iMCP.app"
  [[ "$(imcp_bundle_id "$host")" == co.dododo.iMCP.fixture ]] || exit 2
fi

suites=()
selection=()
if [[ "${RUN_CLI}" == "1" ]]; then
  suites+=(imcp-serverTests)
  if ((${#cli_specs[@]} > 0)); then
    selection+=("${cli_specs[@]}")
  else
    selection+=(-only-testing:imcp-serverTests)
  fi
fi
if [[ "${RUN_APP}" == "1" ]]; then
  suites+=(iMCPTests)
  if ((${#app_specs[@]} > 0)); then
    selection+=("${app_specs[@]}")
  else
    selection+=(-only-testing:iMCPTests)
  fi
fi
run_tests
