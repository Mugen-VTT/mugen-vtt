<#
.SYNOPSIS
    Mugen VTT — Cross-Platform Idempotent Setup Script (Windows PowerShell 5.1+ / 7+)

.DESCRIPTION
    Bootstraps .env with cryptographically strong random secrets, guides remote
    access / tunnel configuration, handles optional private GHCR login, and
    pulls + starts Mugen VTT via Docker Compose v2.

.PARAMETER NonInteractive
    Skip all prompts and use defaults or provided flags.

.PARAMETER Tunnel
    Pre-select tunnel mode without prompting.
    Valid values: none, cloudflared, cloudflared-named, ngrok, zrok, tailscale, mugen_relay, custom

.PARAMETER ReconfigureTunnel
    Re-run the tunnel picker on an existing .env without touching existing secrets.

.PARAMETER RegistryUser
    Container registry username (defaults to $env:VTT_REGISTRY_USER).

.PARAMETER RegistryToken
    Container registry token (defaults to $env:VTT_REGISTRY_TOKEN). Never echoed.

.PARAMETER DryRun
    Generate/update .env and print the exact docker compose commands without
    checking or invoking Docker.

.PARAMETER Help
    Display usage information and exit.
#>
[CmdletBinding()]
param(
    [switch]$NonInteractive,

    [ValidateSet("", "none", "cloudflared", "cloudflared-named", "ngrok", "zrok", "tailscale", "mugen_relay", "custom")]
    [string]$Tunnel = "",

    [switch]$ReconfigureTunnel,

    [string]$RegistryUser = $env:VTT_REGISTRY_USER,

    [string]$RegistryToken = $env:VTT_REGISTRY_TOKEN,

    [switch]$DryRun,

    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

$EnvExample = Join-Path $ScriptDir ".env.example"
$EnvFile    = Join-Path $ScriptDir ".env"

function Write-Info  { param([string]$Message) Write-Host "[setup] $Message" }
function Write-Warn  { param([string]$Message) Write-Warning "[setup] $Message" }
function Write-Err   { param([string]$Message) [Console]::Error.WriteLine("[setup] ERROR: $Message") }

function Show-Help {
    @"
Mugen VTT — Self-Hosted Setup & Upgrade Script (Windows)

Usage:
  .\setup.ps1 [options]

Options:
  -NonInteractive              Skip all prompts and use defaults or provided flags.
  -Tunnel <mode>               Pre-select tunnel mode without prompting.
                               Modes: none | cloudflared | cloudflared-named |
                                      ngrok | zrok | tailscale | mugen_relay | custom
  -ReconfigureTunnel           Re-run the tunnel picker on an existing .env
                               without modifying existing secrets.
  -RegistryUser <user>         Container registry username (or VTT_REGISTRY_USER).
  -RegistryToken <token>       Container registry token (or VTT_REGISTRY_TOKEN).
  -DryRun                      Generate/update .env and print docker compose commands
                               without checking or invoking Docker.
  -Help                        Show this help message and exit.
"@ | Write-Host
}

if ($Help) {
    Show-Help
    exit 0
}

function Test-DockerAvailable {
    if ($DryRun) { return }

    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Write-Err "Docker is not installed or not in PATH."
        Write-Err "Install Docker Desktop: https://docs.docker.com/desktop/install/windows-install/"
        exit 1
    }

    $null = & docker compose version 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Docker Compose v2 ('docker compose') is not available."
        exit 1
    }

    $null = & docker info 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Cannot connect to the Docker daemon. Is Docker Desktop running?"
        exit 1
    }
}

function New-HexSecret {
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    return ([System.BitConverter]::ToString($bytes) -replace "-", "").ToLowerInvariant()
}

function Read-EnvLines {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    return [System.IO.File]::ReadAllLines($Path)
}

function Write-EnvLines {
    param(
        [string]$Path,
        [string[]]$Lines
    )
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($Path, $Lines, $utf8NoBom)
}

function Get-EnvValue {
    param(
        [string]$Path,
        [string]$Key
    )
    if (-not (Test-Path -LiteralPath $Path)) { return "" }
    $val = ""
    $pattern = "^" + [regex]::Escape($Key) + "=(.*)$"
    foreach ($line in (Read-EnvLines -Path $Path)) {
        if ($line -match $pattern) {
            $val = $Matches[1].TrimEnd("`r")
        }
    }
    return $val
}

function Set-EnvValue {
    param(
        [string]$Path,
        [string]$Key,
        [string]$Value
    )
    $lines = Read-EnvLines -Path $Path
    $escaped = [regex]::Escape($Key)
    $activePattern = "^" + $escaped + "="
    $commentPattern = "^#\s*" + $escaped + "="

    $hasActive = $false
    foreach ($line in $lines) {
        if ($line -match $activePattern) {
            $hasActive = $true
            break
        }
    }

    $replaced = $false
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($hasActive) {
            if (-not $replaced -and $line -match $activePattern) {
                $out.Add("$Key=$Value")
                $replaced = $true
            } else {
                $out.Add($line)
            }
        } else {
            if (-not $replaced -and $line -match $commentPattern) {
                $out.Add("$Key=$Value")
                $replaced = $true
            } else {
                $out.Add($line)
            }
        }
    }

    if (-not $replaced) {
        $out.Add("$Key=$Value")
    }

    Write-EnvLines -Path $Path -Lines $out.ToArray()
}

function Replace-AllPlaceholders {
    param([string]$Path)
    $lines = Read-EnvLines -Path $Path
    $keysToReplace = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($line -match "^([A-Za-z_][A-Za-z0-9_]*)=CHANGE_ME_") {
            $keysToReplace.Add($Matches[1])
        }
    }
    foreach ($k in $keysToReplace) {
        Set-EnvValue -Path $Path -Key $k -Value (New-HexSecret)
    }
}

function Read-PlainPrompt {
    param(
        [string]$Prompt,
        [string]$DefaultValue = ""
    )
    if ($DefaultValue) {
        $reply = Read-Host "$Prompt [$DefaultValue]"
        if ([string]::IsNullOrEmpty($reply)) { return $DefaultValue }
        return $reply
    }
    return (Read-Host $Prompt)
}

function Read-SecretPrompt {
    param([string]$Prompt)
    $sec = Read-Host -Prompt $Prompt -AsSecureString
    if ($null -eq $sec) { return "" }
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try {
        return [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Set-TunnelMode {
    param([string]$Mode)

    switch ($Mode) {
        "none" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value ""
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "none"
            Write-Info "Configured remote access: LAN-only (no tunnel)."
        }

        "cloudflared" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value "tunnel-cloudflare"
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "cloudflared"
            Set-EnvValue -Path $EnvFile -Key "CLOUDFLARE_TUNNEL_TOKEN" -Value ""
            Set-EnvValue -Path $EnvFile -Key "CLOUDFLARE_PUBLIC_URL" -Value ""
            Write-Info "Configured remote access: Cloudflare Quick Tunnel (zero account)."
        }

        "cloudflared-named" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value "tunnel-cloudflare"
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "cloudflared"
            if (-not $NonInteractive) {
                $cfToken = Read-SecretPrompt "Cloudflare Tunnel Token (CLOUDFLARE_TUNNEL_TOKEN)"
                $cfUrl   = Read-PlainPrompt "Cloudflare Public URL (e.g. https://vtt.example.com)" (Get-EnvValue -Path $EnvFile -Key "CLOUDFLARE_PUBLIC_URL")
                if ($cfToken) { Set-EnvValue -Path $EnvFile -Key "CLOUDFLARE_TUNNEL_TOKEN" -Value $cfToken }
                if ($cfUrl)   { Set-EnvValue -Path $EnvFile -Key "CLOUDFLARE_PUBLIC_URL" -Value $cfUrl }
            }
            Write-Info "Configured remote access: Cloudflare Named Tunnel."
        }

        "ngrok" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value "tunnel-ngrok"
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "ngrok"
            if (-not $NonInteractive) {
                $ngrokToken  = Read-SecretPrompt "ngrok Authtoken (NGROK_AUTHTOKEN)"
                $ngrokDomain = Read-PlainPrompt "Optional static ngrok domain (NGROK_DOMAIN, leave blank for ephemeral)" (Get-EnvValue -Path $EnvFile -Key "NGROK_DOMAIN")
                if ($ngrokToken) { Set-EnvValue -Path $EnvFile -Key "NGROK_AUTHTOKEN" -Value $ngrokToken }
                Set-EnvValue -Path $EnvFile -Key "NGROK_DOMAIN" -Value $ngrokDomain
            }
            Write-Info "Configured remote access: ngrok."
        }

        "zrok" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value "tunnel-zrok"
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "zrok"
            if (-not $NonInteractive) {
                $zrokToken = Read-SecretPrompt "zrok Enable Token (ZROK_ENABLE_TOKEN)"
                $zrokName  = Read-PlainPrompt "Optional reserved zrok unique name (ZROK_UNIQUE_NAME, leave blank for ephemeral)" (Get-EnvValue -Path $EnvFile -Key "ZROK_UNIQUE_NAME")
                if ($zrokToken) { Set-EnvValue -Path $EnvFile -Key "ZROK_ENABLE_TOKEN" -Value $zrokToken }
                Set-EnvValue -Path $EnvFile -Key "ZROK_UNIQUE_NAME" -Value $zrokName
            }
            Write-Info "Configured remote access: zrok."
        }

        "tailscale" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value "tunnel-tailscale"
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "tailscale"
            if (-not $NonInteractive) {
                $tsKey    = Read-SecretPrompt "Tailscale Auth Key (TS_AUTHKEY)"
                $tsUrl    = Read-PlainPrompt "Tailscale Public URL (e.g. https://mugen-vtt.tailnet.ts.net)" (Get-EnvValue -Path $EnvFile -Key "TS_PUBLIC_URL")
                $tsFunnel = Read-PlainPrompt "Enable Tailscale Funnel for public internet access? (true/false)" (Get-EnvValue -Path $EnvFile -Key "TS_FUNNEL")
                if ([string]::IsNullOrEmpty($tsFunnel)) { $tsFunnel = "true" }
                if ($tsKey) { Set-EnvValue -Path $EnvFile -Key "TS_AUTHKEY" -Value $tsKey }
                if ($tsUrl) { Set-EnvValue -Path $EnvFile -Key "TS_PUBLIC_URL" -Value $tsUrl }
                Set-EnvValue -Path $EnvFile -Key "TS_FUNNEL" -Value $tsFunnel
            }
            Write-Info "Configured remote access: Tailscale."
        }

        "mugen_relay" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value "tunnel-relay"
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "mugen_relay"
            if (-not $NonInteractive) {
                $relayUrl    = Read-PlainPrompt "Mugen Relay WebSocket URL (e.g. wss://relay.example.com/tunnel)" (Get-EnvValue -Path $EnvFile -Key "RELAY_URL")
                $relayPub    = Read-PlainPrompt "Mugen Relay Public URL (e.g. https://relay.example.com)" (Get-EnvValue -Path $EnvFile -Key "RELAY_PUBLIC_URL")
                $relaySecret = Read-SecretPrompt "Mugen Relay Tunnel Secret (RELAY_TUNNEL_SECRET)"
                if ($relayUrl)    { Set-EnvValue -Path $EnvFile -Key "RELAY_URL" -Value $relayUrl }
                if ($relayPub)    { Set-EnvValue -Path $EnvFile -Key "RELAY_PUBLIC_URL" -Value $relayPub }
                if ($relaySecret) { Set-EnvValue -Path $EnvFile -Key "RELAY_TUNNEL_SECRET" -Value $relaySecret }
            }
            Write-Info "Configured remote access: Mugen Relay."
        }

        "custom" {
            Set-EnvValue -Path $EnvFile -Key "COMPOSE_PROFILES" -Value ""
            Set-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER" -Value "custom"
            if (-not $NonInteractive) {
                $pubHost = Read-PlainPrompt "Public hostname or IP for reverse proxy (VTT_PUBLIC_HOST)" (Get-EnvValue -Path $EnvFile -Key "VTT_PUBLIC_HOST")
                Set-EnvValue -Path $EnvFile -Key "VTT_PUBLIC_HOST" -Value $pubHost
            }
            Write-Info "Configured remote access: Custom Reverse Proxy."
        }
    }
}

function Invoke-TunnelPicker {
    if ($Tunnel) {
        Set-TunnelMode -Mode $Tunnel
        return
    }

    if ($NonInteractive) {
        Set-TunnelMode -Mode "none"
        return
    }

    Write-Host ""
    Write-Host "How will players connect to your Mugen VTT table?"
    Write-Host "  1) LAN-only (no tunnel) [default]"
    Write-Host "  2) Cloudflare Quick Tunnel (zero account, ephemeral *.trycloudflare.com URL)"
    Write-Host "  3) Cloudflare Named Tunnel (custom domain via CLOUDFLARE_TUNNEL_TOKEN)"
    Write-Host "  4) ngrok (free account, ephemeral or static *.ngrok-free.app domain)"
    Write-Host "  5) zrok (open-source tunnel via ZROK_ENABLE_TOKEN)"
    Write-Host "  6) Tailscale (private tailnet or public Tailscale Funnel)"
    Write-Host "  7) Mugen Relay (self-hosted relay server, e.g. CapRover)"
    Write-Host "  8) Custom Reverse Proxy (Caddy, Nginx, Traefik, etc.)"

    $choice = Read-Host "Select an option [1-8] (default: 1)"
    if ([string]::IsNullOrWhiteSpace($choice)) { $choice = "1" }

    switch ($choice.Trim()) {
        "1" { Set-TunnelMode -Mode "none" }
        "2" { Set-TunnelMode -Mode "cloudflared" }
        "3" { Set-TunnelMode -Mode "cloudflared-named" }
        "4" { Set-TunnelMode -Mode "ngrok" }
        "5" { Set-TunnelMode -Mode "zrok" }
        "6" { Set-TunnelMode -Mode "tailscale" }
        "7" { Set-TunnelMode -Mode "mugen_relay" }
        "8" { Set-TunnelMode -Mode "custom" }
        default {
            Write-Warn "Unrecognized selection '$choice'; defaulting to 1 (LAN-only)."
            Set-TunnelMode -Mode "none"
        }
    }
}

function Initialize-EnvFile {
    if (-not (Test-Path -LiteralPath $EnvFile)) {
        if (-not (Test-Path -LiteralPath $EnvExample)) {
            Write-Err "Missing $EnvExample. Cannot initialize .env."
            exit 1
        }

        Write-Info "First-time setup: creating .env from .env.example..."
        Copy-Item -LiteralPath $EnvExample -Destination $EnvFile

        Write-Info "Generating cryptographically random secrets..."
        Replace-AllPlaceholders -Path $EnvFile

        Invoke-TunnelPicker
    } else {
        Write-Info "Existing .env detected; preserving secrets and configuration."

        if (Test-Path -LiteralPath $EnvExample) {
            $currentVer = Get-EnvValue -Path $EnvFile -Key "VTT_VERSION"
            $exampleVer = Get-EnvValue -Path $EnvExample -Key "VTT_VERSION"

            if ($exampleVer -and ($currentVer -ne $exampleVer)) {
                if ($NonInteractive) {
                    Set-EnvValue -Path $EnvFile -Key "VTT_VERSION" -Value $exampleVer
                    Write-Info "Updated VTT_VERSION: $currentVer -> $exampleVer"
                } else {
                    $ans = Read-Host "Update VTT_VERSION in .env from '$currentVer' to '$exampleVer'? [Y/n]"
                    if ([string]::IsNullOrWhiteSpace($ans) -or $ans -match "^[Yy]$") {
                        Set-EnvValue -Path $EnvFile -Key "VTT_VERSION" -Value $exampleVer
                        Write-Info "Updated VTT_VERSION to $exampleVer."
                    }
                }
            }
        }

        if ($ReconfigureTunnel) {
            Invoke-TunnelPicker
        }
    }
}

function Get-RegistryHost {
    $reg = Get-EnvValue -Path $EnvFile -Key "VTT_IMAGE_REGISTRY"
    if ([string]::IsNullOrWhiteSpace($reg)) { $reg = "ghcr.io/mugen-vtt" }
    return ($reg -split "/")[0]
}

function Invoke-DockerLoginSilent {
    param(
        [string]$RegistryHost,
        [string]$User,
        [string]$Token
    )
    $loginUser = if ([string]::IsNullOrWhiteSpace($User)) { "token" } else { $User }

    if ($DryRun) {
        Write-Info "[dry-run] docker login $RegistryHost -u $loginUser --password-stdin"
        return
    }

    Write-Info "Authenticating with container registry $RegistryHost..."
    $Token | & docker login $RegistryHost -u $loginUser --password-stdin *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Err "docker login to $RegistryHost failed."
        exit 1
    }
}

function Invoke-PullAndStart {
    $regHost = Get-RegistryHost

    if (-not [string]::IsNullOrEmpty($RegistryToken)) {
        Invoke-DockerLoginSilent -RegistryHost $regHost -User $RegistryUser -Token $RegistryToken
    }

    if ($DryRun) {
        Write-Info "[dry-run] docker compose pull"
        Write-Info "[dry-run] docker compose up -d"
        return
    }

    Write-Info "Pulling container images..."
    $pullOutput = & docker compose pull 2>&1
    $pullExit = $LASTEXITCODE
    if ($pullOutput) { $pullOutput | ForEach-Object { Write-Host $_ } }

    if ($pullExit -ne 0) {
        $pullText = ($pullOutput | Out-String)
        if ((-not $NonInteractive) -and ($pullText -match "(?i)unauthorized|denied|authentication required|no basic auth credentials")) {
            Write-Warn "Image pull requires authentication for $regHost (private/beta channel)."
            $promptUser  = Read-PlainPrompt "Registry username (e.g. GitHub username)" $RegistryUser
            $promptToken = Read-SecretPrompt "Read-only registry token (PAT)"

            if ([string]::IsNullOrEmpty($promptToken)) {
                Write-Err "No registry token provided; aborting pull."
                exit 1
            }

            Invoke-DockerLoginSilent -RegistryHost $regHost -User $promptUser -Token $promptToken
            Write-Info "Retrying docker compose pull..."
            & docker compose pull
            if ($LASTEXITCODE -ne 0) {
                Write-Err "docker compose pull failed after login."
                exit 1
            }
        } else {
            Write-Err "docker compose pull failed."
            exit 1
        }
    }

    Write-Info "Starting Mugen VTT services..."
    & docker compose up -d
    if ($LASTEXITCODE -ne 0) {
        Write-Err "docker compose up -d failed."
        exit 1
    }
}

function Get-LanIpAddress {
    try {
        $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object {
                $_.IPAddress -notlike "127.*" -and
                $_.IPAddress -notlike "169.254.*" -and
                $_.InterfaceAlias -notmatch "vEthernet|WSL|Docker|Loopback"
            } |
            Sort-Object -Property InterfaceMetric
        if ($ips -and $ips[0].IPAddress) {
            return $ips[0].IPAddress
        }
    } catch {
        # Fallback below
    }

    try {
        $hostIps = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
            Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $_.IPAddressToString -notlike "127.*" }
        if ($hostIps) { return $hostIps[0].IPAddressToString }
    } catch {
        # Fallback to localhost
    }

    return "localhost"
}

function Show-Summary {
    $webPort = Get-EnvValue -Path $EnvFile -Key "VTT_WEB_PORT"
    if ([string]::IsNullOrWhiteSpace($webPort)) { $webPort = "8088" }
    $lanIp = Get-LanIpAddress
    $tunnelProvider = Get-EnvValue -Path $EnvFile -Key "TUNNEL_PROVIDER"
    if ([string]::IsNullOrWhiteSpace($tunnelProvider)) { $tunnelProvider = "none" }

    Write-Host ""
    Write-Info "Mugen VTT setup complete!"
    Write-Host "  Local URL:  http://localhost:$webPort"
    Write-Host "  LAN URL:    http://${lanIp}:$webPort"

    if ($tunnelProvider -ne "none") {
        Write-Host "  Tunnel:     $tunnelProvider"
        Write-Host "  Next Step:  Open Campaign Access & Invites -> Remote Access -> Go Live"
    }
    Write-Host ""
}

Test-DockerAvailable
Initialize-EnvFile
Invoke-PullAndStart
Show-Summary
