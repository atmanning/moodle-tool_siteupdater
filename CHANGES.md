# Changelog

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
