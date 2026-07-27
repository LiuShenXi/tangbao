#!/usr/bin/env bash
set -euo pipefail

readonly relay_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly env_file="${relay_dir}/.env"
readonly tls_dir="${relay_dir}/local-tls"
readonly root_key="${tls_dir}/relay-dev-root-ca.key"
readonly root_cert="${tls_dir}/relay-dev-root-ca.crt"
readonly leaf_key="${tls_dir}/relay-dev-server.key"
readonly leaf_csr="${tls_dir}/relay-dev-server.csr"
readonly leaf_cert="${tls_dir}/relay-dev-server.crt"
readonly leaf_config="${tls_dir}/relay-dev-server.cnf"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  printf '%s\n' 'Usage: scripts/start-local-https.sh [--prepare] [docker compose up options...]'
  printf '%s\n' 'Creates ignored local relay credentials and TLS material, then runs Compose.'
  exit 0
fi

prepare_only=false
if [[ "${1:-}" == "--prepare" ]]; then
  prepare_only=true
  shift
fi

if [[ $# -gt 0 && "$prepare_only" == true ]]; then
  printf '%s\n' 'Usage: scripts/start-local-https.sh [--prepare] [docker compose up options...]' >&2
  exit 64
fi

command -v openssl >/dev/null 2>&1 || {
  printf '%s\n' 'openssl is required to create the local relay development certificate.' >&2
  exit 1
}

generate_secret() {
  openssl rand -base64 32
}

create_environment_if_missing() {
  if [[ -e "$env_file" ]]; then
    return
  fi

  umask 077
  local master_key session_secret temporary_file
  master_key="$(generate_secret)"
  session_secret="$(generate_secret)"
  temporary_file="${env_file}.tmp.$$"
  trap 'rm -f "$temporary_file"' RETURN
  {
    printf '%s\n' '# Generated for local relay development. Do not commit this file.'
    printf '%s\n' 'DATABASE_URL=postgres://relay@db:5432/relay'
    printf '%s\n' "RELAY_MASTER_KEYS=1:${master_key}"
    printf '%s\n' "RELAY_SESSION_SECRET=${session_secret}"
    printf '%s\n' 'RELAY_ALLOWED_PROVIDER_HOSTS=api.openai.com'
    printf '%s\n' 'RELAY_UPLOAD_DIR=/var/lib/relay/uploads'
    printf '%s\n' 'RELAY_BIND_ADDRESS=0.0.0.0'
    printf '%s\n' 'RELAY_PORT=8080'
    printf '%s\n' 'RELAY_HTTPS_HOST_PORT=8443'
  } > "$temporary_file"
  mv "$temporary_file" "$env_file"
  trap - RETURN
  printf '%s\n' "Generated ${env_file}. Configure RELAY_ALLOWED_PROVIDER_HOSTS before using another provider."
}

ensure_pair_state() {
  local description="$1" first="$2" second="$3"
  if [[ -e "$first" && ! -e "$second" ]] || [[ ! -e "$first" && -e "$second" ]]; then
    printf '%s\n' "Incomplete ${description} in ${tls_dir}; restore both files or remove the incomplete pair and rerun." >&2
    exit 1
  fi
}

create_certificates_if_missing() {
  mkdir -p "$tls_dir"
  ensure_pair_state 'local root CA' "$root_key" "$root_cert"
  ensure_pair_state 'local server certificate' "$leaf_key" "$leaf_cert"

  if [[ ! -e "$root_key" ]]; then
    umask 077
    openssl genrsa -out "$root_key" 4096 >/dev/null 2>&1
    openssl req -x509 -new -sha256 -days 3650 -key "$root_key" -out "$root_cert" \
      -subj '/CN=Tangbao Relay Local Development Root CA' \
      -addext 'basicConstraints=critical,CA:TRUE' \
      -addext 'keyUsage=critical,keyCertSign,cRLSign' \
      -addext 'subjectKeyIdentifier=hash' >/dev/null 2>&1
    printf '%s\n' "Generated local root CA ${root_cert}."
  fi

  if [[ ! -e "$leaf_key" ]]; then
    umask 077
    {
      printf '%s\n' '[v3_server]'
      printf '%s\n' 'basicConstraints=critical,CA:FALSE'
      printf '%s\n' 'keyUsage=critical,digitalSignature,keyEncipherment'
      printf '%s\n' 'extendedKeyUsage=serverAuth'
      printf '%s\n' 'subjectAltName=IP:10.0.2.2,IP:127.0.0.1'
      printf '%s\n' 'authorityKeyIdentifier=keyid,issuer'
      printf '%s\n' 'subjectKeyIdentifier=hash'
    } > "$leaf_config"
    openssl genrsa -out "$leaf_key" 2048 >/dev/null 2>&1
    openssl req -new -key "$leaf_key" -out "$leaf_csr" -subj '/CN=10.0.2.2' >/dev/null 2>&1
    openssl x509 -req -sha256 -days 825 -in "$leaf_csr" -CA "$root_cert" -CAkey "$root_key" -CAcreateserial \
      -out "$leaf_cert" -extfile "$leaf_config" -extensions v3_server >/dev/null 2>&1
    rm -f "$leaf_csr" "$leaf_config" "${root_cert%.crt}.srl"
    printf '%s\n' "Generated local HTTPS certificate ${leaf_cert}."
  fi

  local subject_alt_names
  subject_alt_names="$(openssl x509 -in "$leaf_cert" -noout -ext subjectAltName)"
  if ! grep -Fq 'IP Address:10.0.2.2' <<<"$subject_alt_names" || ! grep -Fq 'IP Address:127.0.0.1' <<<"$subject_alt_names"; then
    printf '%s\n' "${leaf_cert} must contain IP SANs 10.0.2.2 and 127.0.0.1." >&2
    printf '%s\n' "Remove only ${leaf_key} and ${leaf_cert}, then rerun this script to issue a replacement from the retained local root CA." >&2
    exit 1
  fi
}

create_environment_if_missing
create_certificates_if_missing

if [[ "$prepare_only" == true ]]; then
  printf '%s\n' 'Local relay HTTPS development files are ready.'
  exit 0
fi

cd "$relay_dir"
exec docker compose -f compose.yaml -f compose.local-https.yaml up --build "$@"
