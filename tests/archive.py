"""Check staged 3x-ui layout and reject a wrong CPU, duplicate or unsafe entry."""
import io
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

src=(Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
code=src.split("<<'ARCHIVE' || return 1\n")[1].split('\nARCHIVE')[0]
def check(path, arch):
    return subprocess.run([sys.executable,'-c',code,str(path),arch],capture_output=True)

archive=Path(sys.argv[1])
assert check(archive,'amd64').returncode == 0
assert check(archive,'arm64').returncode != 0
with tempfile.TemporaryDirectory() as work:
    for name in ('x-ui/../outside','/absolute','x-ui/x-ui'):
        path=Path(work)/'fixture.tar.gz'
        with tarfile.open(path,'w:gz') as out:
            for filename in ('x-ui/x-ui','x-ui/bin/xray-linux-amd64',name):
                binary=bytearray(20)
                binary[:4]=b'\x7fELF'
                binary[18]=62
                member=tarfile.TarInfo(filename)
                member.size=len(binary)
                out.addfile(member,io.BytesIO(binary))
        assert check(path,'amd64').returncode != 0
print('Official amd64 layout accepted, wrong architecture and unsafe members rejected')
