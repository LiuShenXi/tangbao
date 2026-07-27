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
RELAY_INGRESS=''
RELAY_CA_PEM_PATH=''
readonly RELAY_BUILD_CONFIGURATION="${PROJECT_ROOT}/entry/src/main/ets/generated/RelayBuildConfiguration.ets"
readonly RELAY_INGRESS_PATTERN='^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/([A-Za-z0-9/._~!$&()*+,;=:@-]|%[0-9A-Fa-f]{2})*)?$'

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
      --relay-ingress URL   HTTPS relay ingress injected for this build only.
      --relay-ca-pem PATH   One local debug CA PEM (requires --relay-ingress).
  -h, --help                Show this help without requiring DevEco Studio.

Examples:
  ./scripts/build-macos.sh --deveco-studio '/Applications/DevEco-Studio.app' all
  ./scripts/build-macos.sh --relay-ingress 'https://relay.example.test' assembleApp
  ./scripts/build-macos.sh --relay-ingress 'https://relay.example.test' --relay-ca-pem /path/to/debug-ca.pem assembleApp
  ./scripts/build-macos.sh device-status
  ./scripts/build-macos.sh --target '<target>' --hap '<signed-debug.hap>' install
  ./scripts/build-macos.sh --target '<target>' start

The helper exports DEVECOSTUDIO_HOME, DEVECO_SDK_HOME, NODE_HOME, JAVA_HOME,
and PATH only to itself and child processes. A relay ingress and optional
debug CA are injected into an ignored generated file only while the selected
build runs, then reset to the unconfigured default. The helper never writes
signing configuration or chooses a HAP automatically.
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
    --relay-ingress)
      require_value "$1" "${2:-}"
      RELAY_INGRESS="$2"
      shift 2
      ;;
    --relay-ingress=*)
      RELAY_INGRESS="${1#*=}"
      require_value '--relay-ingress' "$RELAY_INGRESS"
      shift
      ;;
    --relay-ca-pem)
      require_value "$1" "${2:-}"
      RELAY_CA_PEM_PATH="$2"
      shift 2
      ;;
    --relay-ca-pem=*)
      RELAY_CA_PEM_PATH="${1#*=}"
      require_value '--relay-ca-pem' "$RELAY_CA_PEM_PATH"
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

trim_whitespace() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

normalize_relay_ingress() {
  local value="$1"
  local normalized port

  normalized="$(trim_whitespace "$value")"
  [[ -n "$normalized" ]] || return 0
  [[ "$normalized" =~ $RELAY_INGRESS_PATTERN ]] || fail 'Relay ingress must be an HTTPS origin/path without credentials, query, or fragment.'

  if [[ "$normalized" =~ ^https://[A-Za-z0-9.-]+:([0-9]{1,5})(/|$) ]]; then
    port="${BASH_REMATCH[1]}"
    if (( 10#$port < 1 || 10#$port > 65535 )); then
      fail 'Relay ingress port must be between 1 and 65535.'
    fi
  fi

  printf '%s' "${normalized%/}"
}

validated_relay_ca_pem() {
  local value="$1"
  local ingress="$2"
  local pem_directory pem_path pem pem_bytes
  local pem_pattern=$'^-----BEGIN CERTIFICATE-----\r?\n([A-Za-z0-9+/=\r\n]+)-----END CERTIFICATE-----\r?\n?$'

  [[ -n "$value" ]] || return 0
  [[ -n "$ingress" ]] || fail 'Relay CA PEM may be supplied only together with an HTTPS relay ingress.'

  if ! pem_directory="$(CDPATH= cd -- "$(dirname -- "$value")" 2>/dev/null && pwd -P)"; then
    fail 'Relay CA PEM must identify a readable local PEM file.'
  fi
  pem_path="${pem_directory}/$(basename -- "$value")"
  [[ -f "$pem_path" && -r "$pem_path" ]] || fail 'Relay CA PEM must identify a readable local PEM file.'

  pem_bytes="$(LC_ALL=C wc -c < "$pem_path")"
  pem_bytes="${pem_bytes//[[:space:]]/}"
  (( pem_bytes <= 8000 )) || fail 'Relay CA PEM exceeds the NetworkKit caData limit.'

  pem="$(<"$pem_path")"
  [[ "$pem" =~ $pem_pattern ]] || fail 'Relay CA PEM must contain exactly one PEM certificate.'
  printf '%s' "$pem"
}

write_relay_build_configuration() {
  local ingress="$1"
  local ca_pem="$2"
  local directory temporary_file ingress_constructor ca_constructor escaped_ca

  directory="$(dirname -- "$RELAY_BUILD_CONFIGURATION")"
  mkdir -p "$directory"
  temporary_file="$(mktemp "${directory}/.RelayBuildConfiguration.XXXXXX")"
  ingress_constructor='undefined'
  ca_constructor='undefined'

  if [[ -n "$ingress" ]]; then
    ingress_constructor="'${ingress}'"
  fi
  if [[ -n "$ca_pem" ]]; then
    escaped_ca="${ca_pem//$'\r\n'/\\n}"
    escaped_ca="${escaped_ca//$'\n'/\\n}"
    ca_constructor="'${escaped_ca}'"
  fi

  if ! cat > "$temporary_file" <<EOF
// Generated by scripts/build-macos.sh. This file is ignored and resets to the
// unconfigured default after every build, so injected relay ingress and debug
// CA data are not retained in source control or normal builds.
import { RelayClientConfiguration, RelayClientConfigurationPort } from '../infrastructure/network/RelayClientConfiguration';

export function relayBuildConfiguration(): RelayClientConfigurationPort {
  return new RelayClientConfiguration(${ingress_constructor}, ${ca_constructor});
}
EOF
  then
    rm -f "$temporary_file"
    fail 'Unable to write the generated relay build configuration.'
  fi

  mv -f "$temporary_file" "$RELAY_BUILD_CONFIGURATION"
}

reset_relay_build_configuration() {
  write_relay_build_configuration '' ''
}

cleanup_relay_build_configuration() {
  local status=$?
  trap - EXIT
  if ! reset_relay_build_configuration; then
    printf 'ERROR: Unable to reset the generated relay build configuration.\n' >&2
    [[ "$status" -ne 0 ]] || status=1
  fi
  exit "$status"
}

cd "$PROJECT_ROOT"

NORMALIZED_RELAY_INGRESS="$(normalize_relay_ingress "$RELAY_INGRESS")"
RELAY_CA_PEM="$(validated_relay_ca_pem "$RELAY_CA_PEM_PATH" "$NORMALIZED_RELAY_INGRESS")"
trap cleanup_relay_build_configuration EXIT
write_relay_build_configuration "$NORMALIZED_RELAY_INGRESS" "$RELAY_CA_PEM"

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
