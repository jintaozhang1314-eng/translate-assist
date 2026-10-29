"""Atomic task metadata, bounded resumable uploads and validated chunk checkpoints."""
import hashlib
import json
import os
from pathlib import Path
import re
import threading
import uuid

MAX_VIDEO = 2_000_000_000
MAX_PHOTO = 32_000_000
CHUNK_UPLOAD = 4 * 1024 * 1024


def digest(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def atomic_json(path, value):
    path = Path(path)
    temp = path.with_suffix('.tmp')
    with temp.open('w', encoding='utf-8') as stream:
        json.dump(value, stream, ensure_ascii=False)
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temp, path)


def validate_options(value):
    if not isinstance(value, dict):
        raise ValueError('参数格式错误')
    result = {**dict(fps=10, restore=True, strength=.5, semanticBlend=True, audio=True, feather=6, preview=False, singleSubject=False), **value}
    if set(result) != {'fps', 'restore', 'strength', 'semanticBlend', 'audio', 'feather', 'preview', 'singleSubject'}:
        raise ValueError('未知处理参数')
    if type(result['fps']) is not int or result['fps'] not in (5, 10, 15):
        raise ValueError('帧率仅支持 5 / 10 / 15')
    if type(result['feather']) is not int or not 1 <= result['feather'] <= 20:
        raise ValueError('融合柔和度错误')
    if type(result['strength']) not in (int, float) or not 0 <= result['strength'] <= 1:
        raise ValueError('修复强度错误')
    if any(type(result[key]) is not bool for key in ['restore', 'semanticBlend', 'audio', 'preview', 'singleSubject']):
        raise ValueError('开关参数错误')
    return result


class Store:
    def __init__(self, root):
        self.root = Path(root)
        self.root.mkdir(parents=True, exist_ok=True)
        self.lock = threading.RLock()
        # A process exit never silently restarts a GPU job; explicit resume is safe.
        for path in self.root.glob('*/job.json'):
            value = json.loads(path.read_text(encoding='utf-8'))
            if value['state'] in ('running', 'queued', 'pausing'):
                value.update(state='paused', message='电脑端已重启，点击继续恢复已保存分段')
                atomic_json(path, value)

    def directory(self, identifier):
        if not re.fullmatch('[0-9a-f]{32}', identifier):
            raise ValueError('无效任务编号')
        directory = self.root / identifier
        if not (directory / 'job.json').exists():
            raise FileNotFoundError('任务不存在')
        return directory

    def get(self, identifier):
        with self.lock:
            return json.loads((self.directory(identifier) / 'job.json').read_text(encoding='utf-8'))

    def patch(self, identifier, **changes):
        with self.lock:
            value = self.get(identifier)
            value.update(changes)
            atomic_json(self.directory(identifier) / 'job.json', value)
            return value

    def create(self, options):
        options = validate_options(options)
        with self.lock:
            if len(list(self.root.glob('*/job.json'))) >= 10:
                raise ValueError('最多保留 10 个任务，请先删除旧任务及素材')
            identifier = uuid.uuid4().hex
            directory = self.root / identifier
            directory.mkdir()
            value = dict(id=identifier, state='uploading', message='等待上传照片和视频', progress=0,
                         options=options, chunks=[], changed=0, frames=0, reference=None)
            atomic_json(directory / 'job.json', value)
            return value

    def upload(self, identifier, kind, offset, data):
        if kind not in ('photo', 'video') or offset < 0 or not data or len(data) > CHUNK_UPLOAD:
            raise ValueError('上传块无效')
        with self.lock:
            value = self.get(identifier)
            if value['state'] != 'uploading':
                raise ValueError('任务已开始，不能修改素材')
            path = self.directory(identifier) / (kind + '.bin')
            length = path.stat().st_size if path.exists() else 0
            if length != offset:
                raise ValueError(f'上传位置不匹配；服务器位置 {length}')
            if offset + len(data) > (MAX_PHOTO if kind == 'photo' else MAX_VIDEO):
                raise ValueError('素材超过大小限制')
            with path.open('ab') as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
            return offset + len(data)

    def offsets(self, identifier):
        directory = self.directory(identifier)
        return {kind: (directory / (kind + '.bin')).stat().st_size if (directory / (kind + '.bin')).exists() else 0
                for kind in ('photo', 'video')}

    def validate_chunks(self, identifier):
        value = self.get(identifier)
        end = 0
        for index, chunk in enumerate(value['chunks']):
            path = self.directory(identifier) / f'chunk-{index:05}.mp4'
            if chunk['start'] != end or chunk['end'] <= end or digest(path) != chunk['sha256']:
                raise ValueError('分段校验失败，请删除任务重新上传')
            end = chunk['end']
        return end
