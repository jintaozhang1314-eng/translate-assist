"""Private HTTPS API. No telemetry, external inference calls, redirects or browser UI."""
import argparse
import sys
import traceback
import asyncio
from contextlib import asynccontextmanager
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import ipaddress
import json
from pathlib import Path
import secrets
import shutil
import socket
import threading

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse
from jobs import Store, CHUNK_UPLOAD, atomic_json, digest
from diagnostics import ProcessingError

HERE = Path(__file__).resolve().parent


def local_address(host):
    try:
        ip = ipaddress.ip_address(host)
        return ip.version == 4 and any(ip in ipaddress.ip_network(net) for net in
            ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '127.0.0.0/8'])
    except ValueError:
        return False


def create_app(store, token, runner, provider='CUDAExecutionProvider', single_subject=False):
    executor = ThreadPoolExecutor(max_workers=1)
    guard = threading.RLock()
    active = {'id': None, 'pause': None}

    @asynccontextmanager
    async def lifespan(app):
        yield
        with guard:
            if active['pause'] is not None:
                active['pause'].set()
        await asyncio.to_thread(executor.shutdown, wait=True)

    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)

    @app.middleware('http')
    async def authorize(request, next_call):
        # Reject browser cross-origin requests and public clients before reading uploads.
        if request.headers.get('origin') or not local_address(request.client.host):
            return JSONResponse({'detail': '仅允许局域网客户端'}, status_code=403)
        authorization = request.headers.get('authorization', '')
        if not hmac.compare_digest(authorization.encode(), ('Bearer ' + token).encode()):
            return JSONResponse({'detail': '配对密钥错误'}, status_code=401)
        response = await next_call(request)
        response.headers['Cache-Control'] = 'no-store'
        response.headers['X-Content-Type-Options'] = 'nosniff'
        return response

    @app.exception_handler(ValueError)
    async def invalid(request, error):
        return JSONResponse({'detail': str(error)}, status_code=400)

    @app.exception_handler(FileNotFoundError)
    async def missing(request, error):
        return JSONResponse({'detail': '任务或文件不存在'}, status_code=404)

    async def small_json(request):
        body = bytearray()
        async for chunk in request.stream():
            body.extend(chunk)
            if len(body) > 8192:
                raise HTTPException(413, '请求过大')
        try:
            return json.loads(body)
        except (ValueError, UnicodeDecodeError):
            raise ValueError('请求 JSON 无效')

    @app.get('/v1/health')
    def health():
        return dict(api=1, provider=provider, active=active['id'], maxSeconds=300, singleSubjectMode=single_subject)

    @app.post('/v1/jobs')
    async def create(request: Request):
        options = await small_json(request)
        if isinstance(options, dict):
            options.setdefault('singleSubject', single_subject)
        return store.create(options)

    @app.get('/v1/jobs/{identifier}')
    def status(identifier: str):
        value = store.get(identifier)
        # Face identity embeddings and filesystem details never leave the PC.
        return {key: value[key] for key in ['id', 'state', 'message', 'progress', 'frames', 'changed', 'options']} | {'offsets': store.offsets(identifier)}

    @app.put('/v1/jobs/{identifier}/{kind}')
    async def upload(identifier: str, kind: str, request: Request, offset: int = 0):
        data = bytearray()
        async for chunk in request.stream():
            data.extend(chunk)
            if len(data) > CHUNK_UPLOAD:
                raise HTTPException(413, '单块上传超过 4 MiB')
        return dict(offset=store.upload(identifier, kind, offset, data))

    @app.post('/v1/jobs/{identifier}/start')
    async def start(identifier: str, request: Request):
        body = await small_json(request)
        if not isinstance(body, dict):
            raise ValueError('素材校验参数错误')
        with guard, store.lock:
            if active['id'] is not None:
                raise HTTPException(409, '已有任务正在处理，请先暂停')
            value = store.get(identifier)
            if value['state'] == 'done':
                return {'state': 'done'}
            if value['state'] == 'uploading':
                for kind in ('photo', 'video'):
                    path = store.directory(identifier) / (kind + '.bin')
                    if not path.exists() or not path.stat().st_size or digest(path) != body.get(kind):
                        raise ValueError('上传素材不完整或校验失败，请继续上传')
                store.patch(identifier, inputs={kind: body[kind] for kind in ('photo', 'video')})
            else:
                for kind, expected in value['inputs'].items():
                    if digest(store.directory(identifier) / (kind + '.bin')) != expected:
                        raise ValueError('素材校验失败，请重新创建任务')
            pause = threading.Event()
            active.update(id=identifier, pause=pause)
            store.patch(identifier, state='queued', message='正在准备 GPU 任务…')
            def work():
                try:
                    runner(store, identifier, pause)
                except Exception as error:
                    # Detailed exceptions stay on the private computer, never in API responses.
                    details = traceback.format_exc()
                    try:
                        (store.directory(identifier) / 'error.log').write_text(details, encoding='utf-8')
                    except OSError:
                        pass
                    print(f'LocalFace task {identifier} failed. Private traceback follows:', file=sys.stderr, flush=True)
                    print(details, file=sys.stderr, flush=True)
                    message = str(error) if isinstance(error, (ValueError, ProcessingError)) else str(ProcessingError('任务处理', error))
                    store.patch(identifier, state='failed', message=message)
                finally:
                    with guard:
                        active.update(id=None, pause=None)
            executor.submit(work)
        return {'state': 'queued'}

    @app.post('/v1/jobs/{identifier}/pause')
    def pause(identifier: str):
        with guard:
            store.get(identifier)
            if active['id'] == identifier:
                active['pause'].set()
                store.patch(identifier, state='pausing', message='正在暂停；等待当前推理结束…')
            return {'state': store.get(identifier)['state']}

    @app.get('/v1/jobs/{identifier}/result')
    def result(identifier: str):
        if store.get(identifier)['state'] != 'done':
            raise HTTPException(409, '结果尚未完成')
        return FileResponse(store.directory(identifier) / 'result.mp4', media_type='video/mp4', filename='LocalFace-result.mp4')

    @app.delete('/v1/jobs/{identifier}')
    def delete(identifier: str):
        with guard, store.lock:
            if active['id'] == identifier:
                raise HTTPException(409, '请先暂停并等待任务停止')
            shutil.rmtree(store.directory(identifier))
            return {'deleted': True}

    app.state.executor = executor
    app.state.active = active
    return app


def pairing(directory):
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import NameOID
    directory.mkdir(parents=True, exist_ok=True)
    settings = directory / 'pairing.json'
    key_path, cert_path = directory / 'server.key', directory / 'server.crt'
    if not key_path.exists() or not cert_path.exists():
        key = rsa.generate_private_key(public_exponent=65537, key_size=3072)
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'LocalFace Private PC')])
        now = datetime.now(timezone.utc)
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=5))
                .not_valid_after(now + timedelta(days=3650)).sign(key, hashes.SHA256()))
        key_path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                              serialization.NoEncryption()))
        key_path.chmod(0o600)
        cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    if not settings.exists():
        atomic_json(settings, {'token': secrets.token_urlsafe(32)})
        settings.chmod(0o600)
    token = json.loads(settings.read_text())['token']
    cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
    fingerprint = cert.fingerprint(hashes.SHA256()).hex()
    return token, fingerprint, key_path, cert_path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--bind', default='0.0.0.0')
    parser.add_argument('--port', type=int, default=8765)
    parser.add_argument('--single-subject', action='store_true', help='Only for videos known to contain the same person throughout')
    args = parser.parse_args()
    for name in ('ffmpeg', 'ffprobe'):
        if not shutil.which(name):
            raise SystemExit(f'Missing {name}. Install FFmpeg and add it to PATH.')
    from engine import Engine
    from processor import process
    print('Checking pinned models and CUDA. CPU fallback is disabled…', flush=True)
    engine = Engine(HERE / 'private/models')
    token, fingerprint, key, cert = pairing(HERE / 'private')
    store = Store(HERE / 'private/jobs')
    app = create_app(store, token, lambda s, i, p: process(s, i, engine, p), single_subject=args.single_subject)
    print("Video mode: " + ("SINGLE SUBJECT - identity gate disabled for a sole face; new jobs only" if args.single_subject else "strict identity tracking"), flush=True)
    print('\nLocalFace private PC ready. Keep these pairing details private:')
    try:
        for address in sorted(set(socket.gethostbyname_ex(socket.gethostname())[2])):
            if local_address(address):
                print(f'PC address: https://{address}:{args.port}')
    except OSError:
        print(f'PC address: https://<your LAN IPv4>:{args.port}')
    print('Certificate SHA256:', fingerprint)
    print('Pairing key:', token)
    print('Allow only Private-network firewall access. Do not forward this port to the Internet.\n')
    import uvicorn
    uvicorn.run(app, host=args.bind, port=args.port, ssl_keyfile=str(key), ssl_certfile=str(cert),
                access_log=False, proxy_headers=False, limit_concurrency=8, timeout_keep_alive=5)


if __name__ == '__main__':
    main()
