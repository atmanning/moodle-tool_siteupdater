# Site updater (tool_siteupdater)

A Moodle admin tool that checks moodle.org for new Moodle releases and upgrades
the site **without touching the version you are running now**:

* the new release is unpacked into its own version-stamped folder next to the
  current one (`/var/www/moodle-4.5.3` → `/var/www/moodle-5.1.3`);
* `config.php`, every add-on plugin and any extra files you list are copied
  across automatically. The plugin asks Moodle itself which plugins are add-ons;
* the database is backed up first, to a folder you choose. Past choices are
  remembered;
* for a **major** upgrade the database is copied (e.g. `moodle` → `moodle_513`)
  and only the copy is upgraded. The old folder and the old database stay a
  complete, working site;
* the web symlink (`/var/www/html/moodle`) is switched only at the end, and
  Apache / PHP-FPM are restarted so the opcache sees the new code;
* backups can also be copied to other local folders, Google Drive, Amazon S3
  Glacier / Deep Archive or any other rclone destination;
* one command (or the rollback in one-click mode) puts everything back.

## Tested platforms

| Platform | Status |
|---|---|
| **Ubuntu 24.04 LTS**, Apache, PHP 8.3, MariaDB 10.11 | **Tested** with real Moodle code: 4.5.17 → 4.5.18, 4.5.18 → 5.1.10 (major upgrade into the new `public/` layout), 5.1.x minor updates, rollbacks after minor and major updates, automatic rollback after a failed upgrade, and converting a real web folder into a symlink |
| **Ubuntu 24.04 LTS**, Moodle 5.3 | **Used for a real update**, 5.3 → 5.3.2, on a separate test server |
| Moodle 4.5 and 5.1 (any OS) | Unit tests and Moodle's code checker run on every push (GitHub Actions) |
| Debian and other systemd Linux | Expected to work (same tools), **not tested** |
| MySQL 8 | Expected to work, **not tested** (MariaDB is) |
| PostgreSQL | Supported in the scripts, **not tested** |
| **Windows** 10/11 and Server 2019+ (IIS, or Apache/XAMPP), PowerShell 5.1+ | New in 1.0.3, **not yet tested on a Windows machine**. Please report problems |
| One-click mode | Linux with systemd only. The service's update run was tested by starting it by hand |
| Cloud copies (rclone) | Tested with local rclone remotes standing in for Google Drive and S3. **Not yet tested** against real Google Drive or Glacier accounts |

## Requirements

* Moodle 4.5 or later (including 5.0–5.3)
* **Linux:** a server you have root on (Ubuntu tested), `bash`, `php-cli`, `tar`, `curl`
* **Windows:** an administrator account, PowerShell 5.1 or later and `tar.exe`
  (both built into Windows 10 1803+ and Server 2019+), and `php.exe` plus
  `mysql.exe` / `mysqldump.exe` (found automatically in the usual XAMPP, WAMP,
  MySQL and MariaDB folders, or on the PATH). See [Windows](#windows).
* MySQL / MariaDB (tested) or PostgreSQL (supported, not yet tested)
* The web path should be a **symbolic link** to the current version folder, e.g.
  `/var/www/html/moodle -> /var/www/moodle-4.5.3`. For Moodle 5.1+ it can point
  at the install folder (with `public/` inside) or at `public/` itself; updates
  keep the same style. If it is still a real folder, the downloaded script
  offers a one-time conversion: the folder is moved next to the new version and
  replaced by a symlink, so the web server configuration doesn't change.
* Optional: `systemd` for one-click mode, `rclone` for cloud backup copies

## Installation

Install like any Moodle plugin: upload the ZIP at *Site administration ›
Plugins › Install plugins*, or unzip it into `admin/tool/siteupdater` (with
5.1+, `public/admin/tool/siteupdater`) and visit *Notifications*.

The page is at **Site administration › Server › Site updater**.
Settings are at **Site administration › Server › Site updater settings**.

## Settings

| Setting | Default | Notes |
|---|---|---|
| Web symlink | auto-detected | Worked out from the path Apache uses to reach the plugin |
| Web server user | auto-detected | The user PHP runs as (`www-data` on Ubuntu) |
| Extra files to carry over | — | Relative paths, e.g. `favicon.ico` |
| Database backup destinations | `/var/backups/moodle` | One per line: local path or `remote:path` |
| Code backup destinations | — | Where to send a `.tar.gz` of the old code folder |

Database settings, `moodledata` and the web address are always read from the
existing `config.php`. The new version uses the same `config.php` and the same
database login; for a major upgrade only `$CFG->dbname` changes.

### Backup destinations (local, Google Drive, S3 Glacier…)

Each line is either an absolute local path (it can be a mounted share) or an
[rclone](https://rclone.org) remote written as `remote:path`. Create the remotes
once, as root:

```bash
sudo apt install rclone
sudo rclone config        # e.g. "gdrive" (type drive), "glacier" (type s3, storage_class DEEP_ARCHIVE)
```

then list `gdrive:moodle-backups` or `glacier:my-bucket/moodle` in the
settings. The backup is always written to a local folder first; copies are sent
after the site is back online, so slow uploads don't add downtime. A failed
upload is reported but never fails the update.

## Running an update

Click **Check for updates**. Each available release shows as a minor update or
a major upgrade.

### Option A – downloaded script (default)

Click **Download update script**. The script has this update's details built
in. Copy it to the server and run it:

```bash
sudo bash moodle-siteupdater-5.1.3.sh
```

It shows what it will do, asks where the database backup should go (offering
the folders used before and the ones configured in the plugin), confirms each
extra copy, then runs. Unattended: `sudo bash moodle-siteupdater-5.1.3.sh --yes --backup-dir /var/backups/moodle`.

### Option B – one-click mode

Install the small root service once:

```bash
sudo bash moodle-siteupdater.sh --install-service    # script from "Download helper script"
```

After that each release has an **Update now** button. The web server never gets
root rights. It can only drop a request file into
`/var/lib/moodle-siteupdater/spool`. A systemd path unit notices the file, and
the root-owned copy of the script checks it strictly before acting:

* download URL must be a `https://download.moodle.org/` package;
* version must be newer than the installed one (no downgrades);
* backup folders must be inside the locations you allowed at install time;
* rclone remotes must already exist in root's rclone config;
* stale requests (> 1 hour) and symlinked request files are refused.

Follow a running update with `journalctl -fu moodle-siteupdater`. The plugin
page also shows the latest status and log. Remove the service with
`--uninstall-service`.

### What happens, step by step

1. Preflight: follows the symlink, reads `version.php` and `config.php`, and
   asks Moodle which plugins are add-ons.
2. Archives the old code folder (if code destinations are set), downloads the
   release, verifies the checksum, unpacks it into `moodle-X.Y.Z`, and copies
   `config.php`, add-ons and extra files. The site is still online during all
   of this.
3. Maintenance mode on. `mysqldump --single-transaction` (or `pg_dump -Fc`)
   into the backup folder, then a check that the dump is complete.
4. Major upgrade only: creates `<db>_<digits>` (first as the Moodle database
   user, then as MySQL root over the local socket if that user can't create
   databases), restores the dump into it, points the new `config.php` at it,
   and checks the stored credentials can read it.
5. Swaps the symlink atomically and restarts Apache / reloads PHP-FPM.
6. Runs `admin/cli/upgrade.php --non-interactive` as the web user. If it fails,
   it rolls back by itself (one-click mode) or offers to.
7. Purges caches and turns maintenance mode off.
8. Sends the extra backup copies.

### Rolling back

```bash
sudo bash moodle-siteupdater.sh --rollback      # or /usr/local/sbin/moodle-siteupdater --rollback
```

The symlink is pointed back at the previous folder. After a **major** upgrade
the old database was never touched, so that's all it takes. After a **minor**
update the database is restored from the backup taken just before. Only the
most recent update can be rolled back this way. Older version folders,
databases and backups are left in place for you to tidy up.

`--status` shows the last update, the one-click service state and the
remembered backup folders.

## Windows

The plugin works the same way on Windows. When Moodle runs on Windows, the
page offers a **PowerShell script** (`moodle-siteupdater-X.Y.Z.ps1`) instead of
the Linux shell script. One-click mode is Linux-only.

### Install

1. Install the plugin ZIP as usual (*Site administration › Plugins › Install
   plugins*). If the web server can't write to the plugin folder, unzip it
   into `admin\tool\siteupdater` (5.1+: `public\admin\tool\siteupdater`) and
   visit *Notifications*.
2. In *Site updater settings*, check the **web folder**. It is detected from
   the path IIS or Apache uses, e.g. `C:\inetpub\wwwroot\moodle` or
   `C:\xampp\htdocs\moodle`. Set the **database backup destinations**, e.g.
   `D:\MoodleBackups`.

### Run an update

1. Click **Check for updates**, then **Download update script**.
2. Copy the `.ps1` file to the server.
3. Open **PowerShell as administrator** (right-click › *Run as administrator*),
   go to the folder with the script and run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\moodle-siteupdater-5.3.2.ps1
   ```

   `-ExecutionPolicy Bypass` applies to this run only, so files downloaded from
   the internet are allowed without changing the computer's policy.
   Alternatively run `Unblock-File .\moodle-siteupdater-5.3.2.ps1` once.
4. Answer the questions: backup folder, extra copies, confirm.

Options: `-Yes -BackupDir D:\MoodleBackups` for no questions, `-PhpPath
C:\php\php.exe` if php.exe isn't found, `-NoUpgrade`, `-Status`, and
`-Rollback` to undo the last update.

### How it differs from Linux

* The web folder becomes a **junction**, a folder link that IIS and Apache
  follow and that needs no special rights. If it's a real folder, the first
  run offers to convert it. It suggests keeping version folders outside the
  web root, e.g. `C:\Moodle\moodle-5.3.2`.
* The **IIS (W3SVC)** or **Apache** Windows service is restarted after the
  switch. If Apache is started from the XAMPP control panel rather than as a
  service, restart it there when the script asks.
* Moodle's command-line tools run as the administrator running the script.
  moodledata must stay writable by the web server's account (the IIS app pool
  identity or the Apache service account), which it normally is through
  inherited folder permissions.
* State, history and logs go to `C:\ProgramData\MoodleSiteUpdater`.
* For major upgrades the database copy is made with the Moodle database user
  first. If that user can't create databases, the script asks for an admin
  login (there's no passwordless root on Windows).

## Notes

* **Moodle 5.1+ layout**: when moving from 5.0 or older, the symlink is pointed
  at the new `public/` folder and `config.php` stays one level above it, as
  Moodle requires. Set up the router (`FallbackResource /r.php`); see
  [Upgrading](https://docs.moodle.org/en/Upgrading). If the old site had a
  `vendor/` folder, `composer install --no-dev --classmap-authoritative` is run
  when Composer is available.
* `moodledata` is shared between versions (Moodle's file store only ever adds
  files). Caches are purged on every switch.
* For a major upgrade, check that each add-on has a release for the new Moodle
  version first. If one doesn't, replace or remove it in the new folder before
  upgrading.
* State and logs live in `/var/lib/moodle-siteupdater`, one-click settings in
  `/etc/moodle-siteupdater.conf`. A remote MySQL server needs
  `ADMIN_DEFAULTS_FILE` there only if the Moodle user can't create databases.

## License

GNU GPL v3 or later.
