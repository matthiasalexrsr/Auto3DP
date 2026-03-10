#!/usr/bin/env bash
# Clarvis AI — One-command setup for the open-source 3D printing assistant.
#
# Usage:
#   ./setup.sh
#
# This script will:
#   1. Ask which capabilities you want (AI creation, search, slice/print)
#   2. Ask for the API keys you need
#   3. Build the skill instructions based on your choices
#   4. Build and start all Docker containers
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# ── UI helpers ──────────────────────────────────────────────────────
section() { echo ""; echo "▸ $1"; echo ""; }
step()    { echo "  $1"; }
dim()     { echo "  $1"; }

is_interactive() { [[ -t 0 ]]; }

upsert_env() {
  local key="$1" val="$2"
  [[ -z "$key" ]] && return
  [[ ! -f "$ENV_FILE" ]] && touch "$ENV_FILE"
  if grep -q "^${key}=" "$ENV_FILE" 2>/dev/null; then
    grep -v "^${key}=" "$ENV_FILE" > "${ENV_FILE}.tmp" || true
    mv "${ENV_FILE}.tmp" "$ENV_FILE"
  fi
  printf '%s=%s\n' "$key" "$val" >> "$ENV_FILE"
}

# ── Pre-flight checks ──────────────────────────────────────────────
if ! command -v docker >/dev/null 2>&1; then
  echo "Error: Docker is required. Install it from https://docs.docker.com/get-docker/" >&2
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Error: Docker Compose V2 is required. Update Docker Desktop or install the compose plugin." >&2
  exit 1
fi

# Verify submodules are present
for sub in claw3d claw3d-skill curaengine-slicer-api; do
  if [[ ! -d "$SCRIPT_DIR/$sub" ]] || [[ -z "$(ls -A "$SCRIPT_DIR/$sub" 2>/dev/null)" ]]; then
    echo "Submodule '$sub' is missing or empty." >&2
    echo "Run: git submodule update --init --recursive" >&2
    exit 1
  fi
done

ENV_FILE="$SCRIPT_DIR/.env"

echo ""
echo "╭──────────────────────────────────────────────────────────╮"
echo "│  Clarvis AI — Open-source 3D printing assistant setup    │"
echo "╰──────────────────────────────────────────────────────────╯"

# ── 1. Capabilities ────────────────────────────────────────────────
section "Capabilities"

WANT_AI_FORGER=false
WANT_PRINTING=false
WANT_DIRECTORY=false

if is_interactive; then
  echo "What do you want Clarvis to do? (comma-separated, e.g. 1 or 2,4)"
  echo ""
  echo "  1) Everything — AI creation + model search + slice & print"
  echo "  2) AI model creation — Turn images, sketches, text into 3D models"
  echo "  3) Slice & print     — Slice models and send to your 3D printer"
  echo "  4) Model search      — Find existing models on Thingiverse"
  echo ""
  printf "  Choice [1]: "
  read -r raw_choice
  raw_choice="${raw_choice:-1}"

  for n in $(echo "$raw_choice" | tr ',' ' '); do
    n="${n//[^0-9]/}"
    [[ -z "$n" ]] && continue
    case "$n" in
      1) WANT_AI_FORGER=true; WANT_PRINTING=true; WANT_DIRECTORY=true; break ;;
      2) WANT_AI_FORGER=true ;;
      3) WANT_PRINTING=true ;;
      4) WANT_DIRECTORY=true ;;
      *) dim "($n invalid — skipped)" ;;
    esac
  done
fi

# Default to all if nothing selected
if [[ "$WANT_AI_FORGER" != "true" && "$WANT_PRINTING" != "true" && "$WANT_DIRECTORY" != "true" ]]; then
  WANT_AI_FORGER=true; WANT_PRINTING=true; WANT_DIRECTORY=true
fi

SUMMARY=""
[[ "$WANT_AI_FORGER" == "true" ]] && SUMMARY="${SUMMARY:+$SUMMARY, }AI creation"
[[ "$WANT_DIRECTORY" == "true" ]] && SUMMARY="${SUMMARY:+$SUMMARY, }model search"
[[ "$WANT_PRINTING" == "true" ]] && SUMMARY="${SUMMARY:+$SUMMARY, }slice & print"
step "Selected: $SUMMARY"

# ── 2. Messaging channel ──────────────────────────────────────────
section "Messaging Channel"

if is_interactive; then
  echo "How will you talk to Clarvis?"
  echo ""
  echo "  1) Telegram — recommended (easy setup via @BotFather)"
  echo "  2) Discord"
  echo "  3) Both"
  echo "  4) I'll configure channels later"
  echo ""
  printf "  Choice [1]: "
  read -r ch_choice
  ch_choice="${ch_choice:-1}"

  case "$ch_choice" in
    1)
      echo ""
      echo "  Create a bot via @BotFather on Telegram, then paste the token."
      printf "  Telegram Bot Token (or Enter to skip): "
      read -r TELEGRAM_BOT_TOKEN
      ;;
    2)
      echo ""
      printf "  Discord Bot Token (or Enter to skip): "
      read -r DISCORD_BOT_TOKEN
      ;;
    3)
      echo ""
      printf "  Telegram Bot Token (or Enter to skip): "
      read -r TELEGRAM_BOT_TOKEN
      echo ""
      printf "  Discord Bot Token (or Enter to skip): "
      read -r DISCORD_BOT_TOKEN
      ;;
    *)
      dim "You can add channel tokens to .env later."
      ;;
  esac
fi

# ── 3. API keys ───────────────────────────────────────────────────
section "API Keys"

if is_interactive; then
  # Google API key (always needed — agent brain)
  echo "Clarvis uses Gemini 2.5 Flash as its AI brain."
  echo "Get a free key at: https://aistudio.google.com/apikey"
  echo ""
  printf "  Google API Key (or Enter to add to .env later): "
  read -r GOOGLE_API_KEY
  echo ""

  # FAL API key (if AI creation)
  if [[ "$WANT_AI_FORGER" == "true" ]]; then
    echo "AI model creation uses FAL.ai (FLUX + Tripo3D)."
    echo "Get your key at: https://fal.ai/dashboard/keys"
    echo ""
    printf "  FAL API Key (or Enter to skip): "
    read -r FAL_API_KEY
    echo ""
  fi

  # Thingiverse token (if search)
  if [[ "$WANT_DIRECTORY" == "true" ]]; then
    echo "Model search uses Thingiverse."
    echo "Get a free token at: https://www.thingiverse.com/apps/create"
    echo ""
    printf "  Thingiverse App Token (or Enter to skip): "
    read -r THINGIVERSE_ACCESS_TOKEN
    echo ""
  fi
fi

# ── 4. Write .env ─────────────────────────────────────────────────
section "Writing .env"

# Trim whitespace from all tokens
for var in GOOGLE_API_KEY FAL_API_KEY THINGIVERSE_ACCESS_TOKEN TELEGRAM_BOT_TOKEN DISCORD_BOT_TOKEN; do
  val="${!var:-}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  declare "$var=$val"
done

upsert_env "OPENCLAW_IMAGE" "clarvis:latest"
upsert_env "OPENCLAW_GATEWAY_BIND" "lan"
[[ -n "${GOOGLE_API_KEY:-}" ]]              && upsert_env "GOOGLE_API_KEY" "$GOOGLE_API_KEY"
[[ -n "${FAL_API_KEY:-}" ]]                 && upsert_env "FAL_API_KEY" "$FAL_API_KEY"
[[ -n "${THINGIVERSE_ACCESS_TOKEN:-}" ]]    && upsert_env "THINGIVERSE_ACCESS_TOKEN" "$THINGIVERSE_ACCESS_TOKEN"
[[ -n "${TELEGRAM_BOT_TOKEN:-}" ]]          && upsert_env "TELEGRAM_BOT_TOKEN" "$TELEGRAM_BOT_TOKEN"
[[ -n "${DISCORD_BOT_TOKEN:-}" ]]           && upsert_env "DISCORD_BOT_TOKEN" "$DISCORD_BOT_TOKEN"

step ".env written"

# ── 5. Configure openclaw.json ────────────────────────────────────
section "Configuring agent"

CONFIG_DIR="${OPENCLAW_CONFIG_DIR:-$HOME/.clarvis}"
mkdir -p "$CONFIG_DIR/workspace/skills"

OPENCLAW_CONFIG="$CONFIG_DIR/openclaw.json"

if command -v python3 >/dev/null 2>&1; then
  python3 - "$OPENCLAW_CONFIG" \
    "${TELEGRAM_BOT_TOKEN:-}" \
    "${DISCORD_BOT_TOKEN:-}" \
    <<'PYEOF'
import json, sys, secrets

config_path = sys.argv[1]
telegram_token = sys.argv[2] if len(sys.argv) > 2 else ""
discord_token = sys.argv[3] if len(sys.argv) > 3 else ""

try:
    with open(config_path) as f:
        cfg = json.load(f)
except (FileNotFoundError, json.JSONDecodeError):
    cfg = {}

# ── Agent model: Gemini 2.5 Flash ──
agents = cfg.setdefault("agents", {})
defaults = agents.setdefault("defaults", {})
model = defaults.setdefault("model", {})
model["primary"] = "google/gemini-2.5-flash"
models = defaults.setdefault("models", {})
models.setdefault("google/gemini-2.5-flash", {})
defaults["workspace"] = "/home/node/.openclaw/workspace"
defaults.setdefault("compaction", {"mode": "safeguard"})
defaults.setdefault("maxConcurrent", 4)
defaults.setdefault("subagents", {"maxConcurrent": 8})

# ── Auth profile ──
auth = cfg.setdefault("auth", {})
profiles = auth.setdefault("profiles", {})
profiles.setdefault("google:default", {"provider": "google", "mode": "api_key"})

# ── Gateway ──
gw = cfg.setdefault("gateway", {})
gw["mode"] = "local"
gw.setdefault("port", 18789)
gw.setdefault("bind", "lan")
gw.setdefault("controlUi", {
    "allowInsecureAuth": True,
    "dangerouslyDisableDeviceAuth": True,
})
if "auth" not in gw or "token" not in gw.get("auth", {}):
    gw["auth"] = {
        "mode": "token",
        "token": secrets.token_hex(32),
    }
gw.setdefault("tailscale", {"mode": "off", "resetOnExit": False})
gw.setdefault("nodes", {
    "denyCommands": [
        "camera.snap", "camera.clip", "screen.record",
        "calendar.add", "contacts.add", "reminders.add",
    ]
})

# ── Channels ──
channels = cfg.setdefault("channels", {})
if telegram_token:
    channels["telegram"] = {
        "enabled": True,
        "botToken": telegram_token,
        "dmPolicy": "pairing",
        "groupPolicy": "allowlist",
        "streamMode": "partial",
        "mediaMaxMb": 50,
    }
if discord_token:
    channels["discord"] = {
        "enabled": True,
        "botToken": discord_token,
    }

# ── Plugins (enable channel plugins) ──
plugins = cfg.setdefault("plugins", {})
entries = plugins.setdefault("entries", {})
if telegram_token:
    entries["telegram"] = {"enabled": True}
if discord_token:
    entries["discord"] = {"enabled": True}

# ── Skills dir ──
skills = cfg.setdefault("skills", {})
load = skills.setdefault("load", {})
extra_dirs = load.setdefault("extraDirs", [])
if "/home/node/.openclaw/workspace/skills" not in extra_dirs:
    extra_dirs.append("/home/node/.openclaw/workspace/skills")

# ── Hooks ──
hooks = cfg.setdefault("hooks", {})
internal = hooks.setdefault("internal", {"enabled": True})
internal["enabled"] = True
hook_entries = internal.setdefault("entries", {})
hook_entries.setdefault("boot-md", {"enabled": True})
hook_entries.setdefault("command-logger", {"enabled": True})
hook_entries.setdefault("session-memory", {"enabled": True})

# ── Commands ──
commands = cfg.setdefault("commands", {})
commands.setdefault("native", "auto")
commands.setdefault("nativeSkills", "auto")

# ── Messages ──
messages = cfg.setdefault("messages", {})
messages.setdefault("ackReactionScope", "group-mentions")

# ── Media limits ──
tools = cfg.setdefault("tools", {})
media = tools.setdefault("media", {})
video = media.setdefault("video", {})
video["maxBytes"] = 52428800
image = media.setdefault("image", {})
image["maxBytes"] = 20971520

with open(config_path, "w") as f:
    json.dump(cfg, f, indent=2)

configured = []
if telegram_token:
    configured.append("Telegram")
if discord_token:
    configured.append("Discord")
ch_str = f" + {', '.join(configured)}" if configured else ""
print(f"  Agent configured: Gemini 2.5 Flash{ch_str}")
PYEOF
else
  dim "python3 not found — will configure on first run inside container"
fi

# ── 6. Build skill ────────────────────────────────────────────────
section "Building skill"

CLAW3D_SKILL_DIR="$SCRIPT_DIR/claw3d-skill"
if [[ -f "$CLAW3D_SKILL_DIR/scripts/build-skill.sh" ]]; then
  CLAW3D_MODULES=""
  [[ "$WANT_AI_FORGER" == "true" ]] && CLAW3D_MODULES="${CLAW3D_MODULES:+$CLAW3D_MODULES,}ai-forger"
  [[ "$WANT_DIRECTORY" == "true" ]] && CLAW3D_MODULES="${CLAW3D_MODULES:+$CLAW3D_MODULES,}directory"
  [[ "$WANT_PRINTING" == "true" ]] && CLAW3D_MODULES="${CLAW3D_MODULES:+$CLAW3D_MODULES,}slicing,printing"
  CLAW3D_MODULES="${CLAW3D_MODULES:-slicing,printing}"
  export CLAW3D_MODULES

  (cd "$CLAW3D_SKILL_DIR" && ./scripts/build-skill.sh)
  dim "Modules: $CLAW3D_MODULES"
else
  echo "  Warning: build-skill.sh not found — using pre-built SKILL.md" >&2
fi

# Copy skill to workspace
rm -rf "$CONFIG_DIR/workspace/skills/claw3d"
cp -r "$CLAW3D_SKILL_DIR" "$CONFIG_DIR/workspace/skills/claw3d"
step "Skill installed to $CONFIG_DIR/workspace/skills/claw3d"

# ── 7. Build & start ──────────────────────────────────────────────
section "Building Docker images"

step "Building clarvis:latest (OpenClaw + claw3d CLI)..."
docker build -t clarvis:latest "$SCRIPT_DIR"

if [[ "$WANT_PRINTING" == "true" ]]; then
  step "Building clarvis:slicer (CuraEngine API)..."
  docker build --platform linux/amd64 \
    -f "$SCRIPT_DIR/curaengine-slicer-api/Dockerfile" \
    -t clarvis:slicer \
    "$SCRIPT_DIR/curaengine-slicer-api"
fi

section "Starting services"

printf "  Start Clarvis now? [Y/n]: "
if is_interactive; then
  read -r start_choice
  start_choice="${start_choice:-Y}"
else
  start_choice="Y"
fi

if [[ "$start_choice" =~ ^[Yy] ]]; then
  docker compose up -d
  echo ""
  echo "╭──────────────────────────────────────────────────────────╮"
  echo "│  Clarvis AI is running!                                  │"
  echo "│                                                          │"
  echo "│  Control UI:  http://127.0.0.1:18789                     │"
  echo "│  Logs:        docker compose logs -f gateway             │"
  echo "│  Stop:        docker compose down                        │"
  echo "╰──────────────────────────────────────────────────────────╯"
  echo ""
  if [[ -n "${TELEGRAM_BOT_TOKEN:-}" ]]; then
    step "Open Telegram and message your bot to start!"
  elif [[ -n "${DISCORD_BOT_TOKEN:-}" ]]; then
    step "Mention your bot on Discord to start!"
  else
    step "Add a channel token to .env and restart: docker compose up -d"
  fi
else
  echo ""
  echo "  To start later:"
  dim "docker compose up -d"
  echo ""
fi

echo ""
step "Setup complete."
[[ -z "${GOOGLE_API_KEY:-}" ]] && dim "Remember to add GOOGLE_API_KEY to .env"
[[ "$WANT_AI_FORGER" == "true" && -z "${FAL_API_KEY:-}" ]] && dim "Remember to add FAL_API_KEY to .env for AI model creation"
[[ "$WANT_DIRECTORY" == "true" && -z "${THINGIVERSE_ACCESS_TOKEN:-}" ]] && dim "Remember to add THINGIVERSE_ACCESS_TOKEN to .env for model search"
echo ""
