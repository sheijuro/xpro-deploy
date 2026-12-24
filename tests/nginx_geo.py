"""Disposable Linux host. Pass MaxMind's GeoIP2-Country-Test.mmdb as argv[1]."""
from pathlib import Path
import tempfile, sys, subprocess, socket, time

src = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
body = src[src.index('geoip_write_conf() {'):src.index('write_geoip_updater() {')]
with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    (root/"logs").mkdir()
    subprocess.run(['bash','-c',body+'''
server_ips() { echo 192.0.2.1; }
whitelist_list() { echo 192.0.2.0/24; }
GEOIP_CONF=acl
GEOIP_DB=$1
GEOIP_ALLOW_COUNTRY="RU GB"
geoip_write_conf
''','bash',str(Path(sys.argv[1]).resolve())],cwd=work,check=True)
    with socket.socket() as sock:
        sock.bind(('127.0.0.1',0))
        port=sock.getsockname()[1]
    conf = root/'nginx.conf'
    conf.write_text('''load_module /usr/lib/nginx/modules/ngx_http_geoip2_module.so;
pid nginx.pid;
events {}
http {
 access_log off;
 include acl;
 server {
  listen 127.0.0.1:PORT proxy_protocol;
  set_real_ip_from 127.0.0.1;
  real_ip_header proxy_protocol;
  location /admin { if ($xpro_admin_allowed = 0) { return 403; } return 200 "$remote_addr"; }
  location /sub { return 200 "$remote_addr"; }
 }
}
'''.replace('PORT',str(port)))
    cmd=['nginx','-p',work,'-c',str(conf)]
    subprocess.run(cmd+['-t'],check=True)
    proc=subprocess.Popen(cmd+['-g','daemon off;'])
    try:
        for ip,path,expected in [('81.2.69.160','admin',200),('192.0.2.4','admin',200),
                                 ('203.0.113.8','admin',403),('203.0.113.8','sub',200)]:
            for _ in range(100):
                try:
                    c=socket.create_connection(('127.0.0.1',port),timeout=4)
                    break
                except ConnectionRefusedError:
                    time.sleep(.02)
            else:
                raise RuntimeError('nginx start')
            with c:
                c.sendall((f'PROXY TCP4 {ip} 127.0.0.1 5678 {port}\r\nGET /{path} HTTP/1.0\r\n'
                           'Host: test\r\nX-Real-IP: 192.0.2.4\r\nX-Forwarded-For: 192.0.2.4\r\n\r\n').encode())
                reply=c.makefile('rb').read().decode()
                assert int(reply.split()[1])==expected, reply
                if expected==200:
                    assert reply.endswith(ip), reply
        print('GeoIP PROXY, whitelist, forged headers and subscription OK')
    finally:
        proc.terminate()
        proc.wait(timeout=5)
