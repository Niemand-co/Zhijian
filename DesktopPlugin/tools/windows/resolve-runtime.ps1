#Requires -Version 5.1
# Developer diagnostic only. Nothing from the package is launched.
[CmdletBinding()]
param([switch]$CodexOnly)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'This diagnostic needs Windows and the current user desktop app installation.'
}
$module = [IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\Modules\Appx\Appx.psd1')
if ($PSVersionTable.PSEdition -eq 'Core') {
    Import-Module -Name $module -UseWindowsPowerShell -WarningAction SilentlyContinue
} else {
    Import-Module -Name $module
}

function Test-ZhijianDesktopFile {
    param([string]$Root, [string]$FilePath)
    try {
        if (-not [IO.File]::Exists($FilePath)) { return $false }
        $path = $FilePath
        while ($path) {
            if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { return $false }
            if ($path -eq $Root) { return $true }
            $path = [IO.Path]::GetDirectoryName($path)
        }
    } catch { return $false }
    return $false
}

$packages = @(Appx\Get-AppxPackage -Name 'OpenAI.Codex' |
    Where-Object {
        $_.Name -eq 'OpenAI.Codex' -and
        $_.Publisher -eq 'CN=50BDFD77-8903-4850-9FFE-6E8522F64D5B' -and
        [string]$_.SignatureKind -eq 'Store' -and
        [string]$_.Status -eq 'Ok' -and -not $_.IsDevelopmentMode
    } | Sort-Object -Property { [Version]$_.Version } -Descending)
if (-not $packages.Count) {
    throw 'No healthy OpenAI.Codex Store installation for this Windows user. Check the desktop app and publisher.'
}
$package = $packages[0]
$root = [string]$package.InstallLocation
if ($root -notmatch '^[a-zA-Z]:\\[^:]+' -or $root.Substring(2).Contains(':') -or
    [IO.Path]::GetFullPath($root) -ne $root -or [IO.DriveInfo]::new($root.Substring(0,1)).DriveType -ne [IO.DriveType]::Fixed) {
    throw 'Expected a local fixed-volume MSIX installation.'
}
$codex = [IO.Path]::Combine($root, 'app\resources\codex.exe')
if (-not (Test-ZhijianDesktopFile $root $codex)) {
    throw 'Cannot verify the desktop App Server executable. Check the current MSIX layout.'
}
$node = $null
if (-not $CodexOnly) {
    $node = [IO.Path]::Combine($root, 'app\resources\cua_node\bin\node.exe')
    if (-not (Test-ZhijianDesktopFile $root $node)) {
        throw 'No bundled Node at the inspected location. Use -CodexOnly for native plugin diagnostics.'
    }
}
[pscustomobject]@{ Codex = $codex; Node = $node; Version = [string]$package.Version; Source = 'OpenAI.Codex' }
