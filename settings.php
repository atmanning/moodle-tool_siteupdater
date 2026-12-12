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
 * Admin tree entries for tool_siteupdater.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 */

defined('MOODLE_INTERNAL') || die();

if ($hassiteconfig) {
    $ADMIN->add('server', new admin_externalpage(
        'tool_siteupdater',
        get_string('pluginname', 'tool_siteupdater'),
        new moodle_url('/admin/tool/siteupdater/index.php')
    ));

    $settings = new admin_settingpage('tool_siteupdater_settings', get_string('settingspage', 'tool_siteupdater'));
    if ($ADMIN->fulltree) {
        $detected = \tool_siteupdater\local\plan::detected_symlink();
        $settings->add(new admin_setting_heading(
            'tool_siteupdater/siteheading',
            get_string('siteheading', 'tool_siteupdater'),
            get_string('siteheading_desc', 'tool_siteupdater')
        ));
        $settings->add(new admin_setting_configtext(
            'tool_siteupdater/symlinkpath',
            get_string('symlinkpath', 'tool_siteupdater'),
            get_string('symlinkpath_desc', 'tool_siteupdater', $detected !== '' ? $detected :
                get_string('notdetected', 'tool_siteupdater')),
            '',
            PARAM_RAW_TRIMMED
        ));
        $settings->add(new admin_setting_configtext(
            'tool_siteupdater/webuser',
            get_string('webuser', 'tool_siteupdater'),
            get_string('webuser_desc', 'tool_siteupdater', \tool_siteupdater\local\plan::detected_web_user() ?:
                get_string('notdetected', 'tool_siteupdater')),
            '',
            PARAM_ALPHANUMEXT
        ));
        $settings->add(new admin_setting_configtextarea(
            'tool_siteupdater/extrapaths',
            get_string('extrapaths', 'tool_siteupdater'),
            get_string('extrapaths_desc', 'tool_siteupdater'),
            '',
            PARAM_RAW_TRIMMED
        ));

        $settings->add(new admin_setting_heading(
            'tool_siteupdater/backupheading',
            get_string('backupheading', 'tool_siteupdater'),
            get_string('backupheading_desc', 'tool_siteupdater')
        ));
        $settings->add(new admin_setting_configtextarea(
            'tool_siteupdater/dbbackupdests',
            get_string('dbbackupdests', 'tool_siteupdater'),
            get_string('dbbackupdests_desc', 'tool_siteupdater'),
            \tool_siteupdater\local\plan::is_windows() ? 'C:\\MoodleBackups' : '/var/backups/moodle',
            PARAM_RAW_TRIMMED
        ));
        $settings->add(new admin_setting_configtextarea(
            'tool_siteupdater/codebackupdests',
            get_string('codebackupdests', 'tool_siteupdater'),
            get_string('codebackupdests_desc', 'tool_siteupdater'),
            '',
            PARAM_RAW_TRIMMED
        ));
    }
    $ADMIN->add('server', $settings);
}
