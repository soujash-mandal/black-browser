# Builds windows\build\Simple Browser.exe. Needs the .NET 10 SDK: winget install Microsoft.DotNet.SDK.10
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
  $app = 'build\Simple Browser.exe'
  $to = if (Test-Path $app) { 'build\new' } else { 'build' } # An app that is there offers the new one as an update
  dotnet publish SimpleBrowser.csproj -c Release -o build\made -v quiet
  if ($LASTEXITCODE) { throw 'The build failed.' }
  New-Item -ItemType Directory -Force $to | Out-Null
  Move-Item -Force 'build\made\Simple Browser.exe' $to
  Remove-Item -Recurse -Force build\made
  Write-Output "Made $to\Simple Browser.exe"
} finally { Pop-Location }
