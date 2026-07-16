# WarpGate API Setup Scripts

Setup scripts for configuring developer tools to use WarpGate API.

## Codex One-Click Setup

Installer URL:

```text
https://raw.githubusercontent.com/aeolialiu2051/warpgateapi-setups/main/codex/install.sh
```

Installation command:

```bash
curl -fsSL https://raw.githubusercontent.com/aeolialiu2051/warpgateapi-setups/main/codex/install.sh | bash -s -- 'PAYLOAD'
```

The frontend generates `PAYLOAD` from:

```json
{
  "version": 1,
  "apiKey": "...",
  "configToml": "..."
}
```

`PAYLOAD` is the UTF-8 JSON encoded as Base64URL without padding.

## Installer Outline

- Supports macOS and Ubuntu.
- Writes `WARPGATE_API_KEY` to the user's Shell configuration.
- Replaces previous `WARPGATE_API_KEY` assignments.
- Preserves the existing `~/.codex/config.toml` content.
- Sets the user-selected `model_provider` at the beginning.
- Adds the matching user-generated provider section at the end.
- Backs up existing files before modification.
- Prompts the user to reopen the terminal and Codex.

## Local Check

```bash
bash -n codex/install.sh
```
