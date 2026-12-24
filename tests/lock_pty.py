"""Linux PTY regression. Uses an isolated lock and never starts the installer."""
import os, signal, subprocess, pty, tempfile, time, fcntl, termios
from pathlib import Path

src = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
pre = src[src.index('acquire_lock() {'):src.index('    # Обновляем созданные предыдущими')]
stub = '''
    nohup sleep 120 </dev/null >/dev/null 2>&1 &
    echo $! > child
    read -r answer || exit 0
}
die() { echo "$2"; exit 1; }
LOCK_FILE=$PWD/test.lock
acquire_lock
'''
def tty():
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)

def test(action):
    with tempfile.TemporaryDirectory() as d:
        path = Path(d)
        master, slave = pty.openpty()
        code = pre + stub + ('run_cli' if action == 'baseline' else src.strip().splitlines()[-1])
        p = subprocess.Popen(['bash','-c',code],stdin=slave,stdout=slave,stderr=slave,cwd=d,preexec_fn=tty)
        os.close(slave)
        child = None
        try:
            for _ in range(500):
                if (path/'child').exists() and (path/'child').stat().st_size:
                    child = int((path/'child').read_text())
                    if Path('/proc/%s/comm'%child).read_text().strip() == 'sleep':
                        break
                time.sleep(.01)
            else:
                raise RuntimeError('missing child')
            lock = path/'test.lock'
            def busy():
                with lock.open('a') as f:
                    try:
                        fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
                    except BlockingIOError:
                        return True
                return False
            assert busy()
            probe = subprocess.run(['bash','-c',pre+stub],cwd=d,capture_output=True,text=True)
            assert probe.returncode == 1 and str(p.pid) in probe.stdout, probe
            if action == 'hangup':
                os.close(master)
                master = None
            elif action == 'EOF':
                os.write(master,b'\x04')
            else:
                p.send_signal(signal.SIGKILL if action == 'baseline' else action)
            p.wait(timeout=5)
            assert Path("/proc/%s/comm"%child).read_text().strip() == "sleep"
            assert busy() == (action == 'baseline'), action
            print('PASS',action,flush=True)
        finally:
            if p.poll() is None:
                p.kill()
                p.wait()
            if child:
                try:
                    os.kill(child,signal.SIGKILL)
                except ProcessLookupError:
                    pass
            if master is not None:
                os.close(master)

for case in ('baseline','hangup','EOF',signal.SIGHUP,signal.SIGINT,signal.SIGTERM,signal.SIGKILL):
    test(case)

# Kill only the outer shell during a shell transaction's EXIT cleanup.
with tempfile.TemporaryDirectory() as d:
    code = pre + '''
    (
        trap 'trap "" HUP INT TERM; echo restoring > phase; while [[ ! -e release ]]; do sleep .02; done' EXIT
        exit 1
    )
}
die() { exit 1; }
LOCK_FILE=$PWD/test.lock
acquire_lock
''' + src.strip().splitlines()[-1]
    path = Path(d)
    p = subprocess.Popen(['bash','-c',code],cwd=d)
    try:
        for _ in range(500):
            if (path/'phase').exists():
                break
            time.sleep(.01)
        assert (path/'phase').exists()
        p.kill()
        p.wait()
        with (path/'test.lock').open('a') as lock:
            try:
                fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                raise AssertionError('rollback was not isolated')
            (path/'release').touch()
            for _ in range(500):
                try:
                    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    time.sleep(.01)
            else:
                raise AssertionError('rollback did not release')
    finally:
        (path/'release').touch()
        p.wait(timeout=5)
    print('PASS rollback')
