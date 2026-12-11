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
    /** @var string Location of the helper script template inside the plugin. */
    const SCRIPT = '/admin/tool/siteupdater/scripts/moodle-siteupdater.sh';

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
     * Work out the web symlink from the path the web server used to reach this plugin.
     *
     * Apache reports the unresolved path, e.g. /var/www/html/moodle/admin/tool/siteupdater/index.php,
     * so walking back up to the Moodle web root gives the symlink, if there is one.
     *
     * @return string Empty if not detected.
     */
    public static function detected_symlink(): string {
        global $CFG;
        $script = (string)($_SERVER['SCRIPT_FILENAME'] ?? '');
        $real = $script !== '' ? realpath($script) : false;
        $root = realpath($CFG->dirroot);
        if ($real === false || $root === false || strpos($real, $root . '/') !== 0) {
            return '';
        }
        // Strip the part of the path inside Moodle to get the web root as the server sees it.
        $rel = substr($real, strlen($root));
        if (substr($script, -strlen($rel)) !== $rel) {
            return '';
        }
        $dir = substr($script, 0, -strlen($rel));
        // The web root itself, or one of its parents, should be the symlink.
        while ($dir !== '' && $dir !== '/') {
            if (@is_link($dir) && self::valid_abspath($dir)) {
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
     * The web symlink: setting if given, otherwise detected, otherwise the Ubuntu default.
     *
     * @return string
     */
    public static function symlink_path(): string {
        $path = rtrim((string)get_config('tool_siteupdater', 'symlinkpath'), '/');
        if ($path !== '' && self::valid_abspath($path)) {
            return $path;
        }
        return self::detected_symlink() ?: '/var/www/html/moodle';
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
     * Is this a valid backup destination: an absolute local path or an rclone remote ("gdrive:moodle")?
     *
     * @param string $dest
     * @return bool
     */
    public static function valid_dest(string $dest): bool {
        if (strpos($dest, '/') === 0) {
            return self::valid_abspath($dest);
        }
        return (bool)preg_match('#^[A-Za-z0-9_-]+:[A-Za-z0-9_./-]*$#', $dest)
            && strpos('/' . substr($dest, strpos($dest, ':') + 1) . '/', '/../') === false;
    }

    /**
     * Is this destination an rclone remote rather than a local folder?
     *
     * @param string $dest
     * @return bool
     */
    public static function is_remote(string $dest): bool {
        return strpos($dest, '/') !== 0;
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
            if ($line !== '/') {
                $line = rtrim($line, '/');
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
            $line = rtrim(trim($line), '/');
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
     * The helper script, with the update plan filled in (or blank for a generic copy).
     *
     * @param info|null $update
     * @return string
     */
    public static function render_script(?info $update): string {
        global $CFG;
        $template = file_get_contents($CFG->dirroot . self::SCRIPT);
        $values = [
            'PLAN_SYMLINK' => self::symlink_path(),
            'PLAN_WEBUSER' => self::web_user(),
            'PLAN_SITE' => $CFG->wwwroot,
            'PLAN_GENERATED' => userdate(time(), '%Y-%m-%d %H:%M', 99, false),
        ];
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
            $lines[] = $name . '=' . self::shell_quote($value) . ' # @plan';
        }
        return str_replace('#@@PLAN@@', implode("\n", $lines), $template);
    }

    /**
     * File name for a downloaded script.
     *
     * @param info|null $update
     * @return string
     */
    public static function script_filename(?info $update): string {
        return $update ? 'moodle-siteupdater-' . self::short_release($update->release) . '.sh' : 'moodle-siteupdater.sh';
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
