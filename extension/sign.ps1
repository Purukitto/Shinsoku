# Signs the Firefox build on AMO as unlisted (self-distributed: signed, never
# shown on the add-ons site) and puts the .xpi where the app bundles it:
# dist/shinsoku-capture.xpi for the next app build, and beside a Windows
# release build already made, so its Add to button uses it straight away.
#
#   ./sign.ps1
#
# Takes the AMO API key from AMO_JWT_ISSUER and AMO_JWT_SECRET, or asks for it.
# AMO signs each version once: bump the version before signing again.

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

$issuer = $env:AMO_JWT_ISSUER
$secret = $env:AMO_JWT_SECRET
if (-not $issuer) { $issuer = Read-Host 'AMO JWT issuer' }
if (-not $secret) {
  $secret = [Net.NetworkCredential]::new('', (Read-Host 'AMO JWT secret' -AsSecureString)).Password
}

& (Join-Path $root 'build.ps1') | Out-Null
$signed = Join-Path $root 'dist/signed'
if (Test-Path $signed) { Remove-Item $signed -Recurse -Force }

# through the environment, not arguments, so the key stays out of the process list
$env:WEB_EXT_API_KEY = $issuer
$env:WEB_EXT_API_SECRET = $secret
try {
  npx --yes web-ext@8 sign --channel unlisted `
    --source-dir (Join-Path $root 'dist/firefox') --artifacts-dir $signed
  if ($LASTEXITCODE -ne 0) { throw 'web-ext sign failed (see above)' }
} finally {
  Remove-Item Env:WEB_EXT_API_KEY, Env:WEB_EXT_API_SECRET -ErrorAction SilentlyContinue
}

$xpi = Get-ChildItem $signed -Filter *.xpi | Select-Object -First 1
if (-not $xpi) { throw 'web-ext sign produced no .xpi' }
$out = Join-Path $root 'dist/shinsoku-capture.xpi'
Copy-Item $xpi.FullName $out -Force
Write-Host "Signed: $out"

$app = Join-Path $root '../app/build/windows/x64/runner/Release/extension'
if (Test-Path $app) {
  Copy-Item $out $app -Force
  Write-Host "Copied beside the release build: Add to in Settings now installs it."
}
