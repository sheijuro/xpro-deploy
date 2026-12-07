"""Transfer HTTP through two official Xray processes, using loopback only."""
from contextlib import contextmanager, ExitStack
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import argparse
import http.client
import json
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def available_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


@contextmanager
def core(binary, directory, name, port, config):
    path = directory / (name + '.json')
    path.write_text(json.dumps(config), encoding='utf-8')
    subprocess.run([binary, 'run', '-test', '-config', path], check=True, cwd=directory,
                   timeout=15, stdout=subprocess.DEVNULL)
    with (directory / (name + '.log')).open('wb') as log:
        process = subprocess.Popen([binary, 'run', '-config', path], cwd=directory, stdout=log,
                                   stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError(f'{name} failed to start')
            try:
                with socket.create_connection(('127.0.0.1', port), timeout=.2):
                    break
            except OSError:
                time.sleep(.1)
        else:
            raise RuntimeError(f'{name} did not start listening')
        yield
    except Exception:
        print((directory / (name + '.log')).read_text(errors='replace'),file=sys.stderr)
        raise
    finally:
        if process.poll() is None:
            process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)


class Fixture(BaseHTTPRequestHandler):
    def do_CONNECT(self):
        if self.path != 'xpro.test:80':
            self.send_error(403)
            return
        self.send_response(200)
        self.end_headers()
        self.connection.settimeout(8)
        self.handle_one_request()

    def do_GET(self):
        body = b'xpro loopback fixture'
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def reality_streams(binary, target, network, fingerprint, mode):
    keys = subprocess.check_output([binary, 'x25519'], text=True, timeout=10).splitlines()
    values = [line.rsplit(': ',1)[1] for line in keys if ': ' in line]
    private, public = values[:2]
    name = 'xpro.test'
    sid = '0123456789abcdef'
    server_tls = dict(target=f'127.0.0.1:{target}', serverNames=[name], privateKey=private, shortIds=[sid])
    client_tls = dict(serverName=name, password=public, shortId=sid, fingerprint=fingerprint, spiderX='/')
    transport = {}
    if network == 'xhttp':
        transport['xhttpSettings'] = dict(path='/loopback', mode=mode)
    elif network == 'grpc':
        transport['grpcSettings'] = dict(serviceName='loopback')
    server = dict(network=network, security='reality', realitySettings=server_tls, **transport)
    client = dict(network=network, security='reality', realitySettings=client_tls, **transport)
    return server, client


def transfer(binary, directory, origin, stream, outbound):
    uuid_client = str(uuid.uuid4())
    port, proxy = available_port(), available_port()
    while proxy == port:
        proxy = available_port()
    server = dict(log=dict(loglevel='debug'),inbounds=[dict(listen='127.0.0.1', port=port, protocol='vless',
                                 settings=dict(clients=[dict(id=uuid_client)], decryption='none'),
                                 streamSettings=stream)], outbounds=[dict(protocol='http',
                                     settings=dict(servers=[dict(address='127.0.0.1',port=origin)]))])
    client = dict(log=dict(loglevel='debug'),inbounds=[dict(listen='127.0.0.1', port=proxy, protocol='http')],
                  outbounds=[dict(protocol='vless', settings=dict(vnext=[
                      dict(address='127.0.0.1',port=port,users=[dict(id=uuid_client,encryption='none')])]),
                      streamSettings=outbound)])
    with core(binary,directory,'server',port,server), core(binary,directory,'client',proxy,client):
        request = http.client.HTTPConnection('127.0.0.1',proxy,timeout=8)
        try:
            request.request('GET','http://xpro.test/')
            response = request.getresponse()
            assert response.status == 200 and response.read() == b'xpro loopback fixture'
        finally:
            request.close()


def run(binary, openssl):
    with tempfile.TemporaryDirectory(prefix='xpro-xray-') as tmp, ExitStack() as stack:
        directory = Path(tmp)
        cert, key = directory/'cert.pem', directory/'key.pem'
        subprocess.run([openssl,'req','-x509','-newkey','rsa:2048','-nodes','-days','1',
                        '-subj','/CN=xpro.test','-addext','subjectAltName=DNS:xpro.test',
                        '-keyout',key,'-out',cert],check=True,timeout=15,stderr=subprocess.DEVNULL)
        origin = stack.enter_context(ThreadingHTTPServer(('127.0.0.1',0),Fixture))
        worker = threading.Thread(target=origin.serve_forever,daemon=True)
        worker.start()
        stack.callback(origin.shutdown)
        target = available_port()
        target_config = dict(inbounds=[dict(listen='127.0.0.1',port=target,protocol='vless',
            settings=dict(clients=[],decryption='none'),
            streamSettings=dict(network='tcp',security='tls',tlsSettings=dict(alpn=['h2'],
                certificates=[dict(certificateFile=str(cert),keyFile=str(key))])))],
            outbounds=[dict(protocol='blackhole')])
        stack.enter_context(core(binary,directory,'target',target,target_config))
        for fingerprint in ('chrome','firefox'):
            for network,mode in [('tcp','auto'),('grpc','auto'),('xhttp','auto'),('xhttp','packet-up'),
                                 ('xhttp','stream-up'),('xhttp','stream-one')]:
                stream,outbound = reality_streams(binary,target,network,fingerprint,mode)
                transfer(binary,directory,origin.server_port,stream,outbound)
                print(network,'REALITY',fingerprint,mode,'OK',flush=True)
        leaf_hash = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
        tls = dict(network='tcp',security='tls',tlsSettings=dict(
            certificates=[dict(certificateFile=str(cert),keyFile=str(key))]))
        for fingerprint in ('chrome','firefox','safari','ios','android','edge'):
            client_tls = dict(network='tcp',security='tls',tlsSettings=dict(
                serverName='xpro.test',fingerprint=fingerprint,pinnedPeerCertSha256=leaf_hash))
            transfer(binary,directory,origin.server_port,tls,client_tls)
            print('tcp TLS',fingerprint,'OK',flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--xray',type=Path,required=True)
    parser.add_argument('--openssl',default='openssl')
    args = parser.parse_args()
    run(args.xray.resolve(),args.openssl)
