"""Offline tests for both update channels. No root, service calls or installed files."""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

src = (Path(__file__).resolve().parents[1] / 'xpro.sh').read_text(encoding='utf8')
functions = src[src.index('xpro_get() {'):src.index('main_menu() {')]
functions += src[src.index('confirm_danger() {'):src.index('# has_table')]
if os.name == 'nt':
    functions = functions.replace('python3 - ', 'python - ')
for prefix in ('/etc/nginx', '/etc/fail2ban', '/etc/systemd', '/root/xpro-downgrade'):
    functions = functions.replace(prefix, '$PWD' + prefix)

setup = r'''
set -uo pipefail
XPRO_BIN=$PWD/xpro
STATE_DIR=$PWD/state
STATE_FILE=$STATE_DIR/state.env
XUIDB=$PWD/mock.db
NGINX_RUNTIME_UNIT=$PWD/runtime
F2B_JAIL_LOCAL=$PWD/jail
L(){ echo "$2"; }
msg_inf(){ echo "$2"; }
msg_wrn(){ echo "$2"; }
confirml(){ [[ $reply == y ]]; }
load_state(){ ADMIN_MODE=standard; F2B_PATH=""; }
admin_config_valid(){ [[ $fail != config ]]; }
backup_db(){ [[ $fail != backup ]] && cp "$XUIDB" "$1"; }
xpro_get(){
    [[ $fail != offline ]] || return 2
    case "$1" in
        */releases/latest) cp release.json "$2" ;;
        */contents/xpro.sh?ref=main) cp main.json "$2" ;;
        */releases/download/v1.7.2/xpro.sh) cp asset "$2" ;;
        *) return 1 ;;
    esac
}
'''
def script(version, text=''):
    return (f'#!/bin/bash\nXPRO_VERSION="{version}"\nSTATE_VARS=(MAIN_DOMAIN PANEL_PORT PANEL_PATH SUB_PORT SUB_PATH GEOIP_ENABLED PORT80_MODE ADMIN_MODE)\n{text}\n').encode()

def main(data):
    return dict(type='file', path='xpro.sh', size=len(data), encoding='base64',
                content=base64.b64encode(data).decode(),
                sha=hashlib.sha1(b'blob %d\0' % len(data)+data).hexdigest())

def release(data):
    return dict(tag_name='v1.7.2', draft=False, prerelease=False, assets=[
        dict(name='xpro.sh', state='uploaded', size=len(data),
             digest='sha256:'+hashlib.sha256(data).hexdigest())])

def run(code):
    result = subprocess.run([os.environ.get('BASH_EXE','bash'),'--noprofile','--norc','-s'],
                            cwd=root, input=(functions+setup+code).encode(),capture_output=True,timeout=60)
    if result.returncode:
        raise AssertionError((result.returncode,result.stdout.decode(),result.stderr.decode()))

with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    stable = script('1.7.2')
    newer = script('1.8.0')
    patch = script('1.7.2','# patch')
    def fixtures(asset=stable, branch=newer, metadata=None, entry=None):
        (root/'asset').write_bytes(asset)
        (root/'main.json').write_text(json.dumps(entry or main(branch)))
        (root/'release.json').write_text(json.dumps(metadata or release(asset)))
    fixtures()
    (root/'root').mkdir()
    (root/'xpro').write_bytes(stable)
    (root/'newer').write_bytes(newer)
    run(r'''
fail=none
reply=y
install_xpro_update release || exit 1
[[ ! -e xpro.bak ]] || exit 2
install_xpro_update main
[[ $? == 10 ]] && cmp xpro newer && cmp xpro.bak asset || exit 3
install_xpro_update release <<<y || exit 4
cmp xpro newer || exit 5
mkdir state
printf 'MAIN_DOMAIN=a\nPANEL_PORT=1\nPANEL_PATH=p\nSUB_PORT=2\nSUB_PATH=s\nGEOIP_ENABLED=n\nPORT80_MODE=open\n' > "$STATE_FILE"
echo data > mock.db
for fail in config backup offline; do
    if install_xpro_update release <<<yes; then exit 6; fi
    cmp xpro newer || exit 7
done
fail=none
cp "$STATE_FILE" old
echo FUTURE_FEATURE=y >> "$STATE_FILE"
if install_xpro_update release <<<yes; then exit 8; fi
cmp xpro newer || exit 9
cp old "$STATE_FILE"
install_xpro_update release <<<yes
[[ $? == 10 ]] && cmp xpro asset && cmp newer xpro.bak || exit 10
find root -name x-ui.sqlite | grep -q . || exit 11
find root -name state.env | grep -q . || exit 12
''')
    fixtures(branch=patch)
    run(r'''
fail=none
reply=n
check_update candidate main && [[ $UPDATE_KIND == patch ]] || exit 13
install_xpro_update main && cmp xpro asset || exit 14
reply=y
install_xpro_update main
[[ $? == 10 ]] && grep -q patch xpro && cmp asset xpro.bak || exit 15
confirml(){ echo changed >> "$candidate"; }
if install_xpro_update release; then exit 16; fi
grep -q patch xpro || exit 17
''')
    fixtures(branch=script('1.6.0'))
    run('fail=none; reply=y; install_xpro_update main <<<yes && grep -q patch xpro || exit 18')
    for channel,kw in [
        ('release',dict(asset=stable[:-1],metadata=release(stable))),
        ('release',dict(metadata=release(stable)|dict(prerelease=True))),
        ('release',dict(asset=newer)), ('release',dict(asset=script('1.7.2','if'))),
        ('release',dict(asset=stable.replace(b'bash',b'BASH'),metadata=release(stable))),
        ('main',dict(entry=main(newer)|dict(sha='0'*40))),
        ('main',dict(entry=main(newer)|dict(content='!'))),
    ]:
        fixtures(**kw)
        run('fail=none; reply=y; if install_xpro_update '+channel+' <<<yes; then exit 19; fi\ngrep -q patch xpro || exit 20')
    run(r'''
install_xpro_update(){ echo "$1" > choice; }
action_update <<<"" && grep -qx release choice || exit 21
action_update <<<2 && grep -qx main choice || exit 22
if compgen -G '.xpro-update.*' >/dev/null; then exit 23; fi
''')
print('Channel selection, update, patch, downgrade, backup, rejection and integrity checks OK')
