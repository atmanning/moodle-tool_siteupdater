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

namespace tool_siteupdater\form;

defined('MOODLE_INTERNAL') || die();

require_once($CFG->libdir . '/formslib.php');

use tool_siteupdater\local\plan;
use tool_siteupdater\local\service;

/**
 * Form to start a one-click update.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 */
class run_form extends \moodleform {
    /**
     * Form definition.
     */
    protected function definition() {
        $mform = $this->_form;

        $mform->addElement('hidden', 'action', 'run');
        $mform->setType('action', PARAM_ALPHA);
        $mform->addElement('hidden', 'version', $this->_customdata['version']);
        $mform->setType('version', PARAM_RAW_TRIMMED);

        // Remembered locations first, then the allowed roots not yet used.
        $choices = [];
        $configured = array_filter(plan::destinations('dbbackupdests'), fn($d) => !plan::is_remote($d));
        foreach (array_merge(service::backup_history(), $configured, service::allowed_roots()) as $dir) {
            if (service::backup_dir_allowed($dir)) {
                $choices[$dir] = $dir;
            }
        }
        $choices['other'] = get_string('backupother', 'tool_siteupdater');
        $mform->addElement('select', 'backupchoice', get_string('backupdir', 'tool_siteupdater'), $choices);
        $mform->addHelpButton('backupchoice', 'backupdir', 'tool_siteupdater');

        $mform->addElement('text', 'backupother', get_string('backupotherpath', 'tool_siteupdater'), ['size' => 50]);
        $mform->setType('backupother', PARAM_RAW_TRIMMED);
        $mform->hideIf('backupother', 'backupchoice', 'neq', 'other');

        $copies = [];
        foreach (['dbbackupdests' => 'copiesdb', 'codebackupdests' => 'copiescode'] as $setting => $label) {
            $dests = plan::destinations($setting);
            $copies[] = get_string($label, 'tool_siteupdater', $dests ? s(implode(', ', $dests)) : get_string('none'));
        }
        $mform->addElement(
            'static',
            'copies',
            get_string('extracopies', 'tool_siteupdater'),
            implode('<br>', $copies) . '<br><small>' . get_string('extracopies_note', 'tool_siteupdater') . '</small>'
        );

        $mform->addElement('advcheckbox', 'runupgrade', get_string('runupgrade', 'tool_siteupdater'));
        $mform->setDefault('runupgrade', 1);
        $mform->addHelpButton('runupgrade', 'runupgrade', 'tool_siteupdater');

        $mform->addElement('checkbox', 'confirm', get_string('confirmrun', 'tool_siteupdater'));
        $mform->addRule('confirm', get_string('required'), 'required', null, 'client');

        $this->add_action_buttons(true, get_string('startupdate', 'tool_siteupdater'));
    }

    /**
     * The chosen backup folder.
     *
     * @param \stdClass|array $data
     * @return string
     */
    public static function chosen_dir($data): string {
        $data = (array)$data;
        $dir = ($data['backupchoice'] ?? '') === 'other' ? ($data['backupother'] ?? '') : ($data['backupchoice'] ?? '');
        return rtrim(trim($dir), '/');
    }

    /**
     * Validation.
     *
     * @param array $data
     * @param array $files
     * @return array
     */
    public function validation($data, $files) {
        $errors = parent::validation($data, $files);
        $dir = self::chosen_dir($data);
        if (!service::backup_dir_allowed($dir)) {
            $field = ($data['backupchoice'] ?? '') === 'other' ? 'backupother' : 'backupchoice';
            $errors[$field] = get_string('backupdirnotallowed', 'tool_siteupdater');
        }
        if (empty($data['confirm'])) {
            $errors['confirm'] = get_string('required');
        }
        return $errors;
    }
}
