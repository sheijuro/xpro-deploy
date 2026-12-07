import contextlib
import io
import json
import os
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch
from test_dashboard import script


class Diagnostics(unittest.TestCase):
    def setUp(self):
        self.d=types.ModuleType('diag')
        exec(script.split("<<'XRAY_DIAG'\n")[1].split('\nXRAY_DIAG')[0], self.d.__dict__)
        self.report={'system_kB':{'MemTotal':1048576,'MemAvailable':524288,'SwapTotal':0,'SwapFree':0},
                     'config':{},'oom_lines':0,'xray_error_lines':None,
                     'processes':[dict(service='xray',pid=42,uptime_s=90061,VmRSS=44088,Pss=44080,
                                       Anonymous=14172,VmSwap=0,Threads=7,fd=11,TCP=6,UDP=0,
                                       tcp_states={'LISTEN':3,'ESTABLISHED':3},version='26.11.9'),
                                  dict(service='nginx',VmRSS=2048,Pss=1024),
                                  dict(service='nginx',VmRSS=3072,Pss=None),
                                  dict(service='dashboard',VmRSS=128,Pss=64)]}

    def test_display(self):
        before=json.dumps(self.report)
        for lang,head,unit in [('ru','Безопасность маршрутизации','МиБ'),('en','Routing security','MiB')]:
            self.d.LANG=lang
            with contextlib.redirect_stdout(io.StringIO()) as out:
                self.d.render(self.report)
            text=out.getvalue()
            self.assertIn(head,text)
            self.assertIn('43.055 '+unit,text)
            self.assertIn('43.047 '+unit,text)
            self.assertIn('01:01:01',text)
            self.assertNotIn('"processes"',text)
            self.assertRegex(text,r'Nginx\s+2\s+5.000 '+unit+r'\s+—')
            self.assertRegex(text,r'CLOSE_WAIT\s+0')
            self.assertEqual(json.dumps(self.report),before)
        self.assertIsNone(self.d.total([], 'Pss'))
        self.assertEqual(self.d.memory(None),'—')

    def test_history_preview(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'history'
            path.write_text('\n'.join(json.dumps(dict(self.report,timestamp=1800000000+i)) for i in range(20))+'\nbroken\n')
            with contextlib.redirect_stdout(io.StringIO()) as out:
                self.d.view_history(path)
            self.assertEqual(out.getvalue().split('Последние замеры Xray',1)[1].count('43.055'),12)

    def test_history_separates_restarts_and_config_changes(self):
        samples = []
        for offset, start, config, rss in [(0,2,1,1024),(300,2,1,2048),
                                           (600,9,1,4096),(900,9,2,8192)]:
            samples.append(dict(self.report, timestamp=1800000000+offset, boot_time=1,
                                config_generation=config, oom_kills=0,
                                processes=[dict(self.report['processes'][0],start_ticks=start,VmRSS=rss)]))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'history'
            path.write_text('\n'.join(map(json.dumps,samples)),encoding='utf8')
            series = self.d.history_series(path)
        self.assertEqual([len(rows) for _,rows in series], [2,1,1])
        first,last = series[0][1]
        self.assertEqual(self.d.history_delta(first,last,'VmRSS','MiB',1024,True), '+1.00 MiB (+100.0%)')

    def test_export_allowlist(self):
        with tempfile.TemporaryDirectory() as folder:
            root=self.d.BASE=self.d.PROC=Path(folder)
            secrets=['192.0.2.7','https://example.com/NOTPUBLIC','11111111-1111-1111-1111-111111111111',
                     'REALITY_CANARY','TOKEN_CANARY','PASSWORD_CANARY']
            (root/'config.json').write_text(json.dumps({'inbounds':[{'settings':{'clients':[{'id':secrets[2]}]},
                  'streamSettings':{'realitySettings':{'privateKey':secrets[3]}}}],'private':secrets}))
            (root/'uptime').write_text('111 0')
            (root/'meminfo').write_text('MemTotal: 1024 kB\n')
            p=root/'125'
            p.mkdir()
            (p/'comm').write_text('python3')
            (p/'cgroup').write_text('0::/system.slice/xpro-dashboard.service\n')
            (p/'stat').write_text('125 (python3) '+'0 '*20)
            (p/'status').write_text('VmRSS: 128 kB\n')
            (p/'fd').mkdir()
            with patch.object(self.d.os,'sysconf',return_value=100,create=True),patch.object(self.d,'command',return_value='xray error timeout '+' '.join(secrets)):
                report=self.d.snapshot()
            self.assertEqual(report['processes'][0]['service'],'dashboard')
            self.assertEqual(report['recent_xray_errors'],['timeout'])
            for secret in secrets:
                self.assertNotIn(secret,json.dumps(report))

    def test_write_json_report(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()) as out:
            # Keep the original constructor because the diagnostics shares this module.
            new_file=tempfile.NamedTemporaryFile
            def create_in_fixture(**kwargs):
                self.assertEqual(kwargs.pop('dir'),'/root')
                return new_file(dir=folder,**kwargs)

            with patch.object(self.d.sys,'argv',['-','y','snapshot','en']), patch.object(self.d,'snapshot',return_value=self.report), patch.object(self.d.tempfile,'NamedTemporaryFile',side_effect=create_in_fixture):
                self.d.run()
            report,=Path(folder).glob('xpro-*.json')
            self.assertEqual(json.loads(report.read_text(encoding='utf8')),self.report)
            self.assertIn(str(report),out.getvalue())
            if os.name=='posix':
                self.assertEqual(report.stat().st_mode & 0o777,0o600)

    def test_history_progress(self):
        for lang,label in [('ru','Следующий замер'),('en','Next sample')]:
            self.d.LANG=lang
            with contextlib.redirect_stdout(io.StringIO()) as out, patch.object(self.d.time,'monotonic',return_value=135), patch.object(self.d.os,'get_terminal_size',return_value=os.terminal_size((80,24))):
                with patch.object(out,'fileno',return_value=1):
                    self.d.history_progress(1,0,300,True)
            self.assertEqual(out.getvalue().count('\n'),0)
            self.assertTrue(out.getvalue().startswith('\r\x1b[2K'))
            self.assertIn('00:02:15',out.getvalue())
            self.assertIn(f'{label}: 02:45',out.getvalue())

    def test_history_cadence_and_interrupt(self):
        clock=0.0
        starts=[]
        sleeps=[]

        def now():
            return clock

        def sleep(seconds):
            nonlocal clock
            sleeps.append(seconds)
            clock+=seconds
            if clock>=11:
                raise KeyboardInterrupt

        def sample(*,light):
            nonlocal clock
            self.assertTrue(light)
            starts.append(clock)
            clock+=2
            return {'timestamp':clock}

        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()) as out:
            path=Path(folder)/'history'
            with patch.object(self.d.time,'monotonic',now), patch.object(self.d.time,'sleep',sleep), patch.object(self.d,'snapshot',sample), patch.object(out,'isatty',return_value=True), patch.object(out,'fileno',return_value=1), patch.object(self.d.os,'get_terminal_size',return_value=os.terminal_size((80,24))), patch.dict(os.environ,TERM='xterm'):
                with path.open("wb",buffering=0) as stream, self.assertRaises(KeyboardInterrupt):
                    self.d.record_samples(stream,path,limit=4096,samples=6,interval=4)
            self.assertEqual(starts,[0,4,8])
            self.assertEqual(sleeps,[1,1,1,1,1])
            self.assertEqual([json.loads(line)['timestamp'] for line in path.read_text().splitlines()],[2,6,10])
            self.assertTrue(out.getvalue().endswith('\n'))

    def test_unknown_socket_table(self):
        with tempfile.TemporaryDirectory() as folder:
            counts=self.d.sockets(Path(folder),[])
            self.assertIsNone(counts['TCP'])
            self.assertIsNone(counts['UDP'])
