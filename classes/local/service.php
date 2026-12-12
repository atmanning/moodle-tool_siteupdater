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

/**
 * Talks to the optional root-owned one-click service through files.
 *
 * The web server never runs privileged commands. It can only drop a request
 * file into a spool folder; a systemd path unit notices it and the root-owned
 * helper script validates the request before doing anything.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 */
class service {
    /** @var string State folder used by the Linux helper script (fixed in the script too). */
    const ROOT = '/var/lib/moodle-siteupdater';

    /**
     * State folder for this platform (the Windows script uses C:\ProgramData\MoodleSiteUpdater).
     *
     * @return string
     */
    public static function root(): string {
        if (plan::is_windows()) {
            $base = getenv('ProgramData') ?: 'C:\\ProgramData';
            return rtrim($base, '\\') . '\\MoodleSiteUpdater';
        }
        return self::ROOT;
    }

    /**
     * Read a JSON file written by the helper script.
     *
     * @param string $file
     * @return array|null
     */
    protected static function read_json(string $file): ?array {
        if (!@is_readable($file)) {
            return null;
        }
        $data = json_decode((string)@file_get_contents($file), true);
        return is_array($data) ? $data : null;
    }

    /**
     * Details of the installed service, or null if it is not installed.
     *
     * @return array|null
     */
    public static function info(): ?array {
        if (plan::is_windows()) {
            return null; // One-click mode is Linux-only.
        }
        return self::read_json(self::root() . '/state/service.json');
    }

    /**
     * Can this site start updates with a click?
     *
     * @return bool
     */
    public static function available(): bool {
        return self::info() !== null && @is_writable(self::root() . '/spool');
    }

    /**
     * Status of the last (or current) run, written by the helper script.
     *
     * @return array|null
     */
    public static function status(): ?array {
        return self::read_json(self::root() . '/state/status.json');
    }

    /**
     * Is a request waiting or an update running?
     *
     * @return bool
     */
    public static function busy(): bool {
        if (@file_exists(self::root() . '/spool/request.json')) {
            return true;
        }
        $status = self::status();
        // A "running" state older than six hours is treated as stale.
        return $status && ($status['state'] ?? '') === 'running' && time() - (int)($status['time'] ?? 0) < 6 * HOURSECS;
    }

    /**
     * Last lines of the most recent helper script log.
     *
     * @param int $lines
     * @return string
     */
    public static function log_tail(int $lines = 40): string {
        $file = self::root() . '/state/last.log';
        if (!@is_readable($file)) {
            return '';
        }
        $content = (string)@file_get_contents($file);
        $content = preg_replace('/\e\[[0-9;]*m/', '', $content); // Strip terminal colours.
        $all = preg_split('/\r?\n/', rtrim($content));
        return implode("\n", array_slice($all, -$lines));
    }

    /**
     * Backup folders the service accepts.
     *
     * @return string[]
     */
    public static function allowed_roots(): array {
        $info = self::info();
        $roots = [];
        foreach ((array)($info['allowed'] ?? []) as $root) {
            if (is_string($root) && plan::valid_abspath($root)) {
                $roots[] = rtrim($root, '/');
            }
        }
        return $roots;
    }

    /**
     * Backup folders used before, most recent first.
     *
     * @return string[]
     */
    public static function backup_history(): array {
        $file = self::root() . (plan::is_windows() ? '/state/backup_locations.txt' : '/state/backup_locations');
        if (!@is_readable($file)) {
            return [];
        }
        $dirs = [];
        foreach (preg_split('/\r?\n/', (string)@file_get_contents($file)) as $line) {
            $line = trim($line);
            if ($line !== '' && plan::valid_localpath($line)) {
                $dirs[] = $line;
            }
        }
        return array_values(array_unique($dirs));
    }

    /**
     * Is this backup folder acceptable to the service?
     *
     * @param string $dir
     * @return bool
     */
    public static function backup_dir_allowed(string $dir): bool {
        $dir = rtrim($dir, '/');
        if (!plan::valid_abspath($dir)) {
            return false;
        }
        foreach (self::allowed_roots() as $root) {
            if ($dir === $root || strpos($dir, $root . '/') === 0) {
                return true;
            }
        }
        return false;
    }

    /**
     * Queue an update request for the service.
     *
     * @param array $request From plan::request().
     * @throws \moodle_exception
     */
    public static function submit(array $request): void {
        if (!self::available()) {
            throw new \moodle_exception('servicenotavailable', 'tool_siteupdater');
        }
        if (self::busy()) {
            throw new \moodle_exception('servicebusy', 'tool_siteupdater');
        }
        if (!self::backup_dir_allowed($request['backupdir'] ?? '')) {
            throw new \moodle_exception('backupdirnotallowed', 'tool_siteupdater');
        }
        $spool = self::root() . '/spool';
        $tmp = $spool . '/.request.' . random_string(8) . '.tmp';
        if (@file_put_contents($tmp, json_encode($request, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES)) === false) {
            throw new \moodle_exception('servicewritefailed', 'tool_siteupdater');
        }
        @chmod($tmp, 0640);
        // The rename is atomic, so the service never sees a half-written file.
        if (!@rename($tmp, $spool . '/request.json')) {
            @unlink($tmp);
            throw new \moodle_exception('servicewritefailed', 'tool_siteupdater');
        }
    }
}
