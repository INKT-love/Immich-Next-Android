#!/usr/bin/env python3
import json
import os
import subprocess
import threading
import time
import urllib.error
import urllib.request
from urllib.parse import quote
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LISTEN = ('0.0.0.0', 3004)
IMMICH_API = os.environ.get('IMMICH_API', 'http://immich-server:2283/api').rstrip('/')
ML_URL = 'http://127.0.0.1:3003'
QUEUES = ('faceDetection', 'facialRecognition', 'smartSearch', 'ocr', 'duplicateDetection')
QUEUE_JOB = ('faceDetection', 'smartSearch', 'ocr', 'duplicateDetection')
LOCK = threading.Lock()


def request(path, token, method='GET', body=None, timeout=12):
    headers = {
        'Authorization': 'Bearer ' + token,
        'x-immich-user-token': token,
        'Cookie': 'immich_access_token=' + quote(token, safe=''),
    }
    payload = None
    if body is not None:
        payload = json.dumps(body).encode()
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request(IMMICH_API + path, data=payload, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as response:
        raw = response.read()
    return json.loads(raw) if raw else None


def local_online():
    try:
        with urllib.request.urlopen(ML_URL + '/ping', timeout=2) as response:
            return response.status == 200 and response.read().strip() == b'pong'
    except (urllib.error.URLError, TimeoutError, OSError):
        return False


def control(token, action):
    user = request('/users/me', token)
    if not user.get('isAdmin'):
        raise PermissionError('此操作需要管理员权限')
    if action == 'status':
        config = request('/admin/config', token)
        return {'online': True, 'gpu_online': local_online(),
                'manual_enabled': bool(config['machineLearning']['enabled']),
                'local_ml_url': config['machineLearning']['urls'][0]}
    if action not in ('start', 'stop'):
        raise ValueError('Unsupported machine learning action')
    if action == 'start':
        subprocess.run(['/usr/local/sbin/immich-ml-control', 'start'], check=True, timeout=90)
        for attempt in range(60):
            if local_online():
                break
            time.sleep(1)
        if not local_online():
            raise ConnectionError('本机机器学习服务还没启动，请先启动本机 GPU 服务')
    config = request('/admin/config', token)
    queues = {row['name']: row for row in request('/queues', token)}
    enabled = action == 'start'
    config['machineLearning']['enabled'] = enabled
    request('/admin/config', token, 'PUT', config)
    for name in QUEUES:
        if queues[name]['isPaused'] == enabled:
            request('/queues/' + name, token, 'PUT', {'isPaused': not enabled})
    if enabled:
        for name in QUEUE_JOB:
            stats = queues[name]['statistics']
            if stats['active'] + stats['waiting'] + stats['delayed'] == 0:
                request('/jobs/' + name, token, 'PUT', {'command': 'start', 'force': False})
    else:
        subprocess.run(['/usr/local/sbin/immich-ml-control', 'stop'], check=True, timeout=45)
    return {'online': True, 'gpu_online': local_online(), 'manual_enabled': enabled,
            'local_ml_url': config['machineLearning']['urls'][0]}


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        return

    def respond(self, status, body):
        payload = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def authenticate(self):
        authorization = self.headers.get('Authorization', '')
        if not authorization.startswith('Bearer '):
            raise PermissionError('请先登录 Immich')
        return authorization[7:].strip()

    def route(self):
        if self.path.split('?', 1)[0] != '/control':
            self.respond(404, {'message': 'Not found'})
            return
        try:
            token = self.authenticate()
            if self.command == 'GET':
                action = 'status'
            else:
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 1024:
                    raise ValueError('请求内容不正确')
                action = json.loads(self.rfile.read(size)).get('action')
            if action == 'status':
                result = control(token, action)
            else:
                with LOCK:
                    result = control(token, action)
            self.respond(200, result)
        except PermissionError as error:
            self.respond(403, {'message': str(error)})
        except ValueError as error:
            self.respond(400, {'message': str(error)})
        except urllib.error.HTTPError as error:
            self.respond(502 if error.code >= 500 else error.code, {'message': 'Immich 服务器请求失败'})
        except (urllib.error.URLError, TimeoutError, OSError, ConnectionError):
            self.respond(503, {'message': '无法连接本机 GPU 服务或 Immich 服务器'})
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            self.respond(503, {'message': 'GPU 服务启动或停止失败，请查看本机服务日志'})

    do_GET = route
    do_POST = route


if __name__ == '__main__':
    ThreadingHTTPServer(LISTEN, Handler).serve_forever()
