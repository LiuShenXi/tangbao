#!/usr/bin/env bash
#
# Runs Tangbao build and HDC commands with the DevEco Studio tools selected for
# this invocation only. It does not sign packages or modify shell profiles.

set -euo pipefail

readonly SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly PROJECT_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd -P)"
readonly BUNDLE_NAME='com.monas.tangbao'
readonly ABILITY_NAME='EntryAbility'

ACTION=''
STUDIO_OVERRIDE=''
TARGET=''
HAP_PATH=''

usage() {
  cat <<'EOF'
Usage:
  scripts/build-macos.sh [options] <action>

Actions:
  tasks          List available Hvigor tasks.
  clean          Clean the project with Hvigor.
  assembleApp    Assemble the application.
  domainTests    Run domain contract cases and assemble entry@ohosTest.
  all            Install OHPM dependencies, clean, and assemble the application.
  device-status  Show the DevEco HDC version and connected targets.
  install        Install one explicitly selected, locally signed HAP on a target.
  start          Start Tangbao's EntryAbility on an explicitly selected target.

Options:
  -s, --deveco-studio PATH  DevEco Studio.app or its Contents directory.
                            Defaults to DEVECOSTUDIO_HOME, then discovery in
                            /Applications and ~/Applications.
  -t, --target TARGET       Required HDC target ID for install or start.
  -p, --hap PATH            Exact .hap file to install (required by install).
  -h, --help                Show this help without requiring DevEco Studio.

Examples:
  ./scripts/build-macos.sh --deveco-studio '/Applications/DevEco-Studio.app' all
  ./scripts/build-macos.sh device-status
  ./scripts/build-macos.sh --target '<target>' --hap '<signed-debug.hap>' install
  ./scripts/build-macos.sh --target '<target>' start

The helper exports DEVECOSTUDIO_HOME, DEVECO_SDK_HOME, NODE_HOME, JAVA_HOME,
and PATH only to itself and child processes. It never writes signing
configuration or secrets, and it never chooses a HAP automatically.
EOF
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

require_value() {
  local option="$1"
  local value="${2:-}"
  [[ -n "$value" ]] || fail "${option} requires a value."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -s|--deveco-studio)
      require_value "$1" "${2:-}"
      STUDIO_OVERRIDE="$2"
      shift 2
      ;;
    --deveco-studio=*)
      STUDIO_OVERRIDE="${1#*=}"
      require_value '--deveco-studio' "$STUDIO_OVERRIDE"
      shift
      ;;
    -t|--target)
      require_value "$1" "${2:-}"
      TARGET="$2"
      shift 2
      ;;
    --target=*)
      TARGET="${1#*=}"
      require_value '--target' "$TARGET"
      shift
      ;;
    -p|--hap)
      require_value "$1" "${2:-}"
      HAP_PATH="$2"
      shift 2
      ;;
    --hap=*)
      HAP_PATH="${1#*=}"
      require_value '--hap' "$HAP_PATH"
      shift
      ;;
    --)
      shift
      [[ $# -eq 1 && -z "$ACTION" ]] || fail 'Pass exactly one action.'
      ACTION="$1"
      shift
      ;;
    -*)
      fail "Unknown option: $1. Run '$0 --help'."
      ;;
    *)
      [[ -z "$ACTION" ]] || fail "Unexpected argument: $1. Pass exactly one action."
      ACTION="$1"
      shift
      ;;
  esac
done

ACTION="${ACTION:-all}"

case "$ACTION" in
  tasks|clean|assembleApp|domainTests|all|device-status|install|start) ;;
  *) fail "Unknown action: ${ACTION}. Run '$0 --help'." ;;
esac

if [[ -n "$TARGET" && "$ACTION" != 'install' && "$ACTION" != 'start' ]]; then
  fail '--target is only valid with install or start.'
fi

if [[ -n "$HAP_PATH" && "$ACTION" != 'install' ]]; then
  fail '--hap is only valid with install.'
fi

if [[ "$ACTION" == 'install' && -z "$HAP_PATH" ]]; then
  fail 'install requires --hap <path-to-locally-signed-HAP>.'
fi

if [[ ( "$ACTION" == 'install' || "$ACTION" == 'start' ) && -z "$TARGET" ]]; then
  fail "${ACTION} requires --target <HDC-target>."
fi

discover_studio() {
  local base candidate name
  local -a candidates=()

  for base in '/Applications' "${HOME}/Applications"; do
    [[ -d "$base" ]] || continue
    for candidate in "$base"/*.app "$base"/*.APP; do
      [[ -d "$candidate" ]] || continue
      name="${candidate##*/}"
      case "$name" in
        *[dD][eE][vV][eE][cC][oO]*) candidates+=("$candidate") ;;
      esac
    done
  done

  if [[ ${#candidates[@]} -eq 1 ]]; then
    STUDIO_OVERRIDE="${candidates[0]}"
    return
  fi

  if [[ ${#candidates[@]} -eq 0 ]]; then
    fail 'DevEco Studio was not found. Install it, set DEVECOSTUDIO_HOME, or pass --deveco-studio <path-to-DevEco Studio.app>.'
  fi

  printf 'ERROR: Multiple DevEco Studio bundles were found. Select one explicitly with --deveco-studio:\n' >&2
  for candidate in "${candidates[@]}"; do
    printf '  %s\n' "$candidate" >&2
  done
  exit 1
}

if [[ -z "$STUDIO_OVERRIDE" && -n "${DEVECOSTUDIO_HOME:-}" ]]; then
  STUDIO_OVERRIDE="$DEVECOSTUDIO_HOME"
fi

if [[ -z "$STUDIO_OVERRIDE" ]]; then
  discover_studio
fi

if ! STUDIO_INPUT="$(CDPATH= cd -- "$STUDIO_OVERRIDE" 2>/dev/null && pwd -P)"; then
  fail "DevEco Studio path does not exist or cannot be opened: ${STUDIO_OVERRIDE}"
fi

if [[ -d "${STUDIO_INPUT}/Contents" ]]; then
  STUDIO_CONTENTS="${STUDIO_INPUT}/Contents"
elif [[ -d "${STUDIO_INPUT}/tools" && -d "${STUDIO_INPUT}/sdk" ]]; then
  STUDIO_CONTENTS="$STUDIO_INPUT"
else
  fail "${STUDIO_INPUT} is not a DevEco Studio.app bundle or Contents directory with tools and sdk."
fi

find_executable() {
  local label="$1"
  shift
  local candidate

  for candidate in "$@"; do
    if [[ -f "$candidate" && -x "$candidate" ]]; then
      FOUND_PATH="$candidate"
      return 0
    fi
  done

  printf 'ERROR: DevEco Studio is missing executable %s. Checked:\n' "$label" >&2
  for candidate in "$@"; do
    printf '  %s\n' "$candidate" >&2
  done
  printf 'Use DevEco Studio 6.1.1 Release and install its HarmonyOS SDK/API 24 components before retrying.\n' >&2
  exit 1
}

JAVA_HOME=''
for candidate in "${STUDIO_CONTENTS}/jbr/Contents/Home" "${STUDIO_CONTENTS}/jbr"; do
  if [[ -x "${candidate}/bin/java" ]]; then
    JAVA_HOME="$candidate"
    break
  fi
done
[[ -n "$JAVA_HOME" ]] || fail "DevEco Studio is missing a usable JBR under ${STUDIO_CONTENTS}/jbr."

NODE_HOME="${STUDIO_CONTENTS}/tools/node"
find_executable 'Node' "${NODE_HOME}/bin/node"
NODE_BIN="$FOUND_PATH"
find_executable 'OHPM' "${STUDIO_CONTENTS}/tools/ohpm/bin/ohpm"
OHPM="$FOUND_PATH"
find_executable 'Hvigor' "${STUDIO_CONTENTS}/tools/hvigor/bin/hvigorw"
HVIGOR="$FOUND_PATH"
find_executable 'HDC' "${STUDIO_CONTENTS}/sdk/default/openharmony/toolchains/hdc"
HDC="$FOUND_PATH"

DEVECO_SDK_HOME="${STUDIO_CONTENTS}/sdk"
[[ -f "${DEVECO_SDK_HOME}/default/sdk-pkg.json" ]] || fail "DevEco SDK metadata is missing: ${DEVECO_SDK_HOME}/default/sdk-pkg.json"

# These exports are intentionally process-local: this script never edits shell
# profiles, project settings, signing files, or any persistent environment.
DEVECOSTUDIO_HOME="$STUDIO_CONTENTS"
export DEVECOSTUDIO_HOME
export DEVECO_SDK_HOME
export NODE_HOME
export JAVA_HOME
export PATH="${JAVA_HOME}/bin:${NODE_HOME}/bin:$(dirname "$OHPM"):$(dirname "$HVIGOR"):$(dirname "$HDC"):${PATH}"

run() {
  printf '+ '
  printf '%q ' "$@"
  printf '\n'
  "$@"
}

run_hdc() {
  local hdc_output=''

  printf '+ '
  printf '%q ' "$HDC" -t "$TARGET" "$@"
  printf '\n'

  # HDC can report a device-side failure as "[Fail]" while returning status 0.
  # Treat that response as a failure so install/start never claim success merely
  # because the command process itself exited normally.
  if ! hdc_output="$("$HDC" -t "$TARGET" "$@" 2>&1)"; then
    [[ -z "$hdc_output" ]] || printf '%s\n' "$hdc_output"
    fail 'HDC command exited unsuccessfully.'
  fi

  [[ -z "$hdc_output" ]] || printf '%s\n' "$hdc_output"
  [[ "$hdc_output" != *'[Fail]'* ]] || fail 'HDC reported a device-side failure.'
}

cd "$PROJECT_ROOT"

case "$ACTION" in
  tasks)
    run "$HVIGOR" tasks --no-daemon
    ;;
  clean)
    run "$HVIGOR" clean --no-daemon
    ;;
  assembleApp)
    run "$HVIGOR" assembleApp --no-daemon
    ;;
  domainTests)
    run "$NODE_BIN" "${PROJECT_ROOT}/scripts/run-domain-contract-tests.mjs"
    run "$HVIGOR" --mode module -p module=entry@ohosTest assembleHap --no-daemon
    ;;
  all)
    run "$OHPM" install
    run "$HVIGOR" clean --no-daemon
    run "$HVIGOR" assembleApp --no-daemon
    ;;
  device-status)
    run "$HDC" version
    run "$HDC" list targets
    ;;
  install)
    HAP_INPUT="$HAP_PATH"
    if ! HAP_DIRECTORY="$(CDPATH= cd -- "$(dirname -- "$HAP_INPUT")" 2>/dev/null && pwd -P)"; then
      fail "HAP directory does not exist or cannot be opened: $(dirname -- "$HAP_INPUT")"
    fi
    HAP_PATH="${HAP_DIRECTORY}/$(basename -- "$HAP_INPUT")"
    [[ -f "$HAP_PATH" ]] || fail "HAP file does not exist: ${HAP_PATH}"
    [[ "$HAP_PATH" == *.hap ]] || fail "HAP file must end in .hap: ${HAP_PATH}"
    run_hdc install -r "$HAP_PATH"
    ;;
  start)
    run_hdc shell aa start -a "$ABILITY_NAME" -b "$BUNDLE_NAME"
    ;;
esac
