"""Exercise the actual panel update transaction with a WAL database and stubbed daemons."""
from contextlib import closing
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile


def sqlite_command(args):
    """Use Python's native SQLite on Windows when the sqlite3 CLI is absent."""
    sys.stdout.reconfigure(newline="\n")
    readonly = False
    while args[0].startswith('-'):
        arg = args.pop(0)
        if arg == '-cmd':
            args.pop(0)
        elif arg == '-readonly':
            readonly = True
    def fixture_path(name):
        prefix = os.environ['POSIX_FIXTURE'] + '/'
        if name.startswith(prefix):
            return Path.cwd() / name[len(prefix):]
        return Path(name).resolve()

    path = fixture_path(args.pop(0))
    sql = args.pop(0)
    uri = path.as_uri() + '?mode=ro' if readonly else str(path)
    with closing(sqlite3.connect(uri, uri=readonly)) as db:
        if sql.startswith(('.backup ', '.restore ')):
            other = sql.split(' ', 1)[1].strip("'")
            with closing(sqlite3.connect(fixture_path(other))) as copy:
                if sql.startswith('.backup '):
                    db.backup(copy)
                else:
                    copy.backup(db)
        else:
            for statement in filter(str.strip, sql.split(';')):
                for row in db.execute(statement):
                    print('|'.join(map(str, row)))
            db.commit()


def run():
    source = (Path(__file__).resolve().parents[1] / 'xpro.sh').read_text(encoding='utf8')

    def region(start, end):
        return source[source.index(start):source.index(end, source.index(start))]

    functions = (region('install_panel() {', '# set_setting KEY') +
                 region('local_inbound_scope() {', 'action_updates() {'))
    for prefix in ('/root/', '/etc/', '/usr/local/', '/usr/bin/'):
        functions = functions.replace(prefix, '$root' + prefix)
    # The fixture runs as an ordinary user and NTFS does not emulate Unix modes.
    if os.name == 'nt':
        functions = functions.replace('mkdir -m 700', 'mkdir')
        functions = functions.replace("""$(stat -c '%u:%a' -- "$change_dir")""", '0:700')
        functions = functions.replace("""$(stat -c '%u:%a' "$dest")""", '0:700')
    else:
        functions = functions.replace('== 0:700', '== "$(id -u):700"')
    test = r"""
set -uo pipefail
root=$(pwd -P)
export POSIX_FIXTURE=$root
mkdir -p root etc/x-ui etc/nginx etc/systemd/system usr/local/x-ui state
XUIDB=$root/etc/x-ui/db
STATE_DIR=$root/state
STATE_FILE=$STATE_DIR/state.env
NGINX_RUNTIME_UNIT=$root/etc/systemd/system/nginx.service.d/60-xpro-runtime.conf
XUI_DIR=$root/usr/local/x-ui
export XUIDB MIGRATION_SQL FAIL_MIGRATION
release_stage=
say(){ echo "$2"; }
msg_inf(){ say "$@"; }
msg_ok(){ say "$@"; }
msg_wrn(){ say "$@" >&2; }
confirml(){ return 0; }
systemctl(){
    case $1 in
        is-active|is-enabled) [[ $* == *x-ui ]] ;;
        *) printf '%s\n' "$*" >> service-actions ;;
    esac
}
restart_xui(){ systemctl restart x-ui; }
ss(){ echo 'LISTEN 0 128 127.0.0.1:12345 0.0.0.0:* xray'; }
sleep(){ :; }
if ! command -v sqlite3 >/dev/null; then
    sqlite3(){ "$TEST_PYTHON" "$SQLITE_FIXTURE" --sqlite "$@"; }
fi
export -f sqlite3 2>/dev/null || true
prepare_panel(){
    mkdir "$1/x-ui" || return 1
    cat > "$1/x-ui/x-ui" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -v ]]; then
    echo test-version
elif [[ $1 == migrate ]]; then
    sqlite3 "$XUIDB" "$MIGRATION_SQL" || exit 1
    [[ $FAIL_MIGRATION == n ]]
fi
STUB
    chmod +x "$1/x-ui/x-ui"
    echo unit > "$1/unit"
}
printf '#!/usr/bin/env bash\necho original-version\n' > "$XUI_DIR/x-ui"
chmod +x "$XUI_DIR/x-ui"
sqlite3 "$XUIDB" 'PRAGMA journal_mode=WAL; CREATE TABLE inbounds(port, enable, listen); INSERT INTO inbounds VALUES(12345,1,"127.0.0.1"); CREATE TABLE probe(value); INSERT INTO probe VALUES(1);' || exit 10
backup=$root/root/.xpro-rollback/last.sqlite
FAIL_MIGRATION=n
for value in 2 3; do
    MIGRATION_SQL="UPDATE probe SET value=$value;"
    update_panel > output 2>&1 || { cat output; exit 11; }
    grep -q '^3x-ui updated\.$' output &&
        ! grep -Eq 'rmdir:|Temporary snapshot retained' output &&
        ! compgen -G 'root/xpro-change.*' >/dev/null &&
        ! compgen -G 'usr/local/.xpro-release.*' >/dev/null || { cat output; exit 12; }
    [[ $(sqlite3 -readonly "$XUIDB" 'SELECT value FROM probe;') == "$value" &&
       $(sqlite3 -readonly "$backup" 'SELECT value FROM probe;') == "$((value-1))" &&
       $(sqlite3 -readonly "$backup" 'PRAGMA journal_mode; PRAGMA integrity_check;') == $'delete\nok' &&
       ! -e $backup-wal && ! -e $backup-shm ]] || exit 13
done
grep -qx 'restart x-ui' service-actions || exit 14

# A failure after a real SQLite write must restore the pre-update DB and unit.
echo installed-unit > etc/systemd/system/x-ui.service
FAIL_MIGRATION=y
MIGRATION_SQL='UPDATE probe SET value=99;'
if update_panel > output 2>&1; then exit 15; fi
grep -q 'Configuration rollback completed' output &&
    grep -qx installed-unit etc/systemd/system/x-ui.service &&
    [[ $(sqlite3 -readonly "$XUIDB" 'SELECT value FROM probe;') == 3 &&
       $(sqlite3 -readonly "$backup" 'SELECT value FROM probe;') == 2 ]] &&
    ! compgen -G 'root/xpro-change.*' >/dev/null || { cat output; exit 16; }

# Unknown content and reinstall archives must survive success cleanup.
(begin_change inbound || exit 1; touch "$change_dir/.keep"; exit 0) > output 2>&1 || exit 17
grep -q 'Temporary snapshot retained' output || exit 18
for leftover in root/xpro-change.*/.keep; do [[ -f $leftover ]] || exit 19; done
(begin_change release || exit 1; mkdir "$change_dir/old-data" && touch "$change_dir/old-data/archive" || exit 1; exit 0) || exit 20
for archive in root/xpro-change.*/old-data/archive; do [[ -f $archive ]] || exit 21; done
echo 'WAL panel update, snapshot cleanup, backup rotation, rollback and retained files OK'
"""
    env = dict(os.environ, MSYS2_ENV_CONV_EXCL="POSIX_FIXTURE", TEST_PYTHON=Path(sys.executable).as_posix(),
               SQLITE_FIXTURE=Path(__file__).resolve().as_posix())
    with tempfile.TemporaryDirectory() as work:
        subprocess.run([os.environ.get('BASH_EXE', 'bash'), '--noprofile', '--norc', '-s'],
                       cwd=work, input=(functions + test).encode(), env=env, check=True)


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == '--sqlite':
        sqlite_command(sys.argv[2:])
    else:
        run()
