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

namespace tool_siteupdater\local;

use core\update\checker;
use core\update\info;

/**
 * Builds the update plan: available releases, add-on list and the helper script.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 */
class plan {
    /** @var string Location of the Linux helper script template inside the plugin. */
    const SCRIPT = '/admin/tool/siteupdater/scripts/moodle-siteupdater.sh';

    /** @var string Location of the Windows helper script template inside the plugin. */
    const SCRIPT_WINDOWS = '/admin/tool/siteupdater/scripts/moodle-siteupdater.ps1';

    /**
     * Is this Moodle running on Windows?
     *
     * @return bool
     */
    public static function is_windows(): bool {
        return PHP_OS_FAMILY === 'Windows';
    }

    /**
     * What this Moodle server is running on, for display.
     *
     * @return array Keys: os, webserver, php, database; values are display strings (may be empty).
     */
    public static function platform(): array {
        global $DB;
        $os = php_uname('s') . ' ' . php_uname('r');
        if (!self::is_windows() && @is_readable('/etc/os-release')) {
            $info = @parse_ini_file('/etc/os-release');
            if (!empty($info['PRETTY_NAME'])) {
                $os = $info['PRETTY_NAME'] . ' (' . php_uname('r') . ')';
            }
        } else if (self::is_windows()) {
            $os = 'Windows ' . php_uname('r') . ' build ' . php_uname('v');
        }
        $db = '';
        try {
            $info = $DB->get_server_info();
            $db = trim($DB->get_name() . ' ' . ($info['version'] ?? ''));
        } catch (\Throwable $e) {
            $db = (string)$DB->get_dbfamily();
        }
        return [
            'os' => $os,
            'webserver' => (string)($_SERVER['SERVER_SOFTWARE'] ?? ''),
            'php' => PHP_VERSION . ' (' . PHP_SAPI . ')',
            'database' => $db,
        ];
    }

    /**
     * Quote a value for PowerShell (single quotes, doubled inside; newlines removed).
     *
     * @param string $value
     * @return string
     */
    public static function ps_quote(string $value): string {
        $value = str_replace(["\r", "\n", "\0"], ' ', $value);
        return "'" . str_replace("'", "''", $value) . "'";
    }

    /**
     * Is this an absolute Windows path such as D:\MoodleBackups?
     *
     * @param string $path
     * @return bool
     */
    public static function valid_winpath(string $path): bool {
        return (bool)preg_match('#^[A-Za-z]:\\\\[A-Za-z0-9_ .()\\\\-]*$#', $path)
            && !preg_match('#\\\\\.\.?(\\\\|$)#', $path);
    }

    /**
     * Is this a valid local folder for this kind of server (Unix or Windows path)?
     *
     * @param string $path
     * @return bool
     */
    public static function valid_localpath(string $path): bool {
        return self::valid_abspath($path) || self::valid_winpath($path);
    }

    /**
     * Turns "5.1.3+ (Build: 20261205)" into "5.1.3".
     *
     * @param string $release
     * @return string Empty if it does not look like a release.
     */
    public static function short_release(string $release): string {
        return preg_match('/^(\d+\.\d+(?:\.\d+)?)/', trim($release), $m) ? $m[1] : '';
    }

    /**
     * Moodle branch number for a release: 4.5 -> 405, 5.1 -> 501.
     *
     * @param string $release
     * @return int 0 if unknown.
     */
    public static function branch_of(string $release): int {
        if (!preg_match('/^(\d+)\.(\d+)/', trim($release), $m)) {
            return 0;
        }
        return (int)$m[1] * 100 + (int)$m[2];
    }

    /**
     * Is moving to this release a major version change for this site?
     *
     * @param string $targetrelease
     * @param int|null $currentbranch Defaults to $CFG->branch.
     * @return bool
     */
    public static function is_major(string $targetrelease, ?int $currentbranch = null): bool {
        global $CFG;
        $currentbranch = $currentbranch ?? (int)$CFG->branch;
        $target = self::branch_of($targetrelease);
        return $target !== 0 && $target !== $currentbranch;
    }

    /**
     * Name the helper script will give the database copy, e.g. moodle -> moodle_513.
     *
     * @param string $olddb
     * @param string $release
     * @return string
     */
    public static function new_dbname(string $olddb, string $release): string {
        $base = preg_replace('/_\d+$/', '', $olddb);
        $name = $base . '_' . str_replace('.', '', self::short_release($release));
        return $name === $olddb ? $name . '_' . date('Ymd') : $name;
    }

    /**
     * Quote a value for a POSIX shell (single quotes; newlines removed).
     *
     * @param string $value
     * @return string
     */
    public static function shell_quote(string $value): string {
        $value = str_replace(["\r", "\n", "\0"], ' ', $value);
        return "'" . str_replace("'", "'\\''", $value) . "'";
    }

    /**
     * Available core updates, as reported by download.moodle.org.
     *
     * @param bool $fetch Contact moodle.org now (otherwise use the last stored answer).
     * @return info[]
     */
    public static function core_updates(bool $fetch = false): array {
        global $CFG;
        $checker = checker::instance();
        if ($fetch) {
            $checker->fetch();
        }
        $updates = $checker->get_update_info('core', [
            'minmaturity' => $CFG->updateminmaturity ?? MATURITY_STABLE,
            'notifybuilds' => false,
        ]);
        $updates = is_array($updates) ? array_values($updates) : [];
        usort($updates, fn($a, $b) => $a->version <=> $b->version);
        return $updates;
    }

    /**
     * Time of the last successful check, or 0.
     *
     * @return int
     */
    public static function last_checked(): int {
        return (int)checker::instance()->get_last_timefetched();
    }

    /**
     * Find a stored core update by its version number.
     *
     * @param string $version
     * @return info|null
     */
    public static function find_update(string $version): ?info {
        foreach (self::core_updates() as $update) {
            if ((string)$update->version === $version) {
                return $update;
            }
        }
        return null;
    }

    /**
     * Package URL for an update; falls back to the standard download.moodle.org pattern.
     *
     * @param info $update
     * @return string
     */
    public static function download_url(info $update): string {
        if (
            !empty($update->download) && preg_match(
                '#^https://download\.moodle\.org/[A-Za-z0-9._/+-]+\.(tgz|zip)$#',
                $update->download
            )
        ) {
            return $update->download;
        }
        $short = self::short_release($update->release);
        return 'https://download.moodle.org/download.php/direct/stable' . self::branch_of($short) .
            '/moodle-' . $short . '.tgz';
    }

    /**
     * Add-on (non-standard) plugins installed in the code tree.
     *
     * @return array component => path relative to $CFG->dirroot, sorted, nested add-ons removed.
     */
    public static function addons(): array {
        global $CFG;
        $root = realpath($CFG->dirroot);
        $found = [];
        foreach (\core_plugin_manager::instance()->get_plugins() as $plugins) {
            foreach ($plugins as $plugin) {
                if ($plugin->is_standard() || empty($plugin->rootdir)) {
                    continue;
                }
                $dir = realpath($plugin->rootdir);
                if ($dir === false || strpos($dir, $root . '/') !== 0) {
                    continue;
                }
                $found[substr($dir, strlen($root) + 1)] = $plugin->component;
            }
        }
        ksort($found);
        $result = [];
        $kept = [];
        foreach ($found as $rel => $component) {
            foreach ($kept as $k) {
                if (strpos($rel, $k . '/') === 0) {
                    continue 2;
                }
            }
            $kept[] = $rel;
            $result[$component] = $rel;
        }
        return $result;
    }

    /**
     * Is this a safe path relative to the Moodle code folder?
     *
     * @param string $path
     * @return bool
     */
    public static function valid_relpath(string $path): bool {
        return (bool)preg_match('#^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$#', $path)
            && strpos('/' . $path . '/', '/../') === false
            && strpos('/' . $path . '/', '/./') === false;
    }

    /**
     * Is this an absolute path without '..' and unusual characters?
     *
     * @param string $path
     * @return bool
     */
    public static function valid_abspath(string $path): bool {
        return (bool)preg_match('#^/[A-Za-z0-9_./-]*$#', $path)
            && strpos($path . '/', '/../') === false
            && strpos($path . '/', '/./') === false;
    }

    /**
     * Extra files to carry over, from the plugin settings.
     *
     * @return string[]
     */
    public static function extra_paths(): array {
        $raw = (string)get_config('tool_siteupdater', 'extrapaths');
        $paths = [];
        foreach (preg_split('/[\r\n]+/', $raw) as $line) {
            $line = trim($line, " \t/");
            if ($line !== '' && self::valid_relpath($line)) {
                $paths[] = $line;
            }
        }
        return array_values(array_unique($paths));
    }

    /**
     * The Moodle web folder as the web server sees it (before following links).
     *
     * Apache and IIS report the unresolved path, e.g. /var/www/html/moodle/admin/tool/siteupdater/index.php,
     * so removing the part that lies inside Moodle gives the web folder.
     *
     * @return string Empty if it cannot be told.
     */
    public static function detected_webroot(): string {
        global $CFG;
        $script = str_replace(['/', '\\'], DIRECTORY_SEPARATOR, (string)($_SERVER['SCRIPT_FILENAME'] ?? ''));
        $real = $script !== '' ? realpath($script) : false;
        $root = realpath($CFG->dirroot);
        if ($real === false || $root === false || stripos($real, $root . DIRECTORY_SEPARATOR) !== 0) {
            return '';
        }
        $rel = substr($real, strlen($root));
        if (strcasecmp(substr($script, -strlen($rel)), $rel) !== 0) {
            return '';
        }
        $dir = substr($script, 0, -strlen($rel));
        // With 5.1+ the web server serves public/; the install folder above it is what gets linked.
        if (basename($dir) === 'public' && file_exists(dirname($dir) . DIRECTORY_SEPARATOR . 'config.php')) {
            $dir = dirname($dir);
        }
        return self::valid_localpath($dir) ? $dir : '';
    }

    /**
     * Work out the web symlink (or Windows junction): the web folder or one of its parents that is a link.
     *
     * @return string Empty if not detected.
     */
    public static function detected_symlink(): string {
        $script = str_replace(['/', '\\'], DIRECTORY_SEPARATOR, (string)($_SERVER['SCRIPT_FILENAME'] ?? ''));
        $web = self::detected_webroot();
        if ($web === '') {
            return '';
        }
        // Check the folder the server used (public/ itself, for 5.1+ sites linked that way) and its parents.
        $dir = $web;
        if (
            is_dir($web . DIRECTORY_SEPARATOR . 'public') && stripos($script, $web . DIRECTORY_SEPARATOR . 'public' .
                DIRECTORY_SEPARATOR) === 0 && @is_link($web . DIRECTORY_SEPARATOR . 'public')
        ) {
            return $web . DIRECTORY_SEPARATOR . 'public';
        }
        while ($dir !== '' && $dir !== DIRECTORY_SEPARATOR && !preg_match('#^[A-Za-z]:\\\\?$#', $dir)) {
            if (@is_link($dir) && self::valid_localpath($dir)) {
                return $dir;
            }
            $dir = dirname($dir);
        }
        return '';
    }

    /**
     * The user PHP is running as (the web server user), if it can be told.
     *
     * @return string
     */
    public static function detected_web_user(): string {
        if (function_exists('posix_geteuid') && function_exists('posix_getpwuid')) {
            $info = posix_getpwuid(posix_geteuid());
            if (!empty($info['name']) && preg_match('/^[a-z_][a-z0-9_-]*$/', $info['name']) && $info['name'] !== 'root') {
                return $info['name'];
            }
        }
        return '';
    }

    /**
     * The web folder link: setting if given, otherwise detected, otherwise a platform default.
     *
     * @return string
     */
    public static function symlink_path(): string {
        $path = rtrim((string)get_config('tool_siteupdater', 'symlinkpath'), '/\\');
        if ($path !== '' && self::valid_localpath($path)) {
            return $path;
        }
        $detected = self::detected_symlink() ?: self::detected_webroot();
        if ($detected !== '') {
            return $detected;
        }
        return self::is_windows() ? 'C:\\inetpub\\wwwroot\\moodle' : '/var/www/html/moodle';
    }

    /**
     * The web server user: setting if given, otherwise detected, otherwise www-data.
     *
     * @return string
     */
    public static function web_user(): string {
        $user = (string)get_config('tool_siteupdater', 'webuser');
        if (preg_match('/^[a-z_][a-z0-9_-]*$/', $user)) {
            return $user;
        }
        return self::detected_web_user() ?: 'www-data';
    }

    /**
     * Is this a valid backup destination: a local folder (Unix or Windows path) or an rclone remote ("gdrive:moodle")?
     *
     * @param string $dest
     * @return bool
     */
    public static function valid_dest(string $dest): bool {
        if (self::valid_localpath($dest)) {
            return true;
        }
        return self::is_remote($dest);
    }

    /**
     * Is this destination an rclone remote ("name:path") rather than a local folder?
     *
     * Remote names have at least two characters, so "D:\x" is never taken for a remote.
     *
     * @param string $dest
     * @return bool
     */
    public static function is_remote(string $dest): bool {
        return (bool)preg_match('#^[A-Za-z0-9_-]{2,}:[A-Za-z0-9_./-]*$#', $dest)
            && strpos('/' . substr($dest, strpos($dest, ':') + 1) . '/', '/../') === false;
    }

    /**
     * Backup destinations from a settings textarea.
     *
     * @param string $setting dbbackupdests or codebackupdests
     * @return string[] Valid destinations; invalid lines are dropped.
     */
    public static function destinations(string $setting): array {
        $raw = (string)get_config('tool_siteupdater', $setting);
        $dests = [];
        foreach (preg_split('/[\r\n]+/', $raw) as $line) {
            $line = trim($line);
            if (!preg_match('#^([A-Za-z]:\\\\|/)$#', $line)) {
                $line = rtrim($line, '/\\');
            }
            if ($line !== '' && self::valid_dest($line)) {
                $dests[] = $line;
            }
        }
        return array_values(array_unique($dests));
    }

    /**
     * Lines in a destinations setting that are not valid (to warn about).
     *
     * @param string $setting
     * @return string[]
     */
    public static function invalid_destinations(string $setting): array {
        $bad = [];
        foreach (preg_split('/[\r\n]+/', (string)get_config('tool_siteupdater', $setting)) as $line) {
            $line = rtrim(trim($line), '/\\');
            if ($line !== '' && !self::valid_dest($line)) {
                $bad[] = $line;
            }
        }
        return $bad;
    }

    /**
     * Version of the bundled helper script.
     *
     * @return string
     */
    public static function script_version(): string {
        global $CFG;
        $head = (string)file_get_contents($CFG->dirroot . self::SCRIPT, false, null, 0, 8192);
        return preg_match('/^SCRIPT_VERSION="([^"]+)"/m', $head, $m) ? $m[1] : '';
    }

    /**
     * The helper script for this platform, with the update plan filled in (or blank for a generic copy).
     *
     * @param info|null $update
     * @param bool|null $windows Defaults to the platform Moodle runs on.
     * @return string
     */
    public static function render_script(?info $update, ?bool $windows = null): string {
        global $CFG;
        $windows = $windows ?? self::is_windows();
        $template = file_get_contents($CFG->dirroot . ($windows ? self::SCRIPT_WINDOWS : self::SCRIPT));
        $values = [
            'PLAN_SYMLINK' => self::symlink_path(),
            'PLAN_WEBUSER' => self::web_user(),
            'PLAN_SITE' => $CFG->wwwroot,
            'PLAN_GENERATED' => userdate(time(), '%Y-%m-%d %H:%M', 99, false),
        ];
        $native = $windows === self::is_windows();
        if (!$native) {
            // A script for the other platform: this server's paths don't apply there, so the script detects or asks.
            unset($values['PLAN_SYMLINK'], $values['PLAN_WEBUSER']);
        }
        if ($windows && $native) {
            // Find php.exe next to the PHP the web server uses (php-cgi.exe under IIS, the PHP folder under Apache).
            $bin = PHP_BINARY;
            $values['PLAN_PHP'] = preg_match('/php(-cgi)?\.exe$/i', $bin) ? $bin : rtrim(PHP_BINDIR, '\\/') . '\\php.exe';
        }
        if ($update) {
            $short = self::short_release($update->release);
            $addons = [];
            foreach (self::addons() as $component => $rel) {
                $addons[] = $component . ' ' . $rel;
            }
            $values += [
                'PLAN_TARGET_RELEASE' => $short,
                'PLAN_TARGET_VERSION' => (string)$update->version,
                'PLAN_TARGET_BRANCH' => (string)self::branch_of($short),
                'PLAN_DOWNLOAD_URL' => self::download_url($update),
                'PLAN_DOWNLOAD_MD5' => preg_match('/^[0-9a-f]{32}$/', (string)($update->downloadmd5 ?? ''))
                    ? $update->downloadmd5 : '',
                'PLAN_ADDONS' => implode(';', $addons),
                'PLAN_EXTRAS' => implode(';', self::extra_paths()),
                'PLAN_DB_DESTS' => implode(';', self::destinations('dbbackupdests')),
                'PLAN_CODE_DESTS' => implode(';', self::destinations('codebackupdests')),
            ];
        }
        $lines = [];
        foreach ($values as $name => $value) {
            $lines[] = $windows
                ? '$' . $name . ' = ' . self::ps_quote($value) . ' # @plan'
                : $name . '=' . self::shell_quote($value) . ' # @plan';
        }
        return str_replace('#@@PLAN@@', implode("\n", $lines), $template);
    }

    /**
     * File name for a downloaded script.
     *
     * @param info|null $update
     * @param bool|null $windows Defaults to the platform Moodle runs on.
     * @return string
     */
    public static function script_filename(?info $update, ?bool $windows = null): string {
        $ext = ($windows ?? self::is_windows()) ? '.ps1' : '.sh';
        return $update ? 'moodle-siteupdater-' . self::short_release($update->release) . $ext : 'moodle-siteupdater' . $ext;
    }

    /**
     * Request sent to the one-click service.
     *
     * @param info $update
     * @param string $backupdir
     * @param bool $runupgrade
     * @return array
     */
    public static function request(info $update, string $backupdir, bool $runupgrade): array {
        global $USER;
        $short = self::short_release($update->release);
        $addons = [];
        foreach (self::addons() as $component => $rel) {
            $addons[] = $component . ' ' . $rel;
        }
        return [
            'action' => 'update',
            'release' => $short,
            'version' => (string)$update->version,
            'branch' => (string)self::branch_of($short),
            'download' => self::download_url($update),
            'md5' => preg_match('/^[0-9a-f]{32}$/', (string)($update->downloadmd5 ?? '')) ? $update->downloadmd5 : '',
            'backupdir' => $backupdir,
            'runupgrade' => $runupgrade ? '1' : '0',
            'requested' => time(),
            'requestedby' => $USER->username,
            'addons' => $addons,
            'extras' => self::extra_paths(),
            'dbdests' => self::destinations('dbbackupdests'),
            'codedests' => self::destinations('codebackupdests'),
        ];
    }
}
