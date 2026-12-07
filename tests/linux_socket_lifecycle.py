"""Exercise nginx and systemd on a disposable Linux CI runner as root."""
import errno
import grp
import os
from pathlib import Path
import socket
import subprocess as sp
import tempfile
import time

assert os.geteuid() == 0
source = (Path(__file__).resolve().parents[1] / 'xpro.sh').read_text(encoding='utf8')
template = source.split("nginx_runtime_unit() {\n    cat <<'UNIT'\n", 1)[1].split('\nUNIT', 1)[0]
with tempfile.TemporaryDirectory(prefix='xpro-nginx-') as name:
    root = Path(name)
    root.chmod(0o755)
    unit = root.name + '.service'
    runtime = Path('/run') / root.name
    gateway = runtime / 'gateway/http.sock'
    admin = runtime / 'ssh/admin.sock'
    legacy = root / 'legacy.sock'
    conf = root / 'nginx.conf'
    args = ['/usr/sbin/nginx', '-c', str(conf)]
    test = args + ['-t']
    address = '127.0.0.123'
    def config(web, *, ssh=False):
        private = f'server {{ listen unix:{admin}; return 200; }}' if ssh else ''
        conf.write_text(f"""user www-data;
pid {root}/pid;
error_log {root}/error.log;
events {{}}
http {{
    access_log off;
    server {{
        listen {address}:443;
        location / {{ return 200; }}
        location /dashboard/ {{ proxy_pass http://unix:{web}:/; }}
    }}
    server {{
        listen unix:{web};
        location / {{ return 200; }}
        location /api/ {{ proxy_pass http://unix:{runtime}/absent.sock:; }}
    }}
    {private}
}}
""")
    def status(path, expected):
        for _ in range(40):
            reply = sp.run(['curl', '--noproxy', '*', '--max-time', '1', '-s',
                            '-o', '/dev/null', '-w', '%{http_code}',
                            f'http://{address}:443{path}'], capture_output=True, text=True)
            if reply.stdout == str(expected):
                return
            time.sleep(.1)
        raise AssertionError((path, expected, reply.stdout))
    def systemctl(*options, check=True):
        return sp.run(['systemctl', *options], check=check)

    # Model both a live owner and the filesystem node left when it exits.
    config(legacy)
    with socket.socket(socket.AF_UNIX) as owner:
        owner.bind(str(legacy))
        owner.listen()
        inode = legacy.stat().st_ino
        sp.run(test, check=True)
        assert sp.run(args + ['-g', 'daemon off;'], timeout=10).returncode != 0
        assert legacy.stat().st_ino == inode
        with socket.socket(socket.AF_UNIX) as client:
            client.connect(str(legacy))
    with socket.socket(socket.AF_UNIX) as client:
        try:
            client.connect(str(legacy))
        except OSError as exc:
            assert exc.errno == errno.ECONNREFUSED
        else:
            raise AssertionError('stale node still has a listener')
    sp.run(test, check=True)
    assert sp.run(args + ['-g', 'daemon off;'], timeout=10).returncode != 0

    config(gateway, ssh=True)
    unitfile = Path('/run/systemd/system') / unit
    rendered = template.replace('xpro-nginx', root.name)
    rendered = rendered.replace("-t -q -g 'daemon on; master_process on;'", f'-t -q -c {conf}')
    unitfile.write_text(rendered + f'\nExecStart=/usr/sbin/nginx -c {conf} -g "daemon off;"\n'
                        'ExecReload=/bin/kill -HUP $MAINPID\n')
    try:
        systemctl('daemon-reload')
        assert not runtime.exists()
        systemctl('start', unit)
        def verify():
            # The fixture runs nginx in the foreground with systemd's default
            # Type=simple. A completed start can precede either Unix bind.
            for _ in range(40):
                if gateway.is_socket() and admin.is_socket():
                    break
                time.sleep(.1)
            else:
                systemctl('status', '--no-pager', unit, check=False)
                raise AssertionError(f'Unix listeners unavailable: gateway={gateway.is_socket()}, admin={admin.is_socket()}')
            systemctl('is-active', '--quiet', unit)
            for path, mode in ((gateway.parent, 0o750), (admin.parent, 0o700)):
                assert path.stat().st_mode & 0o777 == mode
                assert path.stat().st_uid == 0
            assert gateway.parent.stat().st_gid == grp.getgrnam('www-data').gr_gid
            assert admin.parent.stat().st_gid == 0
            assert gateway.is_socket() and admin.is_socket()
            denied = sp.run(['runuser', '-u', 'nobody', '--', 'curl', '--max-time', '1',
                             '--unix-socket', str(gateway), '-fsS', 'http://localhost/'],
                            capture_output=True)
            assert denied.returncode != 0
            status('/', 200)
            status('/dashboard/', 200)
            status('/dashboard/api/', 502)
            assert legacy.stat().st_ino == inode
        verify()
        gateway.parent.chmod(0o700)
        status('/dashboard/', 502)
        status('/', 200)
        systemctl('restart', unit)
        verify()
        for verb in ('start', 'reload', 'restart'):
            systemctl(verb, unit)
            verify()
        systemctl('stop', unit)
        assert not runtime.exists()
        systemctl('start', unit)
        verify()
        systemctl('kill', '--signal=SIGKILL', unit)
        for _ in range(40):
            if not runtime.exists():
                break
            time.sleep(.1)
        assert not runtime.exists()
        systemctl('start', unit)
        verify()
    finally:
        systemctl('stop', unit, check=False)
        unitfile.unlink(missing_ok=True)
        systemctl('daemon-reload')
print('Live/stale bind, managed start/reload/restart/kill and upstream outage checks passed')
