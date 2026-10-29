import json
from pathlib import Path
import shutil
import subprocess
import sys
import threading
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import cv2
import numpy as np
import pytest
from jobs import Store
from processor import process, probe


@pytest.mark.skipif(not shutil.which('ffmpeg'), reason='FFmpeg required')
def test_real_codec_checkpoint_pause_resume_and_audio(tmp_path):
    store = Store(tmp_path / 'jobs')
    identifier = store.create(dict(fps=5, restore=False, semanticBlend=False))['id']
    directory = store.directory(identifier)
    original = tmp_path / 'source.mp4'
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'color=c=blue:s=160x120:r=5:d=2.2',
                    '-f', 'lavfi', '-i', 'sine=frequency=440:duration=2.2', '-c:v', 'libx264', '-threads', '1',
                    '-c:a', 'aac', '-shortest', str(original)], check=True)
    shutil.copyfile(original, directory / 'video.bin')
    ok, photo = cv2.imencode('.png', np.zeros((100, 100, 3), np.uint8))
    (directory / 'photo.bin').write_bytes(photo.tobytes())
    pause = threading.Event()
    class StubEngine:
        reference = None
        calls = 0
        last_reason = "no_face"
        def source(self, photo, reference):
            self.reference = np.array([1, 0], np.float32)
        def process(self, image, options):
            self.calls += 1
            if self.calls == 10:
                pause.set()
            changed = self.calls % 3 != 0
            if changed:
                image[0:10, 0:10] = 255
            return image, changed
    engine = StubEngine()
    process(store, identifier, engine, pause)
    value = store.get(identifier)
    assert value['state'] == 'paused'
    assert value['frames'] == 10
    assert len(value['chunks']) == 1
    pause.clear()
    process(store, identifier, engine, pause)
    assert store.get(identifier)['state'] == 'done'
    assert store.get(identifier)['frames'] == 11
    assert store.get(identifier)['changed'] == 8
    assert store.get(identifier)['skip_counts'] == {'no_face': 3}
    assert '未检测到人脸 3 帧' in store.get(identifier)['message']
    assert engine.calls == 11  # completed frames were not redone
    data = json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-show_streams', '-show_format', '-of', 'json', str(directory / 'result.mp4')]))
    assert {s['codec_type'] for s in data['streams']} == {'video', 'audio'}
    video = next(s for s in data['streams'] if s['codec_type'] == 'video')
    assert int(video['nb_frames']) == 11
    assert abs(float(data['format']['duration']) - 2.2) < .1
