#!/usr/bin/env bash
# This file is part of Moodle - https://moodle.org/
#
# Moodle is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Moodle is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Moodle.  If not, see <https://www.gnu.org/licenses/>.
#
# Moodle Site Updater helper script (part of tool_siteupdater).
#
# What it does, in order:
#   1. Works out where Moodle lives by following the web symlink
#      (default /var/www/html/moodle).
#   2. Asks where the database backup should go (remembers past answers).
#   3. Downloads the new release and unpacks it into a new, version-stamped
#      folder next to the current one (e.g. /var/www/moodle-5.1.3).
#   4. Copies config.php, add-on plugins and any extra files you listed.
#   5. Puts the site into maintenance mode and backs up the database.
#   6. For a major version change, copies the database to a new one
#      (e.g. moodle_513) and points the new config.php at it, so the old
#      folder + old database remain a complete, working rollback copy.
#   7. Repoints the symlink, restarts Apache / reloads PHP-FPM, runs the
#      Moodle CLI upgrade, purges caches and leaves maintenance mode.
#   8. Copies the database backup (and an archive of the old code folder, if
#      configured) to extra destinations: local folders or rclone remotes
#      such as Google Drive or Amazon S3 Glacier / Deep Archive.
#
# Usage (as root):
#   sudo bash moodle-siteupdater-X.Y.Z.sh                 # interactive update
#   sudo bash moodle-siteupdater-X.Y.Z.sh --yes --backup-dir /srv/backups
#   sudo bash moodle-siteupdater.sh --rollback            # undo the last update
#   sudo bash moodle-siteupdater.sh --install-service     # enable one-click mode
#   sudo bash moodle-siteupdater.sh --uninstall-service
#   sudo bash moodle-siteupdater.sh --status
#   sudo bash moodle-siteupdater.sh --help

set -Eeuo pipefail
umask 022

SCRIPT_VERSION="1.0.2"
STATE_ROOT="/var/lib/moodle-siteupdater"
STATE_DIR="$STATE_ROOT/state"
SPOOL_DIR="$STATE_ROOT/spool"
CONF_FILE="/etc/moodle-siteupdater.conf"
SBIN_PATH="/usr/local/sbin/moodle-siteupdater"
UNIT_NAME="moodle-siteupdater"

# ---------------------------------------------------------------------------
# Update plan. The Moodle plugin fills these in when you download the script
# from Site administration > Server > Site updater. Leave them alone.
# ---------------------------------------------------------------------------
PLAN_TARGET_RELEASE=""
PLAN_TARGET_VERSION=""
PLAN_TARGET_BRANCH=""
PLAN_DOWNLOAD_URL=""
PLAN_DOWNLOAD_MD5=""
PLAN_SYMLINK="/var/www/html/moodle"
PLAN_WEBUSER="www-data"
PLAN_ADDONS=""        # "component relpath;component relpath;..."
PLAN_EXTRAS=""        # "relpath;relpath;..."
PLAN_DB_DESTS=""      # Extra copies of the DB backup: "/local/path;rcloneremote:path;..."
PLAN_CODE_DESTS=""    # Where to archive the old code folder (empty = don't archive)
PLAN_SITE=""
PLAN_GENERATED=""
#@@PLAN@@

# ---------------------------------------------------------------------------
# Runtime settings.
# ---------------------------------------------------------------------------
MODE="update"
ASSUME_YES=0
SERVICE_MODE=0
RUN_UPGRADE=1
BACKUP_DIR=""
REQUEST_FILE=""
SYMLINK="$PLAN_SYMLINK"
WEBUSER="$PLAN_WEBUSER"
ALLOWED_BACKUP_ROOTS=""
ADMIN_DEFAULTS_FILE=""
LOGFILE=""
STAGE="init"
TMPFILES=()

# Values discovered at runtime.
OLD_ROOT=""; OLD_CODE=""; OLD_LINK_RAW=""; PARENT_DIR=""
LINK_STYLE="code"   # "code": link points at the web folder; "root": at the install root (5.1+ with public/ inside)
CONVERT=0           # 1 when the web path is a real folder that will be turned into a symlink
NEW_ROOT=""; NEW_CODE=""
CUR_VERSION=""; CUR_RELEASE=""; CUR_BRANCH=""
TARGET_RELEASE=""; TARGET_VERSION=""; TARGET_BRANCH=""
DOWNLOAD_URL=""; DOWNLOAD_MD5=""
IS_MAJOR=0
NEW_DBNAME=""
BACKUP_FILE=""
declare -A CFGV=()
ADDON_LINES=()
EXTRA_LINES=()
DB_DESTS=()
CODE_DESTS=()
CODE_ARCHIVE=""
COPY_REPORT=()

# ---------------------------------------------------------------------------
# Helpers.
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RED=$'\e[31m'; C_YEL=$'\e[33m'; C_GRN=$'\e[32m'; C_BLD=$'\e[1m'; C_OFF=$'\e[0m'
else
    C_RED=""; C_YEL=""; C_GRN=""; C_BLD=""; C_OFF=""
fi

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
step() { printf '\n%s==> %s%s\n' "$C_BLD" "$*" "$C_OFF"; }
warn() { printf '%sWARNING:%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }
ok()   { printf '%s%s%s\n' "$C_GRN" "$*" "$C_OFF"; }

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"; s="${s//$'\r'/}"; s="${s//$'\t'/ }"
    printf '%s' "$s"
}

write_status() {
    # write_status <state> <message>
    [[ -d "$STATE_DIR" ]] || return 0
    local tmp="$STATE_DIR/.status.json.$$"
    {
        printf '{"state":"%s","message":"%s","time":%s,' "$(json_escape "$1")" "$(json_escape "$2")" "$(date +%s)"
        printf '"stage":"%s","target":"%s","current":"%s",' "$(json_escape "$STAGE")" \
            "$(json_escape "$TARGET_RELEASE")" "$(json_escape "$CUR_RELEASE")"
        printf '"backup":"%s","newroot":"%s","newdb":"%s","service":%s,"log":"%s"}\n' \
            "$(json_escape "$BACKUP_FILE")" "$(json_escape "$NEW_ROOT")" "$(json_escape "$NEW_DBNAME")" \
            "$SERVICE_MODE" "$(json_escape "$LOGFILE")"
    } > "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$STATE_DIR/status.json"
}

die() {
    printf '\n%sERROR:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2
    write_status "failed" "$*" || true
    exit 1
}

cleanup() {
    local f
    for f in "${TMPFILES[@]}"; do
        if [[ -n "$f" && -e "$f" ]]; then rm -rf -- "$f"; fi
    done
}
trap cleanup EXIT

newtmp() {
    # newtmp VARNAME [suffix] - creates a private temp file, cleaned up on exit.
    # (Sets a variable instead of printing, so it never runs in a subshell.)
    local f
    f="$(mktemp --suffix="${2:-}")"
    chmod 600 "$f"
    TMPFILES+=("$f")
    printf -v "$1" '%s' "$f"
}

confirm() {
    # confirm "Question" [Y|N]  -> returns 0 for yes.
    local q="$1" def="${2:-Y}" ans
    if (( ASSUME_YES )); then
        [[ "$def" == "Y" ]]
        return
    fi
    local hint="[Y/n]"; [[ "$def" == "N" ]] && hint="[y/N]"
    while true; do
        read -r -p "$q $hint " ans </dev/tty || ans=""
        ans="${ans:-$def}"
        case "$ans" in
            [Yy]*) return 0 ;;
            [Nn]*) return 1 ;;
        esac
    done
}

ask() {
    # ask "Prompt" "default" -> echoes answer.
    local q="$1" def="${2:-}" ans
    if (( ASSUME_YES )); then printf '%s' "$def"; return; fi
    read -r -p "$q${def:+ [$def]}: " ans </dev/tty || ans=""
    printf '%s' "${ans:-$def}"
}

as_web() {
    runuser -u "$WEBUSER" -- "$@"
}

# Moodle 5.x refuses to run CLI scripts when max_input_vars < 5000, and the
# command-line php.ini usually still has the default of 1000. Raise it for our
# PHP calls only (never lower a higher value).
PHP_OPTS=()
init_php_opts() {
    local cur
    cur="$(php -r 'echo (int) ini_get("max_input_vars");' 2>/dev/null || echo 0)"
    if (( cur < 5000 )); then PHP_OPTS=(-d max_input_vars=5000); fi
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Required command '$1' is not installed."
}

valid_relpath() {
    # Relative path inside the Moodle tree: no leading slash, no '..', safe characters.
    [[ "$1" =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]] || return 1
    [[ "/$1/" != *"/../"* && "/$1/" != *"/./"* ]]
}

valid_abspath() {
    [[ "$1" =~ ^/[A-Za-z0-9_./-]*$ ]] || return 1
    [[ "$1/" != *"/../"* && "$1/" != *"/./"* ]]
}

usage() {
    sed -n '/^# Usage/,/^$/p' "$0" | sed 's/^# \{0,1\}//'
    cat <<EOF
Options:
  --yes, -y            Accept defaults, no questions (needs --backup-dir or a remembered location)
  --backup-dir DIR     Where to write the database backup
  --symlink PATH       Web symlink to update (default: $PLAN_SYMLINK)
  --webuser USER       Web server user (default: $PLAN_WEBUSER)
  --no-upgrade         Swap the code but do not run admin/cli/upgrade.php
                       (finish the upgrade in the browser instead)
  --rollback           Point the symlink back to the previous version
  --status             Show the last update and one-click service state
  --install-service    Install the one-click service (systemd)
  --uninstall-service  Remove the one-click service
EOF
}

# ---------------------------------------------------------------------------
# Config file for one-click mode (root-owned; parsed, never sourced).
# ---------------------------------------------------------------------------
load_conf() {
    [[ -f "$CONF_FILE" ]] || return 1
    [[ "$(stat -c %u "$CONF_FILE")" == 0 ]] || die "$CONF_FILE must be owned by root."
    local line key val
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "$line" =~ ^([A-Z_]+)=\"?([^\"]*)\"?$ ]] || continue
        key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
        case "$key" in
            SYMLINK) SYMLINK="$val" ;;
            WEBUSER) WEBUSER="$val" ;;
            ALLOWED_BACKUP_ROOTS) ALLOWED_BACKUP_ROOTS="$val" ;;
            ADMIN_DEFAULTS_FILE) ADMIN_DEFAULTS_FILE="$val" ;;
        esac
    done < "$CONF_FILE"
    return 0
}

# ---------------------------------------------------------------------------
# State: remembered backup locations and the last update record.
# ---------------------------------------------------------------------------
ensure_state_dirs() {
    install -d -m 0755 -o root -g root "$STATE_ROOT" "$STATE_DIR" "$STATE_DIR/logs"
    install -d -m 0700 -o root -g root "$STATE_ROOT/processing"
}

history_list() {
    [[ -f "$STATE_DIR/backup_locations" ]] || return 0
    grep -v '^[[:space:]]*$' "$STATE_DIR/backup_locations" || true
}

history_add() {
    local dir="$1" f="$STATE_DIR/backup_locations" tmp
    newtmp tmp
    { printf '%s\n' "$dir"; history_list | grep -vxF -- "$dir" || true; } | head -n 10 > "$tmp"
    install -m 0644 "$tmp" "$f"
}

record_put() {
    # Key/value file with base64 values so nothing in it is ever executed.
    printf '%s %s\n' "$1" "$(printf '%s' "$2" | base64 -w0)"
}

record_get() {
    # record_get <file> <key>
    local v
    v="$(awk -v k="$2" '$1==k {print $2; exit}' "$1")"
    if [[ -n "$v" ]]; then printf '%s' "$v" | base64 -d; fi
}

# ---------------------------------------------------------------------------
# Discovering the current installation.
# ---------------------------------------------------------------------------
resolve_install() {
    valid_abspath "$SYMLINK" || die "Web path '$SYMLINK' is not a valid absolute path."
    local target
    if [[ -L "$SYMLINK" ]]; then
        OLD_LINK_RAW="$(readlink "$SYMLINK")"
        target="$(readlink -f "$SYMLINK")"
        [[ -d "$target" ]] || die "Symlink $SYMLINK points to $target, which does not exist."
    elif [[ -d "$SYMLINK" ]]; then
        # A real folder. It can be converted once: moved next to the new version
        # and replaced by a symlink, so the web server configuration keeps working.
        (( SERVICE_MODE )) && die "$SYMLINK is a real folder, not a symlink. Run the downloaded update script
       once by hand (sudo bash moodle-siteupdater-X.Y.Z.sh); it offers to convert it."
        CONVERT=1
        OLD_LINK_RAW=""
        target="$SYMLINK"
    else
        die "$SYMLINK does not exist. Set the web symlink path in the plugin settings (or use --symlink)."
    fi

    if [[ "$(basename "$target")" == "public" && -f "$(dirname "$target")/config.php" ]]; then
        OLD_ROOT="$(dirname "$target")"; OLD_CODE="$target"; LINK_STYLE="code"     # link -> .../public
    elif [[ -f "$target/public/version.php" && -f "$target/config.php" ]]; then
        OLD_ROOT="$target"; OLD_CODE="$target/public"; LINK_STYLE="root"           # link -> root, public/ inside
    else
        OLD_ROOT="$target"; OLD_CODE="$target"; LINK_STYLE="code"                  # classic flat layout
    fi
    [[ -f "$OLD_ROOT/config.php" ]] || die "No config.php found in $OLD_ROOT."
    PARENT_DIR="$(dirname "$OLD_ROOT")"
}

plan_conversion() {
    # Called after the summary when the web path is a real folder.
    (( CONVERT )) || return 0
    local def="$PARENT_DIR"
    # Keep version folders out of the web root when we can (with 5.1+ the
    # install root, including config.php, must not be web-accessible).
    if [[ "$PARENT_DIR" == /var/www/html || "$PARENT_DIR" == /var/www/html/* ]]; then def="/var/www"; fi
    cat <<EOF

${C_BLD}$SYMLINK is a real folder, not a symlink.${C_OFF}
This tool keeps each Moodle version in its own folder and points $SYMLINK at
the one in use. It can convert your site now, as part of this update:
  1. the new version goes into  <folder>/moodle-$TARGET_RELEASE
  2. at the switch-over, $SYMLINK is moved to  <folder>/moodle-$CUR_RELEASE
  3. $SYMLINK becomes a symlink to the new version
Your web server configuration does not need to change.

EOF
    confirm "Convert $SYMLINK to a symlink during this update?" Y || die "Cancelled. Nothing was changed."
    PARENT_DIR="$(ask "Folder to keep version folders in" "$def")"
    PARENT_DIR="${PARENT_DIR%/}"
    valid_abspath "$PARENT_DIR" || die "Not a valid folder: $PARENT_DIR"
    case "$PARENT_DIR/" in "$SYMLINK/"*) die "The version folder must not be inside $SYMLINK." ;; esac
    install -d -m 0755 "$PARENT_DIR"
    if [[ "$(stat -c %d "$PARENT_DIR")" != "$(stat -c %d "$OLD_ROOT")" ]]; then
        warn "$PARENT_DIR is on a different disk from $OLD_ROOT; moving the old folder there will copy it (slower switch-over)."
    fi
}

convert_old_folder() {
    # Move the real folder out of the way so the symlink can take its place.
    local dest="$PARENT_DIR/moodle-$CUR_RELEASE"
    if [[ -e "$dest" ]]; then dest="$dest-$(date +%Y%m%d-%H%M)"; fi
    log "Moving $SYMLINK to $dest"
    mv -T "$SYMLINK" "$dest"
    if [[ "$LINK_STYLE" == "root" ]]; then
        OLD_ROOT="$dest"; OLD_CODE="$dest/public"
    else
        OLD_ROOT="$dest"; OLD_CODE="$dest"
    fi
    OLD_LINK_RAW="$dest"
    CONVERT=0
}

link_target() {
    # Point the new link the same way the old one pointed.
    if [[ "$LINK_STYLE" == "root" ]]; then printf '%s' "$NEW_ROOT"; else printf '%s' "$NEW_CODE"; fi
}

version_file() {
    # version_file <root> <code>  -> path to Moodle's main version.php
    if [[ -f "$2/version.php" ]] && grep -q '^\$release' "$2/version.php"; then
        printf '%s' "$2/version.php"
    elif [[ -f "$1/version.php" ]] && grep -q '^\$release' "$1/version.php"; then
        printf '%s' "$1/version.php"
    else
        return 1
    fi
}

read_version_php() {
    # Prints: version<TAB>release<TAB>branch
    as_web php "${PHP_OPTS[@]}" -r '
        define("MOODLE_INTERNAL", true);
        foreach (["MATURITY_ALPHA" => 50, "MATURITY_BETA" => 100, "MATURITY_RC" => 150, "MATURITY_STABLE" => 200] as $k => $v) {
            if (!defined($k)) { define($k, $v); }
        }
        include($argv[1]);
        echo $version, "\t", $release, "\t", $branch, "\n";
    ' "$1"
}

short_release() {
    # "5.1.3+ (Build: 20261205)" -> 5.1.3
    if [[ "$1" =~ ^([0-9]+\.[0-9]+(\.[0-9]+)?) ]]; then printf '%s' "${BASH_REMATCH[1]}"; fi
}

read_config() {
    # Loads DB settings etc. from config.php without connecting to the database.
    local cfgfile="$1" out key val
    CFGV=()
    out="$(as_web php "${PHP_OPTS[@]}" -r '
        define("CLI_SCRIPT", true);
        define("ABORT_AFTER_CONFIG", true);
        require($argv[1]);
        $o = (isset($CFG->dboptions) && is_array($CFG->dboptions)) ? $CFG->dboptions : [];
        $sock = $o["dbsocket"] ?? "";
        $v = [
            "DBTYPE" => $CFG->dbtype ?? "", "DBHOST" => $CFG->dbhost ?? "",
            "DBNAME" => $CFG->dbname ?? "", "DBUSER" => $CFG->dbuser ?? "",
            "DBPASS" => $CFG->dbpass ?? "", "PREFIX" => $CFG->prefix ?? "",
            "DATAROOT" => $CFG->dataroot ?? "", "WWWROOT" => $CFG->wwwroot ?? "",
            "DBPORT" => (string)($o["dbport"] ?? ""),
            "DBSOCKET" => is_string($sock) ? $sock : "",
        ];
        foreach ($v as $k => $x) { echo $k, " ", base64_encode((string)$x), "\n"; }
    ' "$cfgfile")" || die "Could not read $cfgfile with PHP (as $WEBUSER)."
    while read -r key val; do
        [[ -n "$key" ]] && CFGV[$key]="$(printf '%s' "$val" | base64 -d)"
    done <<< "$out"
    [[ -n "${CFGV[DBNAME]:-}" ]] || die "Could not find \$CFG->dbname in $cfgfile."
}

discover_addons() {
    # Ask Moodle itself which plugins are not part of the standard package.
    local out comp rel kept=() k skip sorted
    ADDON_LINES=()
    if out="$(as_web php "${PHP_OPTS[@]}" -r '
            define("CLI_SCRIPT", true);
            require($argv[1]);
            $root = realpath($CFG->dirroot);
            foreach (core_plugin_manager::instance()->get_plugins() as $type => $list) {
                foreach ($list as $p) {
                    if ($p->is_standard() || empty($p->rootdir)) { continue; }
                    $d = realpath($p->rootdir);
                    if ($d === false || strpos($d, $root . "/") !== 0) { continue; }
                    echo $p->component, " ", substr($d, strlen($root) + 1), "\n";
                }
            }
        ' "$OLD_ROOT/config.php" 2>/dev/null)"; then
        :
    else
        warn "Could not ask Moodle for its add-on list; using the list from the plugin page instead."
        out="${PLAN_ADDONS//;/$'\n'}"
    fi
    # Validate, sort by path, and drop anything nested inside another add-on
    # (sub-plugins shipped inside an add-on get copied with their parent).
    sorted="$(while read -r comp rel; do
                  if [[ -z "${rel:-}" ]]; then continue; fi
                  if valid_relpath "$rel" && [[ "$comp" =~ ^[a-z0-9_]+$ ]]; then
                      printf '%s %s\n' "$rel" "$comp"
                  else
                      printf 'Ignoring odd add-on entry: %s %s\n' "$comp" "$rel" >&2
                  fi
              done <<< "$out" | sort -u)"
    while read -r rel comp; do
        if [[ -z "${comp:-}" ]]; then continue; fi
        skip=0
        for k in "${kept[@]}"; do
            if [[ "$rel" == "$k/"* ]]; then skip=1; break; fi
        done
        if (( skip )); then continue; fi
        kept+=("$rel")
        ADDON_LINES+=("$comp $rel")
    done <<< "$sorted"
}

# ---------------------------------------------------------------------------
# Database helpers.
# ---------------------------------------------------------------------------
MYSQL_BIN=""; MYSQLDUMP_BIN=""

mysql_bins() {
    MYSQL_BIN="$(command -v mariadb || command -v mysql || true)"
    MYSQLDUMP_BIN="$(command -v mariadb-dump || command -v mysqldump || true)"
    [[ -n "$MYSQL_BIN" && -n "$MYSQLDUMP_BIN" ]] || die "mysql / mysqldump client tools are not installed."
}

is_local_host() {
    case "$1" in ""|localhost|127.0.0.1|::1) return 0 ;; *) return 1 ;; esac
}

MYSQL_USER_CNF=""; PG_PASSFILE=""
cnf_escape() { local s="${1//\\/\\\\}"; printf '%s' "${s//\"/\\\"}"; }

prepare_db_creds() {
    # Write the Moodle DB credentials to private temp files (never on a command line).
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql)
            newtmp MYSQL_USER_CNF .cnf
            {
                echo "[client]"
                echo "user=\"$(cnf_escape "${CFGV[DBUSER]}")\""
                echo "password=\"$(cnf_escape "${CFGV[DBPASS]}")\""
                if [[ -n "${CFGV[DBHOST]}" ]]; then echo "host=${CFGV[DBHOST]}"; fi
                if [[ -n "${CFGV[DBPORT]}" ]]; then echo "port=${CFGV[DBPORT]}"; fi
                if [[ "${CFGV[DBSOCKET]}" == /* ]]; then echo "socket=${CFGV[DBSOCKET]}"; fi
            } > "$MYSQL_USER_CNF"
            ;;
        pgsql)
            local u p
            u="${CFGV[DBUSER]//\\/\\\\}"; u="${u//:/\\:}"
            p="${CFGV[DBPASS]//\\/\\\\}"; p="${p//:/\\:}"
            newtmp PG_PASSFILE
            printf '*:*:*:%s:%s\n' "$u" "$p" > "$PG_PASSFILE"
            ;;
    esac
}

MYSQL_ADMIN=()
mysql_admin_connect() {
    # Needed to create databases and grant access. Tries, in order:
    # ADMIN_DEFAULTS_FILE from the config, root over the local socket, then asks.
    if [[ -n "$ADMIN_DEFAULTS_FILE" && -f "$ADMIN_DEFAULTS_FILE" ]]; then
        MYSQL_ADMIN=("$MYSQL_BIN" "--defaults-extra-file=$ADMIN_DEFAULTS_FILE")
        "${MYSQL_ADMIN[@]}" -N -e 'SELECT 1' >/dev/null 2>&1 && return 0
        warn "Admin credentials in $ADMIN_DEFAULTS_FILE did not work."
    fi
    if is_local_host "${CFGV[DBHOST]}"; then
        MYSQL_ADMIN=("$MYSQL_BIN" --protocol=socket -uroot)
        "${MYSQL_ADMIN[@]}" -N -e 'SELECT 1' >/dev/null 2>&1 && return 0
    fi
    (( SERVICE_MODE || ASSUME_YES )) && die "Cannot get a MySQL/MariaDB admin connection to create the new database.
       Put admin credentials in a root-only file and set ADMIN_DEFAULTS_FILE in $CONF_FILE."
    echo "A database admin account is needed to create the new database."
    local u p f
    u="$(ask "MySQL/MariaDB admin user" "root")"
    read -r -s -p "Password for $u: " p </dev/tty; echo
    newtmp f .cnf
    {
        echo "[client]"; echo "user=\"$(cnf_escape "$u")\""; echo "password=\"$(cnf_escape "$p")\""
        if [[ -n "${CFGV[DBHOST]}" ]]; then echo "host=${CFGV[DBHOST]}"; fi
        if [[ -n "${CFGV[DBPORT]}" ]]; then echo "port=${CFGV[DBPORT]}"; fi
    } > "$f"
    MYSQL_ADMIN=("$MYSQL_BIN" "--defaults-extra-file=$f")
    "${MYSQL_ADMIN[@]}" -N -e 'SELECT 1' >/dev/null 2>&1 || die "Could not log in as $u."
}

sql_str() {
    local s="${1//\\/\\\\}"
    printf "'%s'" "${s//\'/\'\'}"
}

db_size_bytes() {
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql)
            "$MYSQL_BIN" --defaults-extra-file="$MYSQL_USER_CNF" -N -e \
                "SELECT COALESCE(SUM(data_length+index_length),0) FROM information_schema.tables WHERE table_schema=$(sql_str "${CFGV[DBNAME]}")" 2>/dev/null || echo 0 ;;
        pgsql)
            pg_env psql -tAc "SELECT pg_database_size(current_database())" "${CFGV[DBNAME]}" 2>/dev/null || echo 0 ;;
        *) echo 0 ;;
    esac
}

pg_env() {
    # Run a PostgreSQL client tool as the Moodle DB user.
    local args=()
    if [[ -n "${CFGV[DBHOST]}" ]]; then args+=(-h "${CFGV[DBHOST]}"); fi
    if [[ -n "${CFGV[DBPORT]}" ]]; then args+=(-p "${CFGV[DBPORT]}"); fi
    local tool="$1"; shift
    PGPASSFILE="$PG_PASSFILE" "$tool" "${args[@]}" -U "${CFGV[DBUSER]}" "$@"
}

backup_database() {
    local ts base
    ts="$(date +%Y%m%d-%H%M%S)"
    base="$BACKUP_DIR/moodle-${CFGV[DBNAME]}-$CUR_RELEASE-$ts"
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql)
            BACKUP_FILE="$base.sql.gz"
            log "Dumping ${CFGV[DBNAME]} to $BACKUP_FILE"
            "$MYSQLDUMP_BIN" --defaults-extra-file="$MYSQL_USER_CNF" \
                --single-transaction --quick --routines --triggers --hex-blob \
                --no-tablespaces --default-character-set=utf8mb4 "${CFGV[DBNAME]}" \
                | gzip -6 > "$BACKUP_FILE" || die "Database dump failed."
            gzip -t "$BACKUP_FILE" || die "Backup file is corrupt."
            zcat "$BACKUP_FILE" | tail -n 1 | grep -q 'Dump completed' \
                || die "Backup looks incomplete (no 'Dump completed' line)."
            ;;
        pgsql)
            need_cmd pg_dump
            BACKUP_FILE="$base.pgdump"
            log "Dumping ${CFGV[DBNAME]} to $BACKUP_FILE"
            pg_env pg_dump -Fc -f "$BACKUP_FILE" "${CFGV[DBNAME]}" || die "Database dump failed."
            ;;
        *) die "Database type '${CFGV[DBTYPE]}' is not supported (MySQL/MariaDB and PostgreSQL are)." ;;
    esac
    chmod 0600 "$BACKUP_FILE"
    ok "Backup written: $BACKUP_FILE ($(du -h "$BACKUP_FILE" | cut -f1))"
}

make_new_dbname() {
    local base digits
    base="${CFGV[DBNAME]}"
    if [[ "$base" =~ ^(.*)_[0-9]+$ ]]; then base="${BASH_REMATCH[1]}"; fi
    digits="${TARGET_RELEASE//./}"
    NEW_DBNAME="${base}_${digits}"
    if [[ "$NEW_DBNAME" == "${CFGV[DBNAME]}" ]]; then NEW_DBNAME="${NEW_DBNAME}_$(date +%Y%m%d)"; fi
}

db_exists() {
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql)
            [[ "$("${MYSQL_ADMIN[@]}" -N -e "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME=$(sql_str "$1")")" != "0" ]] ;;
        pgsql)
            [[ "$(runuser -u postgres -- psql -tAc "SELECT 1 FROM pg_database WHERE datname=$(sql_str "$1")")" == "1" ]] ;;
    esac
}

copy_database() {
    # Duplicate the database (from the backup just taken) into NEW_DBNAME.
    # First choice: the Moodle database user from config.php, so the new database
    # is created and owned with the same stored credentials. Only if that user
    # may not create databases do we fall back to an admin connection.
    local alt
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql)
            local cs coll host mine=("$MYSQL_BIN" "--defaults-extra-file=$MYSQL_USER_CNF")
            read -r cs coll < <("${mine[@]}" -N -e \
                "SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME=$(sql_str "${CFGV[DBNAME]}")") || true
            if [[ ! "$cs" =~ ^[a-z0-9_]+$ || ! "$coll" =~ ^[a-z0-9_]+$ ]]; then cs=utf8mb4; coll=utf8mb4_unicode_ci; fi
            [[ "$NEW_DBNAME" =~ ^[A-Za-z0-9_]{1,63}$ ]] || die "Database name '$NEW_DBNAME' is not allowed."

            if "${mine[@]}" -e "CREATE DATABASE \`$NEW_DBNAME\` DEFAULT CHARACTER SET $cs COLLATE $coll" 2>/dev/null; then
                log "Created $NEW_DBNAME as Moodle database user '${CFGV[DBUSER]}' (same credentials as config.php)"
                log "Restoring backup into $NEW_DBNAME (this can take a while)"
                gunzip -c "$BACKUP_FILE" | "${mine[@]}" "$NEW_DBNAME" || die "Restoring into $NEW_DBNAME failed."
            else
                log "Moodle user '${CFGV[DBUSER]}' cannot create databases; using an admin connection"
                mysql_admin_connect
                while db_exists "$NEW_DBNAME"; do
                    if (( SERVICE_MODE || ASSUME_YES )); then die "Database $NEW_DBNAME already exists. Remove or rename it, then retry."; fi
                    alt="$(ask "Database $NEW_DBNAME already exists. Enter another name" "${NEW_DBNAME}_$(date +%H%M)")"
                    NEW_DBNAME="$alt"
                    [[ "$NEW_DBNAME" =~ ^[A-Za-z0-9_]{1,63}$ ]] || die "Database name '$NEW_DBNAME' is not allowed."
                done
                "${MYSQL_ADMIN[@]}" -e "CREATE DATABASE \`$NEW_DBNAME\` DEFAULT CHARACTER SET $cs COLLATE $coll"
                # Give the Moodle user (every host it is defined for) the same rights on the copy.
                while read -r host; do
                    if [[ -z "$host" ]]; then continue; fi
                    "${MYSQL_ADMIN[@]}" -e "GRANT ALL PRIVILEGES ON \`$NEW_DBNAME\`.* TO $(sql_str "${CFGV[DBUSER]}")@$(sql_str "$host")"
                done < <("${MYSQL_ADMIN[@]}" -N -e "SELECT Host FROM mysql.user WHERE User=$(sql_str "${CFGV[DBUSER]}")")
                log "Restoring backup into $NEW_DBNAME (this can take a while)"
                gunzip -c "$BACKUP_FILE" | "${MYSQL_ADMIN[@]}" "$NEW_DBNAME" || die "Restoring into $NEW_DBNAME failed."
            fi
            # Prove the stored credentials work against the copy before switching over.
            "${mine[@]}" -N -e "SELECT COUNT(*) FROM \`$NEW_DBNAME\`.\`${CFGV[PREFIX]}config\`" >/dev/null \
                || die "The Moodle database user cannot read $NEW_DBNAME."
            ;;
        pgsql)
            [[ "$NEW_DBNAME" =~ ^[A-Za-z0-9_]{1,63}$ ]] || die "Database name '$NEW_DBNAME' is not allowed."
            if pg_env createdb -E UTF8 -T template0 "$NEW_DBNAME" 2>/dev/null; then
                log "Created $NEW_DBNAME as Moodle database user '${CFGV[DBUSER]}'"
                pg_env pg_restore --no-owner -Fc -d "$NEW_DBNAME" < "$BACKUP_FILE" || die "Restoring into $NEW_DBNAME failed."
            else
                is_local_host "${CFGV[DBHOST]}" || die "The Moodle user cannot create databases on the remote PostgreSQL server; create $NEW_DBNAME by hand."
                id postgres >/dev/null 2>&1 || die "No local 'postgres' system user found."
                if db_exists "$NEW_DBNAME"; then die "Database $NEW_DBNAME already exists. Remove or rename it, then retry."; fi
                runuser -u postgres -- createdb -O "${CFGV[DBUSER]}" -E UTF8 -T template0 "$NEW_DBNAME"
                runuser -u postgres -- pg_restore --no-owner --role="${CFGV[DBUSER]}" -Fc -d "$NEW_DBNAME" < "$BACKUP_FILE" \
                    || die "Restoring into $NEW_DBNAME failed."
            fi
            ;;
    esac
    ok "Database copied to $NEW_DBNAME"
}

restore_database_inplace() {
    # Used by rollback after a minor update: replace DB contents with the backup.
    local file="$1" db="$2"
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql)
            mysql_bins
            local cs coll mine=("$MYSQL_BIN" "--defaults-extra-file=$MYSQL_USER_CNF") use=()
            read -r cs coll < <("${mine[@]}" -N -e \
                "SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME=$(sql_str "$db")") || true
            if [[ ! "$cs" =~ ^[a-z0-9_]+$ || ! "$coll" =~ ^[a-z0-9_]+$ ]]; then cs=utf8mb4; coll=utf8mb4_unicode_ci; fi
            # Prefer the stored Moodle credentials; DROP DATABASE keeps grants, so recreating is safe.
            if "${mine[@]}" -e "DROP DATABASE \`$db\`; CREATE DATABASE \`$db\` DEFAULT CHARACTER SET $cs COLLATE $coll" 2>/dev/null; then
                use=("${mine[@]}")
            else
                mysql_admin_connect
                "${MYSQL_ADMIN[@]}" -e "DROP DATABASE IF EXISTS \`$db\`; CREATE DATABASE \`$db\` DEFAULT CHARACTER SET $cs COLLATE $coll"
                use=("${MYSQL_ADMIN[@]}")
            fi
            gunzip -c "$file" | "${use[@]}" "$db"
            ;;
        pgsql)
            runuser -u postgres -- dropdb "$db"
            runuser -u postgres -- createdb -O "${CFGV[DBUSER]}" -E UTF8 -T template0 "$db"
            runuser -u postgres -- pg_restore --no-owner --role="${CFGV[DBUSER]}" -Fc -d "$db" < "$file"
            ;;
    esac
}

# ---------------------------------------------------------------------------
# Web server, maintenance, CLI.
# ---------------------------------------------------------------------------
cli_script() {
    # cli_script <root> <code> <name>
    local d
    for d in "$2/admin/cli" "$1/admin/cli"; do
        [[ -f "$d/$3" ]] && { printf '%s' "$d/$3"; return 0; }
    done
    return 1
}

maintenance() {
    # maintenance <root> <code> enable|disable
    local s
    s="$(cli_script "$1" "$2" maintenance.php)" || { warn "maintenance.php not found in $2"; return 1; }
    as_web php "${PHP_OPTS[@]}" "$s" "--$3" >/dev/null && log "Maintenance mode: $3d"
}

purge_caches() {
    local s
    s="$(cli_script "$1" "$2" purge_caches.php)" && as_web php "${PHP_OPTS[@]}" "$s" >/dev/null && log "Caches purged"
}

restart_web() {
    if ! command -v systemctl >/dev/null 2>&1 || [[ ! -d /run/systemd/system ]]; then
        warn "systemd is not running here; restart Apache / PHP-FPM by hand so PHP's opcache sees the new code."
        return 0
    fi
    local u
    for u in apache2 httpd; do
        if systemctl is-active --quiet "$u" 2>/dev/null; then
            log "Restarting $u"
            systemctl restart "$u" || warn "Restarting $u failed."
        fi
    done
    while read -r u _; do
        [[ -n "$u" ]] || continue
        log "Reloading $u (clears PHP opcache)"
        systemctl reload "$u" || warn "Reloading $u failed."
    done < <(systemctl list-units --type=service --state=active --no-legend --plain 'php*-fpm.service' 2>/dev/null || true)
}

swap_symlink() {
    local target="$1" tmp="$SYMLINK.siteupdater-$$"
    if [[ -d "$SYMLINK" && ! -L "$SYMLINK" ]]; then die "$SYMLINK is still a real folder; refusing to replace it."; fi
    ln -s "$target" "$tmp"
    mv -Tf "$tmp" "$SYMLINK"
    log "Symlink $SYMLINK -> $target"
}

# ---------------------------------------------------------------------------
# Backup destinations: local folders or rclone remotes ("gdrive:moodle").
# ---------------------------------------------------------------------------
is_remote_dest() { [[ "$1" != /* ]]; }

valid_dest() {
    local d="$1"
    if [[ "$d" == /* ]]; then
        valid_abspath "$d"
        return
    fi
    [[ "$d" =~ ^[A-Za-z0-9_-]+:[A-Za-z0-9_./-]*$ ]] || return 1
    [[ "/${d#*:}/" != *"/../"* ]]
}

rclone_has_remote() {
    command -v rclone >/dev/null 2>&1 && rclone listremotes 2>/dev/null | grep -qxF -- "${1%%:*}:"
}

parse_dests() {
    # parse_dests "<a;b;c>" ARRAYNAME  - validates and de-duplicates.
    local raw="$1" d seen=" "
    local -n arr="$2"
    arr=()
    while IFS= read -r d; do
        d="${d#"${d%%[![:space:]]*}"}"; d="${d%"${d##*[![:space:]]}"}"
        d="${d%/}"
        if [[ -z "$d" ]]; then continue; fi
        if ! valid_dest "$d"; then warn "Ignoring backup destination '$d' (not a valid path or rclone remote)."; continue; fi
        if [[ "$seen" == *" $d "* ]]; then continue; fi
        seen+="$d "
        arr+=("$d")
    done <<< "${raw//;/$'\n'}"
}

check_dests() {
    # check_dests ARRAYNAME label - drops unusable destinations, asks in interactive mode.
    local -n list="$1"
    local label="$2" d keep=()
    for d in "${list[@]}"; do
        if is_remote_dest "$d"; then
            if ! command -v rclone >/dev/null 2>&1; then
                warn "$label destination $d needs rclone (apt install rclone, then 'rclone config' as root). Skipped."
                continue
            fi
            if ! rclone_has_remote "$d"; then
                warn "$label destination $d: rclone remote '${d%%:*}' is not configured for root. Skipped."
                continue
            fi
        elif (( SERVICE_MODE )) && ! backup_allowed "$d"; then
            warn "$label destination $d is outside ALLOWED_BACKUP_ROOTS in $CONF_FILE. Skipped."
            continue
        fi
        if (( ! ASSUME_YES )) && ! confirm "  Also copy the $label backup to $d?" Y; then
            continue
        fi
        keep+=("$d")
    done
    list=("${keep[@]}")
}

copy_to_dest() {
    # copy_to_dest <file> <dest> <label>
    local f="$1" d="$2" label="$3"
    if is_remote_dest "$d"; then
        log "Uploading $label backup to $d"
        if rclone copy --retries 3 "$f" "$d"; then
            COPY_REPORT+=("$label -> $d: ok")
        else
            warn "Upload of $f to $d failed; the local copy is still in $BACKUP_DIR."
            COPY_REPORT+=("$label -> $d: FAILED")
        fi
    else
        if [[ "$d" == "$BACKUP_DIR" ]]; then return 0; fi
        log "Copying $label backup to $d"
        if install -d -m 0700 "$d" && cp -p "$f" "$d/"; then
            COPY_REPORT+=("$label -> $d: ok")
        else
            warn "Copy of $f to $d failed."
            COPY_REPORT+=("$label -> $d: FAILED")
        fi
    fi
}

archive_old_code() {
    # Archive the current code folder (includes config.php, so kept private).
    (( ${#CODE_DESTS[@]} )) || return 0
    CODE_ARCHIVE="$BACKUP_DIR/moodle-code-$CUR_RELEASE-$(date +%Y%m%d-%H%M%S).tar.gz"
    log "Archiving $OLD_ROOT to $CODE_ARCHIVE"
    tar -czf "$CODE_ARCHIVE" -C "$PARENT_DIR" "$(basename "$OLD_ROOT")" || { warn "Code archive failed."; CODE_ARCHIVE=""; return 0; }
    chmod 0600 "$CODE_ARCHIVE"
    ok "Code archive written: $CODE_ARCHIVE ($(du -h "$CODE_ARCHIVE" | cut -f1))"
}

send_copies() {
    # Runs after the site is back online, so slow uploads don't extend downtime.
    local d
    if (( ${#DB_DESTS[@]} == 0 && ${#CODE_DESTS[@]} == 0 )); then return 0; fi
    step "Copying backups to the configured destinations"
    if [[ -n "$BACKUP_FILE" && -f "$BACKUP_FILE" ]]; then
        for d in "${DB_DESTS[@]}"; do copy_to_dest "$BACKUP_FILE" "$d" "database"; done
    fi
    if [[ -n "$CODE_ARCHIVE" && -f "$CODE_ARCHIVE" ]]; then
        for d in "${CODE_DESTS[@]}"; do copy_to_dest "$CODE_ARCHIVE" "$d" "code"; done
    fi
}

# ---------------------------------------------------------------------------
# Choosing the backup location.
# ---------------------------------------------------------------------------
backup_allowed() {
    # In one-click mode the backup folder must be inside an allowed root.
    local dir="$1" r
    [[ -z "$ALLOWED_BACKUP_ROOTS" ]] && return 1
    IFS=':' read -r -a roots <<< "$ALLOWED_BACKUP_ROOTS"
    for r in "${roots[@]}"; do
        r="${r%/}"
        [[ -n "$r" && ( "$dir" == "$r" || "$dir" == "$r/"* ) ]] && return 0
    done
    return 1
}

choose_backup_dir() {
    local hist=() i choice d
    mapfile -t hist < <(history_list)
    # Local destinations configured in the plugin are offered too (after past choices).
    for d in "${DB_DESTS[@]}"; do
        if ! is_remote_dest "$d" && ! printf '%s\n' "${hist[@]}" | grep -qxF -- "$d"; then hist+=("$d"); fi
    done
    if [[ -z "$BACKUP_DIR" ]]; then
        if (( ASSUME_YES )); then
            [[ ${#hist[@]} -gt 0 ]] || die "No backup location given (--backup-dir) and none remembered."
            BACKUP_DIR="${hist[0]}"
        else
            echo
            echo "${C_BLD}Where should the database backup be stored?${C_OFF}"
            if [[ ${#hist[@]} -gt 0 ]]; then
                for i in "${!hist[@]}"; do
                    printf '  %d) %s\n' "$((i + 1))" "${hist[$i]}"
                done
                echo "  n) Enter a new location"
                choice="$(ask "Choice" "1")"
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#hist[@]} )); then
                    BACKUP_DIR="${hist[$((choice - 1))]}"
                fi
            fi
            [[ -n "$BACKUP_DIR" ]] || BACKUP_DIR="$(ask "Backup folder" "/var/backups/moodle")"
        fi
    fi
    BACKUP_DIR="${BACKUP_DIR%/}"
    valid_abspath "$BACKUP_DIR" || die "Backup folder must be an absolute path with no '..' (got '$BACKUP_DIR')."
    if (( SERVICE_MODE )); then
        backup_allowed "$BACKUP_DIR" || die "Backup folder $BACKUP_DIR is not inside ALLOWED_BACKUP_ROOTS in $CONF_FILE."
    fi
    case "$BACKUP_DIR/" in
        "$OLD_ROOT/"*|"${CFGV[DATAROOT]%/}/"*) die "Don't put backups inside the Moodle code or moodledata folder." ;;
    esac
    install -d -m 0700 "$BACKUP_DIR"
    history_add "$BACKUP_DIR"
    log "Backup folder: $BACKUP_DIR"
}

# ---------------------------------------------------------------------------
# Download and unpack.
# ---------------------------------------------------------------------------
download_package() {
    local pkg ext="tgz" sum
    if [[ "$DOWNLOAD_URL" == *.zip ]]; then ext="zip"; fi
    newtmp pkg ".$ext"
    log "Downloading $DOWNLOAD_URL"
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 3 --proto '=https' -o "$pkg" "$DOWNLOAD_URL" || die "Download failed."
    else
        need_cmd wget
        wget -q --https-only -O "$pkg" "$DOWNLOAD_URL" || die "Download failed."
    fi
    if [[ -n "$DOWNLOAD_MD5" ]]; then
        sum="$(md5sum "$pkg" | cut -d' ' -f1)"
        [[ "$sum" == "$DOWNLOAD_MD5" ]] || die "Checksum mismatch (expected $DOWNLOAD_MD5, got $sum)."
        log "Checksum OK"
    fi
    PACKAGE="$pkg"
}

unpack_package() {
    local tmp stamp
    tmp="$(mktemp -d "$PARENT_DIR/.siteupdater-XXXXXX")"; TMPFILES+=("$tmp")
    log "Unpacking into $PARENT_DIR"
    case "$PACKAGE" in
        *.zip) need_cmd unzip; unzip -q "$PACKAGE" -d "$tmp" ;;
        *)     tar -xzf "$PACKAGE" -C "$tmp" --no-same-owner ;;
    esac
    [[ -d "$tmp/moodle" ]] || die "Package does not contain a 'moodle' folder."
    NEW_ROOT="$PARENT_DIR/moodle-$TARGET_RELEASE"
    if [[ -e "$NEW_ROOT" ]]; then
        stamp="$(date +%Y%m%d-%H%M)"
        warn "$NEW_ROOT already exists; using $NEW_ROOT-$stamp"
        NEW_ROOT="$NEW_ROOT-$stamp"
    fi
    mv "$tmp/moodle" "$NEW_ROOT"
    if [[ -d "$NEW_ROOT/public" && -f "$NEW_ROOT/public/index.php" ]]; then
        NEW_CODE="$NEW_ROOT/public"
    else
        NEW_CODE="$NEW_ROOT"
    fi
    local vf v r b
    vf="$(version_file "$NEW_ROOT" "$NEW_CODE")" || die "New package has no version.php."
    IFS=$'\t' read -r v r b < <(read_version_php "$vf")
    if [[ -n "$TARGET_VERSION" && "${v%%.*}" != "${TARGET_VERSION%%.*}" ]]; then
        warn "Package version $v differs from the expected $TARGET_VERSION (newer build?)."
    fi
    awk -v a="$v" -v b="$CUR_VERSION" 'BEGIN { exit !(a + 0 > b + 0) }' \
        || die "Package version $v is not newer than the installed $CUR_VERSION."
    TARGET_VERSION="$v"; TARGET_BRANCH="$b"
    ok "New code in $NEW_ROOT  (Moodle $r)"
}

copy_site_files() {
    local entry comp rel src dst
    cp -p "$OLD_ROOT/config.php" "$NEW_ROOT/config.php"
    log "Copied config.php"

    for entry in "${ADDON_LINES[@]}"; do
        comp="${entry%% *}"; rel="${entry#* }"
        src="$OLD_CODE/$rel"; dst="$NEW_CODE/$rel"
        [[ -d "$src" ]] || { warn "Add-on $comp: $src missing, skipped."; continue; }
        if [[ -e "$dst" ]]; then
            warn "Add-on $comp already exists in the new release ($rel) - kept the new release's copy."
            continue
        fi
        mkdir -p "$(dirname "$dst")"
        cp -a "$src" "$dst"
        log "Copied add-on $comp ($rel)"
    done

    for rel in "${EXTRA_LINES[@]}" ".htaccess"; do
        [[ -z "$rel" ]] && continue
        valid_relpath "$rel" || { warn "Skipping extra path '$rel' (not a safe relative path)."; continue; }
        src="$OLD_CODE/$rel"; dst="$NEW_CODE/$rel"
        [[ -e "$src" ]] || continue
        if [[ -e "$dst" && "$rel" == ".htaccess" ]]; then continue; fi
        mkdir -p "$(dirname "$dst")"
        cp -a "$src" "$dst"
        log "Copied extra file $rel"
    done

    chown -R --reference="$OLD_ROOT" "$NEW_ROOT"

    # Composer dependencies (Moodle 5.1+): keep vendor/ in step if it was in use.
    if [[ -f "$NEW_ROOT/composer.json" && -d "$OLD_ROOT/vendor" && ! -d "$NEW_ROOT/vendor" ]]; then
        if command -v composer >/dev/null 2>&1; then
            log "Running composer install in $NEW_ROOT"
            (cd "$NEW_ROOT" && COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --classmap-authoritative --no-interaction -q) \
                || warn "composer install failed; run it by hand in $NEW_ROOT."
            chown -R --reference="$OLD_ROOT" "$NEW_ROOT"
        else
            warn "The old site had a vendor/ folder but composer is not installed. Run
         'composer install --no-dev --classmap-authoritative' in $NEW_ROOT."
        fi
    fi
}

point_config_at_db() {
    local cfg="$NEW_ROOT/config.php"
    sed -i -E "s/^([[:space:]]*\\\$CFG->dbname[[:space:]]*=[[:space:]]*)(['\"])[^'\"]*(['\"])/\\1'${NEW_DBNAME}'/" "$cfg"
    local before="${CFGV[DBNAME]}"
    read_config "$cfg"
    [[ "${CFGV[DBNAME]}" == "$NEW_DBNAME" ]] || die "Could not change \$CFG->dbname in $cfg; edit it by hand."
    log "New config.php uses database $NEW_DBNAME (old site keeps $before)"
}

save_last_update() {
    local f="$STATE_DIR/last_update" tmp
    newtmp tmp
    {
        record_put TIME "$(date '+%F %T')"
        record_put SYMLINK "$SYMLINK"
        record_put PREV_LINK "$OLD_LINK_RAW"
        record_put PREV_ROOT "$OLD_ROOT"
        record_put PREV_CODE "$OLD_CODE"
        record_put PREV_RELEASE "$CUR_RELEASE"
        record_put NEW_ROOT "$NEW_ROOT"
        record_put NEW_CODE "$NEW_CODE"
        record_put NEW_RELEASE "$TARGET_RELEASE"
        record_put MAJOR "$IS_MAJOR"
        record_put OLD_DB "$OLD_DBNAME_SAVED"
        record_put NEW_DB "$NEW_DBNAME"
        record_put BACKUP "$BACKUP_FILE"
        record_put STATUS "$1"
    } > "$tmp"
    install -m 0644 "$tmp" "$f"
    printf '%s\t%s -> %s\t%s\t%s\n' "$(date '+%F %T')" "$CUR_RELEASE" "$TARGET_RELEASE" "$1" "$BACKUP_FILE" \
        >> "$STATE_DIR/history.log"
    chmod 0644 "$STATE_DIR/history.log"
}

# ---------------------------------------------------------------------------
# The update itself.
# ---------------------------------------------------------------------------
on_error() {
    local rc=$?
    trap - ERR
    case "$STAGE" in
        maintenance|backup|dbcopy)
            warn "Failed before the switch-over; taking the old site out of maintenance mode."
            maintenance "$OLD_ROOT" "$OLD_CODE" disable || true ;;
        switched|upgrade)
            warn "Failed after the switch-over. The site stays in maintenance mode."
            warn "Roll back with:  sudo bash $0 --rollback" ;;
    esac
    write_status "failed" "Failed during stage '$STAGE' (exit $rc). See $LOGFILE" || true
    exit "$rc"
}

do_update() {
    [[ -n "$DOWNLOAD_URL" && -n "$TARGET_RELEASE" ]] || die "This copy of the script has no update plan.
       Download it from Site administration > Server > Site updater after clicking 'Check for updates'."
    need_cmd php; need_cmd tar; need_cmd gzip; need_cmd runuser; need_cmd md5sum
    id "$WEBUSER" >/dev/null 2>&1 || die "Web server user '$WEBUSER' does not exist (use --webuser)."

    STAGE="preflight"
    write_status "running" "Checking the current installation"
    step "Checking the current installation"
    resolve_install
    local vf
    vf="$(version_file "$OLD_ROOT" "$OLD_CODE")" || die "Cannot find version.php under $OLD_ROOT."
    IFS=$'\t' read -r CUR_VERSION CUR_RELEASE CUR_BRANCH < <(read_version_php "$vf")
    CUR_RELEASE="$(short_release "$CUR_RELEASE")"
    read_config "$OLD_ROOT/config.php"
    OLD_DBNAME_SAVED="${CFGV[DBNAME]}"
    case "${CFGV[DBTYPE]}" in
        mysqli|mariadb|auroramysql) mysql_bins ;;
        pgsql) need_cmd pg_dump; need_cmd pg_restore ;;
        *) die "Database type '${CFGV[DBTYPE]}' is not supported (MySQL/MariaDB and PostgreSQL are)." ;;
    esac
    if [[ -n "$TARGET_BRANCH" && "$TARGET_BRANCH" != "$CUR_BRANCH" ]]; then IS_MAJOR=1; fi
    prepare_db_creds
    discover_addons
    mapfile -t EXTRA_LINES <<< "${PLAN_EXTRAS//;/$'\n'}"
    parse_dests "$PLAN_DB_DESTS" DB_DESTS
    parse_dests "$PLAN_CODE_DESTS" CODE_DESTS
    if [[ -n "$PLAN_SITE" && "${PLAN_SITE%/}" != "${CFGV[WWWROOT]%/}" ]]; then
        warn "This script was generated on $PLAN_GENERATED for $PLAN_SITE, but the symlink leads to ${CFGV[WWWROOT]}."
        confirm "Use it on this site anyway?" N || die "Cancelled (site mismatch)."
    fi

    cat <<EOF

  Web path          : $SYMLINK $( (( CONVERT )) && echo "(real folder - will be converted to a symlink)" || echo "-> $OLD_LINK_RAW")
  Current code      : $OLD_ROOT
  Current version   : $CUR_RELEASE (branch $CUR_BRANCH)
  Target version    : $TARGET_RELEASE (branch ${TARGET_BRANCH:-?})  $( (( IS_MAJOR )) && echo "${C_YEL}MAJOR upgrade${C_OFF}" || echo "minor update")
  New folder        : $( (( CONVERT )) && echo "moodle-$TARGET_RELEASE (you choose where, below)" || echo "$PARENT_DIR/moodle-$TARGET_RELEASE")
  Database          : ${CFGV[DBTYPE]} ${CFGV[DBNAME]} on ${CFGV[DBHOST]:-localhost}
  moodledata        : ${CFGV[DATAROOT]}
  Add-on plugins    : ${#ADDON_LINES[@]}
EOF
    local e
    for e in "${ADDON_LINES[@]}"; do printf '                      - %s\n' "$e"; done
    echo "  DB backup copies  : ${DB_DESTS[*]:-(local folder only)}"
    echo "  Code archive to   : ${CODE_DESTS[*]:-(not archived; old folder is kept)}"
    if (( IS_MAJOR )); then
        make_new_dbname
        echo "  Database copy     : ${CFGV[DBNAME]} -> $NEW_DBNAME (old database left untouched)"
        echo
        warn "Check that every add-on above has a release for Moodle $TARGET_RELEASE before going on."
    fi
    if (( IS_MAJOR )) && [[ "$OLD_CODE" == "$OLD_ROOT" ]] && [[ "${TARGET_BRANCH:-0}" -ge 501 ]] && (( CUR_BRANCH < 501 )); then
        warn "Moving to the Moodle 5.1+ layout: the symlink will point at the new 'public' folder.
         Set up routing (FallbackResource /r.php) - see https://docs.moodle.org/en/Upgrading"
    fi
    if [[ "$PARENT_DIR/" == /var/www/html/* && "${TARGET_BRANCH:-0}" -ge 501 ]]; then
        warn "$PARENT_DIR is inside the web root; with 5.1+ the version folders
         (and config.php) should live outside it, e.g. /var/www."
    fi

    # Free space checks (warnings only).
    local dbsize free
    dbsize="$(db_size_bytes)"; dbsize="${dbsize:-0}"
    free="$(df -PB1 "$PARENT_DIR" | awk 'NR==2 {print $4}')"
    if (( free < 2 * 1024 * 1024 * 1024 )); then warn "Less than 2 GB free in $PARENT_DIR."; fi
    echo
    confirm "Continue with the update?" Y || die "Cancelled."
    plan_conversion

    choose_backup_dir
    if (( ${#DB_DESTS[@]} || ${#CODE_DESTS[@]} )); then
        echo; echo "${C_BLD}Extra backup copies${C_OFF} (local folders or rclone remotes):"
        check_dests DB_DESTS database
        check_dests CODE_DESTS code
    fi
    free="$(df -PB1 "$BACKUP_DIR" | awk 'NR==2 {print $4}')"
    if (( dbsize > 0 && free < dbsize )); then
        warn "Backup folder has $(numfmt --to=iec "$free") free; database is about $(numfmt --to=iec "$dbsize") (a compressed dump is usually much smaller)."
    fi

    STAGE="download"
    write_status "running" "Downloading Moodle $TARGET_RELEASE"
    step "Preparing the new code (site stays online)"
    archive_old_code
    download_package
    unpack_package
    # The package's own version.php is the final word on major vs minor.
    if [[ "$TARGET_BRANCH" != "$CUR_BRANCH" && "$IS_MAJOR" == 0 ]]; then
        IS_MAJOR=1
        make_new_dbname
        warn "This turns out to be a major upgrade; the database will be copied to $NEW_DBNAME."
    fi
    copy_site_files

    trap on_error ERR
    STAGE="maintenance"
    write_status "running" "Site in maintenance mode; backing up the database"
    step "Maintenance mode and database backup"
    maintenance "$OLD_ROOT" "$OLD_CODE" enable
    STAGE="backup"
    backup_database

    if (( IS_MAJOR )); then
        STAGE="dbcopy"
        write_status "running" "Copying database to $NEW_DBNAME"
        step "Copying the database for the major upgrade"
        copy_database
        point_config_at_db
    fi

    STAGE="switched"
    write_status "running" "Switching to the new code"
    step "Switching the site to Moodle $TARGET_RELEASE"
    if (( CONVERT )); then convert_old_folder; fi
    swap_symlink "$(link_target)"
    save_last_update "switched"
    restart_web

    if (( RUN_UPGRADE )); then
        STAGE="upgrade"
        write_status "running" "Running the Moodle database upgrade"
        step "Running the Moodle upgrade (admin/cli/upgrade.php)"
        local up
        up="$(cli_script "$NEW_ROOT" "$NEW_CODE" upgrade.php)" || die "upgrade.php not found in the new code."
        trap - ERR
        if ! as_web php "${PHP_OPTS[@]}" "$up" --non-interactive; then
            upgrade_failed
            return
        fi
        trap on_error ERR
        purge_caches "$NEW_ROOT" "$NEW_CODE" || true
        maintenance "$NEW_ROOT" "$NEW_CODE" disable
        STAGE="done"
        save_last_update "success"
        trap - ERR
        send_copies
        write_status "success" "Updated from $CUR_RELEASE to $TARGET_RELEASE${COPY_REPORT[*]:+ (copies: ${COPY_REPORT[*]})}"
        echo
        ok "Moodle $TARGET_RELEASE is live."
    else
        maintenance "$NEW_ROOT" "$NEW_CODE" disable || true
        STAGE="done"
        save_last_update "code-switched"
        trap - ERR
        send_copies
        write_status "success" "Code switched to $TARGET_RELEASE; finish the upgrade at ${CFGV[WWWROOT]}/admin/index.php"
        echo
        ok "Code switched. Visit ${CFGV[WWWROOT]}/admin/index.php to finish the upgrade."
    fi
    cat <<EOF

  Old version kept in : $OLD_ROOT$( (( IS_MAJOR )) && echo " (database $OLD_DBNAME_SAVED)")
  Database backup     : $BACKUP_FILE${CODE_ARCHIVE:+
  Code archive        : $CODE_ARCHIVE}$( ((${#COPY_REPORT[@]})) && printf '\n  Copies              : %s' "${COPY_REPORT[@]}")
  To undo             : sudo bash $(readlink -f "$0") --rollback
  Log                 : $LOGFILE
EOF
}

upgrade_failed() {
    STAGE="upgrade"
    warn "The Moodle CLI upgrade failed."
    save_last_update "upgrade-failed"
    if (( SERVICE_MODE )) || confirm "Roll back to Moodle $CUR_RELEASE now?" Y; then
        RESTORE_DB_DEFAULT=Y
        do_rollback
        write_status "failed" "Upgrade to $TARGET_RELEASE failed and was rolled back to $CUR_RELEASE. See $LOGFILE"
        exit 1
    fi
    write_status "failed" "Upgrade to $TARGET_RELEASE failed; site left in maintenance mode. See $LOGFILE"
    die "Site left in maintenance mode on the new code. Fix the problem and run upgrade.php, or use --rollback."
}

# ---------------------------------------------------------------------------
# Rollback.
# ---------------------------------------------------------------------------
RESTORE_DB_DEFAULT=Y
do_rollback() {
    local f="$STATE_DIR/last_update"
    [[ -f "$f" ]] || die "No previous update recorded in $f."
    local link prev_root prev_code prev_link new_root new_code major old_db backup prev_rel new_rel status
    link="$(record_get "$f" SYMLINK)"; prev_link="$(record_get "$f" PREV_LINK)"
    prev_root="$(record_get "$f" PREV_ROOT)"; prev_code="$(record_get "$f" PREV_CODE)"
    new_root="$(record_get "$f" NEW_ROOT)"; new_code="$(record_get "$f" NEW_CODE)"
    major="$(record_get "$f" MAJOR)"; old_db="$(record_get "$f" OLD_DB)"
    backup="$(record_get "$f" BACKUP)"; prev_rel="$(record_get "$f" PREV_RELEASE)"
    new_rel="$(record_get "$f" NEW_RELEASE)"; status="$(record_get "$f" STATUS)"
    [[ "$status" == "rolled-back" ]] && die "The last update ($prev_rel -> $new_rel) was already rolled back."
    [[ -d "$prev_code" ]] || die "Previous code folder $prev_code no longer exists."
    SYMLINK="$link"

    step "Rolling back $new_rel -> $prev_rel"
    echo "  Symlink will point to : $prev_link"
    if [[ "$major" == "1" ]]; then
        echo "  Database              : old database $old_db (untouched by the upgrade)"
    else
        echo "  Database              : $old_db was upgraded in place; backup is $backup"
    fi
    (( SERVICE_MODE )) || confirm "Roll back now?" Y || die "Cancelled."

    read_config "$prev_root/config.php"
    prepare_db_creds
    if [[ -d "$new_code" ]]; then maintenance "$new_root" "$new_code" enable || true; fi
    swap_symlink "$prev_link"

    if [[ "$major" != "1" ]]; then
        if [[ -f "$backup" ]]; then
            if (( SERVICE_MODE )) || confirm "Restore database $old_db from $backup? (changes made since the update are lost)" "$RESTORE_DB_DEFAULT"; then
                log "Restoring $old_db from $backup"
                restore_database_inplace "$backup" "$old_db"
                ok "Database restored"
            else
                warn "Database NOT restored. The old code may refuse to run against an upgraded database."
            fi
        else
            warn "Backup file $backup not found; database not restored."
        fi
    fi

    restart_web
    purge_caches "$prev_root" "$prev_code" || true
    maintenance "$prev_root" "$prev_code" disable || true
    local tmp; newtmp tmp
    grep -v '^STATUS ' "$f" > "$tmp"; record_put STATUS "rolled-back" >> "$tmp"
    install -m 0644 "$tmp" "$f"
    printf '%s\t%s -> %s\trolled-back\t\n' "$(date '+%F %T')" "$new_rel" "$prev_rel" >> "$STATE_DIR/history.log"
    ok "Rolled back to $prev_rel. The $new_rel folder ($new_root) was left in place."
}

# ---------------------------------------------------------------------------
# One-click service.
# ---------------------------------------------------------------------------
install_service() {
    command -v systemctl >/dev/null 2>&1 || die "systemd is required for one-click mode."
    local script_path link user roots r hist=()
    script_path="$(readlink -f "$0")"
    [[ -f "$script_path" ]] || die "Run this from a saved file (sudo bash moodle-siteupdater.sh --install-service)."
    load_conf || true

    step "Installing the one-click update service"
    cat <<'EOF'
This lets the Moodle plugin start updates with a button. The web server can
only drop a request file; a root-owned systemd service validates it and runs
this script. Backups may only go to the folders you allow here.

EOF
    link="$(ask "Web symlink to Moodle" "$SYMLINK")"
    valid_abspath "$link" || die "Not a valid path: $link"
    [[ -L "$link" ]] || warn "$link is not a symlink yet."
    user="$(ask "Web server user" "$WEBUSER")"
    [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] && id "$user" >/dev/null 2>&1 || die "No such user: $user"
    mapfile -t hist < <(history_list)
    roots="${ALLOWED_BACKUP_ROOTS:-$(IFS=:; echo "${hist[*]:-/var/backups/moodle}")}"
    roots="$(ask "Allowed backup folders (separate with ':')" "$roots")"
    IFS=':' read -r -a arr <<< "$roots"
    for r in "${arr[@]}"; do valid_abspath "$r" || die "Not a valid path: $r"; done

    cat > "$CONF_FILE" <<EOF
# Moodle Site Updater - one-click service settings (root-owned).
SYMLINK="$link"
WEBUSER="$user"
ALLOWED_BACKUP_ROOTS="$roots"
# Optional: a root-only MySQL option file with an admin account, needed when
# the database server is remote (used to create the copy for major upgrades).
ADMIN_DEFAULTS_FILE="${ADMIN_DEFAULTS_FILE}"
EOF
    chmod 0644 "$CONF_FILE"; chown root:root "$CONF_FILE"

    install -m 0755 -o root -g root "$script_path" "$SBIN_PATH"
    # Strip any embedded update plan from the installed copy; requests carry their own.
    sed -i -E '/^PLAN_[A-Z_]+=.*# @plan$/d' "$SBIN_PATH"
    ensure_state_dirs
    install -d -m 2770 -o root -g "$user" "$SPOOL_DIR"
    # Offer the allowed roots as backup choices without displacing the last-used folder.
    local hf="$STATE_DIR/backup_locations"
    for r in "${arr[@]}"; do
        r="${r%/}"
        if ! history_list | grep -qxF -- "$r"; then printf '%s\n' "$r" >> "$hf"; fi
    done
    if [[ -f "$hf" ]]; then chmod 0644 "$hf"; fi

    {
        printf '{"version":"%s","installed":%s,"symlink":"%s","webuser":"%s","allowed":[' \
            "$SCRIPT_VERSION" "$(date +%s)" "$(json_escape "$link")" "$(json_escape "$user")"
        local first=1
        for r in "${arr[@]}"; do
            (( first )) || printf ','; first=0
            printf '"%s"' "$(json_escape "${r%/}")"
        done
        printf ']}\n'
    } > "$STATE_DIR/service.json"
    chmod 0644 "$STATE_DIR/service.json"

    cat > "/etc/systemd/system/$UNIT_NAME.path" <<EOF
[Unit]
Description=Watch for Moodle Site Updater requests

[Path]
PathExists=$SPOOL_DIR/request.json
Unit=$UNIT_NAME.service

[Install]
WantedBy=multi-user.target
EOF
    cat > "/etc/systemd/system/$UNIT_NAME.service" <<EOF
[Unit]
Description=Moodle Site Updater (one-click update)
After=network-online.target mysql.service mariadb.service postgresql.service

[Service]
Type=oneshot
ExecStart=$SBIN_PATH --from-request $SPOOL_DIR/request.json
TimeoutStartSec=4h
EOF
    systemctl daemon-reload
    systemctl enable --now "$UNIT_NAME.path"
    ok "One-click mode is on. Reload the Site updater page in Moodle."
    echo "Watch a running update with:  journalctl -fu $UNIT_NAME"
}

uninstall_service() {
    step "Removing the one-click update service"
    systemctl disable --now "$UNIT_NAME.path" 2>/dev/null || true
    rm -f "/etc/systemd/system/$UNIT_NAME.path" "/etc/systemd/system/$UNIT_NAME.service"
    systemctl daemon-reload 2>/dev/null || true
    rm -rf "$SPOOL_DIR"
    rm -f "$STATE_DIR/service.json" "$SBIN_PATH"
    ok "Removed. Settings in $CONF_FILE and history in $STATE_DIR were kept."
}

run_from_request() {
    SERVICE_MODE=1; ASSUME_YES=1
    load_conf || die "One-click mode is not installed ($CONF_FILE missing)."
    ensure_state_dirs
    local src="$1" req out key val
    req="$STATE_ROOT/processing/request-$(date +%Y%m%d-%H%M%S).json"
    [[ -e "$src" || -L "$src" ]] || die "No request file."
    mv -f "$src" "$req"            # moves a symlink itself, never its target
    [[ -L "$req" ]] && die "Request file was a symlink; refused."
    [[ -f "$req" ]] || die "Request is not a regular file."
    (( $(stat -c %s "$req") < 65536 )) || die "Request file too large."

    out="$(php -r '
        $j = json_decode(file_get_contents($argv[1]), true);
        if (!is_array($j)) { exit(2); }
        $s = fn($k) => is_scalar($j[$k] ?? null) ? (string)$j[$k] : "";
        foreach (["action","release","version","branch","download","md5","backupdir","runupgrade","requested","requestedby"] as $k) {
            echo strtoupper($k), " ", base64_encode($s($k)), "\n";
        }
        foreach (["addons" => "ADDON", "extras" => "EXTRA", "dbdests" => "DBDEST", "codedests" => "CODEDEST"] as $k => $p) {
            foreach ((array)($j[$k] ?? []) as $line) {
                if (is_string($line)) { echo $p, " ", base64_encode($line), "\n"; }
            }
        }
    ' "$req")" || die "Request file is not valid JSON."

    declare -A R=()
    local addons="" extras="" dbdests="" codedests=""
    while read -r key val; do
        val="$(printf '%s' "$val" | base64 -d)"
        case "$key" in
            ADDON) addons+="$val"$'\n' ;;
            EXTRA) extras+="$val"$'\n' ;;
            DBDEST) dbdests+="$val;" ;;
            CODEDEST) codedests+="$val;" ;;
            *) R[$key]="$val" ;;
        esac
    done <<< "$out"

    local age=$(( $(date +%s) - ${R[REQUESTED]:-0} ))
    (( age >= 0 && age < 3600 )) || die "Request is stale or has a bad timestamp."
    log "Request from Moodle user '${R[REQUESTEDBY]}' for action '${R[ACTION]}'"

    [[ "${R[ACTION]:-update}" == "update" ]] || die "Unknown action '${R[ACTION]}'."
    [[ "${R[RELEASE]}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "Bad release value."
    [[ "${R[VERSION]}" =~ ^[0-9]{10}(\.[0-9]{1,2})?$ ]] || die "Bad version value."
    [[ -z "${R[BRANCH]}" || "${R[BRANCH]}" =~ ^[0-9]{3,4}$ ]] || die "Bad branch value."
    [[ "${R[DOWNLOAD]}" =~ ^https://download\.moodle\.org/[A-Za-z0-9._/+-]+\.(tgz|zip)$ ]] \
        || die "Download URL must be a https://download.moodle.org/ package."
    [[ -z "${R[MD5]}" || "${R[MD5]}" =~ ^[0-9a-f]{32}$ ]] || die "Bad checksum value."
    [[ "${R[RUNUPGRADE]}" == "0" ]] && RUN_UPGRADE=0

    TARGET_RELEASE="${R[RELEASE]}"; TARGET_VERSION="${R[VERSION]}"; TARGET_BRANCH="${R[BRANCH]}"
    DOWNLOAD_URL="${R[DOWNLOAD]}"; DOWNLOAD_MD5="${R[MD5]}"
    BACKUP_DIR="${R[BACKUPDIR]}"
    PLAN_ADDONS="$addons"; PLAN_EXTRAS="$extras"
    PLAN_DB_DESTS="$dbdests"; PLAN_CODE_DESTS="$codedests"
    do_update
}

show_status() {
    local f="$STATE_DIR/last_update"
    if [[ -f "$f" ]]; then
        echo "Last update : $(record_get "$f" TIME)  $(record_get "$f" PREV_RELEASE) -> $(record_get "$f" NEW_RELEASE)  [$(record_get "$f" STATUS)]"
        echo "Backup      : $(record_get "$f" BACKUP)"
    else
        echo "No updates recorded yet."
    fi
    if [[ -f "$STATE_DIR/service.json" ]]; then
        echo "One-click   : installed ($(systemctl is-active "$UNIT_NAME.path" 2>/dev/null || echo unknown))"
    else
        echo "One-click   : not installed"
    fi
    echo "Remembered backup folders:"; history_list | sed 's/^/  /'
}

# ---------------------------------------------------------------------------
# Main.
# ---------------------------------------------------------------------------
main() {
    # Settings priority: command line > /etc/moodle-siteupdater.conf > plan.
    if [[ -f "$CONF_FILE" ]]; then load_conf || true; fi
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -y|--yes) ASSUME_YES=1 ;;
            --backup-dir) BACKUP_DIR="${2:?}"; shift ;;
            --symlink) SYMLINK="${2:?}"; shift ;;
            --webuser) WEBUSER="${2:?}"; shift ;;
            --no-upgrade) RUN_UPGRADE=0 ;;
            --rollback) MODE="rollback" ;;
            --status) MODE="status" ;;
            --install-service) MODE="install" ;;
            --uninstall-service) MODE="uninstall" ;;
            --from-request) MODE="request"; REQUEST_FILE="${2:?}"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
        esac
        shift
    done

    [[ "$(id -u)" == 0 ]] || { echo "Please run as root:  sudo bash $0 $*" >&2; exit 1; }
    [[ "$WEBUSER" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Bad web user name."

    ensure_state_dirs
    LOGFILE="$STATE_DIR/logs/$(date +%Y%m%d-%H%M%S)-$MODE.log"
    exec > >(tee -a "$LOGFILE") 2>&1
    ln -sfn "$LOGFILE" "$STATE_DIR/last.log"
    chmod 0644 "$LOGFILE"
    log "moodle-siteupdater $SCRIPT_VERSION, mode: $MODE"
    init_php_opts

    TARGET_RELEASE="$PLAN_TARGET_RELEASE"; TARGET_VERSION="$PLAN_TARGET_VERSION"
    TARGET_BRANCH="$PLAN_TARGET_BRANCH"; DOWNLOAD_URL="$PLAN_DOWNLOAD_URL"; DOWNLOAD_MD5="$PLAN_DOWNLOAD_MD5"

    case "$MODE" in
        update)    do_update ;;
        rollback)  do_rollback ;;
        status)    show_status ;;
        install)   install_service ;;
        uninstall) uninstall_service ;;
        request)   run_from_request "$REQUEST_FILE" ;;
    esac
}

main "$@"
