<#
This file is part of Moodle - https://moodle.org/

Moodle is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

Moodle is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with Moodle.  If not, see <https://www.gnu.org/licenses/>.

.SYNOPSIS
Moodle Site Updater helper script for Windows (part of tool_siteupdater).

.DESCRIPTION
Windows version of moodle-siteupdater.sh. In order, it:
  1. Follows the web folder link (e.g. C:\inetpub\wwwroot\moodle) to the
     current version folder. A real folder can be converted to a link once.
  2. Asks where the database backup should go (remembers past answers).
  3. Downloads the new release and unpacks it into a new version-stamped
     folder (e.g. C:\Moodle\moodle-5.3.2).
  4. Copies config.php, add-on plugins and any extra files you listed.
  5. Puts the site into maintenance mode and backs up the database.
  6. For a major version change, copies the database (e.g. moodle_532) and
     points the new config.php at it; the old folder and database are kept.
  7. Repoints the web link, restarts Apache / IIS, runs the Moodle CLI
     upgrade, purges caches and leaves maintenance mode.
  8. Copies the backups to extra destinations (folders or rclone remotes).

Run it from an elevated PowerShell window (Run as administrator):
  powershell -ExecutionPolicy Bypass -File .\moodle-siteupdater-5.3.2.ps1
  powershell -ExecutionPolicy Bypass -File .\moodle-siteupdater-5.3.2.ps1 -Rollback

.PARAMETER Yes
Accept defaults without asking (needs -BackupDir or a remembered location).
.PARAMETER BackupDir
Folder for the database backup.
.PARAMETER WebPath
Web folder link to update (default: from the plugin settings).
.PARAMETER PhpPath
Full path of php.exe (default: found automatically).
.PARAMETER NoUpgrade
Switch the code but leave the database upgrade to the browser.
.PARAMETER Rollback
Point the web folder back at the previous version.
.PARAMETER Status
Show the last update and the remembered backup folders.
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [switch]$Yes,
    [string]$BackupDir = '',
    [string]$WebPath = '',
    [string]$PhpPath = '',
    [switch]$NoUpgrade,
    [switch]$Rollback,
    [switch]$Status
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with the progress bar.

$ScriptVersion = '1.0.3'

# ---------------------------------------------------------------------------
# Update plan. The Moodle plugin fills these in when you download the script
# from Site administration > Server > Site updater. Leave them alone.
# ---------------------------------------------------------------------------
$PLAN_TARGET_RELEASE = ''
$PLAN_TARGET_VERSION = ''
$PLAN_TARGET_BRANCH = ''
$PLAN_DOWNLOAD_URL = ''
$PLAN_DOWNLOAD_MD5 = ''
$PLAN_SYMLINK = ''
$PLAN_WEBUSER = ''
$PLAN_ADDONS = ''        # "component relpath;component relpath;..."
$PLAN_EXTRAS = ''        # "relpath;relpath;..."
$PLAN_DB_DESTS = ''      # "D:\Backups;gdrive:moodle;..."
$PLAN_CODE_DESTS = ''
$PLAN_SITE = ''
$PLAN_GENERATED = ''
$PLAN_PHP = ''           # php.exe path seen by the web server, if known
#@@PLAN@@

# ---------------------------------------------------------------------------
# State lives in C:\ProgramData\MoodleSiteUpdater (history, logs, last update).
# ---------------------------------------------------------------------------
$StateRoot = Join-Path $env:ProgramData 'MoodleSiteUpdater'
$StateDir = Join-Path $StateRoot 'state'
$LogDir = Join-Path $StateDir 'logs'
$TempFiles = New-Object System.Collections.ArrayList

$StoppedServices = @()
$S = @{
    Stage = 'init'; LogFile = ''; WebPath = ''; LinkStyle = 'code'; Convert = $false
    OldRoot = ''; OldCode = ''; OldLink = ''; ParentDir = ''
    NewRoot = ''; NewCode = ''; CurVersion = ''; CurRelease = ''; CurBranch = ''
    TargetRelease = ''; TargetVersion = ''; TargetBranch = ''; Url = ''; Md5 = ''
    IsMajor = $false; NewDb = ''; OldDb = ''; BackupFile = ''; CodeArchive = ''
    Php = ''; Cfg = @{}; Addons = @(); Extras = @(); DbDests = @(); CodeDests = @()
    Copies = @(); Package = ''; SqlFile = ''
}

# ---------------------------------------------------------------------------
# Helpers.
# ---------------------------------------------------------------------------
function Write-UpdaterLog([string]$Message) { Write-Host ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) }
function Write-Step([string]$Message) { Write-Host ''; Write-Host ('==> ' + $Message) -ForegroundColor Cyan }
function Write-Warn([string]$Message) { Write-Host ('WARNING: ' + $Message) -ForegroundColor Yellow }
function Write-Ok([string]$Message) { Write-Host $Message -ForegroundColor Green }

function Save-Status([string]$State, [string]$Message) {
    if (-not (Test-Path $StateDir)) { return }
    $o = [ordered]@{
        state = $State; message = $Message; time = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        stage = $S.Stage; target = $S.TargetRelease; current = $S.CurRelease; backup = $S.BackupFile
        newroot = $S.NewRoot; newdb = $S.NewDb; service = 0; log = $S.LogFile
    }
    $o | ConvertTo-Json | Set-Content -Path (Join-Path $StateDir 'status.json') -Encoding ASCII
}

function Stop-Updater([string]$Message) {
    Write-Host ''
    Write-Host ('ERROR: ' + $Message) -ForegroundColor Red
    try { Save-Status 'failed' $Message } catch { }
    throw $Message
}

function New-TempFile([string]$Suffix = '.tmp') {
    $f = Join-Path ([System.IO.Path]::GetTempPath()) ('siteupdater-' + [guid]::NewGuid().ToString('N') + $Suffix)
    New-Item -ItemType File -Path $f -Force | Out-Null
    [void]$TempFiles.Add($f)
    return $f
}

function Remove-TempFiles {
    foreach ($f in $TempFiles) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Recurse -Force -ErrorAction SilentlyContinue } }
}

function Confirm-Step([string]$Question, [bool]$Default = $true) {
    if ($Yes) { return $Default }
    $hint = '[Y/n]'; if (-not $Default) { $hint = '[y/N]' }
    while ($true) {
        $a = Read-Host "$Question $hint"
        if ([string]::IsNullOrWhiteSpace($a)) { return $Default }
        if ($a -match '^[Yy]') { return $true }
        if ($a -match '^[Nn]') { return $false }
    }
}

function Read-Answer([string]$Question, [string]$Default = '') {
    if ($Yes) { return $Default }
    $prompt = $Question; if ($Default) { $prompt = "$Question [$Default]" }
    $a = Read-Host $prompt
    if ([string]::IsNullOrWhiteSpace($a)) { return $Default }
    return $a.Trim()
}

function Test-RelPath([string]$p) {
    if ($p -notmatch '^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$') { return $false }
    return -not (('/' + $p + '/') -match '/\.\.?/')
}

function Test-AbsPath([string]$p) {
    if ($p -notmatch '^[A-Za-z]:\\[A-Za-z0-9_ .()\\-]*$') { return $false }
    return -not (($p + '\') -match '\\\.\.?\\')
}

function Test-Remote([string]$d) { return ($d -match '^[A-Za-z0-9_-]{2,}:[A-Za-z0-9_./-]*$') -and -not (('/' + ($d -replace '^[^:]+:', '') + '/') -match '/\.\./') }

function Split-List([string]$raw) {
    $out = @()
    foreach ($x in ($raw -split '[;\r\n]+')) { $x = $x.Trim(); if ($x) { $out += $x } }
    return $out
}

function Invoke-Native {
    # Invoke-Native <exe> <args...>; returns stdout lines, throws on non-zero exit.
    param([string]$Exe, [string[]]$Arguments, [switch]$AllowFail)
    $out = & $Exe @Arguments 2>&1
    $code = $LASTEXITCODE
    if (($code -ne 0) -and -not $AllowFail) {
        $text = ($out | Out-String).Trim()
        Stop-Updater "$([System.IO.Path]::GetFileName($Exe)) failed (exit $code): $text"
    }
    return $out
}

function Get-PhpOpts {
    # Moodle 5.x CLI refuses to run with max_input_vars < 5000; raise it for our calls only.
    $cur = 0
    try { $cur = [int](& $S.Php -r "echo (int) ini_get('max_input_vars');" 2>$null) } catch { }
    if ($cur -lt 5000) { return @('-d', 'max_input_vars=5000') }
    return @()
}

function Invoke-Php {
    # Invoke-Php <php source> <args...> - runs a small PHP helper from a temp file
    # (avoids Windows command-line quoting problems).
    param([string]$Code, [string[]]$Arguments = @(), [switch]$AllowFail)
    $f = New-TempFile '.php'
    Set-Content -Path $f -Value ("<?php`n" + $Code) -Encoding ASCII
    return Invoke-Native -Exe $S.Php -Arguments (@(Get-PhpOpts) + @($f) + $Arguments) -AllowFail:$AllowFail
}

function Invoke-MoodleCli([string]$Script, [string[]]$Arguments = @(), [switch]$AllowFail) {
    return Invoke-Native -Exe $S.Php -Arguments (@(Get-PhpOpts) + @($Script) + $Arguments) -AllowFail:$AllowFail
}

function ConvertFrom-B64([string]$v) { if (-not $v) { return '' }; return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($v)) }

# ---------------------------------------------------------------------------
# Finding PHP, MySQL and the installation.
# ---------------------------------------------------------------------------
function Find-Php {
    $candidates = @()
    if ($PhpPath) { $candidates += $PhpPath }
    if ($PLAN_PHP) {
        $candidates += $PLAN_PHP
        # The web server may use php-cgi.exe; the CLI php.exe sits next to it.
        $candidates += (Join-Path (Split-Path $PLAN_PHP) 'php.exe')
    }
    $cmd = Get-Command php.exe -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $candidates += 'C:\xampp\php\php.exe', 'C:\php\php.exe', 'C:\Program Files\PHP\php.exe'
    $candidates += @(Get-ChildItem 'C:\Program Files\PHP\*\php.exe', 'C:\tools\php*\php.exe' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    foreach ($c in $candidates) {
        if ($c -and ($c -like '*php.exe') -and (Test-Path -LiteralPath $c)) { return $c }
    }
    Stop-Updater 'php.exe not found. Use -PhpPath "C:\path\to\php.exe".'
}

function Find-DbTool([string]$Name) {
    $cmd = Get-Command "$Name.exe" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $globs = @("C:\xampp\mysql\bin\$Name.exe", "C:\Program Files\MySQL\MySQL Server*\bin\$Name.exe",
        "C:\Program Files\MariaDB*\bin\$Name.exe", "C:\Program Files\PostgreSQL\*\bin\$Name.exe",
        "C:\wamp64\bin\mysql\*\bin\$Name.exe", "C:\wamp64\bin\mariadb\*\bin\$Name.exe")
    foreach ($g in $globs) {
        $hit = Get-ChildItem $g -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return ''
}

function Get-LinkTarget([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.LinkType -in @('Junction', 'SymbolicLink')) {
        $t = @($item.Target)[0]
        if ($t -match '^\\\\\?\\') { $t = $t.Substring(4) }
        if (-not [System.IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path $Path) $t }
        return (Resolve-Path -LiteralPath $t).Path
    }
    return ''
}

function Resolve-Install {
    $path = $S.WebPath.TrimEnd('\')
    if (-not (Test-AbsPath $path)) { Stop-Updater "Web folder '$path' is not a valid absolute path (e.g. C:\inetpub\wwwroot\moodle)." }
    if (-not (Test-Path -LiteralPath $path)) { Stop-Updater "$path does not exist. Set the web folder in the plugin settings or use -WebPath." }
    $target = Get-LinkTarget $path
    if ($target) {
        $S.OldLink = $target
    } else {
        $S.Convert = $true
        $S.OldLink = ''
        $target = $path
    }
    if (((Split-Path $target -Leaf) -eq 'public') -and (Test-Path (Join-Path (Split-Path $target) 'config.php'))) {
        $S.OldRoot = Split-Path $target; $S.OldCode = $target; $S.LinkStyle = 'code'
    } elseif ((Test-Path (Join-Path $target 'public\version.php')) -and (Test-Path (Join-Path $target 'config.php'))) {
        $S.OldRoot = $target; $S.OldCode = Join-Path $target 'public'; $S.LinkStyle = 'root'
    } else {
        $S.OldRoot = $target; $S.OldCode = $target; $S.LinkStyle = 'code'
    }
    if (-not (Test-Path (Join-Path $S.OldRoot 'config.php'))) { Stop-Updater "No config.php found in $($S.OldRoot)." }
    $S.ParentDir = Split-Path $S.OldRoot
}

function Get-VersionFile([string]$Root, [string]$Code) {
    foreach ($f in @((Join-Path $Code 'version.php'), (Join-Path $Root 'version.php'))) {
        if ((Test-Path $f) -and (Select-String -Path $f -Pattern '^\$release' -Quiet)) { return $f }
    }
    return ''
}

function Read-VersionPhp([string]$File) {
    $code = @'
define("MOODLE_INTERNAL", true);
foreach (["MATURITY_ALPHA" => 50, "MATURITY_BETA" => 100, "MATURITY_RC" => 150, "MATURITY_STABLE" => 200] as $k => $v) {
    if (!defined($k)) { define($k, $v); }
}
include($argv[1]);
echo $version, "|", $release, "|", $branch, "\n";
'@
    $line = (Invoke-Php -Code $code -Arguments @($File) | Select-Object -Last 1).ToString()
    $p = $line.Split('|')
    return @{ Version = $p[0]; Release = $p[1]; Branch = $p[2] }
}

function Get-ShortRelease([string]$r) { if ($r -match '^(\d+\.\d+(\.\d+)?)') { return $Matches[1] }; return '' }

function Read-Config([string]$File) {
    $code = @'
define("CLI_SCRIPT", true);
define("ABORT_AFTER_CONFIG", true);
require($argv[1]);
$o = (isset($CFG->dboptions) && is_array($CFG->dboptions)) ? $CFG->dboptions : [];
$sock = $o["dbsocket"] ?? "";
$v = [
    "DBTYPE" => $CFG->dbtype ?? "", "DBHOST" => $CFG->dbhost ?? "",
    "DBNAME" => $CFG->dbname ?? "", "DBUSER" => $CFG->dbuser ?? "",
    "DBPASS" => $CFG->dbpass ?? "", "PREFIX" => $CFG->prefix ?? "",
    "DATAROOT" => $CFG->dataroot ?? "", "WWWROOT" => $CFG->wwwroot ?? "",
    "DBPORT" => (string)($o["dbport"] ?? ""), "DBSOCKET" => is_string($sock) ? $sock : "",
];
foreach ($v as $k => $x) { echo $k, " ", base64_encode((string)$x), "\n"; }
'@
    $cfg = @{}
    foreach ($line in (Invoke-Php -Code $code -Arguments @($File))) {
        $parts = $line.ToString().Trim().Split(@(' '), 2)
        if ($parts.Count -eq 2 -and $parts[0] -match '^[A-Z]+$') { $cfg[$parts[0]] = ConvertFrom-B64 $parts[1] }
    }
    if (-not $cfg['DBNAME']) { Stop-Updater "Could not read `$CFG->dbname from $File." }
    return $cfg
}

function Get-Addons {
    $code = @'
define("CLI_SCRIPT", true);
require($argv[1]);
$root = realpath($CFG->dirroot);
foreach (core_plugin_manager::instance()->get_plugins() as $type => $list) {
    foreach ($list as $p) {
        if ($p->is_standard() || empty($p->rootdir)) { continue; }
        $d = realpath($p->rootdir);
        if ($d === false || strpos($d, $root . DIRECTORY_SEPARATOR) !== 0) { continue; }
        echo $p->component, " ", str_replace("\\", "/", substr($d, strlen($root) + 1)), "\n";
    }
}
'@
    $lines = Invoke-Php -Code $code -Arguments @((Join-Path $S.OldRoot 'config.php')) -AllowFail
    if ($LASTEXITCODE -ne 0) {
        Write-Warn 'Could not ask Moodle for its add-on list; using the list from the plugin page instead.'
        $lines = @(Split-List $PLAN_ADDONS)
    }
    $found = @{}
    foreach ($l in $lines) {
        $p = $l.ToString().Trim().Split(' ')
        if ($p.Count -eq 2 -and ($p[0] -match '^[a-z0-9_]+$') -and (Test-RelPath $p[1])) { $found[$p[1]] = $p[0] }
    }
    $kept = @(); $result = @()
    foreach ($rel in ($found.Keys | Sort-Object)) {
        $nested = $false
        foreach ($k in $kept) { if ($rel.StartsWith($k + '/')) { $nested = $true; break } }
        if ($nested) { continue }
        $kept += $rel
        $result += , @($found[$rel], $rel)
    }
    return ,$result
}

# ---------------------------------------------------------------------------
# Database.
# ---------------------------------------------------------------------------
function New-MyCnf([string]$User, [string]$Pass) {
    $f = New-TempFile '.cnf'
    $esc = { param($v) ($v -replace '\\', '\\\\') -replace '"', '\"' }
    $lines = @('[client]', ('user="' + (& $esc $User) + '"'), ('password="' + (& $esc $Pass) + '"'))
    if ($S.Cfg.DBHOST) { $lines += "host=$($S.Cfg.DBHOST)" }
    if ($S.Cfg.DBPORT) { $lines += "port=$($S.Cfg.DBPORT)" }
    Set-Content -Path $f -Value $lines -Encoding ASCII
    return $f
}

function Test-Mysql { return $S.Cfg.DBTYPE -in @('mysqli', 'mariadb', 'auroramysql') }

function Invoke-MySql([string]$Cnf, [string]$Sql, [string]$Database = '', [switch]$AllowFail) {
    $a = @("--defaults-extra-file=$Cnf", '-N', '-e', $Sql)
    if ($Database) { $a += $Database }
    return Invoke-Native -Exe $script:MysqlExe -Arguments $a -AllowFail:$AllowFail
}

function ConvertTo-SqlString([string]$v) { return "'" + (($v -replace '\\', '\\\\') -replace "'", "''") + "'" }

function Backup-Database {
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $base = Join-Path $BackupDir ("moodle-{0}-{1}-{2}" -f $S.Cfg.DBNAME, $S.CurRelease, $ts)
    if (Test-Mysql) {
        $S.SqlFile = "$base.sql"
        Write-UpdaterLog "Dumping $($S.Cfg.DBNAME) to $($S.SqlFile)"
        Invoke-Native -Exe $script:MysqldumpExe -Arguments @("--defaults-extra-file=$script:UserCnf", '--single-transaction', '--quick',
            '--routines', '--triggers', '--hex-blob', '--no-tablespaces', '--default-character-set=utf8mb4',
            "--result-file=$($S.SqlFile)", $S.Cfg.DBNAME) | Out-Null
        $tail = Get-Content -LiteralPath $S.SqlFile -Tail 1
        if ($tail -notmatch 'Dump completed') { Stop-Updater "Backup looks incomplete (no 'Dump completed' line)." }
        # Compress to .sql.gz (the plain .sql is kept until a database copy, if any, is done).
        $S.BackupFile = "$($S.SqlFile).gz"
        $in = [IO.File]::OpenRead($S.SqlFile); $out = [IO.File]::Create($S.BackupFile)
        $gz = New-Object IO.Compression.GZipStream($out, [IO.Compression.CompressionMode]::Compress)
        try { $in.CopyTo($gz) } finally { $gz.Dispose(); $out.Dispose(); $in.Dispose() }
    } elseif ($S.Cfg.DBTYPE -eq 'pgsql') {
        $S.BackupFile = "$base.pgdump"
        $env:PGPASSWORD = $S.Cfg.DBPASS
        $a = @('-U', $S.Cfg.DBUSER, '-Fc', '-f', $S.BackupFile)
        if ($S.Cfg.DBHOST) { $a += @('-h', $S.Cfg.DBHOST) }
        if ($S.Cfg.DBPORT) { $a += @('-p', $S.Cfg.DBPORT) }
        Invoke-Native -Exe $script:PgDumpExe -Arguments ($a + @($S.Cfg.DBNAME)) | Out-Null
        Remove-Item Env:\PGPASSWORD
    } else {
        Stop-Updater "Database type '$($S.Cfg.DBTYPE)' is not supported (MySQL/MariaDB and PostgreSQL are)."
    }
    Write-Ok ("Backup written: {0} ({1:N1} MB)" -f $S.BackupFile, ((Get-Item $S.BackupFile).Length / 1MB))
}

function Get-NewDbName {
    $base = $S.Cfg.DBNAME -replace '_\d+$', ''
    $name = $base + '_' + ($S.TargetRelease -replace '\.', '')
    if ($name -eq $S.Cfg.DBNAME) { $name += '_' + (Get-Date -Format 'yyyyMMdd') }
    return $name
}

function Copy-Database {
    $db = $S.NewDb
    if ($db -notmatch '^[A-Za-z0-9_]{1,63}$') { Stop-Updater "Database name '$db' is not allowed." }
    if (Test-Mysql) {
        $cs = 'utf8mb4'; $coll = 'utf8mb4_unicode_ci'
        $row = Invoke-MySql $script:UserCnf ("SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME=" + (ConvertTo-SqlString $S.Cfg.DBNAME)) -AllowFail
        if ($row) { $p = ($row | Select-Object -First 1).ToString() -split '\s+'; if ($p.Count -eq 2 -and $p[0] -match '^[a-z0-9_]+$' -and $p[1] -match '^[a-z0-9_]+$') { $cs = $p[0]; $coll = $p[1] } }
        $create = "CREATE DATABASE ``$db`` DEFAULT CHARACTER SET $cs COLLATE $coll"
        $cnf = $script:UserCnf
        Invoke-MySql $cnf $create -AllowFail | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-UpdaterLog "Created $db as Moodle database user '$($S.Cfg.DBUSER)' (same credentials as config.php)"
        } else {
            Write-UpdaterLog "Moodle user '$($S.Cfg.DBUSER)' cannot create databases; an admin account is needed."
            if ($Yes) { Stop-Updater "Cannot create $db with the Moodle database user. Run without -Yes to enter admin credentials, or create it by hand." }
            $u = Read-Answer 'MySQL/MariaDB admin user' 'root'
            $sec = Read-Host "Password for $u" -AsSecureString
            $p = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
            $cnf = New-MyCnf $u $p
            Invoke-MySql $cnf $create | Out-Null
            $hosts = Invoke-MySql $cnf ("SELECT Host FROM mysql.user WHERE User=" + (ConvertTo-SqlString $S.Cfg.DBUSER))
            foreach ($h in $hosts) {
                $h = $h.ToString().Trim(); if (-not $h) { continue }
                Invoke-MySql $cnf ("GRANT ALL PRIVILEGES ON ``$db``.* TO " + (ConvertTo-SqlString $S.Cfg.DBUSER) + '@' + (ConvertTo-SqlString $h)) | Out-Null
            }
        }
        Write-UpdaterLog "Restoring backup into $db (this can take a while)"
        $src = $S.SqlFile -replace '\\', '/'
        Invoke-MySql $cnf "source $src" $db | Out-Null
        Invoke-MySql $script:UserCnf ("SELECT COUNT(*) FROM ``$db``.``" + $S.Cfg.PREFIX + "config``") | Out-Null
    } else {
        $env:PGPASSWORD = $S.Cfg.DBPASS
        $a = @('-U', $S.Cfg.DBUSER); if ($S.Cfg.DBHOST) { $a += @('-h', $S.Cfg.DBHOST) }; if ($S.Cfg.DBPORT) { $a += @('-p', $S.Cfg.DBPORT) }
        Invoke-Native -Exe (Join-Path (Split-Path $script:PgDumpExe) 'createdb.exe') -Arguments ($a + @('-E', 'UTF8', '-T', 'template0', $db)) | Out-Null
        Invoke-Native -Exe (Join-Path (Split-Path $script:PgDumpExe) 'pg_restore.exe') -Arguments ($a + @('--no-owner', '-d', $db, $S.BackupFile)) | Out-Null
        Remove-Item Env:\PGPASSWORD
    }
    Write-Ok "Database copied to $db"
}

function Restore-DatabaseInPlace([string]$File, [string]$Db) {
    if (-not (Test-Mysql)) { Stop-Updater 'Automatic restore is only available for MySQL/MariaDB on Windows; restore the backup with pg_restore by hand.' }
    $sql = New-TempFile '.sql'
    $in = [IO.File]::OpenRead($File); $out = [IO.File]::Create($sql)
    $gz = New-Object IO.Compression.GZipStream($in, [IO.Compression.CompressionMode]::Decompress)
    try { $gz.CopyTo($out) } finally { $gz.Dispose(); $out.Dispose(); $in.Dispose() }
    Invoke-MySql $script:UserCnf "DROP DATABASE ``$Db``; CREATE DATABASE ``$Db`` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci" | Out-Null
    Invoke-MySql $script:UserCnf ("source " + ($sql -replace '\\', '/')) $Db | Out-Null
}

# ---------------------------------------------------------------------------
# Folders, links, web server.
# ---------------------------------------------------------------------------
function Get-CliScript([string]$Root, [string]$Code, [string]$Name) {
    foreach ($d in @((Join-Path $Code 'admin\cli'), (Join-Path $Root 'admin\cli'))) {
        $f = Join-Path $d $Name
        if (Test-Path $f) { return $f }
    }
    return ''
}

function Set-Maintenance([string]$Root, [string]$Code, [string]$Mode) {
    $s = Get-CliScript $Root $Code 'maintenance.php'
    if (-not $s) { Write-Warn "maintenance.php not found in $Code"; return }
    Invoke-MoodleCli $s @("--$Mode") | Out-Null
    Write-UpdaterLog "Maintenance mode: ${Mode}d"
}

function Clear-Caches([string]$Root, [string]$Code) {
    $s = Get-CliScript $Root $Code 'purge_caches.php'
    if ($s) { Invoke-MoodleCli $s -AllowFail | Out-Null; Write-UpdaterLog 'Caches purged' }
}

function Set-WebLink([string]$Target) {
    # Junctions need no special rights and are followed by IIS and Apache.
    $p = $S.WebPath.TrimEnd('\')
    if (Test-Path -LiteralPath $p) {
        if (-not (Get-LinkTarget $p)) { Stop-Updater "$p is still a real folder; refusing to replace it." }
        cmd /c rmdir "$p" | Out-Null            # removes the link only, never the target's contents
        if (Test-Path -LiteralPath $p) { Stop-Updater "Could not remove the old link $p." }
    }
    New-Item -ItemType Junction -Path $p -Target $Target | Out-Null
    Write-UpdaterLog "Link $p -> $Target"
}

$WebServices = @('W3SVC', 'Apache2.4', 'Apache2.2', 'Apache', 'httpd', 'nginx')

function Stop-WebServer {
    $stopped = @()
    foreach ($name in $WebServices) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -eq 'Running') { Write-UpdaterLog "Stopping $($svc.DisplayName)"; Stop-Service -Name $name -Force; $stopped += $name }
    }
    return ,$stopped
}

function Restart-WebServer {
    $restarted = $false
    foreach ($name in $WebServices) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($svc -and ($svc.Status -eq 'Running' -or $script:StoppedServices -contains $name)) {
            Write-UpdaterLog "Restarting $($svc.DisplayName)"
            Restart-Service -Name $name -Force
            $restarted = $true
        }
    }
    if (-not $restarted) {
        Write-Warn 'No running Apache or IIS service found (XAMPP started from its control panel?). Restart the web server by hand so PHP sees the new code.'
    }
}

function Add-BackupHistory([string]$Dir) {
    $f = Join-Path $StateDir 'backup_locations.txt'
    $list = @($Dir)
    if (Test-Path $f) { $list += @(Get-Content $f | Where-Object { $_ -and ($_ -ne $Dir) }) }
    $list | Select-Object -First 10 | Set-Content -Path $f -Encoding ASCII
}

function Get-BackupHistory {
    $f = Join-Path $StateDir 'backup_locations.txt'
    if (Test-Path $f) { return @(Get-Content $f | Where-Object { $_ }) }
    return @()
}

function Select-BackupDir {
    $hist = @(Get-BackupHistory)
    foreach ($d in $S.DbDests) { if (-not (Test-Remote $d) -and ($hist -notcontains $d)) { $hist += $d } }
    if (-not $script:BackupDir) {
        if ($Yes) {
            if ($hist.Count -eq 0) { Stop-Updater 'No backup folder given (-BackupDir) and none remembered.' }
            $script:BackupDir = $hist[0]
        } else {
            Write-Host ''
            Write-Host 'Where should the database backup be stored?' -ForegroundColor White
            for ($i = 0; $i -lt $hist.Count; $i++) { Write-Host ("  {0}) {1}" -f ($i + 1), $hist[$i]) }
            if ($hist.Count -gt 0) {
                Write-Host '  n) Enter a new location'
                $c = Read-Answer 'Choice' '1'
                if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $hist.Count) { $script:BackupDir = $hist[[int]$c - 1] }
            }
            if (-not $script:BackupDir) { $script:BackupDir = Read-Answer 'Backup folder' 'C:\MoodleBackups' }
        }
    }
    $script:BackupDir = $script:BackupDir.TrimEnd('\')
    if (-not (Test-AbsPath $script:BackupDir)) { Stop-Updater "Backup folder must be an absolute path such as D:\MoodleBackups (got '$script:BackupDir')." }
    $dr = $S.Cfg.DATAROOT.TrimEnd('\', '/')
    if ($script:BackupDir.StartsWith($S.OldRoot, 'OrdinalIgnoreCase') -or ($dr -and $script:BackupDir.StartsWith($dr, 'OrdinalIgnoreCase'))) {
        Stop-Updater "Don't put backups inside the Moodle code or moodledata folder."
    }
    New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null
    Add-BackupHistory $script:BackupDir
    Write-UpdaterLog "Backup folder: $script:BackupDir"
}

function Select-Dests([string[]]$List, [string]$Label) {
    $keep = @()
    foreach ($d in $List) {
        if (Test-Remote $d) {
            if (-not (Get-Command rclone.exe -ErrorAction SilentlyContinue)) { Write-Warn "$Label destination $d needs rclone.exe on the PATH. Skipped."; continue }
            $remotes = & rclone.exe listremotes 2>$null
            if ($remotes -notcontains (($d -split ':')[0] + ':')) { Write-Warn "$Label destination ${d}: rclone remote not configured. Skipped."; continue }
        } elseif (-not (Test-AbsPath $d)) { Write-Warn "Ignoring $Label destination '$d'."; continue }
        if (-not $Yes) { if (-not (Confirm-Step "  Also copy the $Label backup to ${d}?" $true)) { continue } }
        $keep += $d
    }
    return ,$keep
}

function Copy-ToDest([string]$File, [string]$Dest, [string]$Label) {
    try {
        if (Test-Remote $Dest) {
            Write-UpdaterLog "Uploading $Label backup to $Dest"
            & rclone.exe copy --retries 3 $File $Dest
            if ($LASTEXITCODE -ne 0) { throw "rclone exit $LASTEXITCODE" }
        } else {
            if ($Dest.TrimEnd('\') -ieq $script:BackupDir) { return }
            Write-UpdaterLog "Copying $Label backup to $Dest"
            New-Item -ItemType Directory -Path $Dest -Force | Out-Null
            Copy-Item -LiteralPath $File -Destination $Dest -Force
        }
        $S.Copies += "$Label -> ${Dest}: ok"
    } catch {
        Write-Warn "Copy of $File to $Dest failed: $_"
        $S.Copies += "$Label -> ${Dest}: FAILED"
    }
}

function Save-LastUpdate([string]$State) {
    $o = [ordered]@{
        time = (Get-Date -Format 's'); webpath = $S.WebPath; prevlink = $S.OldLink; prevroot = $S.OldRoot; prevcode = $S.OldCode
        prevrelease = $S.CurRelease; newroot = $S.NewRoot; newcode = $S.NewCode; newrelease = $S.TargetRelease
        major = $S.IsMajor; olddb = $S.OldDb; newdb = $S.NewDb; backup = $S.BackupFile; status = $State
    }
    $o | ConvertTo-Json | Set-Content -Path (Join-Path $StateDir 'last_update.json') -Encoding ASCII
    Add-Content -Path (Join-Path $StateDir 'history.log') -Value ("{0}`t{1} -> {2}`t{3}`t{4}" -f (Get-Date -Format 's'), $S.CurRelease, $S.TargetRelease, $State, $S.BackupFile)
}

# ---------------------------------------------------------------------------
# Update.
# ---------------------------------------------------------------------------
function Invoke-Update {
    if (-not $PLAN_DOWNLOAD_URL -or -not $PLAN_TARGET_RELEASE) {
        Stop-Updater "This copy of the script has no update plan. Download it from Site administration > Server > Site updater after clicking 'Check for updates'."
    }
    $S.TargetRelease = $PLAN_TARGET_RELEASE; $S.TargetVersion = $PLAN_TARGET_VERSION; $S.TargetBranch = $PLAN_TARGET_BRANCH
    $S.Url = $PLAN_DOWNLOAD_URL; $S.Md5 = $PLAN_DOWNLOAD_MD5

    $S.Stage = 'preflight'
    Save-Status 'running' 'Checking the current installation'
    Write-Step 'Checking the current installation'
    Resolve-Install
    $vf = Get-VersionFile $S.OldRoot $S.OldCode
    if (-not $vf) { Stop-Updater "Cannot find version.php under $($S.OldRoot)." }
    $v = Read-VersionPhp $vf
    $S.CurVersion = $v.Version; $S.CurRelease = Get-ShortRelease $v.Release; $S.CurBranch = $v.Branch
    $S.Cfg = Read-Config (Join-Path $S.OldRoot 'config.php')
    $S.OldDb = $S.Cfg.DBNAME
    if (Test-Mysql) {
        $script:MysqlExe = Find-DbTool 'mysql'; $script:MysqldumpExe = Find-DbTool 'mysqldump'
        if (-not $script:MysqlExe) { $script:MysqlExe = Find-DbTool 'mariadb' }
        if (-not $script:MysqldumpExe) { $script:MysqldumpExe = Find-DbTool 'mariadb-dump' }
        if (-not $script:MysqlExe -or -not $script:MysqldumpExe) { Stop-Updater 'mysql.exe / mysqldump.exe not found. Add the MySQL or MariaDB bin folder to PATH.' }
        $script:UserCnf = New-MyCnf $S.Cfg.DBUSER $S.Cfg.DBPASS
    } elseif ($S.Cfg.DBTYPE -eq 'pgsql') {
        $script:PgDumpExe = Find-DbTool 'pg_dump'
        if (-not $script:PgDumpExe) { Stop-Updater 'pg_dump.exe not found. Add the PostgreSQL bin folder to PATH.' }
    } else {
        Stop-Updater "Database type '$($S.Cfg.DBTYPE)' is not supported (MySQL/MariaDB and PostgreSQL are)."
    }
    if ($S.TargetBranch -and ($S.TargetBranch -ne $S.CurBranch)) { $S.IsMajor = $true }
    $S.Addons = Get-Addons
    $S.Extras = @(Split-List $PLAN_EXTRAS | Where-Object { Test-RelPath $_ })
    $S.DbDests = @(Split-List $PLAN_DB_DESTS); $S.CodeDests = @(Split-List $PLAN_CODE_DESTS)
    if ($PLAN_SITE -and ($PLAN_SITE.TrimEnd('/') -ne $S.Cfg.WWWROOT.TrimEnd('/'))) {
        Write-Warn "This script was generated on $PLAN_GENERATED for $PLAN_SITE, but the web folder leads to $($S.Cfg.WWWROOT)."
        if (-not (Confirm-Step 'Use it on this site anyway?' $false)) { Stop-Updater 'Cancelled (site mismatch).' }
    }

    $type = 'minor update'; if ($S.IsMajor) { $type = 'MAJOR upgrade'; $S.NewDb = Get-NewDbName }
    $linkText = "-> $($S.OldLink)"; if ($S.Convert) { $linkText = '(real folder - will be converted to a link)' }
    Write-Host ''
    Write-Host "  Web folder        : $($S.WebPath) $linkText"
    Write-Host "  Current code      : $($S.OldRoot)"
    Write-Host "  Current version   : $($S.CurRelease) (branch $($S.CurBranch))"
    Write-Host "  Target version    : $($S.TargetRelease) (branch $($S.TargetBranch))  $type"
    Write-Host "  Database          : $($S.Cfg.DBTYPE) $($S.Cfg.DBNAME) on $($S.Cfg.DBHOST)"
    Write-Host "  moodledata        : $($S.Cfg.DATAROOT)"
    Write-Host "  PHP               : $($S.Php)"
    Write-Host "  Add-on plugins    : $($S.Addons.Count)"
    foreach ($a in $S.Addons) { Write-Host "                      - $($a[0]) $($a[1])" }
    if ($S.IsMajor) {
        Write-Host "  Database copy     : $($S.Cfg.DBNAME) -> $($S.NewDb) (old database left untouched)"
        Write-Warn "Check that every add-on above has a release for Moodle $($S.TargetRelease) before going on."
    }
    Write-Host ''
    if (-not (Confirm-Step 'Continue with the update?' $true)) { Stop-Updater 'Cancelled.' }

    if ($S.Convert) {
        Write-Host ''
        Write-Host "$($S.WebPath) is a real folder, not a link." -ForegroundColor White
        Write-Host "It can be converted now: the new version goes into <folder>\moodle-$($S.TargetRelease), and at the"
        Write-Host "switch-over $($S.WebPath) is moved to <folder>\moodle-$($S.CurRelease) and replaced by a link."
        Write-Host 'Your web server configuration does not need to change.'
        if (-not (Confirm-Step "Convert $($S.WebPath) to a link during this update?" $true)) { Stop-Updater 'Cancelled. Nothing was changed.' }
        $def = Split-Path $S.WebPath
        if ($def -match '\\(wwwroot|htdocs|www)$') { $def = Join-Path (Split-Path $def -Qualifier) 'Moodle' }
        $S.ParentDir = (Read-Answer 'Folder to keep version folders in' $def).TrimEnd('\')
        if (-not (Test-AbsPath $S.ParentDir)) { Stop-Updater "Not a valid folder: $($S.ParentDir)" }
        if ($S.ParentDir.StartsWith($S.WebPath.TrimEnd('\') + '\', 'OrdinalIgnoreCase')) { Stop-Updater "The version folder must not be inside $($S.WebPath)." }
        New-Item -ItemType Directory -Path $S.ParentDir -Force | Out-Null
    }

    Select-BackupDir
    if ($S.DbDests.Count -or $S.CodeDests.Count) {
        Write-Host ''; Write-Host 'Extra backup copies (folders or rclone remotes):' -ForegroundColor White
        $S.DbDests = Select-Dests $S.DbDests 'database'
        $S.CodeDests = Select-Dests $S.CodeDests 'code'
    }

    # ----- Prepare new code (site still online).
    $S.Stage = 'download'
    Save-Status 'running' "Downloading Moodle $($S.TargetRelease)"
    Write-Step 'Preparing the new code (site stays online)'
    if ($S.CodeDests.Count) {
        $S.CodeArchive = Join-Path $script:BackupDir ("moodle-code-{0}-{1}.tar.gz" -f $S.CurRelease, (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Write-UpdaterLog "Archiving $($S.OldRoot) to $($S.CodeArchive)"
        Invoke-Native -Exe "$env:SystemRoot\System32\tar.exe" -Arguments @('-czf', $S.CodeArchive, '-C', (Split-Path $S.OldRoot), (Split-Path $S.OldRoot -Leaf)) | Out-Null
    }
    $ext = '.tgz'; if ($S.Url -like '*.zip') { $ext = '.zip' }
    $S.Package = New-TempFile $ext
    Write-UpdaterLog "Downloading $($S.Url)"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $S.Url -OutFile $S.Package -UseBasicParsing
    if ($S.Md5) {
        $sum = (Get-FileHash -Algorithm MD5 -LiteralPath $S.Package).Hash.ToLower()
        if ($sum -ne $S.Md5) { Stop-Updater "Checksum mismatch (expected $($S.Md5), got $sum)." }
        Write-UpdaterLog 'Checksum OK'
    }
    $tmp = Join-Path $S.ParentDir ('.siteupdater-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    [void]$TempFiles.Add($tmp)
    Write-UpdaterLog "Unpacking into $($S.ParentDir)"
    Invoke-Native -Exe "$env:SystemRoot\System32\tar.exe" -Arguments @('-xf', $S.Package, '-C', $tmp) | Out-Null
    if (-not (Test-Path (Join-Path $tmp 'moodle'))) { Stop-Updater "Package does not contain a 'moodle' folder." }
    $S.NewRoot = Join-Path $S.ParentDir "moodle-$($S.TargetRelease)"
    if (Test-Path $S.NewRoot) { $S.NewRoot += '-' + (Get-Date -Format 'yyyyMMdd-HHmm'); Write-Warn "Folder exists; using $($S.NewRoot)" }
    Move-Item -LiteralPath (Join-Path $tmp 'moodle') -Destination $S.NewRoot
    $S.NewCode = $S.NewRoot
    if (Test-Path (Join-Path $S.NewRoot 'public\index.php')) { $S.NewCode = Join-Path $S.NewRoot 'public' }
    $nv = Read-VersionPhp (Get-VersionFile $S.NewRoot $S.NewCode)
    if ([double]$nv.Version -le [double]$S.CurVersion) { Stop-Updater "Package version $($nv.Version) is not newer than the installed $($S.CurVersion)." }
    $S.TargetVersion = $nv.Version; $S.TargetBranch = $nv.Branch
    if (($S.TargetBranch -ne $S.CurBranch) -and -not $S.IsMajor) { $S.IsMajor = $true; $S.NewDb = Get-NewDbName; Write-Warn "This is a major upgrade; the database will be copied to $($S.NewDb)." }
    Write-Ok "New code in $($S.NewRoot) (Moodle $($nv.Release))"

    Copy-Item -LiteralPath (Join-Path $S.OldRoot 'config.php') -Destination (Join-Path $S.NewRoot 'config.php')
    Write-UpdaterLog 'Copied config.php'
    foreach ($a in $S.Addons) {
        $src = Join-Path $S.OldCode ($a[1] -replace '/', '\'); $dst = Join-Path $S.NewCode ($a[1] -replace '/', '\')
        if (-not (Test-Path $src)) { Write-Warn "Add-on $($a[0]): $src missing, skipped."; continue }
        if (Test-Path $dst) { Write-Warn "Add-on $($a[0]) already exists in the new release - kept the new release's copy."; continue }
        New-Item -ItemType Directory -Path (Split-Path $dst) -Force | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst -Recurse
        Write-UpdaterLog "Copied add-on $($a[0]) ($($a[1]))"
    }
    foreach ($rel in ($S.Extras + @('.htaccess', 'web.config'))) {
        $src = Join-Path $S.OldCode ($rel -replace '/', '\'); $dst = Join-Path $S.NewCode ($rel -replace '/', '\')
        if (-not (Test-Path $src)) { continue }
        if ((Test-Path $dst) -and ($rel -in @('.htaccess', 'web.config'))) { continue }
        New-Item -ItemType Directory -Path (Split-Path $dst) -Force | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
        Write-UpdaterLog "Copied extra file $rel"
    }

    # ----- Maintenance, backup, database copy.
    try {
        $S.Stage = 'maintenance'
        Save-Status 'running' 'Site in maintenance mode; backing up the database'
        Write-Step 'Maintenance mode and database backup'
        Set-Maintenance $S.OldRoot $S.OldCode 'enable'
        $S.Stage = 'backup'
        Backup-Database
        if ($S.IsMajor) {
            $S.Stage = 'dbcopy'
            Save-Status 'running' "Copying database to $($S.NewDb)"
            Write-Step 'Copying the database for the major upgrade'
            Copy-Database
            $cfgFile = Join-Path $S.NewRoot 'config.php'
            $text = [IO.File]::ReadAllText($cfgFile)
            $text = [regex]::Replace($text, '(?m)^(\s*\$CFG->dbname\s*=\s*)([''"])[^''"]*([''"])', ('${1}''' + $S.NewDb + "'"))
            [IO.File]::WriteAllText($cfgFile, $text)
            if ((Read-Config $cfgFile).DBNAME -ne $S.NewDb) { Stop-Updater "Could not change `$CFG->dbname in $cfgFile; edit it by hand." }
            Write-UpdaterLog "New config.php uses database $($S.NewDb) (old site keeps $($S.OldDb))"
        }
    } catch {
        Write-Warn 'Failed before the switch-over; taking the old site out of maintenance mode.'
        try { Set-Maintenance $S.OldRoot $S.OldCode 'disable' } catch { }
        throw
    } finally {
        if ($S.SqlFile -and (Test-Path $S.SqlFile)) { Remove-Item -LiteralPath $S.SqlFile -Force }
    }

    # ----- Switch-over.
    $S.Stage = 'switched'
    Save-Status 'running' 'Switching to the new code'
    Write-Step "Switching the site to Moodle $($S.TargetRelease)"
    if ($S.Convert) {
        $dest = Join-Path $S.ParentDir "moodle-$($S.CurRelease)"
        if (Test-Path $dest) { $dest += '-' + (Get-Date -Format 'yyyyMMdd-HHmm') }
        $script:StoppedServices = Stop-WebServer
        Write-UpdaterLog "Moving $($S.WebPath) to $dest"
        Move-Item -LiteralPath $S.WebPath.TrimEnd('\') -Destination $dest
        $S.OldRoot = $dest; $S.OldLink = $dest
        if ($S.LinkStyle -eq 'root') { $S.OldCode = Join-Path $dest 'public' } else { $S.OldCode = $dest }
        $S.Convert = $false
    }
    $target = $S.NewCode; if ($S.LinkStyle -eq 'root') { $target = $S.NewRoot }
    Set-WebLink $target
    Save-LastUpdate 'switched'
    Restart-WebServer

    if (-not $NoUpgrade) {
        $S.Stage = 'upgrade'
        Save-Status 'running' 'Running the Moodle database upgrade'
        Write-Step 'Running the Moodle upgrade (admin\cli\upgrade.php)'
        $up = Get-CliScript $S.NewRoot $S.NewCode 'upgrade.php'
        & $S.Php @(Get-PhpOpts) $up --non-interactive
        if ($LASTEXITCODE -ne 0) {
            Write-Warn 'The Moodle CLI upgrade failed.'
            Save-LastUpdate 'upgrade-failed'
            if (Confirm-Step "Roll back to Moodle $($S.CurRelease) now?" $true) {
                Invoke-Rollback -Auto
                $S.Stage = 'rolled-back'
                throw "Upgrade to $($S.TargetRelease) failed and was rolled back to $($S.CurRelease)."
            }
            Stop-Updater 'Site left in maintenance mode on the new code. Fix the problem and run upgrade.php, or use -Rollback.'
        }
        Clear-Caches $S.NewRoot $S.NewCode
        Set-Maintenance $S.NewRoot $S.NewCode 'disable'
        Save-LastUpdate 'success'
    } else {
        Set-Maintenance $S.NewRoot $S.NewCode 'disable'
        Save-LastUpdate 'code-switched'
    }
    $S.Stage = 'done'

    if ($S.DbDests.Count -or $S.CodeDests.Count) {
        Write-Step 'Copying backups to the configured destinations'
        foreach ($d in $S.DbDests) { Copy-ToDest $S.BackupFile $d 'database' }
        if ($S.CodeArchive) { foreach ($d in $S.CodeDests) { Copy-ToDest $S.CodeArchive $d 'code' } }
    }
    Save-Status 'success' "Updated from $($S.CurRelease) to $($S.TargetRelease)"
    Write-Host ''
    Write-Ok "Moodle $($S.TargetRelease) is live."
    Write-Host "  Old version kept in : $($S.OldRoot)"
    Write-Host "  Database backup     : $($S.BackupFile)"
    if ($S.CodeArchive) { Write-Host "  Code archive        : $($S.CodeArchive)" }
    foreach ($c in $S.Copies) { Write-Host "  Copy                : $c" }
    Write-Host "  To undo             : run this script again with -Rollback"
    Write-Host "  Log                 : $($S.LogFile)"
}

# ---------------------------------------------------------------------------
# Rollback.
# ---------------------------------------------------------------------------
function Invoke-Rollback([switch]$Auto) {
    $f = Join-Path $StateDir 'last_update.json'
    if (-not (Test-Path $f)) { Stop-Updater "No previous update recorded in $f." }
    $u = Get-Content $f -Raw | ConvertFrom-Json
    if ($u.status -eq 'rolled-back') { Stop-Updater "The last update ($($u.prevrelease) -> $($u.newrelease)) was already rolled back." }
    if (-not (Test-Path $u.prevcode)) { Stop-Updater "Previous code folder $($u.prevcode) no longer exists." }
    $S.WebPath = $u.webpath
    Write-Step "Rolling back $($u.newrelease) -> $($u.prevrelease)"
    if (-not $Auto -and -not (Confirm-Step 'Roll back now?' $true)) { Stop-Updater 'Cancelled.' }
    $S.Cfg = Read-Config (Join-Path $u.prevroot 'config.php')
    if (Test-Mysql) {
        if (-not $script:MysqlExe) { $script:MysqlExe = Find-DbTool 'mysql'; if (-not $script:MysqlExe) { $script:MysqlExe = Find-DbTool 'mariadb' } }
        $script:UserCnf = New-MyCnf $S.Cfg.DBUSER $S.Cfg.DBPASS
    }
    if (Test-Path $u.newcode) { try { Set-Maintenance $u.newroot $u.newcode 'enable' } catch { } }
    Set-WebLink $u.prevlink
    if (-not $u.major) {
        if (Test-Path $u.backup) {
            if ($Auto -or (Confirm-Step "Restore database $($u.olddb) from $($u.backup)? (changes made since the update are lost)" $true)) {
                Write-UpdaterLog "Restoring $($u.olddb) from $($u.backup)"
                Restore-DatabaseInPlace $u.backup $u.olddb
                Write-Ok 'Database restored'
            } else { Write-Warn 'Database NOT restored. The old code may refuse to run against an upgraded database.' }
        } else { Write-Warn "Backup file $($u.backup) not found; database not restored." }
    }
    Restart-WebServer
    Clear-Caches $u.prevroot $u.prevcode
    try { Set-Maintenance $u.prevroot $u.prevcode 'disable' } catch { }
    $u.status = 'rolled-back'
    $u | ConvertTo-Json | Set-Content -Path $f -Encoding ASCII
    Add-Content -Path (Join-Path $StateDir 'history.log') -Value ("{0}`t{1} -> {2}`trolled-back" -f (Get-Date -Format 's'), $u.newrelease, $u.prevrelease)
    Write-Ok "Rolled back to $($u.prevrelease). The $($u.newrelease) folder ($($u.newroot)) was left in place."
}

function Show-Status {
    $f = Join-Path $StateDir 'last_update.json'
    if (Test-Path $f) {
        $u = Get-Content $f -Raw | ConvertFrom-Json
        Write-Host "Last update : $($u.time)  $($u.prevrelease) -> $($u.newrelease)  [$($u.status)]"
        Write-Host "Backup      : $($u.backup)"
    } else { Write-Host 'No updates recorded yet.' }
    Write-Host 'Remembered backup folders:'
    Get-BackupHistory | ForEach-Object { Write-Host "  $_" }
}

# ---------------------------------------------------------------------------
# Main.
# ---------------------------------------------------------------------------
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$mode = 'update'; if ($Rollback) { $mode = 'rollback' } elseif ($Status) { $mode = 'status' }
$S.LogFile = Join-Path $LogDir ((Get-Date -Format 'yyyyMMdd-HHmmss') + "-$mode.log")
Start-Transcript -Path $S.LogFile -Append | Out-Null
Copy-Item -LiteralPath $S.LogFile -Destination (Join-Path $StateDir 'last.log') -Force -ErrorAction SilentlyContinue
$exitCode = 0
try {
    Write-UpdaterLog "moodle-siteupdater.ps1 $ScriptVersion, mode: $mode"
    $S.WebPath = $WebPath; if (-not $S.WebPath) { $S.WebPath = $PLAN_SYMLINK }
    if (-not $S.WebPath -and $mode -eq 'update') { $S.WebPath = Read-Answer 'Web folder that serves Moodle' 'C:\inetpub\wwwroot\moodle' }
    if ($mode -ne 'status') { $S.Php = Find-Php }
    switch ($mode) {
        'update' { Invoke-Update }
        'rollback' { Invoke-Rollback }
        'status' { Show-Status }
    }
} catch {
    $exitCode = 1
    Write-Host ''
    Write-Host "Stopped during stage '$($S.Stage)': $_" -ForegroundColor Red
    if ($S.Stage -in @('switched', 'upgrade') -and (Test-Path (Join-Path $StateDir 'last_update.json'))) {
        Write-Warn 'The site is on the new code and in maintenance mode. Run this script with -Rollback to go back.'
    }
    try { Save-Status 'failed' "Failed during stage '$($S.Stage)': $_" } catch { }
} finally {
    Remove-TempFiles
    Stop-Transcript | Out-Null
    Copy-Item -LiteralPath $S.LogFile -Destination (Join-Path $StateDir 'last.log') -Force -ErrorAction SilentlyContinue
}
exit $exitCode
