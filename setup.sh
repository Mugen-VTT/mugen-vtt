#!/usr/bin/env bash
set -euo pipefail

# Mugen VTT — Cross-Platform Idempotent Setup Script (Linux & macOS)
# Usage: ./setup.sh [options]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ENV_EXAMPLE="$SCRIPT_DIR/.env.example"
ENV_FILE="$SCRIPT_DIR/.env"

NON_INTERACTIVE=false
TUNNEL_ARG=""
RECONFIGURE_TUNNEL=false
REGISTRY_USER="${VTT_REGISTRY_USER:-}"
REGISTRY_TOKEN="${VTT_REGISTRY_TOKEN:-}"
DRY_RUN=false

log_info()  { printf '[setup] %s\n' "$*"; }
log_warn()  { printf '[setup] WARN: %s\n' "$*" >&2; }
log_error() { printf '[setup] ERROR: %s\n' "$*" >&2; }

print_help() {
  cat <<'EOF'
Mugen VTT — Self-Hosted Setup & Upgrade Script

Usage:
  ./setup.sh [options]

Options:
  --non-interactive              Skip all prompts and use defaults or provided flags.
  --tunnel <mode>                Pre-select tunnel mode without prompting.
                                 Modes: none | cloudflared | cloudflared-named |
                                        ngrok | zrok | tailscale | mugen_relay | custom
  --reconfigure-tunnel           Re-run the tunnel picker on an existing .env
                                 without modifying existing secrets.
  --registry-user <user>         Container registry username (or VTT_REGISTRY_USER).
  --registry-token <token>       Container registry token (or VTT_REGISTRY_TOKEN).
  --dry-run                      Generate/update .env and print docker compose commands
                                 without checking or invoking Docker.
  -h, --help                     Show this help message and exit.
EOF
}

validate_tunnel_mode() {
  local mode="$1"
  case "$mode" in
    none|cloudflared|cloudflared-named|ngrok|zrok|tailscale|mugen_relay|custom)
      return 0
      ;;
    *)
      log_error "Invalid --tunnel mode: '$mode'"
      log_error "Valid modes: none, cloudflared, cloudflared-named, ngrok, zrok, tailscale, mugen_relay, custom"
      exit 1
      ;;
  esac
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --non-interactive)
        NON_INTERACTIVE=true
        shift
        ;;
      --tunnel)
        [[ $# -ge 2 ]] || { log_error "--tunnel requires a value"; exit 1; }
        TUNNEL_ARG="$2"
        validate_tunnel_mode "$TUNNEL_ARG"
        shift 2
        ;;
      --tunnel=*)
        TUNNEL_ARG="${1#*=}"
        validate_tunnel_mode "$TUNNEL_ARG"
        shift
        ;;
      --reconfigure-tunnel)
        RECONFIGURE_TUNNEL=true
        shift
        ;;
      --registry-user)
        [[ $# -ge 2 ]] || { log_error "--registry-user requires a value"; exit 1; }
        REGISTRY_USER="$2"
        shift 2
        ;;
      --registry-user=*)
        REGISTRY_USER="${1#*=}"
        shift
        ;;
      --registry-token)
        [[ $# -ge 2 ]] || { log_error "--registry-token requires a value"; exit 1; }
        REGISTRY_TOKEN="$2"
        shift 2
        ;;
      --registry-token=*)
        REGISTRY_TOKEN="${1#*=}"
        shift
        ;;
      --dry-run)
        DRY_RUN=true
        shift
        ;;
      -h|--help)
        print_help
        exit 0
        ;;
      *)
        log_error "Unknown option: $1"
        print_help >&2
        exit 1
        ;;
    esac
  done
}

check_docker() {
  if [[ "$DRY_RUN" == true ]]; then
    return 0
  fi

  if ! command -v docker >/dev/null 2>&1; then
    log_error "Docker is not installed or not in PATH."
    log_error "Install Docker Desktop or Docker Engine: https://docs.docker.com/get-docker/"
    exit 1
  fi

  if ! docker compose version >/dev/null 2>&1; then
    log_error "Docker Compose v2 ('docker compose') is not available."
    log_error "Upgrade Docker or install the Compose plugin: https://docs.docker.com/compose/install/"
    exit 1
  fi

  if ! docker info >/dev/null 2>&1; then
    log_error "Cannot connect to the Docker daemon. Is Docker running?"
    exit 1
  fi
}

generate_hex_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 32
  else
    od -An -tx1 -N32 /dev/urandom | tr -d ' \n'
    printf '\n'
  fi
}

get_env_val() {
  local file="$1"
  local key="$2"
  [[ -f "$file" ]] || return 0
  awk -v k="$key" '
    $0 ~ "^" k "=" {
      sub("^" k "=", "", $0)
      sub(/\r$/, "", $0)
      val = $0
    }
    END { print val }
  ' "$file"
}

set_env_val() {
  local file="$1"
  local key="$2"
  local val="$3"
  local tmp_file
  tmp_file="$(mktemp "${file}.tmp.XXXXXX")"

  ENV_KEY="$key" ENV_VAL="$val" awk '
    BEGIN {
      k = ENVIRON["ENV_KEY"]
      v = ENVIRON["ENV_VAL"]
      found_active = 0
    }
    {
      line = $0
      sub(/\r$/, "", line)
      lines[NR] = line
      if (line ~ "^" k "=") {
        found_active = 1
      }
    }
    END {
      replaced = 0
      for (i = 1; i <= NR; i++) {
        line = lines[i]
        if (found_active) {
          if (!replaced && line ~ "^" k "=") {
            print k "=" v
            replaced = 1
          } else {
            print line
          }
        } else {
          if (!replaced && line ~ "^#[[:space:]]*" k "=") {
            print k "=" v
            replaced = 1
          } else {
            print line
          }
        }
      }
      if (!replaced) {
        print k "=" v
      }
    }
  ' "$file" > "$tmp_file"

  chmod 600 "$tmp_file"
  mv "$tmp_file" "$file"
}

replace_all_placeholders() {
  local file="$1"
  local keys
  keys="$(awk -F= '/^[A-Za-z_][A-Za-z0-9_]*=CHANGE_ME_/ { print $1 }' "$file")"
  local key secret
  for key in $keys; do
    secret="$(generate_hex_secret)"
    set_env_val "$file" "$key" "$secret"
  done
}

prompt_value() {
  local prompt_text="$1"
  local default_val="${2:-}"
  local reply=""
  if [[ -n "$default_val" ]]; then
    read -r -p "$prompt_text [$default_val]: " reply || true
    printf '%s' "${reply:-$default_val}"
  else
    read -r -p "$prompt_text: " reply || true
    printf '%s' "$reply"
  fi
}

prompt_secret() {
  local prompt_text="$1"
  local reply=""
  read -rs -p "$prompt_text: " reply || true
  printf '\n' >&2
  printf '%s' "$reply"
}

apply_tunnel_mode() {
  local mode="$1"

  case "$mode" in
    none)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" ""
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "none"
      log_info "Configured remote access: LAN-only (no tunnel)."
      ;;

    cloudflared)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" "tunnel-cloudflare"
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "cloudflared"
      set_env_val "$ENV_FILE" "CLOUDFLARE_TUNNEL_TOKEN" ""
      set_env_val "$ENV_FILE" "CLOUDFLARE_PUBLIC_URL" ""
      log_info "Configured remote access: Cloudflare Quick Tunnel (zero account)."
      ;;

    cloudflared-named)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" "tunnel-cloudflare"
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "cloudflared"
      if [[ "$NON_INTERACTIVE" == false ]]; then
        local cf_token cf_url
        cf_token="$(prompt_secret "Cloudflare Tunnel Token (CLOUDFLARE_TUNNEL_TOKEN)")"
        cf_url="$(prompt_value "Cloudflare Public URL (e.g. https://vtt.example.com)" "$(get_env_val "$ENV_FILE" "CLOUDFLARE_PUBLIC_URL")")"
        [[ -n "$cf_token" ]] && set_env_val "$ENV_FILE" "CLOUDFLARE_TUNNEL_TOKEN" "$cf_token"
        [[ -n "$cf_url" ]] && set_env_val "$ENV_FILE" "CLOUDFLARE_PUBLIC_URL" "$cf_url"
      fi
      log_info "Configured remote access: Cloudflare Named Tunnel."
      ;;

    ngrok)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" "tunnel-ngrok"
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "ngrok"
      if [[ "$NON_INTERACTIVE" == false ]]; then
        local ngrok_token ngrok_domain
        ngrok_token="$(prompt_secret "ngrok Authtoken (NGROK_AUTHTOKEN)")"
        ngrok_domain="$(prompt_value "Optional static ngrok domain (NGROK_DOMAIN, leave blank for ephemeral)" "$(get_env_val "$ENV_FILE" "NGROK_DOMAIN")")"
        [[ -n "$ngrok_token" ]] && set_env_val "$ENV_FILE" "NGROK_AUTHTOKEN" "$ngrok_token"
        set_env_val "$ENV_FILE" "NGROK_DOMAIN" "$ngrok_domain"
      fi
      log_info "Configured remote access: ngrok."
      ;;

    zrok)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" "tunnel-zrok"
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "zrok"
      if [[ "$NON_INTERACTIVE" == false ]]; then
        local zrok_token zrok_name
        zrok_token="$(prompt_secret "zrok Enable Token (ZROK_ENABLE_TOKEN)")"
        zrok_name="$(prompt_value "Optional reserved zrok unique name (ZROK_UNIQUE_NAME, leave blank for ephemeral)" "$(get_env_val "$ENV_FILE" "ZROK_UNIQUE_NAME")")"
        [[ -n "$zrok_token" ]] && set_env_val "$ENV_FILE" "ZROK_ENABLE_TOKEN" "$zrok_token"
        set_env_val "$ENV_FILE" "ZROK_UNIQUE_NAME" "$zrok_name"
      fi
      log_info "Configured remote access: zrok."
      ;;

    tailscale)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" "tunnel-tailscale"
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "tailscale"
      if [[ "$NON_INTERACTIVE" == false ]]; then
        local ts_key ts_url ts_funnel
        ts_key="$(prompt_secret "Tailscale Auth Key (TS_AUTHKEY)")"
        ts_url="$(prompt_value "Tailscale Public URL (e.g. https://mugen-vtt.tailnet.ts.net)" "$(get_env_val "$ENV_FILE" "TS_PUBLIC_URL")")"
        ts_funnel="$(prompt_value "Enable Tailscale Funnel for public internet access? (true/false)" "$(get_env_val "$ENV_FILE" "TS_FUNNEL")")"
        ts_funnel="${ts_funnel:-true}"
        [[ -n "$ts_key" ]] && set_env_val "$ENV_FILE" "TS_AUTHKEY" "$ts_key"
        [[ -n "$ts_url" ]] && set_env_val "$ENV_FILE" "TS_PUBLIC_URL" "$ts_url"
        set_env_val "$ENV_FILE" "TS_FUNNEL" "$ts_funnel"
      fi
      log_info "Configured remote access: Tailscale."
      ;;

    mugen_relay)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" "tunnel-relay"
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "mugen_relay"
      if [[ "$NON_INTERACTIVE" == false ]]; then
        local relay_url relay_pub relay_secret
        relay_url="$(prompt_value "Mugen Relay WebSocket URL (e.g. wss://relay.example.com/tunnel)" "$(get_env_val "$ENV_FILE" "RELAY_URL")")"
        relay_pub="$(prompt_value "Mugen Relay Public URL (e.g. https://relay.example.com)" "$(get_env_val "$ENV_FILE" "RELAY_PUBLIC_URL")")"
        relay_secret="$(prompt_secret "Mugen Relay Tunnel Secret (RELAY_TUNNEL_SECRET)")"
        [[ -n "$relay_url" ]] && set_env_val "$ENV_FILE" "RELAY_URL" "$relay_url"
        [[ -n "$relay_pub" ]] && set_env_val "$ENV_FILE" "RELAY_PUBLIC_URL" "$relay_pub"
        [[ -n "$relay_secret" ]] && set_env_val "$ENV_FILE" "RELAY_TUNNEL_SECRET" "$relay_secret"
      fi
      log_info "Configured remote access: Mugen Relay."
      ;;

    custom)
      set_env_val "$ENV_FILE" "COMPOSE_PROFILES" ""
      set_env_val "$ENV_FILE" "TUNNEL_PROVIDER" "custom"
      if [[ "$NON_INTERACTIVE" == false ]]; then
        local pub_host
        pub_host="$(prompt_value "Public hostname or IP for reverse proxy (VTT_PUBLIC_HOST)" "$(get_env_val "$ENV_FILE" "VTT_PUBLIC_HOST")")"
        set_env_val "$ENV_FILE" "VTT_PUBLIC_HOST" "$pub_host"
      fi
      log_info "Configured remote access: Custom Reverse Proxy."
      ;;
  esac
}

run_tunnel_picker() {
  if [[ -n "$TUNNEL_ARG" ]]; then
    apply_tunnel_mode "$TUNNEL_ARG"
    return 0
  fi

  if [[ "$NON_INTERACTIVE" == true ]]; then
    apply_tunnel_mode "none"
    return 0
  fi

  cat <<'EOF'

How will players connect to your Mugen VTT table?
  1) LAN-only (no tunnel) [default]
  2) Cloudflare Quick Tunnel (zero account, ephemeral *.trycloudflare.com URL)
  3) Cloudflare Named Tunnel (custom domain via CLOUDFLARE_TUNNEL_TOKEN)
  4) ngrok (free account, ephemeral or static *.ngrok-free.app domain)
  5) zrok (open-source tunnel via ZROK_ENABLE_TOKEN)
  6) Tailscale (private tailnet or public Tailscale Funnel)
  7) Mugen Relay (self-hosted relay server, e.g. CapRover)
  8) Custom Reverse Proxy (Caddy, Nginx, Traefik, etc.)
EOF

  local choice=""
  read -r -p "Select an option [1-8] (default: 1): " choice || true
  choice="${choice:-1}"

  case "$choice" in
    1) apply_tunnel_mode "none" ;;
    2) apply_tunnel_mode "cloudflared" ;;
    3) apply_tunnel_mode "cloudflared-named" ;;
    4) apply_tunnel_mode "ngrok" ;;
    5) apply_tunnel_mode "zrok" ;;
    6) apply_tunnel_mode "tailscale" ;;
    7) apply_tunnel_mode "mugen_relay" ;;
    8) apply_tunnel_mode "custom" ;;
    *)
      log_warn "Unrecognized selection '$choice'; defaulting to 1 (LAN-only)."
      apply_tunnel_mode "none"
      ;;
  esac
}

bootstrap_env() {
  if [[ ! -f "$ENV_FILE" ]]; then
    if [[ ! -f "$ENV_EXAMPLE" ]]; then
      log_error "Missing $ENV_EXAMPLE. Cannot initialize .env."
      exit 1
    fi

    log_info "First-time setup: creating .env from .env.example..."
    cp "$ENV_EXAMPLE" "$ENV_FILE"
    chmod 600 "$ENV_FILE"

    log_info "Generating cryptographically random secrets..."
    replace_all_placeholders "$ENV_FILE"

    run_tunnel_picker
  else
    chmod 600 "$ENV_FILE"
    log_info "Existing .env detected; preserving secrets and configuration."

    if [[ -f "$ENV_EXAMPLE" ]]; then
      local current_ver example_ver
      current_ver="$(get_env_val "$ENV_FILE" "VTT_VERSION")"
      example_ver="$(get_env_val "$ENV_EXAMPLE" "VTT_VERSION")"

      if [[ -n "$example_ver" && "$current_ver" != "$example_ver" ]]; then
        if [[ "$NON_INTERACTIVE" == true ]]; then
          set_env_val "$ENV_FILE" "VTT_VERSION" "$example_ver"
          log_info "Updated VTT_VERSION: ${current_ver:-<unset>} -> ${example_ver}"
        else
          local answer=""
          read -r -p "Update VTT_VERSION in .env from '${current_ver:-<unset>}' to '${example_ver}'? [Y/n]: " answer || true
          answer="${answer:-Y}"
          if [[ "$answer" =~ ^[Yy]$ ]]; then
            set_env_val "$ENV_FILE" "VTT_VERSION" "$example_ver"
            log_info "Updated VTT_VERSION to ${example_ver}."
          fi
        fi
      fi
    fi

    if [[ "$RECONFIGURE_TUNNEL" == true ]]; then
      run_tunnel_picker
    fi
  fi
}

get_registry_host() {
  local reg
  reg="$(get_env_val "$ENV_FILE" "VTT_IMAGE_REGISTRY")"
  reg="${reg:-ghcr.io/mugen-vtt}"
  printf '%s' "${reg%%/*}"
}

docker_login_silent() {
  local host="$1"
  local user="$2"
  local token="$3"
  local login_user="${user:-token}"

  if [[ "$DRY_RUN" == true ]]; then
    log_info "[dry-run] docker login ${host} -u ${login_user} --password-stdin"
    return 0
  fi

  log_info "Authenticating with container registry ${host}..."
  if ! printf '%s' "$token" | docker login "$host" -u "$login_user" --password-stdin >/dev/null; then
    log_error "docker login to ${host} failed."
    exit 1
  fi
}

pull_and_start() {
  local reg_host
  reg_host="$(get_registry_host)"

  if [[ -n "$REGISTRY_TOKEN" ]]; then
    docker_login_silent "$reg_host" "$REGISTRY_USER" "$REGISTRY_TOKEN"
  fi

  if [[ "$DRY_RUN" == true ]]; then
    log_info "[dry-run] docker compose pull"
    log_info "[dry-run] docker compose up -d"
    return 0
  fi

  log_info "Pulling container images..."
  local pull_err_file
  pull_err_file="$(mktemp)"

  if ! docker compose pull 2>&1 | tee "$pull_err_file"; then
    if [[ "$NON_INTERACTIVE" == false ]] && grep -qiE 'unauthorized|denied|authentication required|no basic auth credentials' "$pull_err_file"; then
      rm -f "$pull_err_file"
      log_warn "Image pull requires authentication for ${reg_host} (private/beta channel)."
      local prompt_user prompt_token
      prompt_user="$(prompt_value "Registry username (e.g. GitHub username)" "$REGISTRY_USER")"
      prompt_token="$(prompt_secret "Read-only registry token (PAT)")"

      if [[ -z "$prompt_token" ]]; then
        log_error "No registry token provided; aborting pull."
        exit 1
      fi

      docker_login_silent "$reg_host" "$prompt_user" "$prompt_token"
      log_info "Retrying docker compose pull..."
      docker compose pull
    else
      rm -f "$pull_err_file"
      log_error "docker compose pull failed."
      exit 1
    fi
  else
    rm -f "$pull_err_file"
  fi

  log_info "Starting Mugen VTT services..."
  docker compose up -d
}

detect_lan_ip() {
  local ip=""
  if command -v ip >/dev/null 2>&1; then
    ip="$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
  fi
  if [[ -z "$ip" ]] && command -v hostname >/dev/null 2>&1; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  fi
  if [[ -z "$ip" ]] && command -v ipconfig >/dev/null 2>&1; then
    ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
  fi
  printf '%s' "${ip:-localhost}"
}

print_summary() {
  local web_port lan_ip tunnel_provider
  web_port="$(get_env_val "$ENV_FILE" "VTT_WEB_PORT")"
  web_port="${web_port:-8088}"
  lan_ip="$(detect_lan_ip)"
  tunnel_provider="$(get_env_val "$ENV_FILE" "TUNNEL_PROVIDER")"
  tunnel_provider="${tunnel_provider:-none}"

  printf '\n'
  log_info "Mugen VTT setup complete!"
  printf '  Local URL:  http://localhost:%s\n' "$web_port"
  printf '  LAN URL:    http://%s:%s\n' "$lan_ip" "$web_port"

  if [[ "$tunnel_provider" != "none" && -n "$tunnel_provider" ]]; then
    printf '  Tunnel:     %s\n' "$tunnel_provider"
    printf '  Next Step:  Open Campaign Access & Invites -> Remote Access -> Go Live\n'
  fi
  printf '\n'
}

main() {
  parse_args "$@"
  check_docker
  bootstrap_env
  pull_and_start
  print_summary
}

main "$@"
