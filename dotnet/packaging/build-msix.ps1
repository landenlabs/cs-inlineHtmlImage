<#
.SYNOPSIS
  Package a published InlineHtmlImages folder as an MSIX and optionally sign it.

.EXAMPLE
  dotnet publish dotnet\InlineHtmlImages\InlineHtmlImages.csproj -c Release -r win-x64 -p:PublishSingleFile=true -o publish\win-x64
  .\dotnet\packaging\build-msix.ps1 -PublishDir publish\win-x64 -Version 6.12.10 -Arch x64 -OutFile InlineHtmlImages-x64.msix `
      -Publisher "CN=LanDen Labs" -PfxPath my.pfx -PfxPassword secret
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $PublishDir,
    [Parameter(Mandatory)] [string] $Version,
    [Parameter(Mandatory)] [ValidateSet('x64', 'arm64', 'x86')] [string] $Arch,
    [Parameter(Mandatory)] [string] $OutFile,
    [Parameter(Mandatory)] [string] $Publisher,
    [string] $PfxPath,
    [string] $PfxPassword,
    [string] $TimestampUrl
)

$ErrorActionPreference = 'Stop'

function Find-SdkTool([string] $name) {
    $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    $tool = Get-ChildItem -Path $kits -Filter $name -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\' } |
        Sort-Object { $v = $null; [void][version]::TryParse($_.Directory.Parent.Name, [ref]$v); $v } |
        Select-Object -Last 1
    if (-not $tool) { throw "$name not found under $kits - install the Windows 10/11 SDK" }
    return $tool.FullName
}

# MSIX needs a 4-part numeric version: 6.12.10 -> 6.12.10.0, 6.12 -> 6.12.0.0
$numeric = ($Version -split '[-+]')[0]
$parts = @($numeric.Split('.') | ForEach-Object { [int]$_ })
while ($parts.Count -lt 4) { $parts += 0 }
$msixVersion = ($parts[0..3] -join '.')

$root = $PSScriptRoot
$layout = Join-Path ([System.IO.Path]::GetTempPath()) ("msix-layout-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $layout | Out-Null
try {
    Copy-Item -Path (Join-Path $PublishDir '*') -Destination $layout -Recurse
    Get-ChildItem $layout -Filter *.pdb -Recurse | Remove-Item
    Copy-Item -Path (Join-Path $root 'msix\Assets') -Destination $layout -Recurse

    $manifest = Get-Content (Join-Path $root 'msix\AppxManifest.xml') -Raw
    $manifest = $manifest.Replace('$(Version)', $msixVersion).Replace('$(Arch)', $Arch).Replace('$(Publisher)', [System.Security.SecurityElement]::Escape($Publisher))
    Set-Content -Path (Join-Path $layout 'AppxManifest.xml') -Value $manifest -Encoding utf8

    $makeappx = Find-SdkTool 'makeappx.exe'
    & $makeappx pack /o /h SHA256 /d $layout /p $OutFile
    if ($LASTEXITCODE -ne 0) { throw "makeappx failed ($LASTEXITCODE)" }

    if ($PfxPath) {
        $signtool = Find-SdkTool 'signtool.exe'
        $signArgs = @('sign', '/fd', 'SHA256', '/f', $PfxPath)
        if ($PfxPassword) { $signArgs += @('/p', $PfxPassword) }
        if ($TimestampUrl) { $signArgs += @('/tr', $TimestampUrl, '/td', 'SHA256') }
        & $signtool @signArgs $OutFile
        if ($LASTEXITCODE -ne 0) { throw "signtool failed ($LASTEXITCODE)" }
    }
    else {
        Write-Warning "No -PfxPath given: $OutFile is unsigned and cannot be installed until signed."
    }

    Write-Host "Created $OutFile (version $msixVersion, $Arch)"
}
finally {
    Remove-Item -Recurse -Force $layout -ErrorAction SilentlyContinue
}
