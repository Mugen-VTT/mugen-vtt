# Changelog

All notable releases of **Mugen VTT** are documented here.

To upgrade an existing installation, update `VTT_VERSION` in `.env` (if pinned) and run:
```bash
docker compose pull && docker compose up -d
```

---

## [1.0.0] — Initial Self-Hosted Release

### Highlights
- **Boundless Mega-Map Canvas:** Multi-gigapixel XYZ tiled map engine (`libvips`) with animated WebP/APNG/GIF support, smooth zoom/pan/rotation, and low-VRAM two-tier caching.
- **Tactical Tabletop Tools:** Tokens & Token Templates (with Server Library packs, `.zip` import/export, and portrait auto-fit), Vector Fog of War (polygon & brush), Directed Waypoints & Bookmarks, Ruler & Range Visualizer, Campaign Events & Map Variants, and Tabletop/TV Display Mode.
- **Built-In Dice Roller:** 3D Dice Overlay, Standard / d20 / Daggerheart (2d12 Hope & Fear with `0–12` Fear tracker) modes, Roll Macros, and Public / GM Secret / Blind GM visibility.
- **AI Agent MCP Integration:** Role-scoped Model Context Protocol (`/mcp`) for GM world-building and Player assistive/hands-free play.
- **Flexible Remote Access:** LAN-only by default, with opt-in least-privilege sidecars for **Mugen Relay** (CapRover/VPS), **Cloudflare Tunnel**, **Tailscale**, **ngrok**, **zrok**, and **Custom Reverse Proxy** — all protected by the GM **Live / Standby** gate.
- **Multi-Arch Production Images:** Pre-built `linux/amd64` and `linux/arm64` containers via `ghcr.io/mugen-vtt`.
