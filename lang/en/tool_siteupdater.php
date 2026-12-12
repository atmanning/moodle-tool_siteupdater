<?php
// This file is part of Moodle - https://moodle.org/
//
// Moodle is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// Moodle is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with Moodle.  If not, see <https://www.gnu.org/licenses/>.

/**
 * English strings for tool_siteupdater.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 */

defined('MOODLE_INTERNAL') || die();

$string['addons'] = 'Add-on plugins to carry over ({$a})';
$string['addonsnote'] = 'These folders are copied into the new version. For a major upgrade, make sure each add-on has a release for the new Moodle version first; replace any outdated copy in the new folder before upgrading.';
$string['autodetected'] = 'auto-detected';
$string['availableupdates'] = 'Available Moodle updates';
$string['backupcode'] = 'Code (old version folder)';
$string['backupdb'] = 'Database';
$string['backupdestshelp'] = 'Destinations are set in <a href="{$a}">Site updater settings</a>. The backup is always written to a local folder first; the copies are sent after the site is back online, so slow uploads do not lengthen the downtime.';
$string['backupdir'] = 'Database backup folder';
$string['backupdir_help'] = 'The database is dumped here before anything changes. Folders used before are listed first. For security, the one-click service only accepts folders inside the locations allowed when it was installed.';
$string['backupdirnotallowed'] = 'That folder is not allowed. Choose a folder inside one of the locations allowed when the one-click service was installed (re-run the installer to change them).';
$string['backupheading'] = 'Backup destinations';
$string['backupheading_desc'] = '<p>One destination per line. Each line is either a <strong>local folder</strong> (an absolute path such as <code>/mnt/data/moodle-backups</code>, which can also be a mounted network share) or an <strong>rclone remote</strong> written as <code>remote:path</code>.</p>
<p>rclone handles the cloud services. Install it on the server with <code>sudo apt install rclone</code>, then create each remote as root with <code>sudo rclone config</code>:</p>
<ul>
<li><strong>Google Drive:</strong> make a remote of type <em>drive</em>, e.g. named <code>gdrive</code>, then use <code>gdrive:moodle-backups</code>.</li>
<li><strong>Amazon S3 Glacier:</strong> make a remote of type <em>s3</em> (provider AWS), e.g. named <code>glacier</code>, and set its storage class to <code>GLACIER</code>, <code>GLACIER_IR</code> or <code>DEEP_ARCHIVE</code>. Then use <code>glacier:my-bucket/moodle</code>. Restoring from Glacier or Deep Archive takes hours, so keep a local or Drive copy as well.</li>
<li>Any other rclone backend (OneDrive, Dropbox, Backblaze B2, SFTP and more) works the same way.</li>
</ul>
<p>In one-click mode, local folders must be inside the locations allowed when the service was installed, and rclone remotes must exist in root\'s rclone configuration.</p>';
$string['backupother'] = 'Another folder…';
$string['backupotherpath'] = 'Folder path';
$string['backupwhat'] = 'Backup';
$string['branch'] = 'branch';
$string['checkdone'] = 'Checked moodle.org for updates.';
$string['checkfailed'] = 'Could not check for updates: {$a}';
$string['checkforupdates'] = 'Check for updates';
$string['codebackupdests'] = 'Code backup destinations';
$string['codebackupdests_desc'] = 'Where to send a .tar.gz archive of the current code folder (including config.php and add-ons) before updating. Leave empty to skip the archive; the old folder is kept on the server either way.';
$string['codedestsnone'] = 'Not archived (the old folder stays on the server)';
$string['codefolder'] = 'Code folder';
$string['component'] = 'Plugin';
$string['confirmrun'] = 'I understand the site will be in maintenance mode during the update';
$string['copiescode'] = 'Code archive: {$a}';
$string['copiesdb'] = 'Database backup copies: {$a}';
$string['database'] = 'Database';
$string['dataroot'] = 'moodledata';
$string['dbbackupdests'] = 'Database backup destinations';
$string['dbbackupdests_desc'] = 'Where copies of the database backup go. Local folders listed here are also offered as the main backup folder when the update runs.';
$string['dbdestsnone'] = 'Only the folder chosen when the update runs';
$string['defaultvalue'] = 'default';
$string['destination'] = 'Destination';
$string['destinvalid'] = 'Invalid - ignored';
$string['destlocal'] = 'Local folder';
$string['destremote'] = 'Cloud (rclone remote)';
$string['downloadgeneric'] = 'Download helper script (install one-click mode / roll back)';
$string['downloadotherlinux'] = 'Download the Linux (.sh) version instead';
$string['downloadotherwindows'] = 'Download the Windows (.ps1) version instead';
$string['downloadscript'] = 'Download update script';
$string['downloadscriptlinux'] = 'Download update script (.sh)';
$string['downloadscriptwin'] = 'Download update script (.ps1)';
$string['extracopies'] = 'Extra backup copies';
$string['extracopies_note'] = 'Sent after the site is back online. Change them in the plugin settings.';
$string['extrapaths'] = 'Extra files to carry over';
$string['extrapaths_desc'] = 'One path per line, relative to the Moodle code folder (for example <code>favicon.ico</code> or <code>local/custom/logo.png</code>). config.php and add-on plugins are always copied.';
$string['fromto'] = 'Update';
$string['howitruns'] = 'How the update runs';
$string['intro'] = 'Checks moodle.org for new Moodle releases and prepares an update that keeps your current version intact: the new release goes into its own version-stamped folder next to the current one, the database is backed up first, and the web symlink is switched only at the end. Major upgrades also get their own copy of the database, so you can roll back instantly.';
$string['lastchecked'] = 'Last checked: {$a}';
$string['lastlog'] = 'Latest update log';
$string['laststatus'] = 'Last update run: <strong>{$a->state}</strong> ({$a->time}) — {$a->message}';
$string['major'] = 'Major upgrade';
$string['manualinstructions'] = '<p><strong>Downloaded script:</strong> the server steps need root, so the update is delivered as a script with this update\'s details built in. On the Moodle server:</p>
<ol>
<li>Copy the downloaded file to the server, e.g. <code>scp moodle-siteupdater-X.Y.Z.sh you@server:</code></li>
<li>Run it: <code>sudo bash moodle-siteupdater-X.Y.Z.sh</code></li>
<li>Answer the questions (backup folder — past choices are offered — then confirm). The site goes into maintenance mode only while the database is backed up and upgraded.</li>
<li>If anything goes wrong: <code>sudo bash moodle-siteupdater-X.Y.Z.sh --rollback</code> points <code>{$a->symlink}</code> back to the previous version.</li>
</ol>
<p>Run it with <code>--help</code> to see options such as <code>--yes --backup-dir /path</code> for unattended use.</p>';
$string['manualinstructions_win'] = '<p><strong>Windows:</strong> the server steps need administrator rights, so the update is delivered as a PowerShell script with this update\'s details built in. On the Moodle server:</p>
<ol>
<li>Copy the downloaded <code>moodle-siteupdater-X.Y.Z.ps1</code> to the server.</li>
<li>Open PowerShell with <em>Run as administrator</em> and go to the folder you saved it in.</li>
<li>Run it: <code>powershell -ExecutionPolicy Bypass -File .\moodle-siteupdater-X.Y.Z.ps1</code></li>
<li>Answer the questions (backup folder, then confirm). The site goes into maintenance mode only while the database is backed up and upgraded.</li>
<li>If anything goes wrong, run it again with <code>-Rollback</code>; it points <code>{$a->symlink}</code> back to the previous version.</li>
</ol>
<p>The web folder becomes a junction (a folder link that IIS and Apache follow). If it is still a real folder, the script offers to convert it on the first run.</p>';
$string['maturity'] = 'Maturity';
$string['minor'] = 'Minor update';
$string['neverchecked'] = 'Updates have not been checked yet.';
$string['newdb'] = 'Database copy';
$string['newfolder'] = 'New folder';
$string['noaddons'] = 'No add-on plugins are installed; only config.php will be carried over.';
$string['notallowedservice'] = 'outside the one-click allowed folders';
$string['notdetected'] = '(not detected)';
$string['oneclicklinuxonly'] = 'One-click updates need systemd and are available on Linux servers only. On Windows, use the downloaded PowerShell script.';
$string['path'] = 'Folder';
$string['pluginname'] = 'Site updater';
$string['privacy:metadata'] = 'The Site updater plugin does not store any personal data. The username of the administrator who starts a one-click update is written to the server-side update log.';
$string['release'] = 'Release';
$string['requestqueued'] = 'Update requested. The site will go into maintenance mode within a few seconds; this page will show the result when it is back. On the server you can follow progress with: journalctl -fu moodle-siteupdater';
$string['requestwaiting'] = 'An update request is waiting to be picked up by the server.';
$string['runheading'] = 'Update to Moodle {$a}';
$string['runnow'] = 'Update now';
$string['runupgrade'] = 'Run the database upgrade automatically';
$string['runupgrade_help'] = 'Runs admin/cli/upgrade.php after switching to the new code. If the upgrade fails, the service switches back to the previous version automatically (restoring the database backup for minor updates). Untick to finish the upgrade yourself on the Notifications page.';
$string['runwarning'] = 'The current database will be upgraded in place after it is backed up. The old code folder is kept for rollback.';
$string['runwarningmajor'] = 'This is a major upgrade. The database will be copied and the copy upgraded; the current database and code folder are left untouched for rollback. Check that every add-on plugin has a version for the new release first.';
$string['scriptforlinux'] = 'Detected Linux: update scripts are bash (.sh) scripts, run with sudo.';
$string['scriptforwindows'] = 'Detected Windows: update scripts are PowerShell (.ps1) scripts, run as administrator.';
$string['serverplatform'] = 'Server';
$string['servicebusy'] = 'An update is already queued or running.';
$string['servicenotavailable'] = 'One-click mode is not installed on this server.';
$string['servicenotwritable'] = 'The one-click service is installed, but the web server cannot write to {$a}. Re-run the installer and give the correct web server user.';
$string['serviceoffhelp'] = '<p><strong>One-click mode (optional):</strong> to start updates from this page instead, run the helper script once as root on the server with <code>sudo bash moodle-siteupdater.sh --install-service</code>. It installs a small systemd service. The web server never gets root rights; it can only leave a request that the service checks before acting, and backups may only go to folders you allow.</p>';
$string['serviceon'] = 'One-click mode is installed (helper version {$a->version}). Allowed backup locations: {$a->roots}.';
$string['serviceoutdated'] = 'The installed helper is older than the one in this plugin ({$a}). Download the helper script and run <code>sudo bash moodle-siteupdater.sh --install-service</code> again.';
$string['servicewritefailed'] = 'Could not write the update request for the one-click service.';
$string['settingspage'] = 'Site updater settings';
$string['siteheading'] = 'This server';
$string['siteheading_desc'] = 'Database settings, moodledata and the web address are read from your existing config.php. The new version uses the same config.php and the same database credentials; for a major upgrade only the database name changes.';
$string['startupdate'] = 'Start update';
$string['symlinkpath'] = 'Web symlink';
$string['symlinkpath_desc'] = 'The path your web server serves Moodle from, which should be a symbolic link to the current version folder, e.g. <code>/var/www/html/moodle</code> → <code>/var/www/moodle-4.5.3</code>. With Moodle 5.1+ the link can point at the install folder (with <code>public/</code> inside) or at <code>public/</code> itself; the update keeps the same style. If it is still a real folder, the downloaded script offers to convert it. Leave blank to use the detected link: <code>{$a}</code>';
$string['thissite'] = 'This site';
$string['type'] = 'Type';
$string['updatenotfound'] = 'That update is no longer listed. Check for updates again.';
$string['uptodate'] = 'This site is running the latest release for its update settings.';
$string['versionlabel'] = 'Version';
$string['webpathisfolder'] = '<strong>{$a}</strong> is a real folder, not a symlink. The first time you run a downloaded update script, it offers to convert it: the current folder is moved next to the new version (named after its release) and replaced by a symlink, so your web server configuration keeps working. One-click updates become available after that first conversion.';
$string['webuser'] = 'Web server user';
$string['webuser_desc'] = 'The user Apache/PHP runs as; Moodle CLI commands are run as this user. Leave blank to use the detected user: <code>{$a}</code>';
