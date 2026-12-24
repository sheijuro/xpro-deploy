"""Run on a disposable Linux CI runner as root. No system service configuration."""
import json
import os
from pathlib import Path
import secrets
import signal
import subprocess as sp
import tempfile
import time

source = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text()
assert os.geteuid()==0
with tempfile.TemporaryDirectory() as folder:
    root=Path(folder)
    (root/"logs").mkdir()
    root.chmod(0o755)
    key=secrets.token_hex(32)
    auth=root/'auth'
    sp.run(['htpasswd','-i','-B','-C','10','-c',auth,'test'],input=b'test-only-password\n',check=True)
    auth.chmod(0o644)
    (root/'index.html').write_text('test')
    backend=source.split("<<'DASH_PY' || return 1\n")[1].split('\nDASH_PY')[0]
    backend=backend.replace('/run/xpro-dashboard/api.sock',folder+'/api.sock').replace('/etc/nginx/.htpasswd-f2b',str(auth))
    backend=backend.replace("pwd.getpwnam('xpro-dash')","pwd.getpwnam('nobody')").replace('/usr/bin/fail2ban-client','/bin/false')
    backend=backend.replace('file:/var/lib/fail2ban/fail2ban.sqlite3','file:'+folder+'/absent')
    (root/'api.py').write_text(backend)
    template=source.split('cat > "$tmp/nginx" <<EOF\n')[1].split('\nEOF')[0]
    text=sp.check_output(['bash','-eu','-c','cat <<EOF\n'+template+'\nEOF\n'],
             env=dict(os.environ,DASH_SOCKET=folder+'/web.sock',DASH_ROOT=folder,DASH_HTPASSWD=str(auth),
                      key=key,dash_hash='map_hash_bucket_size 128;'),text=True)
    text=text.replace('/run/xpro-dashboard/api.sock',folder+'/api.sock').replace('/var/log/nginx/f2b-dash.error.log',folder+'/error.log')
    conf=root/'nginx.conf'
    conf.write_text('user www-data;\npid '+folder+'/pid;\nevents {}\nhttp {\n'+text+'\n}\n')
    nginx=['nginx','-p',folder,'-c',str(conf)]
    sp.run(nginx+['-t'],check=True)
    api=sp.Popen(['python3','-IB',str(root/'api.py')],env=dict(os.environ,XPRO_KEY=key),start_new_session=True)
    web=None
    try:
        web=sp.Popen(nginx+['-g','daemon off;'])
        for _ in range(1200):
            if all((root/name).is_socket() for name in ('api.sock','web.sock')):
                break
            time.sleep(.05)
        def request(path,code,*args,via='web'):
            r=sp.check_output(['curl','--max-time','6','--unix-socket',folder+'/'+via+'.sock','-sS',
                               '-H','X-Real-IP: 192.0.2.1','-H','X-Requested-With: XMLHttpRequest',
                               '-H','Origin: https://localhost','-w','\n%{http_code}',*args,'http://localhost/'+path],text=True)
            body,status=r.rsplit('\n',1)
            assert int(status)==code,(path,status,code)
            return body
        request('',200)
        request('api/summary',403,via='api')
        request('api/summary',403,'-H','X-Xpro-User: forged')
        request('api/login',403,'-d','','-H','X-Xpro-User: forged')
        request('api/login',403,'-d','','-u','test:wrong')
        token=json.loads(request('api/login',200,'-d','','-u','test:test-only-password'))['token']
        opts=['-H','X-Xpro-Session: '+token]
        request('api/summary',200,*opts)
        request('api/logout',200,'-d','',*opts)
        request('api/summary',403,*opts)
        request('api/debug',404)
        for _ in range(2):
            request('api/login',403,'-d','')
        request('api/login',429,'-d','')
        if api.poll() is None:
            os.killpg(api.pid,signal.SIGTERM)
            api.wait(timeout=5)
        request('',200)
        request('api/summary',502)
        # Emulate systemd removing the old API RuntimeDirectory after service exit.
        (root/'api.sock').unlink()
        api=sp.Popen(['python3','-IB',str(root/'api.py')],
                     env=dict(os.environ,XPRO_KEY=key),start_new_session=True)
        for _ in range(1200):
            if (root/'api.sock').is_socket():
                break
            time.sleep(.05)
        request('api/summary',403,*opts)
    finally:
        if web:
            web.terminate()
            web.wait(timeout=5)
        if api.poll() is None:
            os.killpg(api.pid,signal.SIGTERM)
            api.wait(timeout=5)
