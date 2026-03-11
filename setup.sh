#!/usr/bin/env bash
# Clarvis AI — One-command setup for the open-source 3D printing assistant.
#
# Usage:
#   ./setup.sh
#
# This script will:
#   1. Ask which capabilities you want (AI creation, search, slice/print)
#   2. Ask for your API keys (Google, FAL, Thingiverse)
#   3. Build the skill instructions based on your choices
#   4. Build Docker images
#   5. Run OpenClaw's own setup wizard (gateway, channels, auth)
#   6. Add claw3d-specific config on top
#   7. Start all services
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
CONFIG_DIR="${OPENCLAW_CONFIG_DIR:-$HOME/.clarvis}"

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

# ── 2. API keys ────────────────────────────────────────────────────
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

# ── 3. Write .env ─────────────────────────────────────────────────
section "Writing .env"

# Trim whitespace from all tokens
for var in GOOGLE_API_KEY FAL_API_KEY THINGIVERSE_ACCESS_TOKEN; do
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

step ".env written"

# ── 4. Build skill ────────────────────────────────────────────────
section "Building skill"

mkdir -p "$CONFIG_DIR/workspace/skills"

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

# ── 5. Build Docker images ────────────────────────────────────────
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

# ── 6. OpenClaw setup (gateway, channels, auth) ──────────────────
section "OpenClaw Setup"

echo "Now running OpenClaw's setup wizard inside the container."
echo "This will configure your gateway, messaging channels"
echo "(Telegram, Discord, etc.), and authentication."
echo ""

# Pass claw3d env vars so they're available inside the container
OC_ENV_ARGS=()
[[ -n "${GOOGLE_API_KEY:-}" ]]           && OC_ENV_ARGS+=(-e "GOOGLE_API_KEY=${GOOGLE_API_KEY}")
[[ -n "${FAL_API_KEY:-}" ]]              && OC_ENV_ARGS+=(-e "FAL_API_KEY=${FAL_API_KEY}")
[[ -n "${THINGIVERSE_ACCESS_TOKEN:-}" ]] && OC_ENV_ARGS+=(-e "THINGIVERSE_ACCESS_TOKEN=${THINGIVERSE_ACCESS_TOKEN}")

if is_interactive; then
  # Interactive: run OpenClaw's full config wizard
  docker compose run --rm -it "${OC_ENV_ARGS[@]}" \
    gateway \
    node dist/index.js config
else
  # Non-interactive: set essentials, let doctor --fix handle the rest
  docker compose run --rm "${OC_ENV_ARGS[@]}" gateway \
    node dist/index.js config set gateway.mode local 2>&1 | tail -1
  docker compose run --rm "${OC_ENV_ARGS[@]}" gateway \
    node dist/index.js config set gateway.controlUi.allowedOrigins \
    '["http://localhost:18789","http://127.0.0.1:18789"]' 2>&1 | tail -1
  docker compose run --rm "${OC_ENV_ARGS[@]}" gateway \
    node dist/index.js doctor --fix 2>&1 | grep -E "^(Updated|◇)" | head -5
fi

# ── 7. Add claw3d-specific config on top ─────────────────────────
section "Configuring claw3d"

OPENCLAW_CONFIG="$CONFIG_DIR/openclaw.json"

if command -v python3 >/dev/null 2>&1 && [[ -f "$OPENCLAW_CONFIG" ]]; then
  python3 - "$OPENCLAW_CONFIG" <<'PYEOF'
import json, sys

config_path = sys.argv[1]
try:
    with open(config_path) as f:
        cfg = json.load(f)
except (FileNotFoundError, json.JSONDecodeError):
    cfg = {}

# Agent model: Gemini 2.5 Flash
agents = cfg.setdefault("agents", {})
defaults = agents.setdefault("defaults", {})
model = defaults.setdefault("model", {})
model["primary"] = "google/gemini-2.5-flash"
models = defaults.setdefault("models", {})
models.setdefault("google/gemini-2.5-flash", {})

# Auth profile for Google
auth = cfg.setdefault("auth", {})
profiles = auth.setdefault("profiles", {})
profiles.setdefault("google:default", {"provider": "google", "mode": "api_key"})

# Skills dir (ensure claw3d skill is loaded)
skills = cfg.setdefault("skills", {})
load = skills.setdefault("load", {})
extra_dirs = load.setdefault("extraDirs", [])
if "/home/node/.openclaw/workspace/skills" not in extra_dirs:
    extra_dirs.append("/home/node/.openclaw/workspace/skills")

# Media limits (50MB video, 20MB image)
tools = cfg.setdefault("tools", {})
media = tools.setdefault("media", {})
media.setdefault("video", {})["maxBytes"] = 52428800
media.setdefault("image", {})["maxBytes"] = 20971520

with open(config_path, "w") as f:
    json.dump(cfg, f, indent=2)

print("  Claw3D config applied (model, skills, media limits)")
PYEOF
else
  dim "Skipped — openclaw.json will be configured on first start"
fi

# ── 8. Start services ─────────────────────────────────────────────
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
