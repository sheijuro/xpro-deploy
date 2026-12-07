from email.message import Message
from io import BytesIO
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import types
import unittest
from unittest.mock import patch


script = (Path(__file__).resolve().parents[1] / "xpro.sh").read_text(encoding="utf-8")
source = script.split("<<'DASH_PY' || return 1\n", 1)[1].split("\nDASH_PY\n", 1)[0]
api = types.ModuleType("dashboard")
exec(compile(source, "api.py", "exec"), api.__dict__)


class DashboardTests(unittest.TestCase):
    def test_live_status(self):
        outputs = ["Status\n`- Jail list: sshd, nginx", "Currently banned: 1\nTotal banned: 8\nBanned IP list: 192.0.2.1",
                   "Currently banned: 0\nTotal banned: 0\nBanned IP list:"]
        with patch.object(api, "client", side_effect=outputs), patch.object(api, "history", return_value=(None, None, {})):
            data = api.summary()
        self.assertEqual(data["bans"], [("192.0.2.1", "sshd", None, None)])
        self.assertEqual(data["jails"][0]["total"], 8)

    def test_history(self):
        now = 3600 * 1000
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "history.sqlite"
            db = sqlite3.connect(path)
            db.execute("CREATE TABLE bans(jail,ip,timeofban,data)")
            for hours in (0, 25, 169, 721):
                db.execute("INSERT INTO bans VALUES(?,?,?,?)", ("sshd", "192.0.2.1", now-hours*3600, '{"failures":4}'))
            db.commit()
            db.close()
            key = ("sshd", "192.0.2.1")
            hours, count, detail = api.history(now, [key], path.resolve().as_uri() + "?mode=ro")
            self.assertEqual([sum(hours[-n:]) for n in (24, 168, 720)], [1, 2, 3])
            self.assertEqual((count, detail[key]), (1, (now, 4)))
            self.assertEqual(api.history(now, [], "file:missing-dashboard-db?mode=ro"), (None, None, {}))

    def test_invalid_targets(self):
        for value in ("::1", " 192.0.2.1", "--help", "192.0.2.1/32", "999.0.0.0"):
            with self.assertRaises(ValueError):
                api.target({"ip": value, "jail": "sshd"}, ["sshd"])
        with self.assertRaises(ValueError):
            api.target({"ip": "192.0.2.1", "jail": "other"}, ["sshd"])

    def test_post_controls(self):
        headers = {"Host": "vpn.example", "X-Xpro-Gateway": "secret", "X-Requested-With": "XMLHttpRequest",
                   "Content-Type": "application/json", "Origin": "https://vpn.example"}
        def post(**overrides):
            body = json.dumps({"ip": "192.0.2.1", "jail": "sshd"}).encode()
            handler = object.__new__(api.API)
            handler.path = "/api/unban"
            handler.headers = Message()
            for name, value in (headers | overrides).items():
                handler.headers[name] = value
            handler.headers["Content-Length"] = str(len(body))
            handler.rfile = BytesIO(body)
            with patch.object(handler, "reply") as reply:
                handler.do_POST()
                return reply.call_args.args[0]
        api.REQUESTS.clear()
        with patch.object(api.os, 'stat', return_value=types.SimpleNamespace(st_ino=1, st_mtime_ns=1)), patch.dict(os.environ, XPRO_KEY="secret"), patch.object(api, "jails", return_value=["sshd"]), patch.object(api, "client", return_value="1") as call:
            self.assertEqual(post(), 403)
            headers['X-Xpro-Session'] = api.session()
            for invalid in ({"Origin":"https://other.example"}, {"Content-Type":"text/plain"},
                            {"X-Requested-With":""}, {"X-Xpro-Gateway":"invalid"}):
                self.assertEqual(post(**invalid), 403)
            call.assert_not_called()
            self.assertEqual(post(), 200)
            call.assert_called_once_with("set", "sshd", "unbanip", "192.0.2.1")
            for _ in range(19):
                self.assertTrue(api.allowed(api.time.monotonic()))
            self.assertEqual(post(), 429)
