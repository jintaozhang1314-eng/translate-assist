import hashlib
import json
import sys
from pathlib import Path
import threading
import time
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import numpy as np
import pytest
from fastapi.testclient import TestClient
from jobs import Store, digest, atomic_json, validate_options, CHUNK_UPLOAD
from server import create_app, pairing, local_address
from engine import select_target, alignment, iou


@pytest.fixture
def api(tmp_path):
    store = Store(tmp_path / 'jobs')
    def runner(s, identifier, pause):
        s.patch(identifier, state='running')
        pause.wait(2)
        s.patch(identifier, state='paused')
    app = create_app(store, 'private-pairing-key', runner, provider='CPU_TEST_ONLY')
    with TestClient(app, client=('192.168.1.2', 1234)) as client:
        client.headers['Authorization'] = 'Bearer private-pairing-key'
        yield client, store
    if app.state.active['pause']:
        app.state.active['pause'].set()
    app.state.executor.shutdown(wait=True)


def test_auth_before_body_and_origin_rejected(api):
    client, _ = api
    assert client.get('/v1/health', headers={'Authorization': 'wrong'}).status_code == 401
    assert client.get('/v1/health', headers={'Origin': 'https://example.org'}).status_code == 403
    assert client.get('/v1/health').json()['provider'] == 'CPU_TEST_ONLY'


def test_resumable_upload_digest_start_pause_delete(api):
    client, store = api
    value = client.post('/v1/jobs', json={}).json()
    identifier = value['id']
    base = '/v1/jobs/' + identifier
    assert client.put(base + '/video?offset=0', content=b'abc').json()['offset'] == 3
    assert client.put(base + '/video?offset=0', content=b'abc').status_code == 400
    assert client.get(base).json()['offsets']['video'] == 3
    assert client.put(base + '/video?offset=3', content=b'def').json()['offset'] == 6
    assert client.put(base + '/photo', content=b'face').status_code == 200
    hashes = {'video': hashlib.sha256(b'abcdef').hexdigest(), 'photo': hashlib.sha256(b'face').hexdigest()}
    assert client.post(base + '/start', json={}).status_code == 400
    assert client.post(base + '/start', json=hashes).status_code == 200
    assert client.delete(base).status_code == 409
    assert client.put(base + '/photo?offset=4', content=b'bad').status_code == 400
    assert client.get(base + '/result').status_code == 409
    assert client.post(base + '/pause').status_code == 200
    for _ in range(100):
        if store.get(identifier)['state'] == 'paused':
            break
        time.sleep(.01)
    assert store.get(identifier)['state'] == 'paused'
    assert 'reference' not in client.get(base).json()
    assert client.delete(base).status_code == 200
    assert client.get(base).status_code == 404


def test_invalid_metadata_and_upload_size(api):
    client, _ = api
    for body in [{'fps': 30}, {'fps': True}, {'strength': float('inf')}, {'restore': 'true'}, {'unknown': 1}]:
        # JSON cannot represent infinity, test that case directly below.
        if body.get('strength') == float('inf'):
            with pytest.raises(ValueError):
                validate_options(body)
        else:
            assert client.post('/v1/jobs', json=body).status_code == 400
    assert client.post('/v1/jobs', content=b'[').status_code == 400
    assert client.post('/v1/jobs', content=b'x' * 9000).status_code == 413
    identifier = client.post('/v1/jobs', json={}).json()['id']
    assert client.put(f'/v1/jobs/{identifier}/video', content=b'x' * (CHUNK_UPLOAD + 1)).status_code == 413
    assert client.put(f'/v1/jobs/{identifier}/other', content=b'x').status_code == 400


def test_recovery_and_corrupt_chunk(tmp_path):
    store = Store(tmp_path)
    identifier = store.create({})['id']
    path = store.directory(identifier) / 'chunk-00000.mp4'
    path.write_bytes(b'completed chunk')
    store.patch(identifier, state='running', chunks=[dict(start=0, end=10, sha256=digest(path))])
    restored = Store(tmp_path)
    assert restored.get(identifier)['state'] == 'paused'
    assert restored.validate_chunks(identifier) == 10
    path.write_bytes(b'corrupt')
    with pytest.raises(ValueError, match='分段校验失败'):
        restored.validate_chunks(identifier)
    with pytest.raises(ValueError):
        store.directory('../escape')


def test_pairing_certificate_persists(tmp_path):
    first = pairing(tmp_path)
    second = pairing(tmp_path)
    assert first[:2] == second[:2]
    assert len(first[1]) == 64
    assert len(first[0]) >= 32


def test_private_network_only():
    for host in ['192.168.1.5', '10.1.2.3', '172.16.0.5', '127.0.0.1']:
        assert local_address(host)
    for host in ['8.8.8.8', 'example.org', '169.254.1.1', '172.32.0.1', '::1']:
        assert not local_address(host)


def test_target_selection_does_not_abort_or_jump():
    face = lambda box, identity: {'box': np.array(box), 'identity': np.array(identity, np.float32)}
    a = face([0, 0, 100, 100], [1, 0])
    b = face([200, 0, 210, 10], [0, 1])
    embed = lambda f: f['identity']
    selected, reference = select_target([a, b], None, embed)
    assert selected is a
    for _ in range(20):
        selected, _ = select_target([a, b], reference, embed)
        assert selected is a
    assert select_target([b], reference, embed)[0] is None
    assert select_target([], reference, embed)[0] is None
    c = face([200, 0, 300, 100], [0, 1])
    assert select_target([a, c], None, embed)[0] is None


def test_alignment_and_overlap():
    from engine import ARC
    matrix = alignment(ARC, 112)
    assert np.allclose(matrix, [[1, 0, 0], [0, 1, 0]], atol=1e-4)
    assert np.isclose(iou(np.array([0, 0, 10, 10]), np.array([0, 0, 10, 10])), 1)


def test_public_client_is_denied(tmp_path):
    app = create_app(Store(tmp_path), 'secret', lambda *args: None)
    try:
        with TestClient(app, client=('8.8.8.8', 456)) as client:
            assert client.get('/v1/health', headers={'Authorization': 'Bearer secret'}).status_code == 403
    finally:
        app.state.executor.shutdown(wait=True)


def test_real_https_certificate_and_auth(tmp_path):
    import http.client
    import socket
    import ssl
    import uvicorn
    token, fingerprint, key, cert = pairing(tmp_path / 'pair')
    app = create_app(Store(tmp_path / 'jobs'), token, lambda *args: None, provider='CPU_TEST_ONLY')
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0))
    listener.listen()
    port = listener.getsockname()[1]
    server = uvicorn.Server(uvicorn.Config(app, ssl_keyfile=str(key), ssl_certfile=str(cert), access_log=False, log_level='error', lifespan='off'))
    thread = threading.Thread(target=lambda: server.run(sockets=[listener]), daemon=True)
    thread.start()
    try:
        for _ in range(200):
            if server.started:
                break
            time.sleep(.01)
        context = ssl.create_default_context(cafile=str(cert))
        context.check_hostname = False  # test pins the self-signed certificate below
        connection = http.client.HTTPSConnection('127.0.0.1', port, context=context, timeout=5)
        connection.connect()
        assert hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest() == fingerprint
        connection.request('GET', '/v1/health', headers={'Authorization': 'Bearer ' + token})
        response = connection.getresponse()
        assert response.status == 200
        assert json.loads(response.read())['provider'] == 'CPU_TEST_ONLY'
        connection.close()
    finally:
        server.should_exit = True
        thread.join(timeout=5)
        listener.close()
        app.state.executor.shutdown(wait=True)


def test_failure_reports_stage_but_keeps_raw_error_on_pc(tmp_path, capsys):
    from diagnostics import call
    store = Store(tmp_path)
    def fail(*args):
        def inference():
            raise RuntimeError('CUDA out of memory; private media C:/Users/example/photo.bin')
        call('swap 模型推理', inference)
    app = create_app(store, 'test-key', fail)
    try:
        with TestClient(app, client=('192.168.1.2', 123)) as client:
            client.headers['Authorization'] = 'Bearer test-key'
            identifier = client.post('/v1/jobs', json={}).json()['id']
            base = '/v1/jobs/' + identifier
            for kind in ('photo', 'video'):
                client.put(base + '/' + kind, content=b'input')
            sha = hashlib.sha256(b'input').hexdigest()
            assert client.post(base + '/start', json={'photo': sha, 'video': sha}).status_code == 200
            for _ in range(100):
                value = client.get(base).json()
                if value['state'] == 'failed':
                    break
                time.sleep(.01)
            assert value['state'] == 'failed'
            assert 'swap 模型推理' in value['message']
            assert '显存' in value['message']
            assert 'C:/Users' not in value['message']
            assert 'private media' in (store.directory(identifier) / 'error.log').read_text()
            assert 'CUDA out of memory' in capsys.readouterr().err
    finally:
        app.state.executor.shutdown(wait=True)


def test_single_subject_server_default_is_saved_in_new_jobs(tmp_path):
    app = create_app(Store(tmp_path), 'secret', lambda *args: None, single_subject=True)
    with TestClient(app, client=('192.168.1.2', 123)) as client:
        client.headers['Authorization'] = 'Bearer secret'
        assert client.get('/v1/health').json()['singleSubjectMode'] is True
        identifier = client.post('/v1/jobs', json={}).json()['id']
        assert client.get('/v1/jobs/'+identifier).json()['options']['singleSubject'] is True
        assert client.post('/v1/jobs', json={'singleSubject': 'yes'}).status_code == 400
