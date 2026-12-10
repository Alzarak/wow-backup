#Requires -Version 5.1
<#
.SYNOPSIS
Back up and restore World of Warcraft settings and addons.

.DESCRIPTION
Creates a .zip archive of the WTF, Interface and Fonts folders of one WoW version
(_retail_, _classic_, _classic_era_, _ptr_, ...) and restores it again later.

Works with Windows PowerShell 5.1 (built into Windows 10 and 11) and PowerShell 7.

.PARAMETER WowPath
Optional path to your World of Warcraft folder (the one containing _retail_, _classic_, ...).
When omitted the script looks it up in the registry and in common install locations.

.EXAMPLE
powershell.exe -ExecutionPolicy Bypass -File .\wow-backup.ps1

.EXAMPLE
.\wow-backup.ps1 -WowPath "D:\Games\World of Warcraft"
#>
param(
    [string]$WowPath
)

$ErrorActionPreference = "Stop"

$script:ToolVersion = '2.0.1'
$script:BackupFolders = @('WTF', 'Interface', 'Fonts')
$script:MetadataFileName = 'wow-backup.json'
$script:FlavorPattern = '^_[A-Za-z0-9_]+_$'

# Known WoW version folders, in the order they are listed. Any other "_name_" folder
# Blizzard adds later is still detected automatically, it just has no friendly label.
$script:FlavorLabels = [ordered]@{
    '_retail_'          = 'Retail'
    '_ptr_'             = 'Retail PTR'
    '_xptr_'            = 'Retail Experimental PTR'
    '_beta_'            = 'Retail Beta'
    '_classic_'         = 'Classic (progression)'
    '_classic_ptr_'     = 'Classic PTR'
    '_classic_beta_'    = 'Classic Beta'
    '_anniversary_'     = 'Classic Anniversary'
    '_classic_era_'     = 'Classic Era / Hardcore'
    '_classic_era_ptr_' = 'Classic Era PTR'
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
}

#region Core logic (no user interaction)

function Get-FlavorLabel {
    param([string]$Name)
    if ($Name -and $script:FlavorLabels.Contains($Name.ToLowerInvariant())) {
        return $script:FlavorLabels[$Name.ToLowerInvariant()]
    }
    return ''
}

function ConvertTo-FlavorFromFileName {
    <# Gets the WoW version folder from a backup file name, e.g. "_classic_era_2026-11-29_14-05-00.zip". #>
    param([string]$FileName)
    if ($FileName -match '^(_[A-Za-z0-9_]+?_)(?=\d)') {
        return $Matches[1].ToLowerInvariant()
    }
    return $null
}

function ConvertTo-WowRoot {
    <# Normalizes a registry value or user selection to the WoW root folder. #>
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $p = $Path.Trim().Trim('"').TrimEnd('\', '/')
    if ($p -match '\.exe$') { $p = Split-Path -Parent $p }
    if ($p -and ((Split-Path -Leaf $p) -match $script:FlavorPattern)) { $p = Split-Path -Parent $p }
    if ($p -match '^[A-Za-z]:$') { $p += '\' }
    if ([string]::IsNullOrWhiteSpace($p)) { return $null }
    return $p
}

function Test-WowRoot {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    $flavors = @(Get-ChildItem -LiteralPath $Path -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $script:FlavorPattern })
    return ($flavors.Count -gt 0)
}

function Find-WowRoot {
    <# Returns every World of Warcraft folder that could be found on this PC. #>
    $candidates = New-Object System.Collections.Generic.List[string]

    if ($WowPath) { $candidates.Add((ConvertTo-WowRoot $WowPath)) }

    # Battle.net writes these when it installs the game.
    $registryKeys = @(
        'HKLM:\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft',
        'HKLM:\SOFTWARE\Blizzard Entertainment\World of Warcraft',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\World of Warcraft',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\World of Warcraft'
    )
    foreach ($key in $registryKeys) {
        $props = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        foreach ($name in 'InstallPath', 'InstallLocation', 'GamePath') {
            $value = $props.$name
            if ($value) { $candidates.Add((ConvertTo-WowRoot $value)) }
        }
    }

    # Common install locations on every local drive.
    $relativePaths = @(
        'Program Files (x86)\World of Warcraft',
        'Program Files\World of Warcraft',
        'World of Warcraft',
        'Games\World of Warcraft',
        'Battle.net\World of Warcraft',
        'Blizzard\World of Warcraft'
    )
    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        try {
            if ($drive.DriveType -ne 'Fixed' -or -not $drive.IsReady) { continue }
        } catch { continue }
        foreach ($relative in $relativePaths) {
            $candidates.Add((Join-Path $drive.RootDirectory.FullName $relative))
        }
    }

    $seen = @{}
    foreach ($candidate in $candidates) {
        if (-not $candidate -or -not (Test-WowRoot $candidate)) { continue }
        $full = (Get-Item -LiteralPath $candidate).FullName.TrimEnd('\', '/')
        if ($full -match '^[A-Za-z]:$') { $full += '\' }
        $key = $full.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $full
    }
}

function Get-WowFlavors {
    <# Lists the WoW version folders (_retail_, _classic_, ...) inside a WoW root folder. #>
    param([Parameter(Mandatory)][string]$WowRoot)
    $order = @($script:FlavorLabels.Keys)
    Get-ChildItem -LiteralPath $WowRoot -Directory |
        Where-Object { $_.Name -match $script:FlavorPattern } |
        ForEach-Object {
            $dir = $_
            [pscustomobject]@{
                Name    = $dir.Name
                Path    = $dir.FullName
                Label   = Get-FlavorLabel $dir.Name
                Folders = @($script:BackupFolders | Where-Object { Test-Path -LiteralPath (Join-Path $dir.FullName $_) -PathType Container })
            }
        } |
        Sort-Object @{ Expression = { $i = [array]::IndexOf($order, $_.Name.ToLowerInvariant()); if ($i -lt 0) { 999 } else { $i } } }, Name
}

function New-WowBackupArchive {
    <# Zips the WTF / Interface / Fonts folders of one WoW version folder. #>
    param(
        [Parameter(Mandatory)][string]$FlavorPath,
        [Parameter(Mandatory)][string]$DestinationPath,
        [string[]]$Folders = $script:BackupFolders
    )

    $flavorDir = Get-Item -LiteralPath $FlavorPath
    $root = $flavorDir.FullName.TrimEnd('\', '/')
    $included = @($Folders | Where-Object { Test-Path -LiteralPath (Join-Path $root $_) -PathType Container })
    if ($included.Count -eq 0) {
        throw "No $($Folders -join ', ') folder found in $root. Start this version of WoW once so it creates them."
    }

    $files = @(foreach ($folder in $included) {
            Get-ChildItem -LiteralPath (Join-Path $root $folder) -Recurse -File -Force
        })

    $skipped = New-Object System.Collections.Generic.List[string]
    $activity = "Creating backup $(Split-Path -Leaf $DestinationPath)"
    $zip = $null
    $completed = $false
    $closeError = $null
    $stream = [System.IO.File]::Open($DestinationPath, [System.IO.FileMode]::CreateNew)
    try {
        $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)

        # A folder entry for each included folder, so even an empty folder is restored.
        foreach ($folder in $included) { [void]$zip.CreateEntry("$folder/") }

        for ($i = 0; $i -lt $files.Count; $i++) {
            $file = $files[$i]
            if ($i % 100 -eq 0) {
                Write-Progress -Activity $activity -Status "$i of $($files.Count) files" -PercentComplete ([int](100 * $i / $files.Count))
            }
            # Zip entries always use forward slashes so the archive opens correctly everywhere.
            $entryName = $file.FullName.Substring($root.Length + 1).Replace('\', '/')
            # Only a file that cannot be opened is skipped; errors writing the archive abort the backup.
            try {
                $source = New-Object System.IO.FileStream($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
            } catch {
                $skipped.Add($file.FullName)
                continue
            }
            try {
                $entry = $zip.CreateEntry($entryName, [System.IO.Compression.CompressionLevel]::Optimal)
                try { $entry.LastWriteTime = $file.LastWriteTime } catch { }  # zip dates only cover 1980-2107
                $entryStream = $entry.Open()
                try { $source.CopyTo($entryStream) } finally { $entryStream.Dispose() }
            } finally {
                $source.Dispose()
            }
        }

        $metadata = [ordered]@{
            tool        = 'wow-backup'
            toolVersion = $script:ToolVersion
            flavor      = $flavorDir.Name
            created     = (Get-Date).ToString('o')
            folders     = $included
        }
        $metaEntry = $zip.CreateEntry($script:MetadataFileName)
        $writer = New-Object System.IO.StreamWriter($metaEntry.Open())
        try { $writer.Write(($metadata | ConvertTo-Json)) } finally { $writer.Dispose() }

        $completed = $true
    } finally {
        Write-Progress -Activity $activity -Completed
        # Closing the zip writes its central directory, so the backup only counts once both closes succeed.
        try { if ($zip) { $zip.Dispose() } } catch { $completed = $false; if (-not $closeError) { $closeError = $_ } }
        try { if ($stream) { $stream.Dispose() } } catch { $completed = $false; if (-not $closeError) { $closeError = $_ } }
        if (-not $completed -and (Test-Path -LiteralPath $DestinationPath)) {
            Remove-Item -LiteralPath $DestinationPath -Force -ErrorAction SilentlyContinue
        }
    }
    if ($closeError) { throw $closeError }

    [pscustomobject]@{
        Path      = (Get-Item -LiteralPath $DestinationPath).FullName
        Flavor    = $flavorDir.Name
        Folders   = $included
        FileCount = $files.Count - $skipped.Count
        Skipped   = @($skipped)
        Size      = (Get-Item -LiteralPath $DestinationPath).Length
    }
}

function Get-WowBackupInfo {
    <# Reads which WoW version and folders a backup archive contains, without extracting it. #>
    param([Parameter(Mandatory)][string]$ArchivePath)

    $metadata = $null
    $folders = @()
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $metaEntry = $zip.GetEntry($script:MetadataFileName)
        if ($metaEntry) {
            $reader = New-Object System.IO.StreamReader($metaEntry.Open())
            try { $metadata = $reader.ReadToEnd() | ConvertFrom-Json } catch { $metadata = $null } finally { $reader.Dispose() }
        }
        foreach ($entry in $zip.Entries) {
            # Backups made by older versions with Compress-Archive may use backslashes.
            $name = $entry.FullName.Replace('\', '/')
            $top = $name.Split('/')[0]
            if ($name.Length -le $top.Length) { continue }
            foreach ($folder in $script:BackupFolders) {
                if ($top -ieq $folder -and $folders -notcontains $folder) { $folders += $folder }
            }
        }
    } finally {
        $zip.Dispose()
    }

    $flavor = $null
    if ($metadata -and $metadata.flavor -and ($metadata.flavor -match $script:FlavorPattern)) {
        $flavor = ([string]$metadata.flavor).ToLowerInvariant()
    } else {
        $flavor = ConvertTo-FlavorFromFileName (Split-Path -Leaf $ArchivePath)
    }

    $created = $null
    if ($metadata) { $created = $metadata.created }

    [pscustomobject]@{
        Path    = (Get-Item -LiteralPath $ArchivePath).FullName
        Flavor  = $flavor
        Folders = @($script:BackupFolders | Where-Object { $folders -contains $_ })
        Created = $created
    }
}

function Expand-WowBackupArchive {
    <# Extracts only the WTF / Interface / Fonts entries of a backup into a folder. #>
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string[]]$Folders
    )

    $separator = [System.IO.Path]::DirectorySeparatorChar
    $destRoot = [System.IO.Path]::GetFullPath($Destination).TrimEnd('\', '/') + $separator
    $activity = "Extracting $(Split-Path -Leaf $ArchivePath)"
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $entries = $zip.Entries
        $count = $entries.Count
        $i = 0
        foreach ($entry in $entries) {
            if ($i % 100 -eq 0) {
                Write-Progress -Activity $activity -Status "$i of $count files" -PercentComplete ([int](100 * $i / [Math]::Max($count, 1)))
            }
            $i++

            $name = $entry.FullName.Replace('\', '/')
            $parts = $name.Split('/')
            if ($parts.Count -lt 2) { continue }
            # Plain loops and .NET calls here: per-entry pipelines are very slow on large addon folders.
            $folder = $null
            foreach ($candidate in $Folders) {
                if ($candidate -ieq $parts[0]) { $folder = $candidate; break }
            }
            if (-not $folder) { continue }

            $relative = (@($folder) + $parts[1..($parts.Count - 1)]) -join $separator
            $destPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($destRoot, $relative))
            if (-not $destPath.StartsWith($destRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Backup archive contains an unsafe path and was not restored: $($entry.FullName)"
            }

            if ($name.EndsWith('/')) {
                [void][System.IO.Directory]::CreateDirectory($destPath)
                continue
            }
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($destPath))
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destPath, $true)
        }
        foreach ($folder in $Folders) {
            [void][System.IO.Directory]::CreateDirectory((Join-Path $destRoot $folder))
        }
    } finally {
        Write-Progress -Activity $activity -Completed
        $zip.Dispose()
    }
}

function Remove-DirectoryNoFollow {
    <#
    Deletes a folder tree without following symbolic links or junctions: a link is removed,
    never what it points to. Remove-Item -Recurse follows them in Windows PowerShell 5.1.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        [System.IO.Directory]::Delete($item.FullName, $false)
        return
    }
    foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force)) {
        if ($child.PSIsContainer) {
            Remove-DirectoryNoFollow -Path $child.FullName
        } else {
            Remove-Item -LiteralPath $child.FullName -Force
        }
    }
    Remove-Item -LiteralPath $item.FullName -Force
}

function Restore-WowBackupArchive {
    <#
    Replaces the folders contained in the backup inside a WoW version folder.
    Folders that are not in the backup are left alone. The current folders are moved
    aside first and put back if anything goes wrong.
    #>
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string]$FlavorPath,
        [switch]$KeepPrevious
    )

    $info = Get-WowBackupInfo -ArchivePath $ArchivePath
    if ($info.Folders.Count -eq 0) {
        throw "The archive does not contain a $($script:BackupFolders -join ', ') folder, so it is not a WoW backup."
    }

    $target = (Get-Item -LiteralPath $FlavorPath).FullName.TrimEnd('\', '/')
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    # Extract next to the live folders (same drive) so the final step is a quick rename.
    $staging = Join-Path $target ".wow-backup-restore-$stamp"
    $movedAside = @()
    $restored = @()

    [void](New-Item -ItemType Directory -Path $staging)
    try {
        Expand-WowBackupArchive -ArchivePath $info.Path -Destination $staging -Folders $info.Folders

        try {
            foreach ($folder in $info.Folders) {
                $live = Join-Path $target $folder
                if (Test-Path -LiteralPath $live) {
                    $asideName = "$folder.pre-restore-$stamp"
                    Rename-Item -LiteralPath $live -NewName $asideName
                    $movedAside += [pscustomobject]@{ Live = $live; Aside = (Join-Path $target $asideName) }
                }
                Move-Item -LiteralPath (Join-Path $staging $folder) -Destination $live
                $restored += $live
            }
        } catch {
            $failure = $_.Exception.Message
            foreach ($path in $restored) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
            $notRolledBack = @()
            foreach ($moved in $movedAside) {
                if (-not (Test-Path -LiteralPath $moved.Live)) {
                    Rename-Item -LiteralPath $moved.Aside -NewName (Split-Path -Leaf $moved.Live) -ErrorAction SilentlyContinue
                }
                if (Test-Path -LiteralPath $moved.Aside) { $notRolledBack += $moved.Aside }
            }
            $message = "Restore failed and was rolled back: $failure"
            if ($notRolledBack.Count -gt 0) {
                $message += " Your previous folders could not all be put back and are still here: $($notRolledBack -join '; ')"
            }
            throw $message
        }
    } finally {
        if (Test-Path -LiteralPath $staging) {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $leftovers = @()
    foreach ($moved in $movedAside) {
        if ($KeepPrevious) { $leftovers += $moved.Aside; continue }
        try {
            Remove-DirectoryNoFollow -Path $moved.Aside
        } catch {
            $leftovers += $moved.Aside
        }
    }

    [pscustomobject]@{
        Target    = $target
        Folders   = $info.Folders
        Leftovers = $leftovers
    }
}

function Get-RunningWow {
    # Wow.exe, WowClassic.exe and their PTR/beta variants (WowT, WowB, WowClassicT, ...).
    @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -cmatch '^Wow(Classic)?[A-Z]?(-64)?$' })
}

function Get-InnermostErrorMessage {
    <# The useful message of an error, without PowerShell's "Exception calling ..." wrappers. #>
    param($ErrorRecord)
    $exception = $ErrorRecord
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $exception = $ErrorRecord.Exception }
    while ($exception.InnerException) { $exception = $exception.InnerException }
    return $exception.Message
}

function Initialize-BackupFolder {
    <# Creates the backup folder if needed and returns its full path. Errors name the full path. #>
    param([Parameter(Mandatory)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    if (Test-Path -LiteralPath $full -PathType Leaf) {
        throw [System.IO.IOException]::new("A file named '$full' is in the way of the backup folder.")
    }
    try {
        [void][System.IO.Directory]::CreateDirectory($full)
    } catch {
        $inner = $_.Exception
        while ($inner.InnerException) { $inner = $inner.InnerException }
        throw [System.IO.IOException]::new("Could not create the backup folder '$full': $($inner.Message)", $inner)
    }
    return $full
}

function Format-Size {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N0} KB' -f ($Bytes / 1KB) }
    return "$Bytes bytes"
}

#endregion

#region User interface

function Exit-Script {
    param([int]$Code = 0)
    Write-Host ""
    [void](Read-Host "Press <enter> or close this window to exit")
    exit $Code
}

function Read-Answer {
    param([string]$Prompt)
    return "$(Read-Host $Prompt)".Trim().Trim('"')
}

function Show-Menu {
    <# Numbered console menu. Returns the 0-based index, or -1 when "Browse" was chosen. #>
    param([string]$Title, [string[]]$Items, [switch]$AllowBrowse)
    Write-Host ""
    Write-Host $Title -ForegroundColor Cyan
    for ($i = 0; $i -lt $Items.Count; $i++) {
        Write-Host ("  {0}. {1}" -f ($i + 1), $Items[$i])
    }
    if ($AllowBrowse) { Write-Host "  B. Browse for a different folder..." }
    Write-Host "  Q. Quit"
    Write-Host ""

    $prompt = if ($Items.Count -eq 1) { "Enter your choice (press <enter> for 1)" } else { "Enter your choice" }
    while ($true) {
        $answer = Read-Answer $prompt
        if ($answer -eq '' -and $Items.Count -eq 1) { return 0 }
        if ($answer -ieq 'q') { Exit-Script }
        if ($AllowBrowse -and $answer -ieq 'b') { return -1 }
        $number = 0
        if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $Items.Count) {
            return $number - 1
        }
        Write-Host "Invalid choice, please try again." -ForegroundColor Yellow
    }
}

function Show-WinFormsDialog {
    <# Shows a dialog on top of the console window (Windows Terminal otherwise hides it). #>
    param($Dialog)
    $owner = New-Object System.Windows.Forms.Form
    $owner.TopMost = $true
    $owner.ShowInTaskbar = $false
    try {
        return $Dialog.ShowDialog($owner)
    } finally {
        $owner.Dispose()
    }
}

function Select-FolderDialog {
    param([string]$Description, [string]$InitialPath)
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    $dialog.ShowNewFolderButton = $true
    if ($dialog.PSObject.Properties['UseDescriptionForTitle']) { $dialog.UseDescriptionForTitle = $true }
    if ($InitialPath -and (Test-Path -LiteralPath $InitialPath)) { $dialog.SelectedPath = $InitialPath }
    try {
        if ((Show-WinFormsDialog $dialog) -eq [System.Windows.Forms.DialogResult]::OK) {
            return $dialog.SelectedPath
        }
        return $null
    } finally {
        $dialog.Dispose()
    }
}

function Select-FileDialog {
    param([string]$Title, [string]$InitialPath)
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = $Title
    $dialog.Filter = 'ZIP Files (*.zip)|*.zip|All Files (*.*)|*.*'
    $dialog.Multiselect = $false
    $dialog.RestoreDirectory = $true
    if ($InitialPath -and (Test-Path -LiteralPath $InitialPath)) { $dialog.InitialDirectory = $InitialPath }
    try {
        if ((Show-WinFormsDialog $dialog) -eq [System.Windows.Forms.DialogResult]::OK) {
            return $dialog.FileName
        }
        return $null
    } finally {
        $dialog.Dispose()
    }
}

function Get-DefaultBackupFolder {
    Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WoW Backups'
}

function Select-WowRoot {
    Write-Host ""
    Write-Host "Looking for World of Warcraft..."
    $found = @(Find-WowRoot)
    if ($found.Count -gt 0) {
        $choice = Show-Menu -Title "World of Warcraft installation:" -Items $found -AllowBrowse
        if ($choice -ge 0) { return $found[$choice] }
    } else {
        Write-Host "Could not find World of Warcraft automatically, please select its folder." -ForegroundColor Yellow
    }

    while ($true) {
        $path = Select-FolderDialog -Description "Select your World of Warcraft folder (the one that contains _retail_, _classic_, ...)."
        if (-not $path) { throw "No World of Warcraft folder selected." }
        $root = ConvertTo-WowRoot $path
        if (Test-WowRoot $root) { return (Get-Item -LiteralPath $root).FullName }
        Write-Host "No WoW version folders (_retail_, _classic_, ...) found in: $path" -ForegroundColor Yellow
        Write-Host "Please select the main World of Warcraft folder." -ForegroundColor Yellow
    }
}

function Format-FlavorItem {
    param($Flavor)
    $label = if ($Flavor.Label) { $Flavor.Label } else { 'Unknown version' }
    $folders = if ($Flavor.Folders.Count -gt 0) { $Flavor.Folders -join ', ' } else { 'no settings yet' }
    return ('{0,-20} {1,-28} [{2}]' -f $Flavor.Name, $label, $folders)
}

function Wait-WowClosed {
    while ($true) {
        $running = Get-RunningWow
        if ($running.Count -eq 0) { return }
        $names = ($running | ForEach-Object { "$($_.ProcessName).exe" } | Sort-Object -Unique) -join ', '
        Write-Host ""
        Write-Host "World of Warcraft is still running ($names)." -ForegroundColor Yellow
        Write-Host "Please exit the game completely. WoW saves your settings to the WTF folder when it closes." -ForegroundColor Yellow
        $answer = Read-Answer "Press <enter> to check again, or type Q to quit"
        if ($answer -ieq 'q') { Exit-Script }
    }
}

function Invoke-BackupWizard {
    $wowRoot = Select-WowRoot
    Write-Host "Using World of Warcraft folder: $wowRoot"

    $flavors = @(Get-WowFlavors -WowRoot $wowRoot | Where-Object { $_.Folders.Count -gt 0 })
    if ($flavors.Count -eq 0) {
        throw "No WoW version in $wowRoot has a WTF, Interface or Fonts folder yet. Start the game once first."
    }
    $choice = Show-Menu -Title "Choose the version of WoW to back up:" -Items @($flavors | ForEach-Object { Format-FlavorItem $_ })
    $flavor = $flavors[$choice]

    Wait-WowClosed

    $destination = Get-DefaultBackupFolder
    Write-Host ""
    Write-Host "The backup will be saved in: $destination"
    $answer = Read-Answer "Press <enter> to use this folder, or type B to browse for a different one"
    if ($answer -ieq 'b') {
        $initial = if (Test-Path -LiteralPath $destination) { $destination } else { [Environment]::GetFolderPath('MyDocuments') }
        $destination = Select-FolderDialog -Description "Select the folder where the backup file will be saved." -InitialPath $initial
        if (-not $destination) { throw "No backup folder selected." }
    }

    $fileName = "$($flavor.Name)$(Get-Date -Format 'yyyy-MM-dd_HH-mm-ss').zip"
    $filePath = Join-Path $destination $fileName

    Write-Host ""
    Write-Host "Will back up WoW with the following settings:"
    Write-Host "--------------------------------------------------------------------------------"
    Write-Host "WoW Version:        $($flavor.Name) $($flavor.Label)"
    Write-Host "Source Folder:      $($flavor.Path)"
    Write-Host "Folders:            $($flavor.Folders -join ', ')"
    Write-Host "Backup Folder:      $destination"
    Write-Host "Backup File Name:   $fileName"
    Write-Host "--------------------------------------------------------------------------------"
    Write-Host ""
    $answer = Read-Answer "Press <enter> to start the backup, or type Q to quit"
    if ($answer -ieq 'q') { Exit-Script }

    $result = $null
    while (-not $result) {
        Wait-WowClosed
        try {
            $destination = Initialize-BackupFolder -Path $destination
            $filePath = Join-Path $destination $fileName
            Write-Host "Creating backup archive, please wait..."
            $result = New-WowBackupArchive -FlavorPath $flavor.Path -DestinationPath $filePath
        } catch {
            Write-Host ""
            Write-Host "Could not save the backup in: $destination" -ForegroundColor Red
            Write-Host "  $(Get-InnermostErrorMessage $_)" -ForegroundColor Red
            Write-Host ""
            Write-Host "Windows Security's 'Controlled folder access' often blocks apps from saving in Documents," -ForegroundColor Yellow
            Write-Host "Desktop and Pictures, and reports it as a missing file. Either allow this app under" -ForegroundColor Yellow
            Write-Host "Windows Security > Virus & threat protection > Ransomware protection > Allow an app," -ForegroundColor Yellow
            Write-Host "or save the backup somewhere else, such as C:\WoW Backups or another drive." -ForegroundColor Yellow
            Write-Host ""
            $answer = Read-Answer "Type B to choose a different folder, press <enter> to try again, or type Q to quit"
            if ($answer -ieq 'q') { Exit-Script 1 }
            if ($answer -ieq 'b') {
                $picked = Select-FolderDialog -Description "Select the folder where the backup file will be saved." -InitialPath ([Environment]::GetFolderPath('MyComputer'))
                if (-not $picked) { throw "No backup folder selected." }
                $destination = $picked
            }
        }
    }

    Write-Host ""
    Write-Host "Success! WoW backup has completed." -ForegroundColor Green
    Write-Host ""
    Write-Host "Backup File:   $($result.Path)"
    Write-Host "Size:          $(Format-Size $result.Size) ($($result.FileCount) files)"
    if ($result.Skipped.Count -gt 0) {
        Write-Host ""
        Write-Host "$($result.Skipped.Count) file(s) could not be read and were skipped:" -ForegroundColor Yellow
        $result.Skipped | Select-Object -First 10 | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
    }
}

function Invoke-RestoreWizard {
    Write-Host ""
    Write-Host "Please select the backup archive to restore..."
    $initial = Get-DefaultBackupFolder
    if (-not (Test-Path -LiteralPath $initial)) { $initial = [Environment]::GetFolderPath('MyDocuments') }
    $archivePath = Select-FileDialog -Title "Select the backup file to restore" -InitialPath $initial
    if (-not $archivePath) { throw "No backup archive selected." }
    Write-Host "Using backup archive: $archivePath"

    $info = Get-WowBackupInfo -ArchivePath $archivePath
    if ($info.Folders.Count -eq 0) {
        throw "This archive does not contain a WTF, Interface or Fonts folder, so it is not a WoW backup."
    }

    $wowRoot = Select-WowRoot
    Write-Host "Using World of Warcraft folder: $wowRoot"

    $flavors = @(Get-WowFlavors -WowRoot $wowRoot)
    $flavor = $flavors | Where-Object { $_.Name -ieq $info.Flavor } | Select-Object -First 1
    if ($flavor) {
        Write-Host "Backup is for $($flavor.Name) $($flavor.Label)"
    } else {
        Write-Host ""
        if ($info.Flavor) {
            Write-Host "This backup is for $($info.Flavor), which is not installed in $wowRoot." -ForegroundColor Yellow
            Write-Host "Install it and start it once, or choose a different version to restore into." -ForegroundColor Yellow
        } else {
            Write-Host "Could not tell which WoW version this backup is for (the file may have been renamed)." -ForegroundColor Yellow
        }
        $choice = Show-Menu -Title "Choose the version of WoW to restore into:" -Items @($flavors | ForEach-Object { Format-FlavorItem $_ })
        $flavor = $flavors[$choice]
    }

    Wait-WowClosed

    Write-Host ""
    Write-Host "Will restore WoW with the following settings:"
    Write-Host "--------------------------------------------------------------------------------"
    Write-Host "Backup File:        $($info.Path)"
    if ($info.Created) {
        Write-Host "Backup Created:     $($info.Created)"
    }
    Write-Host "Restore Into:       $($flavor.Path)"
    foreach ($folder in $info.Folders) {
        $state = if (Test-Path -LiteralPath (Join-Path $flavor.Path $folder)) { 'will be REPLACED' } else { 'will be created' }
        Write-Host ("{0,-20}{1}" -f "$folder Folder:", "$(Join-Path $flavor.Path $folder) ($state)")
    }
    Write-Host "--------------------------------------------------------------------------------"
    Write-Host ""
    Write-Host "Please review the details above! The folders listed will be replaced by the backup."
    Write-Host ""

    do {
        $answer = Read-Answer 'To start the restore type "proceed", or type Q to quit'
        if ($answer -ieq 'q') { Exit-Script }
    } while ($answer -ine 'proceed')

    Wait-WowClosed
    Write-Host "Restoring backup, please wait..."
    $result = Restore-WowBackupArchive -ArchivePath $info.Path -FlavorPath $flavor.Path

    Write-Host ""
    Write-Host "Success! WoW restore has completed." -ForegroundColor Green
    Write-Host "Restored $($result.Folders -join ', ') into $($result.Target)"
    if ($result.Leftovers.Count -gt 0) {
        Write-Host ""
        Write-Host "Your previous folders could not be deleted, you can remove them manually:" -ForegroundColor Yellow
        $result.Leftovers | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
    }
}

function Write-ErrorHint {
    param($ErrorRecord)
    $exception = $ErrorRecord.Exception
    $denied = $false
    while ($exception) {
        if ($exception -is [System.UnauthorizedAccessException]) { $denied = $true }
        $exception = $exception.InnerException
    }
    if ($denied) {
        Write-Host ""
        Write-Host "Windows denied access to a file or folder. Things to try:" -ForegroundColor Yellow
        Write-Host "  - If 'Controlled folder access' is on in Windows Security, allow this app or pick another folder." -ForegroundColor Yellow
        Write-Host "  - Close WoW, Battle.net and any addon manager, then try again." -ForegroundColor Yellow
        Write-Host "  - If WoW is installed under Program Files, try running this as administrator." -ForegroundColor Yellow
    }
}

function Start-WowBackup {
    Write-Host ""
    Write-Host "WoW Backup and Restore v$($script:ToolVersion)" -ForegroundColor Cyan
    Write-Host "Backs up your WTF (settings), Interface (addons) and Fonts folders."

    $choice = Show-Menu -Title "What would you like to do?" -Items @(
        'Backup   -  Create a new backup file',
        'Restore  -  Restore WoW from a backup file'
    )

    try {
        if ($choice -eq 0) { Invoke-BackupWizard } else { Invoke-RestoreWizard }
    } catch {
        Write-Host ""
        Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
        Write-ErrorHint $_
        Exit-Script 1
    }
    Exit-Script
}

#endregion

# Run the menu unless the script is dot-sourced (the tests do that to load the functions).
if ($MyInvocation.InvocationName -ne '.') {
    Start-WowBackup
}
