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
 * Site updater main page.
 *
 * @package    tool_siteupdater
 * @copyright  2026 atmanning
 * @license    https://www.gnu.org/copyleft/gpl.html GNU GPL v3 or later
 */

require_once(__DIR__ . '/../../../config.php');
require_once($CFG->libdir . '/adminlib.php');
require_once($CFG->libdir . '/filelib.php');

use tool_siteupdater\local\plan;
use tool_siteupdater\local\service;
use tool_siteupdater\form\run_form;

admin_externalpage_setup('tool_siteupdater');

$action = optional_param('action', '', PARAM_ALPHA);
$version = optional_param('version', '', PARAM_RAW_TRIMMED);
$pageurl = new moodle_url('/admin/tool/siteupdater/index.php');
$strname = get_string('pluginname', 'tool_siteupdater');

// Check for updates (POST + sesskey, then redirect so a refresh does not re-check).
if ($action === 'check') {
    require_sesskey();
    try {
        plan::core_updates(true);
        redirect($pageurl, get_string('checkdone', 'tool_siteupdater'), null, \core\output\notification::NOTIFY_INFO);
    } catch (\Throwable $e) {
        redirect(
            $pageurl,
            get_string('checkfailed', 'tool_siteupdater', $e->getMessage()),
            null,
            \core\output\notification::NOTIFY_ERROR
        );
    }
}

// Download the helper script, with or without an update plan.
if ($action === 'download' || $action === 'installer') {
    require_sesskey();
    $update = null;
    if ($action === 'download') {
        $update = plan::find_update($version);
        if (!$update) {
            redirect(
                $pageurl,
                get_string('updatenotfound', 'tool_siteupdater'),
                null,
                \core\output\notification::NOTIFY_ERROR
            );
        }
    }
    // The script matches the server Moodle runs on; ?os=linux|windows asks for the other one.
    $os = optional_param('os', '', PARAM_ALPHA);
    $windows = $os === '' ? plan::is_windows() : ($os === 'windows');
    send_file(
        plan::render_script($update, $windows),
        plan::script_filename($update, $windows),
        0,
        0,
        true,
        true,
        $windows ? 'text/plain' : 'application/x-sh'
    );
}

// One-click update form.
if ($action === 'run') {
    $update = plan::find_update($version);
    if (!$update) {
        redirect($pageurl, get_string('updatenotfound', 'tool_siteupdater'), null, \core\output\notification::NOTIFY_ERROR);
    }
    if (!service::available()) {
        redirect(
            $pageurl,
            get_string('servicenotavailable', 'tool_siteupdater'),
            null,
            \core\output\notification::NOTIFY_ERROR
        );
    }
    $form = new run_form($pageurl, ['version' => $version]);
    if ($form->is_cancelled()) {
        redirect($pageurl);
    }
    if ($data = $form->get_data()) {
        try {
            service::submit(plan::request($update, run_form::chosen_dir($data), !empty($data->runupgrade)));
            redirect(
                $pageurl,
                get_string('requestqueued', 'tool_siteupdater'),
                null,
                \core\output\notification::NOTIFY_SUCCESS
            );
        } catch (\moodle_exception $e) {
            redirect($pageurl, $e->getMessage(), null, \core\output\notification::NOTIFY_ERROR);
        }
    }

    $short = plan::short_release($update->release);
    $major = plan::is_major($short);
    echo $OUTPUT->header();
    echo $OUTPUT->heading(get_string('runheading', 'tool_siteupdater', $short));
    $rows = [
        [get_string('fromto', 'tool_siteupdater'), s(plan::short_release($CFG->release)) . ' &rarr; ' . s($short)],
        [get_string('type', 'tool_siteupdater'), $major ? get_string('major', 'tool_siteupdater') :
            get_string('minor', 'tool_siteupdater')],
        [get_string('newfolder', 'tool_siteupdater'), s(dirname($CFG->root ?? $CFG->dirroot) . '/moodle-' . $short)],
        [get_string('symlinkpath', 'tool_siteupdater'), s(plan::symlink_path())],
    ];
    if ($major) {
        $rows[] = [get_string('newdb', 'tool_siteupdater'), s(plan::new_dbname($CFG->dbname, $short))];
    }
    $table = new html_table();
    $table->attributes['class'] = 'generaltable';
    $table->data = $rows;
    echo html_writer::table($table);
    echo $OUTPUT->notification(
        get_string($major ? 'runwarningmajor' : 'runwarning', 'tool_siteupdater'),
        \core\output\notification::NOTIFY_WARNING
    );
    $form->display();
    echo $OUTPUT->footer();
    die();
}

// Main page.
$updates = plan::core_updates();
$lastchecked = plan::last_checked();
$serviceinfo = service::info();
$serviceok = service::available();
$busy = service::busy();
$status = service::status();
$addons = plan::addons();

echo $OUTPUT->header();
echo $OUTPUT->heading($strname);
echo html_writer::tag('p', get_string('intro', 'tool_siteupdater'));

// Status of a running or recent update.
if ($status) {
    $state = $status['state'] ?? '';
    $type = [
        'running' => \core\output\notification::NOTIFY_INFO,
        'success' => \core\output\notification::NOTIFY_SUCCESS,
        'failed' => \core\output\notification::NOTIFY_ERROR,
    ][$state] ?? \core\output\notification::NOTIFY_INFO;
    $msg = get_string('laststatus', 'tool_siteupdater', (object)[
        'state' => s($state),
        'time' => userdate((int)($status['time'] ?? 0)),
        'message' => s($status['message'] ?? ''),
    ]);
    echo $OUTPUT->notification($msg, $type, false);
    if ($state === 'running') {
        // Keep the page fresh while an update is in progress.
        $PAGE->requires->js_amd_inline("setTimeout(function() { window.location.reload(); }, 15000);");
    }
}
if ($busy && (!$status || ($status['state'] ?? '') !== 'running')) {
    echo $OUTPUT->notification(get_string('requestwaiting', 'tool_siteupdater'), \core\output\notification::NOTIFY_INFO);
}

// The web path must be a symlink; a real folder is converted by the downloaded script.
$webpath = plan::symlink_path();
if (@is_dir($webpath) && !@is_link($webpath)) {
    echo $OUTPUT->notification(
        get_string('webpathisfolder', 'tool_siteupdater', s($webpath)),
        \core\output\notification::NOTIFY_WARNING
    );
}

// This site.
echo $OUTPUT->heading(get_string('thissite', 'tool_siteupdater'), 3);
$table = new html_table();
$table->attributes['class'] = 'generaltable';
$platform = plan::platform();
$table->data = [
    [get_string('serverplatform', 'tool_siteupdater'), s($platform['os']) . ' &middot; ' . s($platform['webserver']) .
        ' &middot; PHP ' . s($platform['php']) . ' &middot; ' . s($platform['database']) . '<br><span class="small text-muted">' .
        get_string(plan::is_windows() ? 'scriptforwindows' : 'scriptforlinux', 'tool_siteupdater') . '</span>'],
    [get_string('release', 'tool_siteupdater'), s($CFG->release)],
    [get_string('versionlabel', 'tool_siteupdater'), s($CFG->version) . ' (' . get_string('branch', 'tool_siteupdater') .
        ' ' . s($CFG->branch) . ')'],
    [get_string('codefolder', 'tool_siteupdater'), s($CFG->root ?? $CFG->dirroot)],
    [get_string('webuser', 'tool_siteupdater'), s(plan::web_user())],
    [get_string('symlinkpath', 'tool_siteupdater'), s(plan::symlink_path()) .
        (get_config('tool_siteupdater', 'symlinkpath') ? '' : ' <span class="text-muted small">(' .
            get_string(plan::detected_symlink() ? 'autodetected' : 'defaultvalue', 'tool_siteupdater') . ')</span>') . ' ' .
        html_writer::link(
            new moodle_url('/admin/settings.php', ['section' => 'tool_siteupdater_settings']),
            get_string('settings'),
            ['class' => 'small']
        )],
    [get_string('database', 'tool_siteupdater'), s($CFG->dbtype . ' / ' . $CFG->dbname . ' @ ' . ($CFG->dbhost ?: 'localhost'))],
    [get_string('dataroot', 'tool_siteupdater'), s($CFG->dataroot)],
];
echo html_writer::table($table);

// Available updates.
echo $OUTPUT->heading(get_string('availableupdates', 'tool_siteupdater'), 3);
echo html_writer::tag('p', $lastchecked
    ? get_string('lastchecked', 'tool_siteupdater', userdate($lastchecked))
    : get_string('neverchecked', 'tool_siteupdater'));
echo $OUTPUT->single_button(
    new moodle_url($pageurl, ['action' => 'check']),
    get_string('checkforupdates', 'tool_siteupdater'),
    'post',
    ['type' => single_button::BUTTON_PRIMARY]
);

if ($lastchecked && !$updates) {
    echo $OUTPUT->notification(get_string('uptodate', 'tool_siteupdater'), \core\output\notification::NOTIFY_SUCCESS);
} else if ($updates) {
    $table = new html_table();
    $table->attributes['class'] = 'generaltable mt-3';
    $table->head = [
        get_string('release', 'tool_siteupdater'),
        get_string('type', 'tool_siteupdater'),
        get_string('maturity', 'tool_siteupdater'),
        get_string('actions'),
    ];
    foreach ($updates as $update) {
        $short = plan::short_release($update->release);
        $major = plan::is_major($short);
        $badge = html_writer::span(
            get_string($major ? 'major' : 'minor', 'tool_siteupdater'),
            'badge ' . ($major ? 'bg-warning text-dark' : 'bg-info text-dark')
        );
        $name = s($update->release);
        if (!empty($update->url)) {
            $name = html_writer::link($update->url, $name, ['target' => '_blank']);
        }
        $actions = $OUTPUT->single_button(
            new moodle_url($pageurl, ['action' => 'download', 'version' => (string)$update->version, 'sesskey' => sesskey()]),
            get_string(plan::is_windows() ? 'downloadscriptwin' : 'downloadscriptlinux', 'tool_siteupdater'),
            'get'
        );
        $other = plan::is_windows() ? 'linux' : 'windows';
        $actions .= html_writer::div(html_writer::link(
            new moodle_url($pageurl, ['action' => 'download', 'version' => (string)$update->version, 'os' => $other,
                'sesskey' => sesskey()]),
            get_string('downloadother' . $other, 'tool_siteupdater')
        ), 'small mt-1');
        if ($serviceok && !$busy) {
            $actions .= ' ' . $OUTPUT->single_button(
                new moodle_url($pageurl, ['action' => 'run', 'version' => (string)$update->version]),
                get_string('runnow', 'tool_siteupdater'),
                'get',
                ['type' => single_button::BUTTON_PRIMARY]
            );
        }
        $table->data[] = [$name, $badge, s(get_string('maturity' . $update->maturity, 'admin')), $actions];
    }
    echo html_writer::table($table);
}

// How the update runs.
echo $OUTPUT->heading(get_string('howitruns', 'tool_siteupdater'), 3);
if ($serviceok) {
    echo $OUTPUT->notification(get_string('serviceon', 'tool_siteupdater', (object)[
        'version' => s($serviceinfo['version'] ?? '?'),
        'roots' => s(implode(', ', service::allowed_roots())),
    ]), \core\output\notification::NOTIFY_SUCCESS, false);
    if (($serviceinfo['version'] ?? '') !== plan::script_version()) {
        echo $OUTPUT->notification(
            get_string('serviceoutdated', 'tool_siteupdater', s(plan::script_version())),
            \core\output\notification::NOTIFY_WARNING,
            false
        );
    }
} else if ($serviceinfo) {
    echo $OUTPUT->notification(
        get_string('servicenotwritable', 'tool_siteupdater', s(service::root() . '/spool')),
        \core\output\notification::NOTIFY_WARNING,
        false
    );
}
echo html_writer::div(get_string(
    plan::is_windows() ? 'manualinstructions_win' : 'manualinstructions',
    'tool_siteupdater',
    (object)['symlink' => s(plan::symlink_path())]
), 'mb-3');
if (plan::is_windows()) {
    echo html_writer::div(get_string('oneclicklinuxonly', 'tool_siteupdater'), 'mb-2 small text-muted');
} else if (!$serviceok) {
    echo html_writer::div(get_string('serviceoffhelp', 'tool_siteupdater'), 'mb-2');
}
echo $OUTPUT->single_button(
    new moodle_url($pageurl, ['action' => 'installer', 'sesskey' => sesskey()]),
    get_string('downloadgeneric', 'tool_siteupdater'),
    'get'
);

// Backup destinations.
echo $OUTPUT->heading(get_string('backupheading', 'tool_siteupdater'), 3);
$table = new html_table();
$table->attributes['class'] = 'generaltable';
$table->head = [get_string('backupwhat', 'tool_siteupdater'), get_string('destination', 'tool_siteupdater'),
    get_string('type', 'tool_siteupdater')];
foreach (['dbbackupdests' => 'backupdb', 'codebackupdests' => 'backupcode'] as $setting => $label) {
    $dests = plan::destinations($setting);
    if (!$dests) {
        $table->data[] = [get_string($label, 'tool_siteupdater'),
            get_string($setting === 'dbbackupdests' ? 'dbdestsnone' : 'codedestsnone', 'tool_siteupdater'), ''];
    }
    foreach ($dests as $dest) {
        $note = '';
        if (!plan::is_remote($dest) && $serviceok && !service::backup_dir_allowed($dest)) {
            $note = ' ' . html_writer::span(get_string('notallowedservice', 'tool_siteupdater'), 'badge bg-warning text-dark');
        }
        $table->data[] = [get_string($label, 'tool_siteupdater'), s($dest) . $note,
            get_string(plan::is_remote($dest) ? 'destremote' : 'destlocal', 'tool_siteupdater')];
    }
    foreach (plan::invalid_destinations($setting) as $bad) {
        $table->data[] = [get_string($label, 'tool_siteupdater'), s($bad),
            html_writer::span(get_string('destinvalid', 'tool_siteupdater'), 'badge bg-danger')];
    }
}
echo html_writer::table($table);
echo html_writer::div(get_string('backupdestshelp', 'tool_siteupdater', (new moodle_url(
    '/admin/settings.php',
    ['section' => 'tool_siteupdater_settings']
))->out()), 'small text-muted mb-3');

// Add-ons that will be carried over.
echo $OUTPUT->heading(get_string('addons', 'tool_siteupdater', count($addons)), 3);
if ($addons) {
    $table = new html_table();
    $table->attributes['class'] = 'generaltable';
    $table->head = [get_string('component', 'tool_siteupdater'), get_string('path', 'tool_siteupdater')];
    foreach ($addons as $component => $rel) {
        $table->data[] = [s($component), s($rel)];
    }
    echo html_writer::table($table);
    echo html_writer::tag('p', get_string('addonsnote', 'tool_siteupdater'), ['class' => 'small text-muted']);
} else {
    echo html_writer::tag('p', get_string('noaddons', 'tool_siteupdater'));
}

// Recent log.
$log = service::log_tail();
if ($log !== '') {
    echo $OUTPUT->heading(get_string('lastlog', 'tool_siteupdater'), 3);
    echo html_writer::tag('pre', s($log), ['class' => 'bg-light p-2 small', 'style' => 'max-height:24em;overflow:auto']);
}

echo $OUTPUT->footer();
