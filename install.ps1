# RESELAT Windows Installer (PowerShell)
# Usage:
#   irm https://raw.githubusercontent.com/Oliver-corp/reselat-flow-releases/main/install.ps1 | iex
# Optional env vars:
#   RESELAT_VERSION   Install a specific version (e.g. 0.1.174); default: latest
#   RESELAT_REPO      Override GitHub repo (default: Oliver-corp/reselat-flow-releases)
#   RESELAT_BASE_URL  Override release download base URL (for testing)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Say([string]$Message) {
  Write-Host "[reselat-install] $Message"
}

$Repo = if ($env:RESELAT_REPO) { $env:RESELAT_REPO } else { "Oliver-corp/reselat-flow-releases" }
$Version = $env:RESELAT_VERSION

if (-not [Environment]::Is64BitOperatingSystem) {
  throw "[reselat-install] RESELAT requires 64-bit Windows (x64)."
}

$BaseUrl = if ($env:RESELAT_BASE_URL) {
  $env:RESELAT_BASE_URL.TrimEnd("/")
} elseif ($Version) {
  "https://github.com/$Repo/releases/download/v$Version"
} else {
  "https://github.com/$Repo/releases/latest/download"
}

$TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("reselat-install-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $TempDir -Force | Out-Null

try {
  $ManifestUrl = "$BaseUrl/latest.yml"
  $ManifestPath = Join-Path $TempDir "latest.yml"
  Say "Fetching manifest $ManifestUrl..."
  Invoke-WebRequest -Uri $ManifestUrl -OutFile $ManifestPath -UseBasicParsing

  $Lines = Get-Content -Path $ManifestPath -Encoding UTF8
  $RelVersion = ""
  $AssetName = ""
  $ExpectedSha512 = ""
  $CurUrl = ""

  foreach ($Line in $Lines) {
    if ($Line -match '^version:\s*[''"]?([^''"\r\n]+)[''"]?') {
      $RelVersion = $Matches[1].Trim()
    } elseif ($Line -match '^\s*-\s*url:\s*[''"]?([^''"\r\n]+)[''"]?') {
      $CurUrl = $Matches[1].Trim()
    } elseif ($Line -match '^\s*sha512:\s*[''"]?([^''"\r\n]+)[''"]?' -and $CurUrl) {
      if ($CurUrl -match '-setup\.exe$' -and -not $AssetName) {
        $AssetName = $CurUrl
        $ExpectedSha512 = $Matches[1].Trim()
      }
    }
  }

  if (-not $RelVersion -or -not $AssetName -or -not $ExpectedSha512) {
    throw "[reselat-install] Could not parse Windows setup installer entry from latest.yml."
  }

  $AssetUrl = if ($env:RESELAT_BASE_URL) {
    "$BaseUrl/$AssetName"
  } else {
    "https://github.com/$Repo/releases/download/v$RelVersion/$AssetName"
  }

  $InstallerPath = Join-Path $TempDir $AssetName
  Say "Downloading RESELAT v$RelVersion ($AssetName)..."
  Invoke-WebRequest -Uri $AssetUrl -OutFile $InstallerPath -UseBasicParsing

  # Mandatory SHA-512 verification (Base64 encoded, matching electron-builder latest.yml)
  $Sha = [System.Security.Cryptography.SHA512]::Create()
  try {
    $Stream = [System.IO.File]::OpenRead($InstallerPath)
    try {
      $HashBytes = $Sha.ComputeHash($Stream)
    } finally {
      $Stream.Close()
    }
  } finally {
    $Sha.Dispose()
  }
  $ActualSha512 = [Convert]::ToBase64String($HashBytes)
  if ($ActualSha512 -ne $ExpectedSha512) {
    throw "[reselat-install] SHA-512 checksum mismatch! Expected $ExpectedSha512, got $ActualSha512. Aborting installation."
  }
  Say "SHA-512 checksum verified."

  Say "Running silent NSIS installer..."
  $Proc = Start-Process -FilePath $InstallerPath -ArgumentList "/S" -Wait -PassThru
  if ($Proc.ExitCode -ne 0) {
    throw "[reselat-install] Installer exited with code $($Proc.ExitCode)."
  }
  Say "RESELAT v$RelVersion installed successfully."
} finally {
  if (Test-Path $TempDir) {
    Remove-Item -Path $TempDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}
