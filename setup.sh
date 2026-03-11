#!/usr/bin/env bash
# Clarvis AI — One-command setup for the open-source 3D printing assistant.
#
# Thin orchestrator that:
#   1. Builds Docker images
#   2. Runs OpenClaw's onboarding (gateway, channels, auth — their stuff)
#   3. Runs claw3d's onboarding (capabilities, providers, API keys — our stuff)
#   4. Starts all services
#
# Usage:
#   git clone --recursive https://github.com/makermate/clarvis-ai.git
#   cd clarvis-ai
#   ./setup.sh
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# ── UI helpers ──────────────────────────────────────────────────────
section() { echo ""; echo "▸ $1"; echo ""; }
step()    { echo "  $1"; }
dim()     { echo "  $1"; }
is_interactive() { [[ -t 0 ]]; }

# ── Pre-flight checks ──────────────────────────────────────────────
if ! command -v docker >/dev/null 2>&1; then
  echo "Error: Docker is required. Install it from https://docs.docker.com/get-docker/" >&2
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Error: Docker Compose V2 is required. Update Docker Desktop or install the compose plugin." >&2
  exit 1
fi

for sub in claw3d claw3d-skill curaengine-slicer-api; do
  if [[ ! -d "$SCRIPT_DIR/$sub" ]] || [[ -z "$(ls -A "$SCRIPT_DIR/$sub" 2>/dev/null)" ]]; then
    echo "Submodule '$sub' is missing or empty." >&2
    echo "Run: git submodule update --init --recursive" >&2
    exit 1
  fi
done

echo ""
echo "╭──────────────────────────────────────────────────────────╮"
echo "│  Clarvis AI — Open-source 3D printing assistant setup    │"
echo "╰──────────────────────────────────────────────────────────╯"

# ── 1. Build Docker images ────────────────────────────────────────
section "Building Docker images"

step "Building clarvis:latest (OpenClaw + claw3d CLI)..."
docker build --progress=plain -t clarvis:latest "$SCRIPT_DIR"

step "Building clarvis:slicer (CuraEngine API)..."
step "(This may take a while on first run — CuraEngine builds under emulation)"
docker build --progress=plain --platform linux/amd64 \
  -f "$SCRIPT_DIR/curaengine-slicer-api/Dockerfile" \
  -t clarvis:slicer \
  "$SCRIPT_DIR/curaengine-slicer-api"

# ── 2. OpenClaw onboarding (gateway, channels, auth) ─────────────
section "OpenClaw Setup"

echo "Running OpenClaw's setup wizard inside the container."
echo "This configures your gateway, messaging channels"
echo "(Telegram, Discord, etc.), and authentication."
echo ""
echo "┌─────────────────────────────────────────────────────────┐"
echo "│  Recommended settings:                                  │"
echo "│                                                         │"
echo "│  • DM policy → select \"open\"                           │"
echo "│    (allows your bot to respond to messages directly)    │"
echo "│                                                         │"
echo "│  • Group policy → select \"open\"                        │"
echo "│    (allows your bot to respond in group chats)          │"
echo "│                                                         │"
echo "│  If unsure about other options, keep the defaults.      │"
echo "│  Clarvis will adjust remaining settings automatically.  │"
echo "└─────────────────────────────────────────────────────────┘"
echo ""

if is_interactive; then
  docker compose run --rm -it \
    gateway \
    node dist/index.js config
else
  echo "  Non-interactive mode — skipping OpenClaw wizard."
  echo "  Run later: docker compose run --rm -it gateway node dist/index.js config"
fi

# ── 3. claw3d onboarding (capabilities, providers, API keys) ─────
section "claw3d Setup"

echo "Now configuring 3D printing capabilities."
echo ""

# The claw3d setup script handles:
#   - Capabilities (AI creation, search, slice/print)
#   - AI provider (FAL / Replicate / Local)
#   - Slicer (Local CuraEngine / Cloud)
#   - Printer backend (Moonraker / PrusaLink)
#   - Directory provider (Thingiverse / Printables)
#   - Agent model (Gemini 2.5 Flash)
#   - API keys for each selected provider
#   - Skill building + installation
#   - openclaw.json config (model, skills, media limits)
#
# We source it adapted for the clarvis-ai context (different paths,
# image names, and env file location).

ENV_FILE="$SCRIPT_DIR/.env"
CONFIG_DIR="${OPENCLAW_CONFIG_DIR:-$HOME/.clarvis}"

# Source claw3d's interactive onboarding (capabilities → providers → keys)
# We inline the relevant sections here since the original script assumes
# a different directory layout (standalone openclaw-base).
source "$SCRIPT_DIR/claw3d/scripts/setup-clarvis.sh"

# ── 4. Network access ──────────────────────────────────────────
section "Network access"

if is_interactive; then
  echo "Who should be able to open the Control UI (web dashboard)?"
  echo ""
  echo "  1) This computer only (localhost) — recommended, most secure"
  echo "  2) Any device on my local network (LAN) — e.g. phone, other PC"
  echo ""
  printf "  Choice [1]: "
  read -r net_choice
  net_choice="${net_choice:-1}"
else
  net_choice="1"
fi

if [[ "$net_choice" == "2" ]]; then
  upsert_env "OPENCLAW_GATEWAY_PORT" "18789"
  step "Control UI: accessible from LAN (port 18789 on all interfaces)"
  step "Note: make sure your router's firewall blocks port 18789 from the internet."
else
  upsert_env "OPENCLAW_GATEWAY_PORT" "127.0.0.1:18789"
  step "Control UI: localhost only (127.0.0.1:18789)"
fi

# ── 5. Start services ────────────────────────────────────────────
section "Starting services"

start_choice="Y"
if is_interactive; then
  printf "  Start Clarvis now? [Y/n]: "
  read -r start_choice
  start_choice="${start_choice:-Y}"
fi

if [[ "$start_choice" =~ ^[Yy] ]]; then
  docker compose up -d

  # Read gateway token from config for the Control UI URL
  GW_TOKEN=""
  if command -v python3 >/dev/null 2>&1 && [[ -f "$CONFIG_DIR/openclaw.json" ]]; then
    GW_TOKEN=$(python3 -c "
import json, sys
try:
    with open('$CONFIG_DIR/openclaw.json') as f:
        print(json.load(f).get('gateway',{}).get('auth',{}).get('token',''))
except: pass
" 2>/dev/null)
  fi

  echo ""
  echo "╭──────────────────────────────────────────────────────────╮"
  echo "│  Clarvis AI is running!                                  │"
  echo "│                                                          │"
  if [[ -n "$GW_TOKEN" ]]; then
  echo "│  Control UI:                                             │"
  echo "│  http://127.0.0.1:18789/?token=$GW_TOKEN"
  else
  echo "│  Control UI:  http://127.0.0.1:18789                     │"
  fi
  echo "│                                                          │"
  echo "│  Logs:        docker compose logs -f gateway             │"
  echo "│  Stop:        docker compose down                        │"
  echo "╰──────────────────────────────────────────────────────────╯"
else
  echo ""
  echo "  To start later:"
  dim "docker compose up -d"
fi
echo ""
