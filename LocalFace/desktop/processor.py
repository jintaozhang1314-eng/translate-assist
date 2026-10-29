import json
from collections import Counter
import math
import os
from pathlib import Path
import shutil
import subprocess
import time

os.environ.setdefault('OPENCV_IO_MAX_IMAGE_PIXELS', '25000000')
import cv2
import numpy as np
from jobs import atomic_json, digest
from diagnostics import call, ProcessingError

FORMATS = 'mov,matroska,webm,avi'


def probe(path):
    result = subprocess.run(['ffprobe', '-v', 'error', '-protocol_whitelist', 'file,pipe',
                             '-format_whitelist', FORMATS, '-show_format', '-show_streams', '-of', 'json', str(path)],
                            capture_output=True, timeout=30)
    (Path(path).parent / 'probe.log').write_bytes(result.stderr)
    result.check_returncode()
    data = json.loads(result.stdout)
    stream = next((s for s in data['streams'] if s['codec_type'] == 'video'), None)
    if stream is None:
        raise ValueError('视频没有图像轨道')
    duration = float(data['format'].get('duration', stream.get('duration', 0)))
    if not math.isfinite(duration) or not 0 < duration <= 300.5:
        raise ValueError('仅支持 5 分钟以内视频')
    w, h = stream['width'], stream['height']
    if min(w, h) < 16 or max(w, h) > 8192:
        raise ValueError('视频尺寸不支持')
    rotation = next((int(s.get('rotation', 0)) for s in stream.get('side_data_list', []) if 'rotation' in s),
                    int(stream.get('tags', {}).get('rotate', 0)))
    if abs(rotation) % 180 == 90:
        w, h = h, w
    scale = min(1, 1280 / max(w, h), 720 / min(w, h))
    return min(duration, 300), max(2, int(w * scale) // 2 * 2), max(2, int(h * scale) // 2 * 2)


def run_checked(command, timeout=300, log_path=None):
    # Native messages are not returned through the API: paths and metadata stay local.
    with open(log_path or os.devnull, 'ab') as log:
        result = subprocess.run(command, stdout=subprocess.DEVNULL, stderr=log, timeout=timeout)
    if result.returncode:
        raise RuntimeError('视频编解码失败；请检查 FFmpeg 安装、素材格式和可用空间')


def spawn(command, log_path, **kwargs):
    with open(log_path, 'ab') as log:
        return subprocess.Popen(command, stderr=log, **kwargs)


def process(store, identifier, engine, pause):
    directory = store.directory(identifier)
    value = store.get(identifier)
    options = value['options']
    signature = getattr(engine, 'signature', 'test-engine')
    if value.get('model_signature', signature) != signature:
        raise ValueError('模型版本已更改，请删除旧任务后重新处理')
    store.patch(identifier, model_signature=signature)
    duration, width, height = call('视频信息读取（FFprobe）', probe, directory / 'video.bin')
    if options['preview']:
        duration = min(duration, 3)
    fps = options['fps']
    total = math.ceil(duration * fps)
    if shutil.disk_usage(directory).free < 4_000_000_000:
        raise ValueError('电脑任务磁盘至少需要 4 GB 剩余空间')
    start = store.validate_chunks(identifier)
    photo = cv2.imdecode(np.fromfile(directory / 'photo.bin', dtype=np.uint8), cv2.IMREAD_COLOR)
    if photo is None:
        raise ValueError('照片无法读取，请选择 JPEG 或 PNG')
    if max(photo.shape[:2]) > 1600:
        photo = cv2.resize(photo, None, fx=1600 / max(photo.shape[:2]), fy=1600 / max(photo.shape[:2]))
    call('照片人脸检测 / 身份提取', engine.source, photo, value['reference'])
    started = time.monotonic()
    initial = start
    store.patch(identifier, state='running', message='GPU 换脸 / 修复 / 融合中', total=total)
    for first in range(start, total, fps * 2):
        if pause.is_set():
            store.patch(identifier, state='paused', message='已暂停；已完成分段保留')
            return
        value = store.get(identifier)
        end = min(total, first + fps * 2)
        count = end - first
        temp = directory / 'encoding.mp4'
        # Exact frame count, relative timestamps per independently seekable 2-second chunk.
        decoder = spawn(['ffmpeg', '-v', 'error', '-nostdin', '-threads', '2',
            '-ss', str(first / fps), '-protocol_whitelist', 'file,pipe', '-format_whitelist', FORMATS,
            '-i', str(directory / 'video.bin'), '-an', '-vf',
            f'fps={fps},scale={width}:{height},tpad=stop_mode=clone:stop_duration=1',
            '-frames:v', str(count), '-f', 'rawvideo', '-pix_fmt', 'bgr24', '-threads', '2', 'pipe:1'],
            stdout=subprocess.PIPE, log_path=directory / 'decode.log')
        try:
            encoder = spawn(['ffmpeg', '-v', 'error', '-nostdin', '-y', '-f', 'rawvideo', '-pix_fmt', 'bgr24',
                '-s', f'{width}x{height}', '-r', str(fps), '-i', 'pipe:0', '-an', '-c:v', 'libx264', '-preset', 'fast',
                '-crf', '19', '-pix_fmt', 'yuv420p', '-threads', '2', '-movflags', '+faststart', str(temp)],
                stdin=subprocess.PIPE, log_path=directory / 'encode.log', stdout=subprocess.DEVNULL)
        except Exception:
            decoder.kill()
            decoder.wait()
            decoder.stdout.close()
            raise
        changed = 0
        skips = Counter()
        try:
            for index in range(count):
                if pause.is_set():
                    store.patch(identifier, state='paused', message='已暂停；当前未完成分段将在继续时重做')
                    return
                data = decoder.stdout.read(width * height * 3)
                if len(data) != width * height * 3:
                    raise ProcessingError('视频解码（见 decode.log）', RuntimeError('视频解码提前结束'))
                image = np.frombuffer(data, np.uint8).reshape(height, width, 3).copy()
                image, did_change = call(f'第 {first+index+1} 帧人脸检测 / 换脸 / 增强', engine.process, image, options)
                changed += int(did_change)
                if not did_change:
                    skips[getattr(engine, "last_reason", "unknown")] += 1
                cv2.putText(image, 'AI FACE EDIT', (12, height - 16), cv2.FONT_HERSHEY_SIMPLEX,
                            .55, (255, 255, 255), 2, cv2.LINE_AA)
                call('视频帧编码（见 encode.log）', encoder.stdin.write, image.tobytes())
                done = first + index + 1
                seconds = max(.001, time.monotonic() - started)
                rate = (done - initial) / seconds
                store.patch(identifier, progress=int(done * 95 / total),
                            message=f'GPU 处理中 {done}/{total} 帧，累计换脸 {value["changed"]+changed} 帧，{rate:.2f} 帧/秒；本段跳过：未检出 {skips["no_face"]}、身份 {skips["identity"]}、多人 {skips["ambiguous"]}、遮罩 {skips["mask"]}；预计剩余 {int((total-done)/rate)} 秒')
            encoder.stdin.close()
            if encoder.wait(timeout=60) != 0 or decoder.wait(timeout=30) != 0:
                raise ProcessingError('视频分段编码（见 decode/encode.log）', RuntimeError('视频分段编码失败'))
        finally:
            for process_ in (decoder, encoder):
                if process_.poll() is None:
                    process_.kill()
                process_.wait()
            decoder.stdout.close()
            if not encoder.stdin.closed:
                try:
                    encoder.stdin.close()
                except OSError:
                    pass
        value = store.get(identifier)
        chunk = directory / f'chunk-{len(value["chunks"]):05}.mp4'
        os.replace(temp, chunk)
        record = dict(start=first, end=end, sha256=digest(chunk))
        store.patch(identifier, chunks=value['chunks'] + [record], frames=end, changed=value['changed'] + changed,
                    skip_counts=dict(Counter(value.get('skip_counts', {}))+skips),
                    reference=engine.reference.tolist() if engine.reference is not None else None)
    value = store.get(identifier)
    if value['changed'] == 0:
        raise ValueError(f'未识别到可稳定替换的人脸；跳过统计：{value.get("skip_counts", {})}')
    if pause.is_set():
        store.patch(identifier, state='paused', message='分段已保存，继续即可合成成品')
        return
    store.patch(identifier, message='正在合并分段与原音…', progress=96)
    listing = directory / 'concat.txt'
    listing.write_text(''.join(f"file 'chunk-{i:05}.mp4'\n" for i in range(len(value['chunks']))), encoding='utf-8')
    command = ['ffmpeg', '-v', 'error', '-nostdin', '-y', '-f', 'concat', '-safe', '1', '-i', str(listing)]
    if options['audio']:
        command += ['-protocol_whitelist', 'file,pipe', '-format_whitelist', FORMATS, '-i', str(directory / 'video.bin'),
                    '-map', '0:v:0', '-map', '1:a:0?', '-c:a', 'aac', '-b:a', '192k']
    else:
        command += ['-map', '0:v:0', '-an']
    command += ['-c:v', 'copy', '-t', str(total / fps), '-movflags', '+faststart', str(directory / 'result.tmp.mp4')]
    call('成品合并 / 音轨处理（见 mux.log）', lambda: run_checked(command, log_path=directory / 'mux.log'))
    os.replace(directory / 'result.tmp.mp4', directory / 'result.mp4')
    labels = {'no_face': '未检测到人脸', 'identity': '身份匹配不足', 'ambiguous': '多人或身份不确定', 'mask': '融合遮罩不足', 'unknown': '其他'}
    summary = '；'.join(f'{labels.get(key, key)} {count} 帧' for key, count in value.get('skip_counts', {}).items())
    unrecorded = total-value['changed']-sum(value.get('skip_counts', {}).values())
    if unrecorded > 0:
        summary += f'；旧分段未记录原因 {unrecorded} 帧'
    if not summary:
        summary = '无跳过帧' if value['changed'] == total else '旧分段未记录跳过原因'
    print(f'LocalFace task {identifier}: {value["changed"]}/{total} frames changed; {summary}', flush=True)
    store.patch(identifier, state='done', progress=100,
                message=f'完成：{value["changed"]}/{total} 帧换脸；{summary}。可下载结果，素材保留至手动删除任务')
