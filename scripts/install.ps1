<#
.SYNOPSIS
    Patch the Claude for Chrome extension so it works in Vivaldi.

.DESCRIPTION
    Copies the installed Claude extension from your Vivaldi profile to a separate
    folder, patches it (manifest, side-panel detection, tab groups), and prints
    instructions for loading the patched copy as an unpacked extension.

    Does not download anything. Does not require admin. Only touches files under
    the current user's profile.

.PARAMETER Destination
    Target folder for the patched copy. Defaults to
    $env:LOCALAPPDATA\claude-extension-vivaldi-patched.

.PARAMETER Force
    Overwrite the destination folder without prompting if it already exists.

.EXAMPLE
    .\install.ps1
    .\install.ps1 -Destination C:\tools\claude-patched -Force
#>
[CmdletBinding()]
param(
    [string]$Destination = (Join-Path $env:LOCALAPPDATA 'claude-extension-vivaldi-patched'),
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ExtensionId = 'fcoeoabgfenejglbffodgkkbkcdhcgfn'
$ShimSource  = Join-Path $PSScriptRoot '..\patches\vivaldi-tabgroups-shim.js'
$Utf8NoBom   = New-Object System.Text.UTF8Encoding $false
$ExtVersion  = '?'

function Write-Step    ($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok      ($msg) { Write-Host "    $msg" -ForegroundColor Green }
function Write-Warn2   ($msg) { Write-Host "    $msg" -ForegroundColor Yellow }
function Write-Err2    ($msg) { Write-Host "    $msg" -ForegroundColor Red }

function Stop-PatchFailed([string]$msg) {
    Write-Err2 $msg
    Write-Err2 "Claude extension $ExtVersion differs from the version this script was written"
    Write-Err2 "for, so this patch needs updating. Please open an issue with this output."
    exit 1
}

function Get-OccurrenceCount([string]$text, [string]$find) {
    $n = 0; $i = 0
    while (($i = $text.IndexOf($find, $i, [System.StringComparison]::Ordinal)) -ge 0) {
        $n++; $i += $find.Length
    }
    $n
}

# Replace the single occurrence of $old with $new in $file.
function Set-ReplaceOnce([string]$name, [string]$file, [string]$old, [string]$new) {
    $text = [System.IO.File]::ReadAllText($file)
    $n = Get-OccurrenceCount $text $old
    if ($n -ne 1) { Stop-PatchFailed "Patch '$name': expected 1 match in $(Split-Path $file -Leaf), found $n." }
    $i = $text.IndexOf($old, [System.StringComparison]::Ordinal)
    $text = $text.Substring(0, $i) + $new + $text.Substring($i + $old.Length)
    [System.IO.File]::WriteAllText($file, $text, $Utf8NoBom)
    Write-Ok $name
}

# Like Set-ReplaceOnce, but finds the one assets\*.js file containing $old.
function Set-JsPatch([string]$name, [string]$old, [string]$new) {
    $files = @(Get-ChildItem -Path (Join-Path $Destination 'assets') -Filter '*.js' -File |
        Where-Object { [System.IO.File]::ReadAllText($_.FullName).Contains($old) })
    if ($files.Count -ne 1) { Stop-PatchFailed "Patch '$name': expected the code in 1 file, found it in $($files.Count)." }
    Set-ReplaceOnce $name $files[0].FullName $old $new
}

if (-not (Test-Path $ShimSource)) {
    Write-Err2 "Missing $ShimSource - run this script from a full clone of the repo."
    exit 1
}

# --- 1. Locate Vivaldi's Claude extension install -----------------------------
Write-Step "Locating Vivaldi's installed Claude extension"

$vivaldiUserData = Join-Path $env:LOCALAPPDATA 'Vivaldi\User Data'
if (-not (Test-Path $vivaldiUserData)) {
    Write-Err2 "Vivaldi user data not found at: $vivaldiUserData"
    Write-Err2 "Is Vivaldi installed for this user? Aborting."
    exit 1
}

# Search every profile (Default, Profile 1, etc.) for the extension
$extRoots = Get-ChildItem -Path $vivaldiUserData -Directory -ErrorAction SilentlyContinue |
    ForEach-Object { Join-Path $_.FullName "Extensions\$ExtensionId" } |
    Where-Object { Test-Path $_ }

# Pick the newest version folder (one containing manifest.json) across all profiles
$latest = $extRoots |
    ForEach-Object { Get-ChildItem -Path $_ -Directory } |
    Where-Object { $_.Name -match '^\d+(\.\d+){0,3}_\d+$' -and (Test-Path (Join-Path $_.FullName 'manifest.json')) } |
    Sort-Object { [version]($_.Name -replace '_\d+$','') } -Descending |
    Select-Object -First 1

if (-not $latest) {
    Write-Err2 "Claude extension ($ExtensionId) not found in any Vivaldi profile."
    Write-Err2 "Install it from the Chrome Web Store in Vivaldi first, then re-run this script."
    exit 1
}

Write-Ok "Found: $($latest.FullName)"

# --- 2. Confirm destination ---------------------------------------------------
Write-Step "Preparing destination: $Destination"
if (Test-Path $Destination) {
    if (-not $Force) {
        $reply = Read-Host "Destination exists. Overwrite? (y/N)"
        if ($reply -notmatch '^[yY]') { Write-Host "Aborted."; exit 0 }
    }
    Remove-Item -Recurse -Force $Destination
}
New-Item -ItemType Directory -Force -Path $Destination | Out-Null

# --- 3. Copy extension (skip _metadata which holds the CRX signature) --------
Write-Step "Copying extension files"
Get-ChildItem -Path $latest.FullName -Force -Exclude '_metadata' | ForEach-Object {
    Copy-Item -Recurse -Force -Path $_.FullName -Destination $Destination
}
Write-Ok "Copied to $Destination"

# --- 4. Patch manifest.json ---------------------------------------------------
Write-Step "Patching manifest.json"
$manifestPath = Join-Path $Destination 'manifest.json'
if (-not (Test-Path $manifestPath)) {
    Write-Err2 "manifest.json not found in $Destination after copying from:"
    Write-Err2 "  $($latest.FullName)"
    exit 1
}
$manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
if ($manifest.version) { $ExtVersion = $manifest.version }

# Add static side_panel.default_path
$manifest | Add-Member -NotePropertyName 'side_panel' `
    -NotePropertyValue ([pscustomobject]@{ default_path = 'sidepanel.html' }) -Force

# Remove update_url so Vivaldi doesn't try to auto-replace us with the CWS copy
if ($manifest.PSObject.Properties.Name -contains 'update_url') {
    $manifest.PSObject.Properties.Remove('update_url')
}

# Rename so it's visually distinct in the extensions list
$manifest.name = 'Claude (Vivaldi-patched)'

# Write back with UTF-8 (no BOM) — Chromium is picky about manifest encoding
$json = $manifest | ConvertTo-Json -Depth 20
[System.IO.File]::WriteAllText($manifestPath, $json, $Utf8NoBom)
Write-Ok "Added side_panel.default_path, removed update_url"

# --- 5. Patch side-panel detection ---------------------------------------------
# Vivaldi hosts the side panel as a tab, so checks that treat "has a tab" as
# "is not the side panel" also accept the extension's own sidepanel.html tab.
Write-Step "Patching side-panel detection (extension $ExtVersion)"
Set-JsPatch "Side panel page: load instead of refusing" `
    'return{kind:"refused",reason:e}' `
    'return"framed"===e?{kind:"refused",reason:e}:{kind:"sidePanel"}'
Set-JsPatch "Service worker: accept the panel's connection" `
    'return void 0!==e&&void 0===e.tab&&e.id===chrome.runtime.id' `
    'return void 0!==e&&(void 0===e.tab||!!e.tab.url?.startsWith(chrome.runtime.getURL("sidepanel.html")))&&e.id===chrome.runtime.id'
Set-JsPatch "Service worker: account info for claude.ai in the panel" `
    'const e=void 0===a.tab,t=Jf(a.origin)' `
    'const e=void 0===a.tab||!!a.tab.url?.startsWith(chrome.runtime.getURL("sidepanel.html")),t=Jf(a.origin)'
Set-JsPatch "Service worker: panel actions for claude.ai in the panel" `
    'if(void 0!==a.tab||!Jf(a.origin))' `
    'if(void 0!==a.tab&&!a.tab.url?.startsWith(chrome.runtime.getURL("sidepanel.html"))||!Jf(a.origin))'

# --- 6. Install tab-group shim -----------------------------------------------
# Vivaldi drops extension-created tab groups, which browser tools rely on.
Write-Step "Installing tab-group shim"
Copy-Item -Force -Path $ShimSource -Destination (Join-Path $Destination 'assets\vivaldi-tabgroups-shim.js')
$loader = Join-Path $Destination 'service-worker-loader.js'
if (-not (Test-Path $loader)) { Stop-PatchFailed "service-worker-loader.js not found." }
$loaderText = "import './assets/vivaldi-tabgroups-shim.js';`n" + [System.IO.File]::ReadAllText($loader)
[System.IO.File]::WriteAllText($loader, $loaderText, $Utf8NoBom)
Write-Ok "Service worker loads the shim"
$shimTag = '<script type="module" src="/assets/vivaldi-tabgroups-shim.js"></script>'
foreach ($page in 'sidepanel.html', 'options.html') {
    Set-ReplaceOnce "$page loads the shim" (Join-Path $Destination $page) `
        '<script type="module"' "$shimTag`n    <script type=`"module`""
}

# --- 7. Verify native messaging host registration ----------------------------
Write-Step "Checking native-messaging host registration for Vivaldi"
$nmKey = 'HKCU:\Software\Vivaldi\NativeMessagingHosts\com.anthropic.claude_browser_extension'
if (Test-Path $nmKey) {
    $nmPath = (Get-ItemProperty $nmKey).'(default)'
    if ($nmPath -and (Test-Path $nmPath)) {
        Write-Ok "Registered: $nmPath"
    } else {
        Write-Warn2 "Registry key exists but manifest file missing: $nmPath"
        Write-Warn2 "Install or repair Claude Desktop if MCP tools fail to connect."
    }
} else {
    Write-Warn2 "Native-messaging host NOT registered for Vivaldi."
    Write-Warn2 "Claude Desktop's MCP browser tools will not reach the Vivaldi extension."
    Write-Warn2 "On Windows, Claude Desktop usually creates this automatically when installed."
    Write-Warn2 "See https://github.com/stolot0mt0m/claude-chromium-native-messaging for manual setup."
}

# --- 8. Next steps ------------------------------------------------------------
Write-Host ""
Write-Host "Done. Manual steps in Vivaldi:" -ForegroundColor Cyan
Write-Host "  1. Open vivaldi://extensions"
Write-Host "  2. Disable (do not remove) the existing 'Claude' extension"
Write-Host "  3. Toggle Developer mode ON (top-right)"
Write-Host "  4. Click 'Load unpacked' and select:"
Write-Host "       $Destination" -ForegroundColor Yellow
Write-Host "  5. Pin the new 'Claude (Vivaldi-patched)' icon and click it"
Write-Host ""
Write-Host "  Re-running this script? Just click the reload icon on 'Claude (Vivaldi-patched)'."
Write-Host ""
