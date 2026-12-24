"""Pass GeoIP2-Country-Test.mmdb as argv[1]. Requires maxminddb."""
from pathlib import Path
import subprocess, sys, tempfile

script=(Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
code=script.split('validate_mmdb() {',1)[1].split("<<'PY'\n",1)[1].split('\nPY\n',1)[0]
fixture=Path(sys.argv[1])
with tempfile.TemporaryDirectory() as work:
    bad=Path(work)/'truncated.mmdb'
    bad.write_bytes(fixture.read_bytes()[:256])
    subprocess.run([sys.executable,'-c',code,str(fixture)],check=True)
    result=subprocess.run([sys.executable,'-c',code,str(bad)],capture_output=True)
    assert result.returncode != 0
    print('Country MMDB accepted, truncated MMDB rejected')
