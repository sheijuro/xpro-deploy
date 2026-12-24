"""Check the real Dashboard publication prologue with offline download fixtures."""
import os
from pathlib import Path
import subprocess
import tempfile
import sys

src = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
fragment = src[src.index("dash_publish() ("):src.index("    dash_backend || return 1",src.index("dash_publish() ("))]
script = fragment + r'''
)
set -uo pipefail
DASH_ROOT=$PWD/root
curl() { cp "$fixture" "${!#}"; }
fixture=wrong
echo broken > wrong
if dash_publish site; then exit 1; fi
asset="$DASH_ROOT/assets/echarts-5.6.0.min.js"
[[ ! -e $asset ]] || exit 2
fixture=good
dash_publish site && cmp "$asset" good || exit 3
fixture=wrong
dash_publish site && cmp "$asset" good || exit 4
echo damaged > "$asset"
if dash_publish site; then exit 5; fi
fixture=good
dash_publish site && cmp "$asset" good || exit 6
'''
with tempfile.TemporaryDirectory() as work:
    (Path(work)/'good').write_bytes(Path(sys.argv[1]).read_bytes())
    result=subprocess.run([os.environ.get('BASH_EXE','bash'),'--noprofile','--norc','-s'],
                          cwd=work,input=script.encode(),stderr=subprocess.PIPE,check=True)
    assert not result.stderr, result.stderr
print('Dashboard absent, cached, damaged and invalid asset checks OK')
