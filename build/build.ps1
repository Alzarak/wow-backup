<#
.SYNOPSIS
Builds WoW-Backup.exe from wow-backup.ps1 using the PS2EXE module.

.EXAMPLE
.\build.ps1            # uses the version in wow-backup.ps1

.EXAMPLE
.\build.ps1 2.0.0
#>
param(
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')]
    [string]$Version
)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$source_file = Join-Path $PSScriptRoot "..\wow-backup.ps1"
$output_file = Join-Path $PSScriptRoot "WoW-Backup.exe"
$application_name = "WoW Backup"
$author_name = "Shane"

if (-not $Version) {
    $match = Select-String -LiteralPath $source_file -Pattern "\`$script:ToolVersion\s*=\s*'([^']+)'" | Select-Object -First 1
    if (-not $match) { throw "Could not read ToolVersion from $source_file, pass a version instead." }
    $Version = $match.Matches[0].Groups[1].Value
}

if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    Write-Output "Installing the ps2exe module for the current user..."
    Install-Module -Name ps2exe -Scope CurrentUser -Force
}
Import-Module ps2exe

if (Test-Path -LiteralPath $output_file) {
    Remove-Item -LiteralPath $output_file -Force
}

Write-Output "Building $output_file version $Version"
Invoke-PS2EXE `
    -inputFile $source_file `
    -outputFile $output_file `
    -iconFile (Join-Path $PSScriptRoot "icon.ico") `
    -title $application_name `
    -description $application_name `
    -product $application_name `
    -company $author_name `
    -copyright $author_name `
    -version $Version `
    -STA `
    -supportOS `
    -DPIAware

if (-not (Test-Path -LiteralPath $output_file)) {
    throw "Build failed, $output_file was not created."
}
