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
 * Tests for the update plan helpers.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 * @covers     \tool_siteupdater\local\plan
 */
final class plan_test extends \advanced_testcase {
    /**
     * Release strings and branch numbers.
     */
    public function test_short_release_and_branch(): void {
        $this->assertSame('5.1.3', plan::short_release('5.1.3+ (Build: 20261205)'));
        $this->assertSame('4.5', plan::short_release('4.5 (Build: 20241007)'));
        $this->assertSame('', plan::short_release('nonsense'));
        $this->assertSame(405, plan::branch_of('4.5.3'));
        $this->assertSame(501, plan::branch_of('5.1.3'));
        $this->assertSame(311, plan::branch_of('3.11.18'));
        $this->assertSame(0, plan::branch_of(''));
    }

    /**
     * Major vs minor detection.
     */
    public function test_is_major(): void {
        $this->assertFalse(plan::is_major('4.5.4', 405));
        $this->assertTrue(plan::is_major('5.1.3', 405));
        $this->assertFalse(plan::is_major('junk', 405));
    }

    /**
     * Name of the database copy.
     */
    public function test_new_dbname(): void {
        $this->assertSame('moodle_513', plan::new_dbname('moodle', '5.1.3'));
        $this->assertSame('moodle_520', plan::new_dbname('moodle_513', '5.2.0'));
        $this->assertSame('lms_db_45', plan::new_dbname('lms_db', '4.5'));
    }

    /**
     * Shell quoting of plan values.
     */
    public function test_shell_quote(): void {
        $this->assertSame("'plain'", plan::shell_quote('plain'));
        $this->assertSame("'it'\\''s'", plan::shell_quote("it's"));
        $this->assertSame("'a b'", plan::shell_quote("a\nb"));
        $this->assertSame("'\$(rm -rf /)'", plan::shell_quote('$(rm -rf /)'));
    }

    /**
     * Path validation.
     */
    public function test_paths(): void {
        $this->assertTrue(plan::valid_relpath('local/myplugin'));
        $this->assertTrue(plan::valid_relpath('favicon.ico'));
        $this->assertFalse(plan::valid_relpath('../etc/passwd'));
        $this->assertFalse(plan::valid_relpath('local/../../x'));
        $this->assertFalse(plan::valid_relpath('/abs'));
        $this->assertFalse(plan::valid_relpath('a b'));
        $this->assertTrue(plan::valid_abspath('/var/backups/moodle'));
        $this->assertFalse(plan::valid_abspath('/var/../etc'));
        $this->assertFalse(plan::valid_abspath('relative'));
        $this->assertFalse(plan::valid_abspath('/tmp/$(id)'));
    }

    /**
     * Backup destination parsing and validation.
     */
    public function test_destinations(): void {
        $this->resetAfterTest();
        $this->assertTrue(plan::valid_dest('/mnt/data/backups'));
        $this->assertTrue(plan::valid_dest('gdrive:moodle-backups'));
        $this->assertTrue(plan::valid_dest('glacier:my-bucket/moodle'));
        $this->assertTrue(plan::valid_dest('gdrive:'));
        $this->assertFalse(plan::valid_dest('gdrive:../x'));
        $this->assertFalse(plan::valid_dest('bad remote:x'));
        $this->assertFalse(plan::valid_dest('relative/path'));
        $this->assertFalse(plan::valid_dest('/tmp/;rm -rf /'));
        $this->assertTrue(plan::is_remote('gdrive:x'));
        $this->assertFalse(plan::is_remote('/var/backups'));
        set_config('dbbackupdests', "/var/backups/moodle/\ngdrive:moodle\n\nnot valid\n/var/backups/moodle", 'tool_siteupdater');
        $this->assertSame(['/var/backups/moodle', 'gdrive:moodle'], plan::destinations('dbbackupdests'));
        $this->assertSame(['not valid'], plan::invalid_destinations('dbbackupdests'));
    }

    /**
     * Windows paths and the PowerShell script.
     */
    public function test_windows(): void {
        $this->resetAfterTest();
        $this->assertTrue(plan::valid_winpath('D:\\MoodleBackups'));
        $this->assertTrue(plan::valid_winpath('C:\\Program Files (x86)\\Moodle'));
        $this->assertFalse(plan::valid_winpath('D:\\a\\..\\b'));
        $this->assertFalse(plan::valid_winpath('D:/forward'));
        $this->assertTrue(plan::valid_dest('D:\\MoodleBackups'));
        $this->assertFalse(plan::is_remote('D:\\MoodleBackups'));
        $this->assertSame("'it''s'", plan::ps_quote("it's"));
        set_config('dbbackupdests', "D:\\MoodleBackups\\\ngdrive:moodle", 'tool_siteupdater');
        $this->assertSame(['D:\\MoodleBackups', 'gdrive:moodle'], plan::destinations('dbbackupdests'));

        $update = new \core\update\info('core', ['version' => 2025100603, 'release' => '5.1.3',
            'download' => 'https://download.moodle.org/download.php/direct/stable501/moodle-5.1.3.tgz']);
        $script = plan::render_script($update, true);
        $this->assertStringContainsString("\$PLAN_TARGET_RELEASE = '5.1.3' # @plan", $script);
        $this->assertStringContainsString("\$PLAN_DB_DESTS = 'D:\\MoodleBackups;gdrive:moodle' # @plan", $script);
        $this->assertStringContainsString('#Requires -RunAsAdministrator', $script);
        $this->assertSame('moodle-siteupdater-5.1.3.ps1', plan::script_filename($update, true));
        $this->assertSame('moodle-siteupdater-5.1.3.sh', plan::script_filename($update, false));
    }

    /**
     * Extra paths setting parsing.
     */
    public function test_extra_paths_setting(): void {
        $this->resetAfterTest();
        set_config('extrapaths', "favicon.ico\n../bad\n local/custom/logo.png \n\nfavicon.ico", 'tool_siteupdater');
        $this->assertSame(['favicon.ico', 'local/custom/logo.png'], plan::extra_paths());
    }

    /**
     * The downloaded script carries the plan.
     */
    public function test_render_script_has_plan(): void {
        global $CFG;
        $this->resetAfterTest();
        set_config('symlinkpath', '/var/www/html/moodle', 'tool_siteupdater');
        $update = new \core\update\info('core', [
            'version' => 2025100603,
            'release' => '5.1.3 (Build: 20261201)',
            'maturity' => MATURITY_STABLE,
            'url' => 'https://download.moodle.org/',
            'download' => 'https://download.moodle.org/download.php/direct/stable501/moodle-5.1.3.tgz',
            'downloadmd5' => str_repeat('a', 32),
        ]);
        $script = plan::render_script($update, false);
        $this->assertStringStartsWith('#!/usr/bin/env bash', $script);
        $this->assertStringContainsString("PLAN_TARGET_RELEASE='5.1.3' # @plan", $script);
        $this->assertStringContainsString("PLAN_TARGET_BRANCH='501' # @plan", $script);
        $this->assertStringContainsString("PLAN_SITE='" . $CFG->wwwroot . "' # @plan", $script);
        $this->assertStringContainsString("PLAN_DB_DESTS='/var/backups/moodle' # @plan", $script);
        $this->assertStringNotContainsString('#@@PLAN@@', $script);

        $generic = plan::render_script(null, false);
        $this->assertStringNotContainsString('PLAN_TARGET_RELEASE=\'', $generic);
    }

    /**
     * Untrusted download URLs fall back to download.moodle.org.
     */
    public function test_download_url_fallback(): void {
        $update = new \core\update\info('core', ['version' => 2024100704, 'release' => '4.5.4', 'download' => 'http://evil/x.tgz']);
        $this->assertSame(
            'https://download.moodle.org/download.php/direct/stable405/moodle-4.5.4.tgz',
            plan::download_url($update)
        );
    }
}
