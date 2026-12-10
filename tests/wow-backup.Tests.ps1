#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'wow-backup.ps1')

    function New-TestFile {
        param([string]$Path, [string]$Content = 'test')
        [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path))
        Set-Content -LiteralPath $Path -Value $Content -NoNewline
    }

    function New-FakeWow {
        $root = Join-Path $TestDrive ("World of Warcraft " + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-TestFile (Join-Path $root '_retail_\WTF\Config.wtf') 'SET gxApi "D3D12"'
        New-TestFile (Join-Path $root '_retail_\WTF\Account\ACCOUNT#1\SavedVariables\MyAddon.lua') 'MyAddonDB = { a = 1 }'
        New-TestFile (Join-Path $root '_retail_\Interface\AddOns\MyAddon\MyAddon.toc') '## Interface: 120000'
        New-TestFile (Join-Path $root '_retail_\Fonts\FRIZQT__.TTF') 'font'
        New-TestFile (Join-Path $root '_classic_era_\WTF\Config.wtf') 'SET portal "US"'
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $root '_retail_\Cache'))
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $root '_classic_'))
        return $root
    }

    function Get-ZipEntryNames {
        param([string]$Path)
        $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
        try { return @($zip.Entries | ForEach-Object { $_.FullName }) } finally { $zip.Dispose() }
    }

    function New-RawZip {
        param([string]$Path, [hashtable]$Entries)
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew)
        $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in $Entries.Keys) {
                $writer = New-Object System.IO.StreamWriter($zip.CreateEntry($name).Open())
                try { $writer.Write($Entries[$name]) } finally { $writer.Dispose() }
            }
        } finally {
            $zip.Dispose()
            $stream.Dispose()
        }
    }
}

Describe 'ConvertTo-FlavorFromFileName' {
    It 'reads <Expected> from <File>' -TestCases @(
        @{ File = '_retail_2026-11-29_14-05-00.zip'; Expected = '_retail_' }
        @{ File = '_retail_11_29_2026-14_05_00.zip'; Expected = '_retail_' }
        @{ File = '_classic_02_10_2021-10_00_00.zip'; Expected = '_classic_' }
        @{ File = '_classic_era_11_29_2026-14_05_00.zip'; Expected = '_classic_era_' }
        @{ File = '_classic_era_ptr_2026-11-29_14-05-00.zip'; Expected = '_classic_era_ptr_' }
        @{ File = '_anniversary_2026-11-29_14-05-00.zip'; Expected = '_anniversary_' }
        @{ File = '_xptr_2026-11-29_14-05-00.zip'; Expected = '_xptr_' }
    ) {
        ConvertTo-FlavorFromFileName $File | Should -Be $Expected
    }

    It 'returns nothing for a renamed file' {
        ConvertTo-FlavorFromFileName 'my wow backup.zip' | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-WowRoot' {
    It 'turns <Value> into the WoW root folder' -TestCases @(
        @{ Value = 'C:\Program Files (x86)\World of Warcraft\_retail_\'; Expected = 'C:\Program Files (x86)\World of Warcraft' }
        @{ Value = 'C:\Program Files (x86)\World of Warcraft\_retail_\Wow.exe'; Expected = 'C:\Program Files (x86)\World of Warcraft' }
        @{ Value = '"D:\Games\World of Warcraft"'; Expected = 'D:\Games\World of Warcraft' }
        @{ Value = 'D:\World of Warcraft\_classic_era_'; Expected = 'D:\World of Warcraft' }
    ) {
        ConvertTo-WowRoot $Value | Should -Be $Expected
    }
}

Describe 'Finding WoW versions' {
    BeforeAll { $script:wow = New-FakeWow }

    It 'recognizes a WoW folder' {
        Test-WowRoot $wow | Should -BeTrue
        Test-WowRoot (Join-Path $wow '_retail_\WTF') | Should -BeFalse
    }

    It 'lists versions with retail first and the folders each one has' {
        $flavors = @(Get-WowFlavors -WowRoot $wow)
        $flavors.Name | Should -Be @('_retail_', '_classic_', '_classic_era_')
        $flavors[0].Folders | Should -Be @('WTF', 'Interface', 'Fonts')
        $flavors[1].Folders.Count | Should -Be 0
        $flavors[2].Folders | Should -Be @('WTF')
    }
}

Describe 'Backup' {
    BeforeAll {
        $script:wow = New-FakeWow
        $script:zipPath = Join-Path $TestDrive 'retail-backup.zip'
        $script:result = New-WowBackupArchive -FlavorPath (Join-Path $wow '_retail_') -DestinationPath $zipPath
    }

    It 'reports what was backed up' {
        $result.Flavor | Should -Be '_retail_'
        $result.Folders | Should -Be @('WTF', 'Interface', 'Fonts')
        $result.FileCount | Should -Be 4
        $result.Skipped.Count | Should -Be 0
    }

    It 'stores entries with forward slashes and skips other folders' {
        $names = Get-ZipEntryNames $zipPath
        $names | Should -Contain 'WTF/Account/ACCOUNT#1/SavedVariables/MyAddon.lua'
        $names | Should -Contain 'Interface/AddOns/MyAddon/MyAddon.toc'
        $names | Should -Contain 'Fonts/FRIZQT__.TTF'
        $names | Where-Object { $_ -like '*\*' } | Should -BeNullOrEmpty
        $names | Where-Object { $_ -like 'Cache*' } | Should -BeNullOrEmpty
    }

    It 'records the WoW version inside the archive' {
        $info = Get-WowBackupInfo $zipPath
        $info.Flavor | Should -Be '_retail_'
        $info.Folders | Should -Be @('WTF', 'Interface', 'Fonts')
        $info.Created | Should -Not -BeNullOrEmpty
    }

    It 'does not overwrite an existing file' {
        { New-WowBackupArchive -FlavorPath (Join-Path $wow '_retail_') -DestinationPath $zipPath } | Should -Throw
        Test-Path -LiteralPath $zipPath | Should -BeTrue
    }

    It 'fails when a version has nothing to back up' {
        $target = Join-Path $TestDrive 'empty.zip'
        { New-WowBackupArchive -FlavorPath (Join-Path $wow '_classic_') -DestinationPath $target } | Should -Throw
        Test-Path -LiteralPath $target | Should -BeFalse
    }
}

Describe 'Restore' {
    It 'puts the backed up files back and removes files added since' {
        $wow = New-FakeWow
        $retail = Join-Path $wow '_retail_'
        $zipPath = Join-Path $TestDrive "roundtrip-$([guid]::NewGuid().ToString('N')).zip"
        [void](New-WowBackupArchive -FlavorPath $retail -DestinationPath $zipPath)

        Set-Content -LiteralPath (Join-Path $retail 'WTF\Config.wtf') -Value 'changed' -NoNewline
        New-TestFile (Join-Path $retail 'Interface\AddOns\NewAddon\NewAddon.toc')

        $result = Restore-WowBackupArchive -ArchivePath $zipPath -FlavorPath $retail

        $result.Folders | Should -Be @('WTF', 'Interface', 'Fonts')
        $result.Leftovers.Count | Should -Be 0
        Get-Content -LiteralPath (Join-Path $retail 'WTF\Config.wtf') -Raw | Should -Be 'SET gxApi "D3D12"'
        Test-Path -LiteralPath (Join-Path $retail 'WTF\Account\ACCOUNT#1\SavedVariables\MyAddon.lua') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $retail 'Interface\AddOns\NewAddon') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $retail 'Cache') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $retail -Force | Where-Object { $_.Name -like '*pre-restore*' -or $_.Name -like '.wow-backup-restore*' }).Count | Should -Be 0
    }

    It 'restores into a fresh install that has no WTF or Interface folder yet' {
        $wow = New-FakeWow
        $zipPath = Join-Path $TestDrive "fresh-$([guid]::NewGuid().ToString('N')).zip"
        [void](New-WowBackupArchive -FlavorPath (Join-Path $wow '_retail_') -DestinationPath $zipPath)

        $fresh = Join-Path $wow '_classic_'
        [void](Restore-WowBackupArchive -ArchivePath $zipPath -FlavorPath $fresh)

        Test-Path -LiteralPath (Join-Path $fresh 'WTF\Config.wtf') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $fresh 'Interface\AddOns\MyAddon\MyAddon.toc') | Should -BeTrue
    }

    It 'leaves folders that are not in the backup alone' {
        $wow = New-FakeWow
        $era = Join-Path $wow '_classic_era_'
        $zipPath = Join-Path $TestDrive "era-$([guid]::NewGuid().ToString('N')).zip"
        [void](New-WowBackupArchive -FlavorPath $era -DestinationPath $zipPath)

        New-TestFile (Join-Path $era 'Interface\AddOns\Questie\Questie.toc')
        $result = Restore-WowBackupArchive -ArchivePath $zipPath -FlavorPath $era

        $result.Folders | Should -Be @('WTF')
        Test-Path -LiteralPath (Join-Path $era 'Interface\AddOns\Questie\Questie.toc') | Should -BeTrue
    }

    It 'reads backups made by older versions of this tool' {
        $wow = New-FakeWow
        $zipPath = Join-Path $TestDrive '_classic_era_11_29_2024-10_00_00.zip'
        New-RawZip -Path $zipPath -Entries @{
            'WTF\Config.wtf'                   = 'old config'
            'Interface\AddOns\Old\Old.toc'     = 'old addon'
        }

        $info = Get-WowBackupInfo $zipPath
        $info.Flavor | Should -Be '_classic_era_'
        $info.Folders | Should -Be @('WTF', 'Interface')

        $era = Join-Path $wow '_classic_era_'
        [void](Restore-WowBackupArchive -ArchivePath $zipPath -FlavorPath $era)
        Get-Content -LiteralPath (Join-Path $era 'WTF\Config.wtf') -Raw | Should -Be 'old config'
        Test-Path -LiteralPath (Join-Path $era 'Interface\AddOns\Old\Old.toc') | Should -BeTrue
    }

    It 'refuses archives with paths that escape the WoW folder' {
        $wow = New-FakeWow
        $retail = Join-Path $wow '_retail_'
        $zipPath = Join-Path $TestDrive "evil-$([guid]::NewGuid().ToString('N')).zip"
        New-RawZip -Path $zipPath -Entries @{ 'WTF/../../../evil.txt' = 'evil' }

        { Restore-WowBackupArchive -ArchivePath $zipPath -FlavorPath $retail } | Should -Throw '*unsafe path*'
        Get-Content -LiteralPath (Join-Path $retail 'WTF\Config.wtf') -Raw | Should -Be 'SET gxApi "D3D12"'
        Test-Path -LiteralPath (Join-Path $wow 'evil.txt') | Should -BeFalse
        @(Get-ChildItem -LiteralPath $retail -Force | Where-Object { $_.Name -like '.wow-backup-restore*' }).Count | Should -Be 0
    }

    It 'rejects zip files that are not WoW backups' {
        $wow = New-FakeWow
        $zipPath = Join-Path $TestDrive "random-$([guid]::NewGuid().ToString('N')).zip"
        New-RawZip -Path $zipPath -Entries @{ 'photos/cat.jpg' = 'meow' }
        { Restore-WowBackupArchive -ArchivePath $zipPath -FlavorPath (Join-Path $wow '_retail_') } | Should -Throw '*not a WoW backup*'
    }
}

Describe 'Initialize-BackupFolder' {
    It 'creates missing folders and returns the full path' {
        $target = Join-Path $TestDrive 'Documents\WoW Backups'
        $result = Initialize-BackupFolder -Path $target
        $result | Should -Be ([System.IO.Path]::GetFullPath($target))
        Test-Path -LiteralPath $target -PathType Container | Should -BeTrue
    }

    It 'accepts a folder that already exists' {
        $target = Join-Path $TestDrive 'Existing Backups'
        [void](New-Item -ItemType Directory -Path $target)
        Initialize-BackupFolder -Path $target | Should -Be ([System.IO.Path]::GetFullPath($target))
    }

    It 'names the full path when the folder cannot be created' {
        $blocker = Join-Path $TestDrive 'not-a-folder'
        Set-Content -LiteralPath $blocker -Value 'x'
        $target = Join-Path $blocker 'WoW Backups'
        { Initialize-BackupFolder -Path $target } | Should -Throw "*$([System.IO.Path]::GetFullPath($target))*"
        { Initialize-BackupFolder -Path $blocker } | Should -Throw "*$([System.IO.Path]::GetFullPath($blocker))*"
    }
}

Describe 'Get-InnermostErrorMessage' {
    It 'unwraps PowerShell method-call errors' {
        try { [System.IO.File]::ReadAllText((Join-Path $TestDrive 'missing.txt')) } catch { $record = $_ }
        Get-InnermostErrorMessage $record | Should -Not -BeLike 'Exception calling*'
    }
}
