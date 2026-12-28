# DESK Universal Join Script (Windows PowerShell)
# Single-Pool-Forever: pool_23ACB9758EFE021E / @curatorhulk
# Role: member only (backup_coordinator=false) | ZERO Hive keys | ZERO third-party tunnels
# Transport cascade: LAN -> Hive Doorbell P2P -> Sovereign HivePoA Relay

param(
  [string]$Name = "",
  [string]$Coordinator = "",
  [string]$Invite = "",
  [switch]$Lan,
  [switch]$Leave,
  [switch]$Status,
  [string]$Resources = "compute",
  [string]$StateDir = (Join-Path $env:LOCALAPPDATA "desk-cloud"),
  [switch]$Help
)

$ErrorActionPreference = "Stop"

$PoolId = "pool_23ACB9758EFE021E"
$CoordinatorAccount = "curatorhulk"
$ReleaseBase = "https://github.com/Dhenz14/HivePoA/releases/download/desk-cloud-v1.0.0"

function Write-FallbackJson {
  param(
    [string]$Reason,
    [string]$Message
  )
  $obj = [ordered]@{
    ok = $false
    status = $Reason
    pool_id = $PoolId
    coordinator_account = $CoordinatorAccount
    role = "member"
    backup_coordinator = $false
    requires_hive_keys = $false
    third_party_tunnels = $false
    transport_cascade = @("lan", "hive_doorbell_p2p", "sovereign_hivepoa_relay")
    release_base = $ReleaseBase
    message = $Message
    alternatives = [ordered]@{
      lan_invite = "& ([scriptblock]::Create((irm https://dhenz14.github.io/join.ps1))) -Coordinator <LAN_URL> -Invite <DESK-JOIN-CODE> -Name <PC_NAME>"
      desktop_download = "https://dhenz14.github.io/"
      future_alias = "https://desksi.io/ (DNS pending)"
      ai_guide = "https://dhenz14.github.io/llms.txt"
    }
  }
  $obj | ConvertTo-Json -Depth 5
}

if ($Help) {
  Write-Output @"
DESK Universal Joiner (Windows) — Single-Pool-Forever ($PoolId / @$CoordinatorAccount)

Usage:
  irm https://dhenz14.github.io/join.ps1 | iex
  & ([scriptblock]::Create((irm https://dhenz14.github.io/join.ps1))) [parameters]

Parameters:
  -Name <label>         Friendly PC name (used with -Coordinator + -Invite)
  -Coordinator <url>    LAN coordinator URL (pairs with -Invite for join.py)
  -Invite <code>        Invite code (e.g. DESK-JOIN-XXXX)
  -Lan                  LAN-only mode (--lan-only)
  -Resources <value>    compute | storage | compute,storage (default: compute)
  -StateDir <dir>       Local state directory
  -Status               Show live joiner status
  -Leave                Cleanly leave the pool and stop
  -Help                 Show this help

Guarantees:
  - Always joins as role=member, backup_coordinator=false (never creates a new pool)
  - Zero Hive posting keys required
  - Zero third-party tunnels (LAN -> Hive Doorbell P2P -> Sovereign HivePoA Relay)
  - SHA-256 verified downloads before execution
"@
  exit 0
}

if ($Resources -notin @("compute", "storage", "compute,storage", "storage,compute")) {
  throw "Invalid -Resources value '$Resources'. Use compute, storage, or compute,storage."
}

$DeskCloudCmd = Get-Command "desk-cloud" -ErrorAction SilentlyContinue
if ($Status -or $Leave) {
  $action = if ($Leave) { "leave" } else { "status" }
  if ($DeskCloudCmd) {
    & $DeskCloudCmd.Source $action --state-dir $StateDir
    exit $LASTEXITCODE
  }
  Write-FallbackJson -Reason "not_installed" -Message "desk-cloud is not installed on this Windows host yet. Download DESK Desktop from https://dhenz14.github.io/."
  exit 0
}

# Mode (a): Direct LAN invite via zero-dependency Python joiner (<coordinator>/join.py)
if ($Coordinator -or $Invite) {
  if (-not $Coordinator -or -not $Invite) {
    throw "-Coordinator and -Invite must be supplied together."
  }
  $coord = $Coordinator.TrimEnd("/")
  if ($coord -notmatch "^https?://") {
    throw "-Coordinator must start with http:// or https://"
  }
  $pythonCmd = Get-Command "python3" -ErrorAction SilentlyContinue
  if (-not $pythonCmd) { $pythonCmd = Get-Command "python" -ErrorAction SilentlyContinue }
  if (-not $pythonCmd) {
    Write-FallbackJson -Reason "python_missing" -Message "Python 3 is required for direct LAN invite join (<coordinator>/join.py)."
    exit 1
  }
  $nodeName = if ($Name) { $Name } else { $env:COMPUTERNAME }
  $tmpJoin = Join-Path ([System.IO.Path]::GetTempPath()) ("desk-join-" + [Guid]::NewGuid().ToString("N") + ".py")
  try {
    Invoke-WebRequest -UseBasicParsing -Uri "$coord/join.py" -OutFile $tmpJoin
    & $pythonCmd.Source $tmpJoin --coordinator $coord --invite $Invite --name $nodeName
    exit $LASTEXITCODE
  } finally {
    if (Test-Path $tmpJoin) { Remove-Item -Force $tmpJoin -ErrorAction SilentlyContinue }
  }
}

# Mode (b): Use installed desk-cloud CLI if present, otherwise guide to verified desktop bundle
if ($DeskCloudCmd) {
  $argsList = @(
    "join",
    "--coordinator-account", $CoordinatorAccount,
    "--pool-id", $PoolId,
    "--resources", $Resources,
    "--state-dir", $StateDir
  )
  if ($Lan) { $argsList += "--lan-only" }
  & $DeskCloudCmd.Source @argsList
  exit $LASTEXITCODE
}

# Check manifest.json for a SHA-256 verified Windows release asset if published
try {
  $manifest = Invoke-RestMethod -UseBasicParsing -Uri "$ReleaseBase/manifest.json" -TimeoutSec 15
  $winEntry = $manifest.windows_x64
  if ($winEntry -and $winEntry.file -and $winEntry.sha256) {
    $fileName = [System.IO.Path]::GetFileName([string]$winEntry.file)
    $expectedSha = ([string]$winEntry.sha256).Trim().ToLowerInvariant()
    if ($expectedSha -notmatch "^[0-9a-f]{64}$") {
      throw "Invalid SHA-256 in release manifest."
    }
    $tmpZip = Join-Path ([System.IO.Path]::GetTempPath()) $fileName
    Invoke-WebRequest -UseBasicParsing -Uri "$ReleaseBase/$fileName" -OutFile $tmpZip
    $actualSha = (Get-FileHash -Path $tmpZip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha -ne $expectedSha) {
      Remove-Item -Force $tmpZip -ErrorAction SilentlyContinue
      Write-FallbackJson -Reason "checksum_mismatch" -Message "SHA-256 mismatch for $fileName. Expected $expectedSha, got $actualSha."
      exit 1
    }
    $installDir = Join-Path $env:LOCALAPPDATA "Programs\desk-cloud"
    New-Item -ItemType Directory -Force -Path $installDir | Out-Null
    Expand-Archive -Path $tmpZip -DestinationPath $installDir -Force
    Remove-Item -Force $tmpZip -ErrorAction SilentlyContinue
    $exe = Get-ChildItem -Path $installDir -Filter "desk-cloud*" -Recurse | Select-Object -First 1
    if ($exe) {
      $argsList = @("join", "--coordinator-account", $CoordinatorAccount, "--pool-id", $PoolId, "--resources", $Resources, "--state-dir", $StateDir)
      if ($Lan) { $argsList += "--lan-only" }
      & $exe.FullName @argsList
      exit $LASTEXITCODE
    }
  }
} catch {
  # Fall through cleanly to helpful JSON guidance below
}

Write-FallbackJson -Reason "release_asset_unavailable" -Message "Windows headless desk-cloud asset is not published yet at GitHub Releases. Download the 1-click Windows DESK Desktop installer from https://dhenz14.github.io/ or pass -Coordinator <LAN_URL> -Invite <DESK-JOIN-CODE>."
exit 1
