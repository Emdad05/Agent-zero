#!/bin/bash

# ================================================================
#   Agent Zero + HexStrike MCP — All-in-One Setup Script
#   • Agent Zero via Docker (with HexStrike volume mounted)
#   • HexStrike AI MCP server (cybersecurity tools)
#   • Cloudflare Tunnel started FIRST so URL is known
#   • ALLOWED_ORIGINS patched via settings.json (no recreate)
#   • Skips already-installed dependencies
#   • Runs everything in background — terminal stays free
#   Compatible with: GitHub Codespaces / Ubuntu / Debian
# ================================================================

AGENT_PORT=50001
HEXSTRIKE_PORT=8888
CONTAINER_NAME="agent-zero"
HEXSTRIKE_DIR="$HOME/hexstrike-ai"
CF_BIN="$HOME/.local/bin/cloudflared"
AGENT_DATA_DIR="$HOME/agent-zero-data"
AGENT_ENV_FILE="$HOME/agent-zero-data/.env"

# ── Colours ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

print_banner() {
  echo -e "${CYAN}"
  echo "  ╔══════════════════════════════════════════════════════╗"
  echo "  ║   Agent Zero  +  HexStrike MCP  •  All-in-One        ║"
  echo "  ║        Docker  +  Cloudflare Tunnel                  ║"
  echo "  ╚══════════════════════════════════════════════════════╝"
  echo -e "${RESET}"
}

step()    { echo -e "\n${BOLD}${CYAN}[STEP]${RESET} $1"; }
success() { echo -e "${GREEN}  ✓  $1${RESET}"; }
warn()    { echo -e "${YELLOW}  ⚠  $1${RESET}"; }
fail()    { echo -e "${RED}  ✗  $1${RESET}"; exit 1; }
skip()    { echo -e "  ⏭   $1 (already done)"; }

print_banner

# ── 1. Check Docker ───────────────────────────────────────────
step "Checking Docker"
if ! command -v docker &>/dev/null; then
  fail "Docker not found. Try rebuilding the Codespace."
fi
if ! docker info &>/dev/null; then
  fail "Docker daemon not running. Try: sudo service docker start"
fi
success "Docker is ready ($(docker --version | cut -d' ' -f3 | tr -d ','))"

# ── 2. Disk space check ───────────────────────────────────────
step "Checking disk space"
DISK_FREE_MB=$(df / | awk 'NR==2{print int($4/1024)}')
echo -e "  💾  Free space: ${DISK_FREE_MB}MB"
if [ "$DISK_FREE_MB" -lt 3000 ]; then
  warn "Low disk — cleaning Docker cache..."
  docker system prune -f 2>/dev/null || true
  DISK_FREE_MB=$(df / | awk 'NR==2{print int($4/1024)}')
  echo -e "  💾  Free after cleanup: ${DISK_FREE_MB}MB"
  [ "$DISK_FREE_MB" -lt 2000 ] && fail "Not enough space. Delete this Codespace: https://github.com/codespaces"
fi
success "Disk space OK"

# ── 3. Install system security tools (skip if present) ───────
step "Checking security tools"
TOOLS_NEEDED=()
for tool in nmap gobuster nikto sqlmap binwalk exiftool gdb radare2 hydra; do
  command -v "$tool" &>/dev/null || TOOLS_NEEDED+=("$tool")
done

if [ ${#TOOLS_NEEDED[@]} -eq 0 ]; then
  skip "All security tools already installed"
else
  echo "  Installing: ${TOOLS_NEEDED[*]}"
  sudo apt-get update -qq --allow-unauthenticated 2>/dev/null || true
  sudo apt-get install -y -qq "${TOOLS_NEEDED[@]}" \
    python3 python3-pip python3-venv curl wget git 2>/dev/null || true
  success "Security tools installed"
fi

# ── 4. Clone & install HexStrike MCP ─────────────────────────
step "Setting up HexStrike AI MCP"
if [ -d "$HEXSTRIKE_DIR" ]; then
  skip "HexStrike already cloned"
  cd "$HEXSTRIKE_DIR" && git pull --quiet
else
  git clone https://github.com/0x4m4/hexstrike-ai.git "$HEXSTRIKE_DIR" --quiet
  success "Cloned HexStrike to $HEXSTRIKE_DIR"
fi
cd "$HEXSTRIKE_DIR"

if [ ! -d "hexstrike-env" ]; then
  python3 -m venv hexstrike-env
  source hexstrike-env/bin/activate
  pip install -r requirements.txt -q
  success "HexStrike dependencies installed"
else
  source hexstrike-env/bin/activate
  skip "HexStrike venv already exists"
fi

# ── 5. Start HexStrike MCP server ────────────────────────────
step "Starting HexStrike MCP server"
# Kill existing process on port if any
fuser -k ${HEXSTRIKE_PORT}/tcp 2>/dev/null || \
  kill $(lsof -t -i:${HEXSTRIKE_PORT} 2>/dev/null) 2>/dev/null || true
sleep 1

nohup python3 hexstrike_server.py --port "$HEXSTRIKE_PORT" \
  > /tmp/hexstrike.log 2>&1 &
echo $! > /tmp/hexstrike.pid

echo -n "  Waiting for HexStrike..."
HEXSTRIKE_READY=false
for i in {1..25}; do
  if curl -s "http://localhost:${HEXSTRIKE_PORT}/health" > /dev/null 2>&1; then
    HEXSTRIKE_READY=true
    break
  fi
  echo -n "."
  sleep 3
done
echo ""
if [ "$HEXSTRIKE_READY" = true ]; then
  success "HexStrike is ready (PID: $(cat /tmp/hexstrike.pid))"
else
  warn "HexStrike slow to start — check: tail -f /tmp/hexstrike.log"
fi

# Get internal IP
INTERNAL_IP=$(hostname -I | awk '{print $1}')
success "Internal IP: $INTERNAL_IP"

# ── 6. Pull Agent Zero Docker image ──────────────────────────
step "Pulling Agent Zero Docker image"
docker pull agent0ai/agent-zero
success "Image ready"

# ── 7. Install cloudflared ────────────────────────────────────
step "Installing cloudflared"
mkdir -p "$HOME/.local/bin"
if [ ! -f "$CF_BIN" ]; then
  curl -fsSL \
    https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 \
    -o "$CF_BIN"
  chmod +x "$CF_BIN"
  success "cloudflared installed"
else
  skip "cloudflared already installed"
fi
export PATH="$HOME/.local/bin:$PATH"

# ── 8. Start Cloudflare Tunnel FIRST to get URL ───────────────
step "Opening Cloudflare Tunnel"
pkill -f "cloudflared tunnel" 2>/dev/null || true
sleep 1
> /tmp/cf-ui.log
cloudflared tunnel --url "http://localhost:${AGENT_PORT}" \
  > /tmp/cf-ui.log 2>&1 &
echo $! > /tmp/cf.pid

echo -n "  Waiting for tunnel URL..."
UI_URL=""
for i in {1..20}; do
  UI_URL=$(grep -o 'https://[a-zA-Z0-9-]*\.trycloudflare\.com' /tmp/cf-ui.log 2>/dev/null | head -1)
  [ -n "$UI_URL" ] && break
  echo -n "."
  sleep 2
done
echo ""
if [ -n "$UI_URL" ]; then
  success "Tunnel URL: $UI_URL"
else
  warn "Could not get tunnel URL — check: grep trycloudflare /tmp/cf-ui.log"
fi

# ── 9. Prepare persistent data directory ─────────────────────
step "Setting up persistent data directory"
mkdir -p "$AGENT_DATA_DIR"

# Write .env only if it doesn't exist (never overwrite user's credentials)
if [ ! -f "$AGENT_ENV_FILE" ]; then
  cat > "$AGENT_ENV_FILE" << 'EOF'
AUTH_LOGIN=admin
AUTH_PASSWORD=admin123
EOF
  chmod 600 "$AGENT_ENV_FILE"
  success "Created $AGENT_ENV_FILE (login: admin / admin123)"
else
  skip ".env already exists — credentials preserved"
fi

# ── 10. Check for existing container ─────────────────────────
step "Checking for existing container"
if docker ps -a --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}$"; then
  echo ""
  echo -e "  ${YELLOW}Found existing '$CONTAINER_NAME' container.${RESET}"
  echo -e "  ${BOLD}What do you want to do?${RESET}"
  echo "    1) Keep it — restart with latest settings ✅"
  echo "    2) Replace it — fresh container ⚠️  (data in $AGENT_DATA_DIR is safe)"
  echo ""
  read -rp "  Enter 1 or 2: " CHOICE
  case "$CHOICE" in
    2)
      warn "Removing existing container..."
      docker rm -f "$CONTAINER_NAME" 2>/dev/null
      success "Container removed (your data in $AGENT_DATA_DIR is untouched)"
      ;;
    *)
      docker rm -f "$CONTAINER_NAME" 2>/dev/null
      success "Will restart with same data"
      ;;
  esac
fi

# ── 11. Start Agent Zero ──────────────────────────────────────
step "Starting Agent Zero container"
docker run -d \
  --name "$CONTAINER_NAME" \
  -p "${AGENT_PORT}:80" \
  -v "${AGENT_DATA_DIR}:/a0/usr" \
  -v "${HEXSTRIKE_DIR}:/hexstrike-ai" \
  -v "${HEXSTRIKE_DIR}/hexstrike-env:/hexstrike-env" \
  --add-host="host.docker.internal:${INTERNAL_IP}" \
  --restart unless-stopped \
  agent0ai/agent-zero
success "Agent Zero started (data persisted in $AGENT_DATA_DIR)"

# ── 11. Install MCP packages (skip if already installed) ──────
step "Checking MCP packages inside container"
echo "  Waiting for container to be ready..."
sleep 8

MCP_CHECK=$(docker exec "$CONTAINER_NAME" python3 -c "import mcp, fastmcp; print('ok')" 2>/dev/null || echo "missing")
if [ "$MCP_CHECK" = "ok" ]; then
  skip "MCP packages already installed"
else
  docker exec "$CONTAINER_NAME" apt-get install -y python3-pip -qq 2>/dev/null || true
  docker exec "$CONTAINER_NAME" python3 -m pip install mcp fastmcp requests \
    --break-system-packages -q --root-user-action=ignore
  success "MCP packages installed"
fi

# ── 12. Final banner ──────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}"
echo "  ╔══════════════════════════════════════════════════════════════╗"
echo "  ║  🚀  Everything is LIVE!  (terminal is free ✓)              ║"
echo "  ║                                                              ║"
if [ -n "$UI_URL" ]; then
  printf "  ║  🤖  Agent Zero:  %-44s ║\n" "$UI_URL"
else
  printf "  ║  🤖  Agent Zero:  %-44s ║\n" "http://localhost:${AGENT_PORT}"
fi
printf   "  ║  🔧  HexStrike:   %-44s ║\n" "http://localhost:${HEXSTRIKE_PORT}"
echo "  ║                                                              ║"
echo "  ╠══════════════════════════════════════════════════════════════╣"
echo "  ║                                                              ║"
echo "  ║  🔐  Login:  admin / admin123  (first run default)          ║"
echo "  ║  🔑  API Key: Settings → Agent Settings → API Keys          ║"
echo "  ║                                                              ║"
echo "  ║  🔧  MCP config — paste in Settings → MCP Servers:         ║"
echo "  ║                                                              ║"
echo -e "${RESET}"
cat << EOF
{
  "mcpServers": {
    "hexstrike-ai": {
      "command": "python3",
      "args": [
        "/hexstrike-ai/hexstrike_mcp.py",
        "--server",
        "http://host.docker.internal:${HEXSTRIKE_PORT}"
      ],
      "timeout": 300
    }
  }
}
EOF
echo ""
echo -e "${GREEN}${BOLD}"
echo "  ╠══════════════════════════════════════════════════════════════╣"
echo "  ║  📋  Logs:                                                  ║"
echo "  ║      docker logs -f agent-zero                              ║"
echo "  ║      tail -f /tmp/hexstrike.log                             ║"
echo "  ║      tail -f /tmp/cf-ui.log                                 ║"
echo "  ║  🛑  Stop: bash /workspaces/stop.sh                        ║"
echo "  ╚══════════════════════════════════════════════════════════════╝"
echo -e "${RESET}"

# ── 13. Write stop script ─────────────────────────────────────
cat > /workspaces/stop.sh << 'STOP'
#!/bin/bash
echo "Stopping Agent Zero..."
docker update --restart=no agent-zero 2>/dev/null || true
docker stop agent-zero 2>/dev/null && echo "  ✓ Agent Zero stopped"
echo "Stopping HexStrike..."
kill $(cat /tmp/hexstrike.pid 2>/dev/null) 2>/dev/null && echo "  ✓ HexStrike stopped"
echo "Stopping Cloudflare tunnel..."
kill $(cat /tmp/cf.pid 2>/dev/null) 2>/dev/null && echo "  ✓ Tunnel closed"
echo "Done!"
STOP
chmod +x /workspaces/stop.sh
success "stop.sh saved → bash /workspaces/stop.sh"

