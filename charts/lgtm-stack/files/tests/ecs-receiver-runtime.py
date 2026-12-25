"""Assert generated receiver behavior against isolated Alloy and Prometheus."""
import base64
import json
import pathlib
import runpy
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request

F = runpy.run_path(str(pathlib.Path(__file__).with_name('ecs-receiver-fixtures.py')))
SIGNALS = ('metrics', 'logs', 'traces')
PLAIN_CASES = [
    (f'2026-01-02{separator}05:39:58{suffix} {level} a.b :: message',
     level not in ('DEBUG', 'INFO'))
    for separator, suffix in ((' ', ',123'), (' ', '.123'), (' ', ''),
                              ('T', 'Z'), ('T', '+07:00'))
    for level in ('DEBUG', 'INFO', 'WARN', 'WARNING', 'ERROR', 'FATAL')
] + [
    ('2026-01-02 05:39:58,123 [DEBUG] a.b :: message', False),
    ('2026-01-02 05:39:58,123 ERROR a.b :: changed level=info', True),
    ('2026-01-02 05:39:58,123 INFO a.b :: level=error', True),
    ('2026-01-02 05:39:58,123 WARN a.b :: DEBUG mode on', True),
    ('request at 2026-01-02 05:39:58 DEBUG', True),
    ('    at example.logger.method(Logger.java:42)', True),
    ('2026-01-02 05:39:58 DEBUGGER a.b :: message', True),
    ('2026-01-02 05:39:58 DEBUG {"level":"unknown"}', True),
]
NESTED_CASES = [
    (body, True)
    for level in ('error', 'warn', 'warning', 'err', 'fatal', 'critical', 'panic')
    for body in (
        '{"level":"%s","payload":{"level":"info"}}' % level,
        '{"payload":{"level":"info"},"level":"%s"}' % level,
        'level=%s msg="changed level=info now"' % level,
        'msg="changed level=info now" level=%s' % level,
        'level="%s" msg="changed level=info now"' % level,
        'msg="changed level=info now" level="%s"' % level,
        '{"level":"info"} level="%s"' % level,
        'level="%s" {"level":"info"}' % level,
    )
] + [('{"level":"info"}', False),
     ('{"level":"info","payload":{"level":"info"}}', False),
     ('{"payload":{"level":"info"},"level":"info"}', False),
     ('level=info msg="changed level=info now"', False)]
FORBIDDEN = {'namespace', 'service_namespace', 'k8s_namespace_name', 'team', 'custom_fixture', 'url_path'}

def request(url, payload=None, headers=None):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(url, data=data, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=10) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


def wait_for(check, seconds=90):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            if check():
                return
        except (OSError, ValueError, KeyError):
            pass
        time.sleep(0.1)
    raise AssertionError('bounded readiness/drain wait expired')


def attrs(items):
    return {item['key']: next(iter(item['value'].values())) for item in items}

def query(expression):
    code, body = request('http://127.0.0.1:9090/api/v1/query?' + urllib.parse.urlencode({'query': expression}))
    result = json.loads(body)
    assert code == 200 and result['status'] == 'success'
    return result['data']['result']


def check_labels(labels, lane, service, task, raw=False):
    if raw:
        assert labels['tenant'] == lane and labels['env'] == 'dev'
        assert labels['service.name'] == service and labels['service.instance.id'] == task
        assert labels['deployment.environment'] == labels['deployment.environment.name'] == 'dev'
        account, cluster, _ = F['LANES'][lane]
        assert labels['cloud.account.id'] == account
        assert labels['aws.ecs.cluster.arn'] == f'arn:aws:ecs:us-west-2:{account}:cluster/{cluster}'
        assert labels['aws.ecs.task.arn'] == task
        assert set(labels) == set(F['IDENTITY']) | {'tenant', 'env', 'deployment.environment', 'deployment.environment.name', 'service.instance.id'}
    else:
        assert labels['tenant'] == lane and labels['env'] == 'dev'
        assert labels['service_name'] == labels['job'] == service and labels['instance'] == task
        assert not FORBIDDEN.intersection(labels)
        assert 'forged' not in labels.values() and 'other' not in labels.values()


def check_signal_attrs(signal, actual, lane, expected_path=None):
    allowed = {'tenant', 'env', 'deployment.environment', 'deployment.environment.name',
               'http.request.method', 'http.response.status_code', 'http.route',
               'jvm.memory.type', 'jvm.memory.pool.name', 'db.system.name'}
    if signal == 'traces':
        allowed.add('url.path')
        assert actual.get('url.path') == expected_path, ('trace url.path not preserved', expected_path, actual.get('url.path'))
    assert set(actual) == allowed
    assert actual['tenant'] == lane and actual['env'] == 'dev'


def run(results):
    results.mkdir(parents=True, exist_ok=True)
    sink = F['make_sink'](18080)
    threading.Thread(target=sink.serve_forever, daemon=True).start()
    proxy = F['make_prom_proxy'](18081)
    threading.Thread(target=proxy.serve_forever, daemon=True).start()
    expected, required, negative, trace_paths = {}, set(), set(), {}
    counter = 0
    def send(signal, lane, payload, serial, keep, required_record=True, auth=None, caller_tenant=None):
        nonlocal counter
        counter += 1
        token = base64.b64encode(f'{auth or lane}:public-{auth or lane}'.encode()).decode()
        headers = {'Content-Type': 'application/json', 'Authorization': 'Basic ' + token}
        if caller_tenant:
            headers['X-Scope-OrgID'] = caller_tenant
        port = {'alpha': 14320, 'beta': 14321, 'legacy': 14322}[lane]
        code, _ = request(f'http://127.0.0.1:{port}/{lane}/v1/{signal}', payload, headers)
        if auth:
            assert code == 401, (signal, lane, code)
            negative.add((signal, serial))
            return
        assert code == 200 if keep and required_record else code in (200, 400, 500), (signal, lane, code)
        if keep:
            record = next(iter(payload.values()))[0]
            resource = attrs(record['resource']['attributes'])
            expected.setdefault((signal, serial), []).append((lane, resource))
            if signal == 'traces':
                trace_paths[serial] = attrs(record['scopeSpans'][0]['spans'][0]['attributes'])['url.path']
            if required_record:
                required.add((signal, serial))
        else:
            negative.add((signal, serial))
    wait_for(lambda: request('http://127.0.0.1:12345/-/ready')[0] == 200)
    wait_for(lambda: request('http://127.0.0.1:9090/-/ready')[0] == 200)
    serial = 0
    for lane in F['LANES']:
        for signal in SIGNALS:
            for case, verdict in F['CASES'].items():
                serial += 1
                send(signal, lane, F['make_payload'](signal, case, lane, serial=serial), serial, verdict == 'keep')
            serial += 1
            send(signal, lane, F['make_payload'](signal, lane=lane, serial=serial), serial, True, caller_tenant='forged')
            serial += 1
            send(signal, lane, F['make_payload'](signal, lane=lane, serial=serial), serial, False, auth='beta' if lane == 'alpha' else 'alpha')
            serial += 1
            foreign = 'beta' if lane == 'alpha' else 'alpha'
            send(signal, lane, F['make_payload'](signal, lane=foreign, serial=serial), serial, False)
            serial += 1
            mixed = F['mixed_payload'](signal, ['valid', 'wrong:service.name', 'type:cloud.account.id'], lane, serial)
            good = F['make_payload'](signal, lane=lane, serial=serial)
            send(signal, lane, mixed, serial, True, required_record=False)
            expected[(signal, serial)] = [(lane, attrs(next(iter(good.values()))[0]['resource']['attributes']))]
            negative.update({(signal, serial + 1), (signal, serial + 2)})
            serial += 2
    for signal in SIGNALS:
        serial += 1
        send(signal, 'legacy', F['make_payload'](signal, lane='legacy', serial=serial), serial, True)
    for environment in ({}, {'deployment.environment.name': 'prod'},
                        {'deployment.environment': 'prod'},
                        {'deployment.environment.name': '', 'deployment.environment': 'prod'}):
        for signal in SIGNALS:
            serial += 1
            payload = F['make_payload'](signal, lane='legacy', serial=serial)
            next(iter(payload.values()))[0]['resource']['attributes'].extend(F['attributes'](environment))
            send(signal, 'legacy', payload, serial, True)
    node_expected = {}
    for index, (body, keep) in enumerate((
            ('{"level":"INFO"}', False), ('{"level":"debug"}', False),
            ('level=trace message=hello', False), ('level=INFO message=hello', False),
            ('I1223 12:00:00 info', False), ('W1223 warning', True),
            ('E1223 failed to list rules', True), ('F1223 fatal', True),
            ('{"level":"error","msg":"failed to list rules"}', True),
            ('level=error msg="failed to list rules"', True),
            ('{"level":"WARN"} level=info', True), ('I1223 level=warn', True),
            ('{"level":"unknown"} level=info', True), ('continuation', True),
            ('{"level":"info","msg":"OutOfMemoryError"}', True),
            ('level=info StackOverflowError', True), ('I1223 OutOfMemoryError', True))
            + tuple(NESTED_CASES) + tuple(PLAIN_CASES)):
        marker = f'node-fixture-{index}'
        node_expected[marker] = keep
        line = f'2026-12-23T00:00:00Z stdout F {body} {marker}'
        code, _ = request('http://127.0.0.1:18082/loki/api/v1/push',
                          {'streams': [{'stream': {'container': 'loki', 'pod': 'fixture'},
                                        'values': [[str(time.time_ns()), line]]}]},
                          {'Content-Type': 'application/json'})
        assert code in (200, 204), ('node ingestion failed', code)
    for namespace in ('example-default', 'example-override'):
        for level, body in [(level, f'level={level}') for level in ('info', 'debug', 'trace')] + [
                (level, f'2026-01-02 05:39:58,123 {level.upper()} a.b :: message')
                for level in ('info', 'debug', 'trace')]:
            marker = f'node-fixture-{namespace}-{level}-{len(node_expected)}'
            node_expected[marker] = namespace == 'example-override' and level == 'info'
            line = f'2026-12-23T00:00:00Z stdout F {body} {marker}'
            code, _ = request('http://127.0.0.1:18082/loki/api/v1/push',
                              {'streams': [{'stream': {'container': 'loki', 'pod': 'fixture',
                                                       'namespace': namespace},
                                            'values': [[str(time.time_ns()), line]]}]},
                              {'Content-Type': 'application/json'})
            assert code in (200, 204), ('namespace node ingestion failed', namespace, code)
    assert len(node_expected) == 127, ('missing node level cases', len(node_expected))
    log_level_cases = 0
    for severity, body, keep in (
            ('INFO', 'ordinary message', False),
            ('debug', 'ordinary message', False),
            ('', '{"level":"INFO"}', False),
            ('', '{"level" : "trace"}', False),
            ('', 'level=info', False),
            ('WARN', 'ordinary message', True),
            ('ERROR', 'ordinary message', True),
            ('FATAL', 'ordinary message', True),
            ('', '{"level":"WARN"}', True),
            ('', 'plain text', True),
            ('WARN', '{"level":"INFO"}', True),
            ('', '{"level":"WARN"} level=info', True),
            ('INFO', 'NullPointerException', True),
            ('INFO', 'OutOfMemoryError', True),
            ('INFO', 'an ERROR occurred', True),
            ('WARN', '2026-01-02 05:39:58 DEBUG a.b :: message', True)
            ) + tuple(('', body, keep) for body, keep in NESTED_CASES + PLAIN_CASES):
        serial += 1
        payload = F['make_payload']('logs', lane='legacy', serial=serial)
        record = payload['resourceLogs'][0]['scopeLogs'][0]['logRecords'][0]
        record.update(severityText=severity, body={'stringValue': f'{body} public-fixture-{serial}'})
        send('logs', 'legacy', payload, serial, keep)
        log_level_cases += 1
    assert log_level_cases == 114, ('missing log level cases', log_level_cases)
    serial += 1
    url_serial = serial
    payload = F['make_payload']('traces', lane='legacy', serial=serial)
    payload['resourceSpans'][0]['scopeSpans'][0]['spans'][0]['attributes'].extend(
        F['attributes'](F['SPAN_URLS']))
    send('traces', 'legacy', payload, serial, True)
    trace_urls_redacted = False
    trace_drop_cases = 0
    for db_key in ('db.system', 'db.system.name'):
        for case, kind, parent, status, database, keep in (
                ('root-client', 3, False, 0, True, False),
                ('error-client', 3, False, 2, True, True),
                ('child-client', 3, True, 0, True, True),
                ('root-server', 2, False, 0, True, True),
                ('root-internal', 1, False, 0, True, True),
                ('root-http-client', 3, False, 0, False, True)):
            serial += 1
            payload = F['make_payload']('traces', lane='legacy', serial=serial)
            span = payload['resourceSpans'][0]['scopeSpans'][0]['spans'][0]
            span.update(kind=kind, status={'code': status})
            span['attributes'] = [a for a in span['attributes'] if a['key'] != 'db.system.name']
            if database:
                span['attributes'].extend(F['attributes']({db_key: 'redis'}))
            if parent:
                span['parentSpanId'] = '1234567890abcdef'
            send('traces', 'legacy', payload, serial, keep)
            trace_drop_cases += 1
    for namespace in (None, 'other'):
        serial += 1
        payload = F['make_payload']('traces', lane='legacy', serial=serial)
        payload['resourceSpans'][0]['resource']['attributes'] = F['attributes'](
            {} if namespace is None else {'k8s.namespace.name': namespace})
        send('traces', 'legacy', payload, serial, False)
    start = str(F['SAMPLE_BASE_NS'] - 5000000000)
    for phase in (0, 1):
        for task in (0, 1):
            payload = F['make_payload']('metrics', task=task, serial=900001)
            for metric in payload['resourceMetrics'][0]['scopeMetrics'][0]['metrics']:
                points = metric['sum']['dataPoints'] if 'sum' in metric else metric['gauge']['dataPoints']
                points[0].update(startTimeUnixNano=start, asDouble=(task + 1) * 100 + phase * (task + 1) * 10 if 'sum' in metric else (task + 1) * 10 + phase * (task + 1))
            send('metrics', 'alpha', payload, 900001, True)
    for signal in SIGNALS:
        serial += 1
        send(signal, 'alpha', F['make_payload'](signal, serial=serial), serial, True)
    (results / 'drain-requested').touch()
    wait_for(lambda: (results / 'alloy-stopped').exists(), seconds=300)
    feedback = {'non_2xx_count': proxy.non_2xx_count, 'errors': proxy.errors,
                'concurrent_alpha_observed': proxy.concurrent_alpha_observed}
    (results / 'prometheus-feedback.json').write_text(json.dumps(feedback))
    assert not proxy.non_2xx_count, ('real Prometheus rejected OTLP', feedback)
    assert not proxy.concurrent_alpha_observed, ('alpha metrics requests were concurrent', feedback)
    seen = set()
    for captured in sink.records:
        body = captured['body']
        signal = 'logs' if 'resourceLogs' in body else 'traces'
        resource_key, scope_key, item_key = ('resourceLogs', 'scopeLogs', 'logRecords') if signal == 'logs' else ('resourceSpans', 'scopeSpans', 'spans')
        for resource in body[resource_key]:
            rattrs = attrs(resource.get('resource', {}).get('attributes', []))
            for scope in resource[scope_key]:
                for item in scope[item_key]:
                    text = item['body']['stringValue'] if signal == 'logs' else item['name']
                    if 'node-fixture-' in text:
                        marker = 'node-fixture-' + text.split('node-fixture-', 1)[1]
                        assert node_expected[marker], ('unexpected node log', text)
                        node_expected.pop(marker)
                        continue
                    identity = int(text.rsplit('-', 1)[1])
                    key = (signal, identity)
                    assert key in expected and key not in negative, ('unexpected sink record', key)
                    lane, original = expected[key][0]
                    assert captured['tenant'] == lane
                    if lane != 'legacy':
                        check_labels(rattrs, lane, original['service.name'], original['aws.ecs.task.arn'], raw=True)
                        assert not scope.get('scope', {}).get('attributes')
                        check_signal_attrs(signal, attrs(item.get('attributes', [])), lane, trace_paths.get(identity))
                    else:
                        assert rattrs['tenant'] == 'legacy' and rattrs['k8s.namespace.name'] == 'example-legacy'
                        if signal == 'traces' and identity == url_serial:
                            span_attrs = attrs(item.get('attributes', []))
                            assert span_attrs['url.full'] == 'https://example.com/p?access_token=REDACTED&page=2&monkey=ok'
                            assert span_attrs['url.query'] == 'client_secret=REDACTED&x=1'
                            trace_urls_redacted = True
                        environment = {k: v for k, v in original.items() if k.startswith('deployment.environment')}
                        if signal == 'logs' and not environment:
                            environment = {'deployment.environment.name': 'dev'}
                        assert {k: v for k, v in rattrs.items() if k.startswith('deployment.environment')} == environment
                    seen.add(key)
    assert not any(node_expected.values()), ('missing kept node logs', node_expected)
    samples = query('{__name__=~"fixture_(counter|gauge)_.*"}')
    instances = {'gauge': {}, 'counter': {}}
    for sample in samples:
        labels = sample['metric']
        name = labels['__name__'].removesuffix('_total')
        identity = int(name.rsplit('_', 1)[1])
        key = ('metrics', identity)
        assert key in expected and key not in negative, ('unexpected metric', key)
        lane, original = next((lane, original) for lane, original in expected[key] if lane == 'legacy' or original['aws.ecs.task.arn'] == labels['instance'])
        if lane != 'legacy':
            check_labels(labels, lane, original['service.name'], original['aws.ecs.task.arn'])
            assert labels['http_request_method'] == 'GET' and labels['http_response_status_code'] == '200' and labels['jvm_memory_type'] == 'heap'
            assert labels['jvm_memory_pool_name'] == 'fixture-pool'
        if identity == 900001:
            instances['gauge' if 'gauge' in name else 'counter'][labels['instance']] = float(sample['value'][1])
        seen.add(key)
    assert required <= seen, ('missing positives', sorted(required - seen))
    assert sorted(instances['gauge'].values()) == [11, 22] and sorted(instances['counter'].values()) == [110, 220]
    infos = query('target_info')
    for lane in F['LANES']:
        account, cluster, service = F['LANES'][lane]
        rows = [row['metric'] for row in infos if row['metric'].get('job') == service]
        assert rows
        for labels in rows:
            assert labels['cloud_account_id'] == account
            assert labels['aws_ecs_cluster_arn'] == f'arn:aws:ecs:us-west-2:{account}:cluster/{cluster}'
            assert labels['aws_ecs_task_arn'] == labels['instance']
            assert not FORBIDDEN.intersection(labels) and 'forged' not in labels.values() and 'other' not in labels.values()
    assert trace_urls_redacted, 'missing redacted URL span'
    sink.shutdown()
    proxy.shutdown()
    return {'status': 'passed', 'requests': counter, 'required_positive_ids': len(required), 'seen_ids': len(seen), 'negative_ids': len(negative), 'drained': True, 'trace_paths_preserved': True, 'trace_urls_redacted': trace_urls_redacted, 'root_db_span_cases': trace_drop_cases, 'log_level_cases': log_level_cases, 'tempo_red_wiring_tested': False, 'prometheus_proxy': feedback}

if __name__ == '__main__':
    directory = pathlib.Path('/results')
    try:
        outcome = run(directory)
    except Exception:
        directory.mkdir(parents=True, exist_ok=True)
        (directory / 'result.json').write_text(json.dumps({'status': 'failed', 'error': traceback.format_exc()}))
        raise
    (directory / 'result.json').write_text(json.dumps(outcome))
