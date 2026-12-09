#!/usr/bin/env python3
"""Forward authenticated Immich administrator controls to the configured PC."""
import ipaddress
import json
import os
import urllib.error
import urllib.request
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

API_BASE = os.environ.get('IMMICH_API', 'http://127.0.0.1:2284/api').rstrip('/')
HOST_FILE = Path('/etc/immich/local-ml-host-ip')
CONTROL_PATH = '/api/local-machine-learning/control'


class RelayError(Exception):
    def __init__(self, status, message):
        self.status = status
        self.message = message


def read_json(url, headers, body=None, timeout=4):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, headers=headers)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def session_token(headers):
    authorization = headers.get('Authorization', '')
    if authorization.startswith('Bearer '):
        return authorization[7:].strip()
    if headers.get('x-immich-user-token'):
        return headers['x-immich-user-token']
    cookies = SimpleCookie()
    cookies.load(headers.get('Cookie', ''))
    token = cookies.get('immich_access_token')
    return unquote(token.value) if token else None


def relay(headers, action):
    if action not in ('status', 'start', 'stop'):
        raise RelayError(400, '机器学习操作不正确')
    credentials = {name: headers[name] for name in ('Authorization', 'Cookie', 'x-immich-user-token') if headers.get(name)}
    token = session_token(headers)
    if not token:
        raise RelayError(401, '请先登录 Immich')
    user = read_json(API_BASE + '/users/me', credentials)
    if not user.get('isAdmin'):
        raise RelayError(403, '此操作需要管理员权限')
    try:
        host = ipaddress.IPv4Address(HOST_FILE.read_text().strip())
        if not host.is_private or host.is_loopback or host.is_unspecified:
            raise ValueError('PC address must be on a private network')
    except (OSError, ValueError):
        raise RelayError(503, '还没收到电脑地址，请先启动电脑连接服务') from None
    control_headers = {'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'}
    try:
        return read_json(
            f'http://{host}:3004/control', control_headers,
            None if action == 'status' else {'action': action},
            timeout=3 if action == 'status' else 100,
        )
    except urllib.error.HTTPError:
        raise
    except (urllib.error.URLError, TimeoutError, OSError):
        if action == 'status':
            return {'online': False, 'gpu_online': False, 'manual_enabled': False,
                    'local_ml_url': f'http://{host}:3003'}
        raise RelayError(503, '电脑离线，请通过米家开机后重试') from None


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        return

    def respond(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.end_headers()
        self.wfile.write(data)

    def route(self):
        if urlsplit(self.path).path != CONTROL_PATH:
            self.respond(404, {'message': 'Not found'})
            return
        try:
            action = 'status'
            if self.command == 'POST':
                if self.headers.get_content_type() != 'application/json':
                    raise RelayError(415, '请求需要 JSON 格式')
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 1024:
                    raise RelayError(400, '请求内容不正确')
                body = json.loads(self.rfile.read(size))
                if not isinstance(body, dict) or set(body) != {'action'}:
                    raise RelayError(400, '请求内容不正确')
                action = body['action']
            self.respond(200, relay(self.headers, action))
        except RelayError as error:
            self.respond(error.status, {'message': error.message})
        except urllib.error.HTTPError as error:
            try:
                body = json.load(error)
            except (ValueError, OSError):
                body = {'message': 'Immich 或电脑控制服务请求失败'}
            self.respond(error.code, body)
        except (ValueError, TypeError):
            self.respond(400, {'message': '请求内容不正确'})
        except (urllib.error.URLError, TimeoutError, OSError):
            self.respond(503, {'message': 'Immich 服务器连接失败'})

    do_GET = route
    do_POST = route


if __name__ == '__main__':
    ThreadingHTTPServer(('127.0.0.1', 2293), Handler).serve_forever()
