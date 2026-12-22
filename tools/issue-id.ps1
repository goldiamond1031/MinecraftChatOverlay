<#
issue-id.ps1 - MCO (DSUI) machine identity generator.

Official copy lives in the public repository:
  https://github.com/goldiamond1031/MinecraftChatOverlay/blob/main/tools/issue-id.ps1

What it does
  1. Reads MachineGuid + the system volume serial number and derives a
     deterministic per-machine identity code:  XXXX-XXXX-XXXX-XXXX
  2. Writes the machine-level record:
       %LOCALAPPDATA%\MinecraftChatOverlay\identity.dat
       HKCU\Software\MinecraftChatOverlay\Identity   (backup copy)
  3. When -AppDir is given, writes <AppDir>\identity.binding so the installed
     program folder is bound to this machine.

The application recomputes the same fingerprint on every start and requires
machine record + binding to match the current machine.

Parameters
  -AppDir  <dir>  install directory to bind (optional)
  -OutFile <file> write the generated code (plain text) to this file (optional)
#>
[CmdletBinding()]
param(
    [string]$AppDir = '',
    [string]$OutFile = ''
)

$ErrorActionPreference = 'Stop'

$AlgoVersion = 1
$FingerprintSalt = 'MCO-DSUI-ID-v1'
$StoreDir = Join-Path $env:LOCALAPPDATA 'MinecraftChatOverlay'
$StoreFile = Join-Path $StoreDir 'identity.dat'
$RegPath = 'HKCU:\Software\MinecraftChatOverlay\Identity'

function Write-TextFile {
    param([string]$Path, [string]$Text, [System.Text.Encoding]$Encoding)
    $full = [System.IO.Path]::GetFullPath($Path)
    $parent = [System.IO.Path]::GetDirectoryName($full)
    if (-not [string]::IsNullOrEmpty($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($full, $Text, $Encoding)
}

function Get-MachineIdentity {
    $guid = ''
    try {
        $guid = [string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name 'MachineGuid' -ErrorAction Stop).MachineGuid
    } catch {
        throw 'Cannot read MachineGuid from HKLM:\SOFTWARE\Microsoft\Cryptography.'
    }
    $guid = $guid.Trim().ToLowerInvariant()
    if ($guid -eq '') {
        throw 'MachineGuid is empty.'
    }

    $sysDrive = $env:SystemDrive
    if ([string]::IsNullOrEmpty($sysDrive)) { $sysDrive = 'C:' }
    if (-not $sysDrive.EndsWith(':')) { $sysDrive = $sysDrive + ':' }
    if ($sysDrive.Length -ne 2) { $sysDrive = 'C:' }

    $vol = ''
    try {
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='" + $sysDrive + "'") -ErrorAction Stop
        $vol = ([string]$disk.VolumeSerialNumber).Trim().ToUpperInvariant()
    } catch {
        throw ('Cannot read the volume serial number of ' + $sysDrive)
    }
    if ($vol.Length -ne 8) {
        throw ('Unexpected volume serial number: [' + $vol + ']')
    }

    # Canonical string is shared with Services/Identity/IdentityGate.cs:
    #   salt + '|' + lowercase MachineGuid + '|' + uppercase 8-hex volume serial
    $canonical = $FingerprintSalt + '|' + $guid + '|' + $vol
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonical))
    } finally {
        $sha.Dispose()
    }

    $hex = -join ($bytes | ForEach-Object { $_.ToString('X2') })
    $raw = $hex.Substring(0, 16)
    $code = $raw.Substring(0, 4) + '-' + $raw.Substring(4, 4) + '-' + $raw.Substring(8, 4) + '-' + $raw.Substring(12, 4)

    return [pscustomobject]@{
        Fingerprint = $hex
        Code        = $code
    }
}

$identity = Get-MachineIdentity
$stamp = (Get-Date).ToString('o')
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# 1) machine-level record: file + registry backup
$machineRecord = [ordered]@{
    version     = $AlgoVersion
    code        = $identity.Code
    fingerprint = $identity.Fingerprint
    createdAt   = $stamp
}
Write-TextFile -Path $StoreFile -Text ($machineRecord | ConvertTo-Json -Compress) -Encoding $utf8NoBom

if (-not (Test-Path -Path $RegPath)) {
    New-Item -Path $RegPath -Force | Out-Null
}
Set-ItemProperty -Path $RegPath -Name 'Code' -Value $identity.Code -Type String
Set-ItemProperty -Path $RegPath -Name 'Fingerprint' -Value $identity.Fingerprint -Type String
Set-ItemProperty -Path $RegPath -Name 'Version' -Value $AlgoVersion -Type DWord
Set-ItemProperty -Path $RegPath -Name 'CreatedAt' -Value $stamp -Type String

# 2) program-folder binding (when -AppDir is supplied)
if ($AppDir -ne '') {
    $appFull = [System.IO.Path]::GetFullPath($AppDir)
    if (-not (Test-Path -LiteralPath $appFull -PathType Container)) {
        throw ('AppDir does not exist: ' + $appFull)
    }
    $bindingRecord = [ordered]@{
        version     = $AlgoVersion
        machineCode = $identity.Code
        fingerprint = $identity.Fingerprint
        boundAt     = $stamp
    }
    $bindingPath = Join-Path $appFull 'identity.binding'
    Write-TextFile -Path $bindingPath -Text ($bindingRecord | ConvertTo-Json -Compress) -Encoding $utf8NoBom
}

# 3) machine-readable output for the installer
if ($OutFile -ne '') {
    Write-TextFile -Path $OutFile -Text $identity.Code -Encoding ([System.Text.Encoding]::ASCII)
}

Write-Output $identity.Code
exit 0
