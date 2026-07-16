#!/usr/bin/env bash

set -euo pipefail

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

PAYLOAD=${1-}
[ -n "$PAYLOAD" ] || die 'Missing PAYLOAD argument.'

umask 077
TMP_DIR=$(mktemp -d 2>/dev/null || mktemp -d -t codex-install)
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

JSON_FILE="$TMP_DIR/payload.json"
API_KEY_FILE="$TMP_DIR/api-key"
CONFIG_FILE="$TMP_DIR/config.toml"

# Base64URL -> standard Base64. Padding is optional in Base64URL payloads.
NORMALIZED=${PAYLOAD//-/+}
NORMALIZED=${NORMALIZED//_/\/}
case $((${#NORMALIZED} % 4)) in
  0) ;;
  2) NORMALIZED="${NORMALIZED}==" ;;
  3) NORMALIZED="${NORMALIZED}=" ;;
  *) die 'PAYLOAD is not valid Base64URL.' ;;
esac

if command -v openssl >/dev/null 2>&1; then
  printf '%s' "$NORMALIZED" | openssl base64 -d -A > "$JSON_FILE" 2>/dev/null || \
    die 'Failed to decode PAYLOAD.'
elif printf '%s' "$NORMALIZED" | base64 --decode > "$JSON_FILE" 2>/dev/null; then
  :
elif printf '%s' "$NORMALIZED" | base64 -D > "$JSON_FILE" 2>/dev/null; then
  :
else
  die 'No supported Base64 decoder was found.'
fi

if command -v python3 >/dev/null 2>&1; then
  python3 - "$JSON_FILE" "$API_KEY_FILE" "$CONFIG_FILE" <<'PY'
import json
import pathlib
import sys

source, api_path, config_path = map(pathlib.Path, sys.argv[1:])
try:
    payload = json.loads(source.read_text(encoding="utf-8"))
except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
    raise SystemExit(f"Error: Invalid PAYLOAD JSON: {exc}")

if payload.get("version") != 1:
    raise SystemExit("Error: Unsupported PAYLOAD version.")

api_key = payload.get("apiKey")
config_toml = payload.get("configToml")
if not isinstance(api_key, str) or not api_key.strip():
    raise SystemExit("Error: API Key is empty or invalid.")
if "\n" in api_key or "\r" in api_key or "\0" in api_key:
    raise SystemExit("Error: API Key must not contain newlines or NUL characters.")
if not isinstance(config_toml, str) or not config_toml.strip():
    raise SystemExit("Error: config.toml is empty or invalid.")
if "\0" in config_toml:
    raise SystemExit("Error: config.toml must not contain NUL characters.")

api_path.write_text(api_key, encoding="utf-8")
config_path.write_text(config_toml, encoding="utf-8")
PY
elif [ "$(uname -s)" = "Darwin" ] && command -v osascript >/dev/null 2>&1; then
  osascript -l JavaScript - "$JSON_FILE" "$API_KEY_FILE" "$CONFIG_FILE" <<'JXA'
ObjC.import('Foundation');

function fail(message) {
  throw new Error(message);
}

function run(argv) {
  const encoding = $.NSUTF8StringEncoding;
  const source = $.NSString.stringWithContentsOfFileEncodingError(argv[0], encoding, null);
  if (!source) fail('Unable to read PAYLOAD JSON.');

  let payload;
  try {
    payload = JSON.parse(ObjC.unwrap(source));
  } catch (error) {
    fail('Invalid PAYLOAD JSON.');
  }

  if (payload.version !== 1) fail('Unsupported PAYLOAD version.');
  if (typeof payload.apiKey !== 'string' || !payload.apiKey.trim()) fail('API Key is empty or invalid.');
  if (/[\r\n\0]/.test(payload.apiKey)) fail('API Key must not contain newlines or NUL characters.');
  if (typeof payload.configToml !== 'string' || !payload.configToml.trim()) fail('config.toml is empty or invalid.');
  if (/\0/.test(payload.configToml)) fail('config.toml must not contain NUL characters.');

  if (!$(payload.apiKey).writeToFileAtomicallyEncodingError(argv[1], true, encoding, null)) {
    fail('Failed to write the temporary API Key file.');
  }
  if (!$(payload.configToml).writeToFileAtomicallyEncodingError(argv[2], true, encoding, null)) {
    fail('Failed to write the temporary config.toml file.');
  }
}
JXA
else
  die 'Python 3 is required; macOS can also use the built-in osascript.'
fi

IFS= read -r API_KEY < "$API_KEY_FILE" || [ -n "${API_KEY-}" ]
[ -n "${API_KEY-}" ] || die 'API Key is empty.'

case "${SHELL##*/}" in
  zsh) SHELL_CONFIG="$HOME/.zshrc" ;;
  bash) SHELL_CONFIG="$HOME/.bashrc" ;;
  *)
    if [ "$(uname -s)" = "Darwin" ]; then
      SHELL_CONFIG="$HOME/.zshrc"
    else
      SHELL_CONFIG="$HOME/.bashrc"
    fi
    printf 'Notice: Unable to detect the current shell; updating %s.\n' "$SHELL_CONFIG"
    ;;
esac

CODEX_DIR="$HOME/.codex"
CODEX_CONFIG="$CODEX_DIR/config.toml"
BACKUP_SUFFIX="$(date '+%Y%m%d-%H%M%S').$$.bak"

mkdir -p "$CODEX_DIR"

if [ -f "$SHELL_CONFIG" ]; then
  cp -p "$SHELL_CONFIG" "${SHELL_CONFIG}.${BACKUP_SUFFIX}"
else
  : > "$SHELL_CONFIG"
fi

if [ -f "$CODEX_CONFIG" ]; then
  cp -p "$CODEX_CONFIG" "${CODEX_CONFIG}.${BACKUP_SUFFIX}"
fi

# Remove only previous WARPGATE_API_KEY assignments, preserving unrelated lines.
awk '!/^[[:space:]]*(export[[:space:]]+)?WARPGATE_API_KEY[[:space:]]*=/' \
  "$SHELL_CONFIG" > "$TMP_DIR/shell-config"

# POSIX-shell-safe single quoting: ' becomes '\''.
QUOTED_API_KEY=$(printf '%s' "$API_KEY" | sed "s/'/'\\\\''/g")
{
  cat "$TMP_DIR/shell-config"
  printf '\nexport WARPGATE_API_KEY='"'"'%s'"'"'\n' "$QUOTED_API_KEY"
} > "$SHELL_CONFIG"

# Read the selected provider name from the user-generated config.toml.
PROVIDER_NAME=$(sed -n \
  's/^[[:space:]]*model_provider[[:space:]]*=[[:space:]]*"\([A-Za-z0-9_-][A-Za-z0-9_-]*\)"[[:space:]]*$/\1/p' \
  "$CONFIG_FILE" | head -n 1)
[ -n "$PROVIDER_NAME" ] || \
  die 'configToml must contain a valid model_provider assignment.'

# Extract the matching provider section from configToml. Its contents remain
# entirely user-controlled; the installer does not hard-code provider values.
awk -v section="[model_providers.${PROVIDER_NAME}]" '
  $0 == section { in_provider_section = 1 }
  in_provider_section && $0 != section && /^[[:space:]]*\[/ { exit }
  in_provider_section { print }
' "$CONFIG_FILE" > "$TMP_DIR/provider-config.toml"
[ -s "$TMP_DIR/provider-config.toml" ] || \
  die "configToml must contain [model_providers.${PROVIDER_NAME}]."

# Preserve the existing Codex configuration while replacing only the active
# model provider and the matching provider section. This keeps the operation
# idempotent and avoids duplicate TOML keys or sections on repeated runs.
if [ -f "$CODEX_CONFIG" ]; then
  awk -v section="[model_providers.${PROVIDER_NAME}]" '
    BEGIN { in_warpgate_section = 0 }
    /^[[:space:]]*model_provider[[:space:]]*=/ { next }
    $0 == section {
      in_warpgate_section = 1
      next
    }
    in_warpgate_section && /^[[:space:]]*\[/ {
      in_warpgate_section = 0
    }
    !in_warpgate_section { print }
  ' "$CODEX_CONFIG" > "$TMP_DIR/existing-config.toml"
else
  : > "$TMP_DIR/existing-config.toml"
fi

{
  printf 'model_provider = "%s"\n' "$PROVIDER_NAME"
  if [ -s "$TMP_DIR/existing-config.toml" ]; then
    printf '\n'
    cat "$TMP_DIR/existing-config.toml"
  fi
  printf '\n'
  cat "$TMP_DIR/provider-config.toml"
} > "$CODEX_CONFIG"

chmod 600 "$SHELL_CONFIG" "$CODEX_CONFIG"

printf '\nCodex configuration completed successfully.\n'
printf 'API Key written to: %s\n' "$SHELL_CONFIG"
printf 'Codex configuration written to: %s\n' "$CODEX_CONFIG"
printf 'Please reopen your terminal and Codex for the changes to take effect.\n'
