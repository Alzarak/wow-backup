# WoW Backup and Restore

A simple script to backup and restore your World of Warcraft settings, addons, and addon settings.

In short it creates a `.zip` archive of your `WTF`, `Interface` and `Fonts` folders with a version and date stamp,
and can put them back later (for example on a new PC or after a reinstall).

Works on Windows 11 and Windows 10, with every current version of WoW: Retail, Classic, Classic Era / Hardcore,
Anniversary, PTR, Beta and any version folder Blizzard adds later.

## Download

Latest Release: [Click Here to Download](https://github.com/Alzarak/wow-backup/releases/latest/download/WoW-Backup.exe).

Or head over to the [releases page](https://github.com/Alzarak/wow-backup/releases).

> Windows SmartScreen or Defender may warn about `WoW-Backup.exe` because it is an unsigned, script-based program.
> Choose **More info > Run anyway**, or run the script directly instead (below).

### Running the script directly

Download [`wow-backup.ps1`](wow-backup.ps1), then in the folder you saved it to run:

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\wow-backup.ps1
```

This uses the Windows PowerShell 5.1 that comes with Windows; PowerShell 7 (`pwsh`) works too.
If WoW is installed somewhere unusual you can point the script at it:

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\wow-backup.ps1 -WowPath "D:\Games\World of Warcraft"
```

## How it Works

Close World of Warcraft before you start: the game writes your settings to `WTF` when it exits.
The script checks for a running game and waits until it is closed.

#### Backup

- Finds your WoW install automatically (Battle.net registry entries and common folders on every drive),
  otherwise lets you choose the folder.
- Lets you pick which version of WoW to backup (`_retail_`, `_classic_`, `_classic_era_`, `_anniversary_`, `_ptr_`, ...).
- Saves to `Documents\WoW Backups` by default, or a folder you choose.
- Displays details of the backup and requires you to press `enter` to proceed.
- Creates a `.zip` archive named like `_retail_2026-11-29_14-05-00.zip` with your `WTF`, `Interface` and `Fonts`
  folders (whichever exist). The WoW version is also recorded inside the archive.

#### Restore

- Lets you pick the backup archive to restore from.
- Finds your WoW install automatically, otherwise lets you choose.
- Detects the WoW version the backup was made from. If it can't (renamed file) or that version is not installed,
  it asks which version to restore into.
- Displays details of the restore and requires you to type `proceed` before continuing.
- Replaces only the folders that are in the backup; anything else (like `Cache` or `Screenshots`) is left alone.
  Works on a fresh install where `WTF` and `Interface` don't exist yet.
- Your current folders are moved aside first and put back automatically if anything goes wrong.

Backups made with older versions of this tool can still be restored.

Restoring on a new PC works best when you log in with the same Battle.net account, because the
`WTF\Account` folder is named after your account.

## Troubleshooting

- **"Could not find file 'WoW Backups'" or "Access denied" when saving a backup:** this is usually Windows Security's
  *Controlled folder access* stopping the app from writing to Documents. Allow it under **Windows Security > Virus & threat
  protection > Ransomware protection > Allow an app through Controlled folder access**, or type `B` when asked and save
  the backup somewhere else, such as `C:\WoW Backups` or another drive.
- **Other "Access denied" errors:** if *Controlled folder access* is enabled in Windows Security, allow the app
  (or PowerShell) or save the backup outside your Documents folder. Close Battle.net and addon managers, and if WoW
  is installed under `Program Files` try running as administrator.
- **Script won't run / "running scripts is disabled":** use the `-ExecutionPolicy Bypass` command above, or
  right-click the file, choose **Properties** and tick **Unblock**.

## Building

`WoW-Backup.exe` is built with the [PS2EXE](https://github.com/MScholtes/PS2EXE) module (installed automatically
for the current user):

```powershell
cd build
.\build.ps1          # version taken from wow-backup.ps1
.\build.ps1 2.0.1    # or set it explicitly
```

GitHub Actions runs the tests in `tests/` with Windows PowerShell 5.1 and PowerShell 7 and builds the exe on every
push and pull request. Pushing a tag like `v2.0.0` publishes a release with the exe attached.

To run the tests locally:

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser -Force -SkipPublisherCheck
Invoke-Pester -Path tests
```
