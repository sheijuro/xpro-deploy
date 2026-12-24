import contextlib
import io
import json
import os
import sqlite3
import sys
import tempfile
import threading
import types
import unittest
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

from test_dashboard import api, script


class Audit(unittest.TestCase):
    def test_http_session(self):
        server = api.ThreadingHTTPServer(('127.0.0.1', 0), api.API)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        headers = {'Host': 'test.example', 'X-Xpro-Gateway': 'key',
                   'X-Requested-With': 'XMLHttpRequest', 'Origin': 'https://test.example'}

        def call(path, code, **extra):
            conn = HTTPConnection(*server.server_address, timeout=3)
            conn.request('GET' if path == 'summary' else 'POST', '/api/'+path,
                         headers={**headers, **extra})
            response = conn.getresponse()
            value = json.loads(response.read())
            conn.close()
            self.assertEqual(response.status, code)
            self.assertEqual(response.getheader('Cache-Control'), 'no-store')
            self.assertNotIn('Python', response.getheader('Server'))
            return value

        generation = types.SimpleNamespace(st_ino=1, st_mtime_ns=1)
        with patch.dict(os.environ, XPRO_KEY='key'), patch.object(api, 'summary', return_value={}), \
                patch.object(api, 'os', types.SimpleNamespace(environ=os.environ, stat=lambda _: generation)):
            call('login', 403)
            call('summary', 403)
            headers['X-Xpro-User'] = 'admin'
            call('login', 403, Origin='https://outside.example')
            call('login', 403, **{'X-Xpro-Gateway': 'wrong'})
            token = call('login', 200)['token']
            headers['X-Xpro-Session'] = token
            call('summary', 200)
            call('logout', 200)
            call('summary', 403)
            headers['X-Xpro-Session'] = call('login', 200)['token']
            self.assertNotEqual(token, headers['X-Xpro-Session'])
            generation.st_ino += 1
            call('summary', 403)
            headers['X-Xpro-Session'] = call('login', 200)['token']
            with patch.object(api.time, 'monotonic', return_value=api.time.monotonic()+1801):
                call('summary', 403)

    def test_route_lifecycle(self):
        code = script.split('inbound_routes() {', 1)[1].split("<<'PY'\n", 1)[1].split('\nPY\n', 1)[0]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'routes.db'
            db = sqlite3.connect(path)
            self.addCleanup(db.close)
            db.execute('CREATE TABLE inbounds(id INTEGER PRIMARY KEY,listen,enable,port,stream_settings)')
            def routes():
                db.commit()
                output = io.StringIO()
                with patch.object(sys, 'argv', ['-', str(path),'0','']), contextlib.redirect_stdout(output):
                    scope = {}
                    exec(code, scope)
                    scope['db'].close()
                return output.getvalue().splitlines()
            for net, sec in [('xhttp','reality'), ('xhttp','none'), ('ws','none'),
                             ('grpc','none'), ('tcp','tls'), ('grpc','reality')]:
                obj = dict(network=net, security=sec, realitySettings=dict(serverNames=['r.example']),
                           tlsSettings=dict(serverName='t.example'))
                obj[net+'Settings'] = dict(path='/test',serviceName='test')
                db.execute("INSERT INTO inbounds VALUES(1,'127.0.0.1',1,1234,?)",(json.dumps(obj),))
                expected = {'tls':'t.example','reality':'r.example'}.get(sec,'test' if net=='grpc' else '/test')
                self.assertEqual(routes(), [f"{net if sec=='none' else 'reality'}\t1234\t{expected}"])
                db.execute('UPDATE inbounds SET enable=0')
                self.assertFalse(routes())
                db.execute('DELETE FROM inbounds')
                self.assertFalse(routes())
            db.execute('ALTER TABLE inbounds ADD COLUMN node_id INTEGER')
            db.execute("INSERT INTO inbounds VALUES(1,'127.0.0.1',1,1234,?,42)",(json.dumps(obj),))
            self.assertFalse(routes())
            db.execute('UPDATE inbounds SET node_id=NULL')
            self.assertTrue(routes())
            db.close()

    def test_diagnostics(self):
        diag = types.ModuleType('diag')
        exec(script.split("<<'XRAY_DIAG'\n")[1].split('\nXRAY_DIAG')[0], diag.__dict__)
        with tempfile.TemporaryDirectory() as folder:
            diag.BASE = root = Path(folder)
            (root/'config.json').write_text(json.dumps(dict(inbounds=[dict(secret='CANARY-PRIVATE-739')],dns={'CANARY-PRIVATE-739':1},
                 policy={'levels':{'0':{'connIdle':300,'bufferSize':'CANARY-PRIVATE-739'}}})))
            self.assertNotIn('CANARY-PRIVATE-739',json.dumps(diag.config()))
            self.assertEqual(diag.config()['level0']['connIdle'],300)
            (root/'net').mkdir()
            for name in ('tcp','udp','tcp6','udp6'):
                (root/'net'/name).write_text('header\n0 x x 01 x x x x x 23\n0 x x 08 x x x x x 42\n')
            with patch.object(os,'readlink',return_value='socket:[23]'):
                counts = diag.sockets(root,[1])
                self.assertEqual(counts['tcp_states'], {'ESTABLISHED':2})
                self.assertEqual(counts['UDP'],2)
