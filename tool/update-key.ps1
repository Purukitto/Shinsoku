# Make the key that signs Shinsoku's updates. Run it once.
#
#   ./tool/update-key.ps1               # make the key; write its public half into the app
#   ./tool/update-key.ps1 -SetSecret    # ...and store the private half as a repository secret
#
# The private half signs each release's update.json in the release workflow
# (the UPDATE_SIGNING_KEY secret). The public half goes into the app
# (core/src/update/public_key.txt), which refuses any update it didn't sign.
# Commit that file: copies built before it was there can't update themselves.
#
# Keep the private key file out of the repository and somewhere safe. A new key
# means copies of the app with the old one can't check the next release, and
# fall back to linking to it until they are updated by hand once.
param(
    [string]$KeyFile = (Join-Path $HOME 'keys/shinsoku-update.pem'),
    [switch]$SetSecret
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

$openssl = (Get-Command openssl -ErrorAction SilentlyContinue).Source
if (-not $openssl) { $openssl = Join-Path $env:ProgramFiles 'Git\usr\bin\openssl.exe' }
if (-not (Test-Path $openssl)) {
    throw 'openssl not found. It comes with Git for Windows; or put it on PATH.'
}

if (Test-Path $KeyFile) {
    throw "$KeyFile already exists. Delete it first only if you mean to replace the key."
}
New-Item -ItemType Directory -Force (Split-Path $KeyFile) | Out-Null
& $openssl genpkey -algorithm ed25519 -out $KeyFile
if ($LASTEXITCODE) { throw 'openssl genpkey failed.' }

# An Ed25519 public key in DER ends with its 32 raw bytes, which is what the app keeps.
$der = [IO.Path]::GetTempFileName()
& $openssl pkey -in $KeyFile -pubout -outform DER -out $der
if ($LASTEXITCODE) { throw 'openssl pkey failed.' }
$bytes = [IO.File]::ReadAllBytes($der)
Remove-Item $der
$public = [Convert]::ToBase64String($bytes[($bytes.Length - 32)..($bytes.Length - 1)])
[IO.File]::WriteAllText((Join-Path $repo 'core/src/update/public_key.txt'), "$public`n")
Write-Host "Private key: $KeyFile"
Write-Host "Public key, written to core/src/update/public_key.txt: $public"

if ($SetSecret) {
    Get-Content $KeyFile -Raw | gh secret set UPDATE_SIGNING_KEY --repo Purukitto/Shinsoku
    if ($LASTEXITCODE) { throw 'gh secret set failed.' }
    Write-Host 'Stored the private key as the UPDATE_SIGNING_KEY repository secret.'
} else {
    Write-Host 'Store the private key as the UPDATE_SIGNING_KEY repository secret:'
    Write-Host "  Get-Content '$KeyFile' -Raw | gh secret set UPDATE_SIGNING_KEY --repo Purukitto/Shinsoku"
}
