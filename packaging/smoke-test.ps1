<#
.SYNOPSIS
  End-to-end smoke test of InlineHtmlImages.exe using the sample files in test.zip.
  Exits non-zero on the first failure.

.EXAMPLE
  .\packaging\smoke-test.ps1 -Exe publish\win-x64\InlineHtmlImages.exe
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Exe,
    [string] $TestZip = (Join-Path $PSScriptRoot '..\test.zip')
)

$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("inlinehtml-test-" + [guid]::NewGuid().ToString('N'))
Expand-Archive -Path $TestZip -DestinationPath $work
$dir = Join-Path $work 'test'

function Invoke-Tool([string[]] $toolArgs) {
    Write-Host "> InlineHtmlImages $toolArgs"
    & $Exe @toolArgs
    if ($LASTEXITCODE -ne 0) { throw "InlineHtmlImages $toolArgs failed, exit code $LASTEXITCODE" }
}
function Assert([bool] $cond, [string] $msg) {
    if (-not $cond) { throw "ASSERT FAILED: $msg" }
    Write-Host "  ok: $msg"
}

Push-Location $dir
try {
    # Help (no args) must succeed.
    Invoke-Tool @('-help')

    # Embed, run from a different directory to prove image paths resolve relative to the html.
    Push-Location $work
    Invoke-Tool @('-embed', '-in', 'test\test.html', '-out', 'test\embeded.html')
    Pop-Location
    $embedded = Get-Content embeded.html -Raw
    Assert ($embedded -notmatch '<img [^>]*src="image\d') 'all <img> local images embedded'
    Assert ($embedded -notmatch 'url\("image') 'background url images embedded'
    Assert ($embedded -match 'data:image/') 'html contains data uris'

    # Output exists, so a second run without -ok must fail and leave the file untouched.
    $before = (Get-FileHash embeded.html).Hash
    & $Exe -embed -in test.html -out embeded.html | Out-Null
    Assert ($LASTEXITCODE -ne 0) 'refuses to overwrite without -ok'
    Assert ((Get-FileHash embeded.html).Hash -eq $before) 'existing output untouched'

    # Exclude with a glob (used to throw a regex error and abort the whole file).
    Invoke-Tool @('-embed', '-in', 'test.html', '-out', 'excluded.html', '-exclude', '*.gif|image2.png')
    $excluded = Get-Content excluded.html -Raw
    Assert ($excluded -match 'src="image1.gif"') 'gif excluded'
    Assert ($excluded -match 'src="image2.png"') 'image2.png excluded'
    Assert ($excluded -notmatch 'src="image3.png"') 'image3.png still embedded'

    # Extract round trip.
    Invoke-Tool @('-extract', '-in', 'embeded.html', '-out', 'raw.html', '-ok')
    Assert (Test-Path cnvimage100.png) 'extracted cnvimage100.png'
    Assert ((Get-Content raw.html -Raw) -notmatch 'base64') 'raw.html has no base64 data'

    # Summary of each.
    foreach ($f in 'test.html', 'embeded.html', 'raw.html') { Invoke-Tool @('-summary', '-in', $f) }

    # Raw base64 file round trip must be byte identical.
    New-Item -ItemType Directory b64 | Out-Null
    Invoke-Tool @('-toB64', '-in', 'image*.png', '-out', 'b64\*.b64')
    Invoke-Tool @('-fromB64', '-in', 'b64\*.b64', '-out', 'b64\*.png')
    foreach ($png in Get-ChildItem image*.png) {
        Assert ((Get-FileHash $png).Hash -eq (Get-FileHash (Join-Path b64 $png.Name)).Hash) "base64 round trip $($png.Name)"
    }

    Write-Host "`nSmoke test PASSED" -ForegroundColor Green
}
finally {
    Pop-Location
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
