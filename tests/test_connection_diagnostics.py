import contextlib
from io import StringIO
import json
from pathlib import Path
import sqlite3
import tempfile
from types import ModuleType, SimpleNamespace
import unittest
from unittest.mock import patch
from test_dashboard import script


class ConnectionDiagnostics(unittest.TestCase):
    def setUp(self):
        source = script.split("<<'CONNECTION_DIAG'\n",1)[1].split('\nCONNECTION_DIAG',1)[0]
        self.diag = ModuleType('connection_diag')
        exec(compile(source,'CONNECTION_DIAG','exec'),self.diag.__dict__)

    def test_selected_route_ignores_credentials_and_reports_drift(self):
        canary = 'private-config-canary'
        stream = {'network':'xhttp','security':'reality',
                  'realitySettings':{'serverNames':['edge.example'],'privateKey':canary},
                  'xhttpSettings':{'path':'/hidden-route'}}
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            db, config = root/'panel.db', root/'config.json'
            with contextlib.closing(sqlite3.connect(db)) as conn:
                conn.execute('CREATE TABLE inbounds (id, tag, listen, port, protocol, enable, stream_settings)')
                conn.execute('INSERT INTO inbounds VALUES (?,?,?,?,?,?,?)',
                             (3,'in-9000','127.0.0.1',9000,'vless',1,json.dumps(stream)))
                conn.commit()
            runtime = dict(tag='in-9000', listen='127.0.0.1', port=9000, protocol='vless',
                           streamSettings=stream)
            command = SimpleNamespace(returncode=0,stdout='REALITY error '+canary)
            for expected, port in [('OK',9000),('Failed',9001)]:
                config.write_text(json.dumps({'inbounds':[dict(runtime,port=port)]}),encoding='utf8')
                with patch.object(self.diag,'command',return_value=command), \
                     patch.object(self.diag,'disk_route',return_value=True), \
                     patch.object(self.diag,'tls_probe') as tls, contextlib.redirect_stdout(StringIO()) as output:
                    self.diag.run(db,config,'site.example','3')
                tls.assert_called_once_with('xhttp','edge.example')
                self.assertRegex(output.getvalue(),rf'SQLite and Xray route consistency\s+{expected}')
                self.assertNotIn(canary,output.getvalue())
                self.assertNotIn('/hidden-route',output.getvalue())
