import contextlib
import os
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest


SOURCE = (Path(__file__).resolve().parents[1] / 'xpro.sh').read_text(encoding='utf8')
LOCK_CODE = SOURCE.split('LOCK_FILE="/run/xpro.lock"\n',1)[1].split(
    '# Меню интерактивное:',1)[0]
DRIVER = r'''
set -uo pipefail
LOCK_FILE=$1
mode=$2
xray_recorder_pid=""
msg_inf() { printf '%s\n' "$2"; }
die() { printf '%s\n' "$2" >&2; exit 1; }
acquire_lock
session_signals
case "$mode" in
    ready)
        printf 'READY\n'
        IFS= read -r line || :
        ;;
    record)
        xray_diagnostics() {
            [[ ! -e /proc/$BASHPID/fd/9 ]] || exit 98
            exec python3 -c 'import time; print("RECORDER", flush=True); time.sleep(60)'
        }
        record_memory_history
        printf 'MENU\n'
        IFS= read -r line || :
        ;;
    transaction)
        (
            [[ /proc/$BASHPID/fd/9 -ef "$LOCK_FILE" ]] || exit 97
            trap 'printf "ROLLBACK\n"; IFS= read -r line; exit 129' HUP
            printf 'TRANSACTION\n'
            IFS= read -r line || :
        )
        ;;
esac
'''


@unittest.skipUnless(sys.platform == 'linux' and shutil.which('flock'), 'Linux flock and signals')
class SessionLock(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.lock = Path(self.tmp.name) / 'xpro.lock'
        self.script = Path(self.tmp.name) / 'fixture.sh'
        self.script.write_text(LOCK_CODE + DRIVER, encoding='utf8')

    def command(self, mode):
        return ['bash', str(self.script), str(self.lock), mode]

    @contextlib.contextmanager
    def owner(self, mode):
        process = subprocess.Popen(self.command(mode),stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE,start_new_session=True,bufsize=0)
        try:
            yield process
        finally:
            # The entire group belongs to this disposable fixture.
            with contextlib.suppress(ProcessLookupError):
                os.killpg(process.pid,signal.SIGKILL)
            process.communicate(timeout=5)

    def line(self, process, expected):
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout,selectors.EVENT_READ)
            self.assertTrue(selector.select(5), f'Missing {expected!r}')
        self.assertEqual(process.stdout.readline().strip(), expected)

    def contender(self):
        return subprocess.run(self.command('check'),capture_output=True,timeout=5,text=True)

    def assert_busy(self, process):
        result = self.contender()
        self.assertEqual(result.returncode,1)
        self.assertIn(f'Owner: PID {process.pid}',result.stderr)
        self.assertRegex(result.stderr,r'started \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z')

    def test_idle_eof_and_signals_reuse_same_inode(self):
        inode = None
        for sig, status in [(None,0),(signal.SIGHUP,129),(signal.SIGTERM,143),(signal.SIGINT,130)]:
            with self.subTest(signal=sig), self.owner('ready') as process:
                self.line(process,b'READY')
                self.assert_busy(process)
                inode = inode or self.lock.stat().st_ino
                if sig is None:
                    process.stdin.close()
                    process.stdin = None
                else:
                    process.send_signal(sig)
                self.assertEqual(process.wait(timeout=5),status)
                self.assertEqual(self.contender().returncode,0)
                self.assertEqual(self.lock.stat().st_ino,inode)

    def test_interrupt_returns_from_recording_and_hangup_releases(self):
        for sig in (signal.SIGINT,signal.SIGHUP,signal.SIGTERM):
            with self.subTest(signal=sig), self.owner('record') as process:
                self.line(process,b'RECORDER')
                self.assert_busy(process)
                process.send_signal(sig)
                if sig == signal.SIGINT:
                    self.line(process,b'MENU')
                    self.assert_busy(process)
                    process.stdin.close()
                    process.stdin = None
                self.assertEqual(process.wait(timeout=5),0 if sig == signal.SIGINT else 128+sig)
                self.assertEqual(self.contender().returncode,0)

    def test_hangup_keeps_the_lock_during_rollback(self):
        with self.owner('transaction') as process:
            self.line(process,b'TRANSACTION')
            os.killpg(process.pid,signal.SIGHUP)
            self.line(process,b'ROLLBACK')
            self.assert_busy(process)
            process.stdin.write(b'done\n')
            self.assertEqual(process.wait(timeout=5),129)
            self.assertEqual(self.contender().returncode,0)

    def test_legacy_or_stale_owner_metadata_is_not_trusted(self):
        with self.lock.open('w') as legacy:
            import fcntl
            fcntl.flock(legacy,fcntl.LOCK_EX)
            legacy.write(f'{os.getpid()} 1 2000-01-01T00:00:00Z\n')
            legacy.flush()
            result = self.contender()
            self.assertEqual(result.returncode,1)
            self.assertIn('Owner PID could not be verified.',result.stderr)
        self.assertEqual(self.contender().returncode,0)
