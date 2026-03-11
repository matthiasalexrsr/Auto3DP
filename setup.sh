#!/usr/bin/env bash
# Clarvis AI — One-command setup for the open-source 3D printing assistant.
#
# Usage:
#   ./setup.sh
#
# This script will:
#   1. Ask which capabilities you want (AI creation, search, slice/print)
#   2. Ask which providers to use for each capability
#   3. Ask for the API keys of your selected providers
#   4. Build the skill instructions based on your choices
#   5. Build Docker images
#   6. Run OpenClaw's own setup wizard (gateway, channels, auth)
#   7. Add claw3d-specific config on top
#   8. Start all services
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
  echo "Which capabilities do you want? (select one or more, comma-separated)"
  echo ""
  echo "  1) All — Full workflow (AI, search, slice, print)"
  echo "  2) AI model creation — Convert images/text to 3D, edit 3D models"
  echo "  3) Slice & print     — Slice models, control printers"
  echo "  4) Model search      — Search for existing 3D models"
  echo ""
  printf "  Choice(s) [1]: "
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

# ── 2. AI Provider ────────────────────────────────────────────────
AI_PROVIDER="fal"
if [[ "$WANT_AI_FORGER" == "true" ]] && is_interactive; then
  section "AI Provider"
  echo "Which provider for AI model creation (image/text → 3D)?"
  echo ""
  echo "  1) FAL.ai — recommended (requires API key from fal.ai/dashboard)"
  echo "  2) Replicate (coming soon)"
  echo "  3) Local (coming soon)"
  echo ""
  printf "  Choice [1]: "
  read -r choice
  choice="${choice:-1}"
  case "$choice" in
    2) AI_PROVIDER="replicate" ;;
    3) dim "Local is coming soon — using FAL for now"; AI_PROVIDER="fal" ;;
    *) AI_PROVIDER="fal" ;;
  esac
  step "AI provider: $AI_PROVIDER"
fi

# ── 3. Slicer ─────────────────────────────────────────────────────
SLICER_MODE="local"
if [[ "$WANT_PRINTING" == "true" ]] && is_interactive; then
  section "Slicing"
  echo "How do you want to slice 3D models?"
  echo ""
  echo "  1) Local slicer (in container) — CuraEngine, recommended"
  echo "  2) Cloud slicer (coming soon)"
  echo ""
  printf "  Choice [1]: "
  read -r choice
  choice="${choice:-1}"
  case "$choice" in
    2) dim "Cloud slicer coming soon — using local for now"; SLICER_MODE="local" ;;
    *) SLICER_MODE="local" ;;
  esac
  step "Slicer: $SLICER_MODE"
fi

# ── 4. Printer backend ───────────────────────────────────────────
PRINTER_BACKEND="moonraker"
if [[ "$WANT_PRINTING" == "true" ]] && is_interactive; then
  section "Printer backend"
  echo "Which protocol for 3D printer control?"
  echo ""
  echo "  1) Moonraker — Klipper/Fluidd/Mainsail"
  echo "  2) PrusaLink (coming soon)"
  echo ""
  printf "  Choice [1]: "
  read -r choice
  choice="${choice:-1}"
  case "$choice" in
    2) dim "PrusaLink coming soon — using Moonraker for now"; PRINTER_BACKEND="moonraker" ;;
    *) PRINTER_BACKEND="moonraker" ;;
  esac
  step "Printer backend: $PRINTER_BACKEND"
fi

# ── 5. Directory provider ────────────────────────────────────────
DIRECTORY_PROVIDER="thingiverse"
if [[ "$WANT_DIRECTORY" == "true" ]] && is_interactive; then
  section "3D model search — provider"
  echo "Which provider for searching 3D models?"
  echo ""
  echo "  1) Thingiverse — free App Token (thingiverse.com/apps/create)"
  echo "  2) Printables, Sketchfab (coming soon)"
  echo ""
  printf "  Choice [1]: "
  read -r choice
  choice="${choice:-1}"
  case "$choice" in
    2) dim "More libraries coming soon — using Thingiverse for now"; DIRECTORY_PROVIDER="thingiverse" ;;
    *) DIRECTORY_PROVIDER="thingiverse" ;;
  esac
  step "Search library: $DIRECTORY_PROVIDER"
fi

# ── 6. AI Agent (multimodal brain) ───────────────────────────────
section "AI Agent (multimodal brain)"
if is_interactive; then
  echo "Clarvis uses a multimodal AI agent for intent analysis, image"
  echo "understanding, and video processing."
  echo ""
  echo "  1) Gemini 2.5 Flash — recommended (free key at aistudio.google.com/apikey)"
  echo ""
  printf "  Choice [1]: "
  read -r agent_choice
  agent_choice="${agent_choice:-1}"
  step "Agent model: Gemini 2.5 Flash"
fi

# ── 7. API keys (only for selected providers) ────────────────────
section "API keys for selected providers"

# Google API key (always needed — agent brain)
if is_interactive; then
  echo "Get a free Google API key at: https://aistudio.google.com/apikey"
  echo "This key powers the AI agent brain AND image/video analysis."
  echo ""
  printf "  Google API Key (or Enter to add to .env later): "
  read -r GOOGLE_API_KEY
  echo ""
fi

# AI provider key
if [[ "$WANT_AI_FORGER" == "true" && "$AI_PROVIDER" == "fal" ]] && is_interactive; then
  echo "You selected FAL.ai for AI model creation."
  echo "Get your API key at: https://fal.ai/dashboard/keys"
  echo ""
  printf "  FAL API Key (or Enter to skip): "
  read -r FAL_API_KEY
  echo ""
fi

if [[ "$WANT_AI_FORGER" == "true" && "$AI_PROVIDER" == "replicate" ]] && is_interactive; then
  echo "You selected Replicate for AI model creation."
  echo "Get your token at: https://replicate.com/account/api-tokens"
  echo ""
  printf "  Replicate API Token (or Enter to skip): "
  read -r REPLICATE_API_TOKEN
  echo ""
fi

# Directory provider key
if [[ "$WANT_DIRECTORY" == "true" && "$DIRECTORY_PROVIDER" == "thingiverse" ]] && is_interactive; then
  echo "You selected Thingiverse for 3D model search."
  echo "Get a free App Token at: https://www.thingiverse.com/apps/create"
  echo ""
  printf "  Thingiverse App Token (or Enter to skip): "
  read -r THINGIVERSE_ACCESS_TOKEN
  echo ""
fi

# ── 8. Write .env ─────────────────────────────────────────────────
section "Writing .env"

# Trim whitespace from all tokens
for var in GOOGLE_API_KEY FAL_API_KEY REPLICATE_API_TOKEN THINGIVERSE_ACCESS_TOKEN; do
  val="${!var:-}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  declare "$var=$val"
done

upsert_env "OPENCLAW_IMAGE" "clarvis:latest"
upsert_env "OPENCLAW_GATEWAY_BIND" "lan"
upsert_env "CLAW3D_PROVIDER" "$AI_PROVIDER"
upsert_env "CLAW3D_DIRECTORY_PROVIDERS" "$DIRECTORY_PROVIDER"
[[ -n "${GOOGLE_API_KEY:-}" ]]              && upsert_env "GOOGLE_API_KEY" "$GOOGLE_API_KEY"
[[ -n "${FAL_API_KEY:-}" ]]                 && upsert_env "FAL_API_KEY" "$FAL_API_KEY"
[[ -n "${REPLICATE_API_TOKEN:-}" ]]         && upsert_env "REPLICATE_API_TOKEN" "$REPLICATE_API_TOKEN"
[[ -n "${THINGIVERSE_ACCESS_TOKEN:-}" ]]    && upsert_env "THINGIVERSE_ACCESS_TOKEN" "$THINGIVERSE_ACCESS_TOKEN"

# Show what was configured
[[ -n "${GOOGLE_API_KEY:-}" ]]           && step "GOOGLE_API_KEY set" || dim "GOOGLE_API_KEY not set — add to .env later"
[[ -n "${FAL_API_KEY:-}" ]]              && step "FAL_API_KEY set"
[[ -n "${REPLICATE_API_TOKEN:-}" ]]      && step "REPLICATE_API_TOKEN set"
[[ -n "${THINGIVERSE_ACCESS_TOKEN:-}" ]] && step "THINGIVERSE_ACCESS_TOKEN set"

# ── 9. Build skill ────────────────────────────────────────────────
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

# ── 10. Build Docker images ──────────────────────────────────────
section "Building Docker images"

step "Building clarvis:latest (OpenClaw + claw3d CLI)..."
docker build -t clarvis:latest "$SCRIPT_DIR"

if [[ "$WANT_PRINTING" == "true" && "$SLICER_MODE" == "local" ]]; then
  step "Building clarvis:slicer (CuraEngine API)..."
  docker build --platform linux/amd64 \
    -f "$SCRIPT_DIR/curaengine-slicer-api/Dockerfile" \
    -t clarvis:slicer \
    "$SCRIPT_DIR/curaengine-slicer-api"
fi

# ── 11. OpenClaw setup (gateway, channels, auth) ─────────────────
section "OpenClaw Setup"

echo "Now running OpenClaw's setup wizard inside the container."
echo "This will configure your gateway, messaging channels"
echo "(Telegram, Discord, etc.), and authentication."
echo ""

# Pass claw3d env vars so they're available inside the container
OC_ENV_ARGS=()
[[ -n "${GOOGLE_API_KEY:-}" ]]              && OC_ENV_ARGS+=(-e "GOOGLE_API_KEY=${GOOGLE_API_KEY}")
[[ -n "${FAL_API_KEY:-}" ]]                 && OC_ENV_ARGS+=(-e "FAL_API_KEY=${FAL_API_KEY}")
[[ -n "${REPLICATE_API_TOKEN:-}" ]]         && OC_ENV_ARGS+=(-e "REPLICATE_API_TOKEN=${REPLICATE_API_TOKEN}")
[[ -n "${THINGIVERSE_ACCESS_TOKEN:-}" ]]    && OC_ENV_ARGS+=(-e "THINGIVERSE_ACCESS_TOKEN=${THINGIVERSE_ACCESS_TOKEN}")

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

# ── 12. Add claw3d-specific config on top ────────────────────────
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

# ── 13. Start services ───────────────────────────────────────────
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
fi

echo ""
INSTALL_SUMMARY="Installed:"
[[ "$WANT_AI_FORGER" == "true" ]] && INSTALL_SUMMARY="$INSTALL_SUMMARY AI=$AI_PROVIDER"
[[ "$WANT_PRINTING" == "true" ]] && INSTALL_SUMMARY="$INSTALL_SUMMARY | Slicer=$SLICER_MODE | Printer=$PRINTER_BACKEND"
[[ "$WANT_DIRECTORY" == "true" ]] && INSTALL_SUMMARY="$INSTALL_SUMMARY | Directory=$DIRECTORY_PROVIDER"
step "$INSTALL_SUMMARY"

if [[ "$WANT_PRINTING" == "true" ]]; then
  dim "Add printers when ready: claw3d printer add --backend $PRINTER_BACKEND --host <printer-ip>"
fi
[[ -z "${GOOGLE_API_KEY:-}" ]] && dim "Remember to add GOOGLE_API_KEY to .env"
[[ "$WANT_AI_FORGER" == "true" && "$AI_PROVIDER" == "fal" && -z "${FAL_API_KEY:-}" ]] && dim "Remember to add FAL_API_KEY to .env"
[[ "$WANT_DIRECTORY" == "true" && -z "${THINGIVERSE_ACCESS_TOKEN:-}" ]] && dim "Remember to add THINGIVERSE_ACCESS_TOKEN to .env"
echo ""
