#!/usr/bin/python3
import argparse
import fcntl
import ipaddress
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

CONFIG = Path('/etc/immich/local-ml-gate.json')
HOST_FILE = Path('/etc/immich/local-ml-host-ip')
STATE = Path('/var/lib/immich-local-ml-gate/state.json')
QUEUES = ['faceDetection', 'facialRecognition', 'smartSearch', 'ocr', 'duplicateDetection']
SCAN_QUEUES = ['faceDetection', 'smartSearch', 'ocr', 'duplicateDetection']


def request(method, url, body=None, key=None, timeout=8):
    headers = {}
    data = None
    if key:
        headers['x-api-key'] = key
    if body is not None:
        data = json.dumps(body).encode()
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as response:
        content = response.read()
    return json.loads(content) if content else None


def main():
    parser = argparse.ArgumentParser()
    action = parser.add_mutually_exclusive_group()
    action.add_argument('--start', action='store_true')
    action.add_argument('--stop', action='store_true')
    action.add_argument('--status', action='store_true')
    args = parser.parse_args()
    STATE.parent.mkdir(parents=True, exist_ok=True)
    with (STATE.parent / 'lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        gate = json.loads(CONFIG.read_text())
        host = str(ipaddress.IPv4Address(HOST_FILE.read_text().strip()))
        target = f'http://{host}:3003'
        base = gate['api_base']
        key = gate['api_key']
        online = False
        try:
            with urllib.request.urlopen(target + '/ping', timeout=2) as response:
                online = response.status == 200 and response.read().strip() == b'pong'
        except (urllib.error.URLError, TimeoutError, OSError):
            pass
        previous = json.loads(STATE.read_text()) if STATE.exists() else {}
        current = request('GET', base + '/admin/config', key=key)
        queues = {queue['name']: queue for queue in request('GET', base + '/queues', key=key)}
        if args.status:
            print(json.dumps({
                'online': online,
                'url': current['machineLearning']['urls'][0],
                'manual_enabled': online and current['machineLearning']['enabled'],
                'queues': {name: queues[name] for name in QUEUES},
            }, indent=2))
            return

        original_ml = json.dumps(current['machineLearning'], sort_keys=True)
        machine_learning = current['machineLearning']
        if machine_learning['urls'] != [target]:
            machine_learning['urls'] = [target]
        if args.start:
            machine_learning['enabled'] = True
        elif args.stop or not online:
            machine_learning['enabled'] = False
        if json.dumps(machine_learning, sort_keys=True) != original_ml:
            current['machineLearning'] = machine_learning
            request('PUT', base + '/admin/config', current, key)

        enabled = online and machine_learning['enabled']
        restore_after_offline = enabled and not previous.get('online')
        changed_queues = []
        for name in QUEUES:
            if args.stop or not online:
                should_pause = True
            elif args.start or restore_after_offline:
                should_pause = False
            else:
                continue
            if queues[name]['isPaused'] != should_pause:
                request('PUT', base + '/queues/' + name, {'isPaused': should_pause}, key=key)
                queues[name]['isPaused'] = should_pause
                changed_queues.append(name)

        should_scan = enabled and (
            args.start or '--queue-missing' in sys.argv or restore_after_offline
            or time.time() - previous.get('last_scan', 0) >= 300
        )
        last_scan = previous.get('last_scan', 0)
        if should_scan:
            for name in SCAN_QUEUES:
                statistics = queues[name]['statistics']
                if statistics['active'] + statistics['waiting'] + statistics['delayed'] == 0:
                    request('PUT', base + '/jobs/' + name,
                            {'command': 'start', 'force': False}, key=key)
                    print('Queued missing ' + name + ' work', flush=True)
            last_scan = time.time()

        status = {'online': online, 'url': target, 'manual_enabled': enabled,
                  'queues_paused': all(queues[name]['isPaused'] for name in QUEUES),
                  'last_scan': last_scan}
        temporary = STATE.with_suffix('.tmp')
        temporary.write_text(json.dumps(status, indent=2))
        os.replace(temporary, STATE)
        if status != previous or changed_queues:
            print(json.dumps({**status, 'changed_queues': changed_queues}), flush=True)


if __name__ == '__main__':
    main()
