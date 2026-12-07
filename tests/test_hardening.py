import io
import json
import os
from pathlib import Path
import socket
import sqlite3
import sys
import tempfile
import threading
import types
import unittest
from unittest.mock import patch

from test_dashboard import api, script


class Hardening(unittest.TestCase):
    def test_framing(self):
        server = api.ThreadingHTTPServer(('127.0.0.1',0),api.API)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        for header in ('Content-Length: 0\r\nContent-Length: 0','Content-Length: +0',
                       'Transfer-Encoding: chunked','Host: attacker','Content-Length: 1025',
                       'Origin: https://one\r\nOrigin: https://two','X-Xpro-Session: a\r\nX-Xpro-Session: b'):
            with socket.create_connection(server.server_address,timeout=3) as conn:
                conn.sendall(('POST /api/login HTTP/1.1\r\nHost: example\r\n'+header+'\r\n\r\n').encode())
                self.assertTrue(conn.recv(1024).startswith(b'HTTP/1.1 400'),header)

    def test_broker_scope(self):
        api.REQUESTS.clear()
        rows = [['shell',None],['unban',{'ip':'--help','jail':'sshd'}],
                ['unban',{'ip':'192.0.2.1','jail':'unknown'}],['unban',{'ip':'192.0.2.1','jail':'sshd'}]]
        buf = io.BytesIO(b''.join(json.dumps(x).encode()+b'\n' for x in rows))
        replies=[]
        with patch.object(api,'jails',return_value=['sshd']),patch.object(api,'client',return_value='1') as client:
            api.broker(buf,replies.append)
            self.assertEqual([json.loads(x) for x in replies],[400,400,400,200])
            client.assert_called_once_with('set','sshd','unbanip','192.0.2.1')

    def test_cache(self):
        with patch.object(api,'CACHE',None),patch.object(api,'summary',return_value={}) as summary, \
                patch.object(api,'jails',return_value=['ssh']), patch.object(api,'client',return_value='1'):
            for _ in range(15):
                api.dispatch('summary')
            summary.assert_called_once()
            api.dispatch('unban',dict(ip='192.0.2.1',jail='ssh'))
            api.dispatch('summary')
            self.assertEqual(summary.call_count,2)

    def test_history_batches(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'b.db'
            db=sqlite3.connect(path)
            db.execute('CREATE TABLE bans(jail,ip,timeofban,data)')
            pairs=[('ssh',str(i)) for i in range(1501)]
            db.executemany("INSERT INTO bans VALUES(?,?,50,'{}')",pairs)
            db.execute("""INSERT INTO bans VALUES('ssh','1500',100,'{"failures":7}')""")
            db.commit()
            db.close()
            hours,count,details=api.history(101,pairs,path.as_uri()+'?mode=ro')
            self.assertEqual((sum(hours),count,len(details),details[pairs[-1]]),(1502,1502,1501,(100,7)))

    def test_summary_migration(self):
        code=script.split("<<'SCRUB'\n")[1].split('\nSCRUB')[0]
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'summary'
            path.write_text("│  Password:  panel\n├─ Дашборд Fail2ban\n│  Ссылка:  https://example/\n│  Логин:   admin\n│  Пароль:  old\n"
                            "Fail2ban dashboard — updated yesterday\n  Link:      https://example/\n  Login:     a\n  Password:  old\n"
                            "Password: untouched\n",encoding='utf8')
            with patch.object(sys,'argv',['-',str(path)]):
                for _ in range(2):
                    exec(code,{})
            result=path.read_text(encoding='utf8')
            self.assertNotIn('old',result)
            self.assertIn('panel',result)
            self.assertIn('untouched',result)

    def test_route_audit(self):
        diag=types.ModuleType('diag')
        exec(script.split("<<'XRAY_DIAG'\n")[1].split('\nXRAY_DIAG')[0],diag.__dict__)
        with tempfile.TemporaryDirectory() as folder:
            diag.BASE=Path(folder)
            obj=dict(inbounds=[],outbounds=[dict(tag='secret',protocol='blackhole'),
                     dict(protocol='freedom',settings=dict(finalRules=[dict(action='block',ip=['geoip:private'])]))],
                     routing=dict(domainStrategy='IPOnDemand',rules=[dict(ip=['geoip:private'],outboundTag='secret')]))
            (diag.BASE/'config.json').write_text(json.dumps(obj))
            result=diag.config()
            self.assertEqual(result['freedom_private_first'],1)
            self.assertTrue(result['routing_resolves_domains'])
            self.assertEqual(result['first_private_rule_index'],0)
            self.assertNotIn('secret',json.dumps(result))

    @unittest.skipUnless(sys.platform=='linux','Linux file permissions')
    def test_record_cap(self):
        diag=types.ModuleType('diag')
        exec(script.split("<<'XRAY_DIAG'\n")[1].split('\nXRAY_DIAG')[0],diag.__dict__)
        with tempfile.TemporaryDirectory() as folder,patch.object(diag,'snapshot',return_value={'a':1}):
            path=Path(folder)/'history'
            diag.record_history(path,limit=16,samples=4,interval=0)
            self.assertEqual(path.stat().st_size,16)
            self.assertEqual(path.stat().st_mode & 0o777,0o600)

