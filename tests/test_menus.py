"""Exercise the actual bilingual CLI with no service or configuration changes."""
import os
from pathlib import Path
import re
import subprocess
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'xpro.sh').read_text(encoding='utf8')


def function(name):
    start = SOURCE.index(name + '() {')
    return SOURCE[start:SOURCE.index('\n}', start) + 2]


class MenuTests(unittest.TestCase):
    def test_numbers(self):
        for name, count in [('action_geoip', 7), ('action_settings', 15),
                            ('action_f2b', 5), ('action_users', 2), ('action_paths', 3),
                            ('action_dot', 2), ('action_updates', 4), ('action_update', 2),
                            ('action_site_custom', 3), ('action_status_menu', 2),
                            ('action_xray_menu', 4), ('show_menu', 5)]:
            with self.subTest(menu=name):
                body = function(name)
                numbers = []
                for line in body.splitlines():
                    if 'say "  ' in line:
                        ids = re.findall(r'"\s{2}(?:\$\{ESC\}\[1;3\dm)?\[(\d+)\]', line)
                        if ids:
                            self.assertEqual(len(set(ids)), 1, line)
                            numbers.append(int(ids[0]))
                    match = re.search(r'status_menu_item (\d+) ', line)
                    if match:
                        numbers.append(int(match[1]))
                expected = list(range(1, count + 1)) + [0]
                self.assertEqual(list(dict.fromkeys(numbers)), expected)
                handlers = function('main_menu') if name == 'show_menu' else body
                for n in expected:
                    self.assertRegex(handlers, rf'(?m)^\s*(?:[^()\n ]+\|)?{n}(?:\||\))')

    def test_geoip(self):
        shell = SOURCE[SOURCE.index('L() {'):SOURCE.index('say() {')]
        shell += function('say') + '\n' + function('action_geoip') + r'''
ESC=$'\033'
XLANG=$1
INSTALLED=$2
GEOIP_ALLOW_COUNTRY=RU
require_install(){ :; }
geoip_status(){ echo STATUS; }
input_closed(){ exit 99; }
msg_wrn(){ echo WARN; }
msg_inf(){ say "$@"; }
askl(){ printf -v "$1" %s "$1"; }
country_codes(){ echo RU; }
whitelist_ask(){ :; }
admin_mode(){ echo "CALL $*"; }
whitelist_add(){ echo "CALL add $*"; }
change_whitelist(){ echo "CALL $*"; }
geoip_download_db(){ echo 'CALL db'; return 1; }
action_geoip
echo BACK
'''
        for lang in ('ru', 'en'):
            for installed in ('y', 'n'):
                p = subprocess.run([os.environ.get('BASH_EXE', 'bash'), '-c', shell,
                                    'test', lang, installed], input='9\n1\n2\n3\n4\n 5 \n6\n7\n0\n',
                                   capture_output=True, encoding='utf8', timeout=15)
                self.assertEqual(p.returncode, 0, p.stderr)
                out = re.sub(r'\x1b\[[0-9;]*m', '', p.stdout)
                self.assertIn('Режимы доступа' if lang == 'ru' else 'Access modes', out)
                self.assertIn('Управление' if lang == 'ru' else 'Management', out)
                self.assertEqual(re.findall(r'^  \[(\d)\]', out, re.M), list('12345670') * 9)
                calls = ['geo RU', 'standard', 'whitelist', 'local', 'add ip', 'del ip', 'db']
                self.assertEqual(re.findall(r'^CALL (.*)$', out, re.M),
                                 calls if installed == 'y' else calls[4:6])
                self.assertEqual(out.count('WARN'), 2 if installed == 'y' else 6)
                self.assertTrue(out.endswith('BACK\n'))


if __name__ == '__main__':
    unittest.main()
