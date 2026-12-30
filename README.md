<p align="center">
  <img src="./assets/logo.png" alt="Mugen VTT" width="128" height="128" />
</p>

<h1 align="center">Mugen VTT</h1>

<p align="center">
  <strong>Boundless Maps. Effortless Play.</strong><br/>
  Self-hosted, system-agnostic Virtual Tabletop with multi-gigapixel tiled maps, 3D dice, tabletop TV display mode, and AI Agent (MCP) support.
</p>

---

## Requirements

- **Docker Engine** + **Docker Compose v2** (`docker compose version`)
  - **Windows 10/11:** Docker Desktop (WSL2)
  - **macOS (Apple Silicon & Intel):** Docker Desktop, OrbStack, or Colima
  - **Linux (x86_64 & ARM64 / Raspberry Pi 4/5):** Docker Engine + Compose plugin
- **Memory:** At least **2 GB** free RAM (**4 GB+** recommended for tiling large 8K+ maps)

All container images are published as multi-architecture (`linux/amd64` + `linux/arm64`) builds at `ghcr.io/mugen-vtt`.

---

## Quickstart (Under 1 Minute)

### Option A — Download the Release `.zip` (No Git Required)
1. Download the latest `mugen-vtt-vX.Y.Z.zip` from the [**Releases**](https://github.com/mugen-vtt/mugen-vtt/releases) page and extract it into a persistent folder (e.g., `~/mugen-vtt` or `C:\mugen-vtt`).
2. Run the setup script from inside that folder:
   - **Linux / macOS:**
     ```bash
     ./setup.sh
     ```
   - **Windows (PowerShell):**
     ```powershell
     .\setup.ps1
     ```
     *(If Windows blocks script execution, run: `powershell -ExecutionPolicy Bypass -File .\setup.ps1`)*
3. Open **Mugen VTT** in your browser:
   - **Web App:** `http://localhost:8088` *(or `http://<your-lan-ip>:8088` from phones/tablets on the same Wi-Fi)*
   - **API / Native Client:** `http://<your-lan-ip>:8080`
   - **AI Agent MCP Endpoint:** `http://localhost:8090/mcp`

### Option B — Clone This Repo
```bash
git clone https://github.com/mugen-vtt/mugen-vtt.git
cd mugen-vtt
./setup.sh   # or .\setup.ps1 on Windows
```

> **What `setup.sh` / `setup.ps1` does:**
> - Generates cryptographically random secrets into `.env` (`POSTGRES_PASSWORD`, `RABBITMQ_PASSWORD`, `JWT_SIGNING_SECRET`, `MINIO_ROOT_PASSWORD`) — never overwrites an existing `.env`.
> - Offers an optional interactive **Remote Access / Tunnel** picker (defaults to **LAN-only**).
> - Pulls the prebuilt images and starts the stack.
> - Supports `--non-interactive`, `--tunnel <mode>`, `--reconfigure-tunnel`, `--registry-token <token>`, and `--dry-run`.

---

## Upgrading (1 Command)

To upgrade to a newer release without losing any campaigns, maps, or tokens:

1. Update `VTT_VERSION` in `.env` (if pinned to a specific version).
2. Run:
   ```bash
   docker compose pull && docker compose up -d
   ```

Database migrations run automatically on startup, and all campaign data persists in Docker volumes.

---

## Private / Beta Channel (GHCR Authentication)

Public stable releases pull anonymously. If you are testing a **private or beta channel** (`VTT_IMAGE_SUFFIX=-beta`), authenticate with a GitHub Personal Access Token (classic) with `read:packages` scope:

- **Via setup script:**
  ```bash
  ./setup.sh --registry-user <github-username> --registry-token ghp_YOUR_TOKEN_HERE
  ```
  ```powershell
  .\setup.ps1 -RegistryUser <github-username> -RegistryToken ghp_YOUR_TOKEN_HERE
  ```
- **Or manually via Docker CLI:**
  ```bash
  echo "ghp_YOUR_TOKEN_HERE" | docker login ghcr.io -u <github-username> --password-stdin
  docker compose pull && docker compose up -d
  ```

---

## Remote Access & Tunnel Modes (Optional)

By default, Mugen VTT runs **100% LAN-only** (`TUNNEL_PROVIDER=none`) with zero tunnel containers. All remote modes default to **Standby** (`TUNNEL_AUTO_LIVE=false`) so your table remains offline to the internet until the GM clicks **Go Live** inside **Campaign Access & Invites**.

You can switch tunnel modes anytime with `./setup.sh --reconfigure-tunnel` (or `.\setup.ps1 -ReconfigureTunnel`), or edit `.env` directly:

| Mode | `TUNNEL_PROVIDER` | `COMPOSE_PROFILES` | Best For |
| :--- | :--- | :--- | :--- |
| **LAN-Only (Default)** | `none` | *(none)* | In-room Wi-Fi & Cast-to-TV |
| **Cloudflare Tunnel** | `cloudflared` | `tunnel-cloudflare` | Free zero-account Quick Tunnel (`*.trycloudflare.com`) or custom Cloudflare domain |
| **ngrok** | `ngrok` | `tunnel-ngrok` | Free permanent static domain (`*.ngrok-free.app`) or ephemeral HTTPS URL |
| **zrok (OpenZiti)** | `zrok` | `tunnel-zrok` | Open-source interstitial-free `*.share.zrok.io` ephemeral or reserved shares |
| **Tailscale** | `tailscale` | `tunnel-tailscale` | Permanent `*.ts.net` public HTTPS (Funnel) or private Tailnet Serve |
| **Mugen Relay** | `mugen_relay` | `tunnel-relay` | Self-hosted CapRover / VPS relay with full ownership & branded Standby page |
| **Custom Proxy** | `custom` | *(none)* | Existing Caddy / Nginx / Traefik proxy in front of `vtt-client-flutter:8081` |

### 1. Cloudflare Tunnel (`cloudflared`)
- **Zero-account Quick Tunnel:** Leave `CLOUDFLARE_TUNNEL_TOKEN` and `CLOUDFLARE_PUBLIC_URL` blank — Mugen auto-discovers the `https://*.trycloudflare.com` URL and shows it in your Share Card.
- **Named Tunnel (custom domain):** Point your Cloudflare Zero Trust tunnel route to `http://vtt-client-flutter:8081` and set both variables.
```env
COMPOSE_PROFILES=tunnel-cloudflare
TUNNEL_PROVIDER=cloudflared
CLOUDFLARE_TUNNEL_TOKEN=
CLOUDFLARE_PUBLIC_URL=
```

### 2. ngrok (`ngrok`)
- Leave `NGROK_DOMAIN` blank for an ephemeral URL, or set your free static `*.ngrok-free.app` domain:
```env
COMPOSE_PROFILES=tunnel-ngrok
TUNNEL_PROVIDER=ngrok
NGROK_AUTHTOKEN=CHANGE_ME_NGROK_AUTHTOKEN
NGROK_DOMAIN=
```

### 3. zrok (`zrok`)
- Leave `ZROK_UNIQUE_NAME` blank for an ephemeral public share, or set a reserved share name:
```env
COMPOSE_PROFILES=tunnel-zrok
TUNNEL_PROVIDER=zrok
ZROK_ENABLE_TOKEN=CHANGE_ME_ZROK_ENABLE_TOKEN
ZROK_UNIQUE_NAME=
```

### 4. Tailscale (`tailscale`)
- Set `TS_FUNNEL=true` for public HTTPS or `TS_FUNNEL=false` for private Tailnet-only access:
```env
COMPOSE_PROFILES=tunnel-tailscale
TUNNEL_PROVIDER=tailscale
TS_AUTHKEY=tskey-auth-CHANGE_ME
TS_HOSTNAME=mugen-vtt
TS_FUNNEL=true
TS_PUBLIC_URL=https://mugen-vtt.your-tailnet.ts.net
```

### 5. Mugen Relay (`mugen_relay`) — 1-Step CapRover Deploy
Deploy the lightweight Go relay on CapRover directly from GHCR (no source code or `.tar` build required):
1. In CapRover, create an app (e.g., `mugen-relay`).
2. Under **HTTP Settings**, set **Container HTTP Port** to `8080` and enable **HTTPS** + **Websocket Support**.
3. Under **App Configs**, set `RELAY_TUNNEL_SECRET` to a random 32+ byte secret (`openssl rand -hex 32`).
4. Under **Deployment → Deploy via ImageName**, enter `ghcr.io/mugen-vtt/mugen-vtt-relay:v1.0.0` and click **Deploy Now**.
5. Configure your home `.env`:
```env
COMPOSE_PROFILES=tunnel-relay
TUNNEL_PROVIDER=mugen_relay
RELAY_URL=wss://mugen-relay.your-domain.com
RELAY_PUBLIC_URL=https://mugen-relay.your-domain.com
RELAY_TUNNEL_SECRET=<same-secret-as-caprover>
RELAY_SLUG=
```

### 6. Custom Reverse Proxy (`custom`)
Point Caddy, Nginx, or Traefik to `vtt-client-flutter:8081` (or inject `X-Mugen-Tunneled: 1`) and set:
```env
TUNNEL_PROVIDER=custom
VTT_PUBLIC_HOST=https://vtt.your-domain.com
```

---

## AI Agent (MCP) Integration

Mugen VTT includes a built-in **Model Context Protocol (MCP)** server at `http://localhost:8090/mcp` (and `/mcp` on your tunneled origin when enabled by the GM):
- Generate a role-scoped API key inside **Campaign Access & Invites → AI Agent** (GM) or **Settings → Accessibility → Assistive AI Play** (Player).
- Copy the ready-to-paste MCP client JSON directly from the UI into Claude Desktop, Cursor, Antigravity, or any Streamable HTTP MCP client.
- To let local AI agents upload large maps or `.zip` token packs directly from disk, set `VTT_MCP_EXCHANGE_DIR=./exchange` (or an absolute path) in `.env`.

---

## Starting, Stopping & Maintenance

`setup.sh` / `setup.ps1` is a **one-time setup**. All containers run with `restart: unless-stopped`, so Mugen VTT stays running in the background and starts back up automatically after reboots whenever Docker starts.

From inside your `mugen-vtt` folder:
- **Stop all services** *(preserves all campaigns, maps, tokens, and `.env`; also stops any active tunnel sidecar)*:
  ```bash
  docker compose down
  ```
- **Start all services again later** *(no need to re-run setup)*:
  ```bash
  docker compose up -d
  ```
- **Switch remote tunnel mode later:** `./setup.sh --reconfigure-tunnel` *(or `.\setup.ps1 -ReconfigureTunnel`)*
- **View server logs:** `docker compose logs -f vtt-server-go`
- **Campaign Backups:** Export/import full portable `.tar.zst` campaign archives directly from **Settings → Portability** in the Web UI.
- **Full Reset *(destroys all campaign data & volumes)*:** `docker compose down -v`
- **Complete Uninstall *(removes containers, volumes & downloaded Docker images)*:**
  ```bash
  docker compose --profile '*' down -v --rmi all
  ```
  *(Omit `-v` if you want to remove the downloaded Docker images while keeping your campaign data volumes. After that, you can delete the `mugen-vtt` folder.)*

---

## License

See [LICENSE](./LICENSE).
