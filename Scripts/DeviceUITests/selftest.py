"""Run a fully local smoke test and stop the spawned simulator data source."""
import base64
import hashlib
import http.client
import json
import os
import socket
import ssl
import struct
import subprocess
from pathlib import Path

ADDRESS = '127.0.0.1'


def connect(host, valid=True):
    port = int(host['url'].rsplit(':', 1)[1])
    assert port in (18781, 18782)
    pem = ssl.get_server_certificate((ADDRESS, port))
    assert hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest() == host['pin']
    trust = ssl.create_default_context(cadata=pem)
    key = base64.b64encode(os.urandom(16)).decode()
    token = host['token'] if valid else 'missing'
    conn = trust.wrap_socket(socket.create_connection((ADDRESS, port), timeout=5), server_hostname=ADDRESS)
    conn.sendall((f'GET / HTTP/1.1\r\nHost: {ADDRESS}:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
                  f'Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: {key}\r\nAuthorization: Bearer {token}\r\n\r\n').encode())
    stream = conn.makefile('rb')
    assert stream.readline().split()[1] == (b'101' if valid else b'401')
    while stream.readline().strip():
        pass
    return conn, stream


def call(conn, stream, method, **params):
    body = json.dumps(dict(id=1, method=method, params=params)).encode()
    mask = os.urandom(4)
    prefix = bytes([0x81, 0x80 | len(body)]) if len(body) < 126 else b'\x81\xfe' + struct.pack('!H', len(body))
    conn.sendall(prefix + mask + bytes(v ^ mask[i % 4] for i, v in enumerate(body)))
    opcode, size = stream.read(2)
    assert opcode == 0x81
    if size == 126:
        size = struct.unpack('!H', stream.read(2))[0]
    return json.loads(stream.read(size))['result']


with subprocess.Popen(['node', str(Path(__file__).with_name('fixture.mjs'))], stdout=subprocess.PIPE) as child:
    try:
        assert child.stdout.readline() == b'ready\n'
        discovery = http.client.HTTPConnection(ADDRESS, 18780, timeout=5)
        discovery.request('GET', '/fixtures')
        hosts = json.load(discovery.getresponse())
        discovery.close()
        assert [host['name'] for host in hosts] == ['Mac Studio', 'Windows PC']
        assert hosts[0]['token'] != hosts[1]['token']
        ids, names = [], []
        for host in hosts:
            bad, handle = connect(host, False)
            handle.close()
            bad.close()
            conn, stream = connect(host)
            with conn, stream:
                call(conn, stream, 'initialize')
                call(conn, stream, 'account/read')
                call(conn, stream, 'account/rateLimits/read')
                projects = call(conn, stream, 'project/list')['data']
                assert len(projects) == 2
                for project in projects:
                    key = project['id']
                    name = project['name']
                    assert call(conn, stream, 'project/read', projectId=key)['project']['name'] == name
                    threads = call(conn, stream, 'thread/list', projectId=key, currentAccountOnly=True, limit=80)['data']
                    assert len(threads) == 1
                    thread = threads[0]
                    assert thread['name'] == name + '测试任务'
                    history = call(conn, stream, 'thread/read', threadId=thread['id'], includeTurns=True)['thread']
                    turns = call(conn, stream, 'thread/turns/list', threadId=thread['id'])['data']
                    assert turns[0]['items'] == history['turns'][0]['items']
                    assert history['turns'][0]['items'][-1]['text'] == name + '历史内容'
                    names.append(name)
                    ids.append(thread['id'])
        assert names == ['设计白板', '产品手册', '游戏原型', '地图编辑器']
        assert ids[0:2] == ids[2:] and len(set(ids)) == 2
        print('PASS: 2 WSS hosts, fresh credentials and certificate pins, 4 projects, isolated history')
    finally:
        if child.poll() is None:
            child.terminate()
            child.wait(timeout=5)
