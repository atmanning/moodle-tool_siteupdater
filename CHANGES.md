# Changelog

## 1.0.4 (2026-12-11)

* The plugin page shows the detected server (operating system, web server,
  PHP and database) and which script type it will generate.
* Each update can also be downloaded as the other platform's script
  (.sh or .ps1), e.g. when Moodle runs in a container.

## 1.0.3 (2026-12-11)

* Windows support: a PowerShell helper script (`moodle-siteupdater.ps1`, run as
  administrator) with the same steps as the Linux script, using a junction for
  the web folder and restarting IIS or the Apache service. Not yet tested on a
  Windows machine.
* The plugin offers the right script for the server's platform, accepts
  Windows paths for backup destinations and shows Windows instructions.
* The web folder is detected even when it is not yet a link.
* README: a clear table of tested platforms.

## 1.0.2 (2026-12-11)

* The helper script raises PHP's max_input_vars to 5000 for its own Moodle
  CLI calls. Moodle 5.x requires this, and the command-line php.ini usually
  still has the default of 1000, which made upgrade.php refuse to run.

## 1.0.1 (2026-12-11)

* Support Moodle 5.1+ sites where the web path points at the install folder
  (with `public/` inside) rather than at `public/`; version.php is now found there.
* If the web path is a real folder, the downloaded script offers to convert it
  to a symlink during the update (the folder is moved next to the new version).
* The plugin page warns when the web path is a real folder.

## 1.0.0 (2026-12-11)

First release.

* Check for core updates from the admin page (uses Moodle's own update checker).
* Downloadable update script with the update plan built in.
* Optional one-click mode through a root-owned systemd service.
* Version-stamped code folders, symlink switch, Apache / PHP-FPM restart.
* Database backup with remembered locations; database copy for major upgrades,
  created with the stored Moodle credentials when possible.
* Extra backup copies to local folders and rclone remotes (Google Drive,
  S3 Glacier / Deep Archive and others); optional code-folder archive.
* Automatic detection of the web symlink and web server user.
* Rollback command, with automatic rollback if the CLI upgrade fails.
* Supports the Moodle 5.1+ `public/` directory layout.
