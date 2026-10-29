"""Explicit CPU reference test for development, never a production fallback or GPU benchmark."""
import argparse
import json
from pathlib import Path
import shutil
import tempfile
import time
import zipfile
import cv2
import numpy as np
from engine import Engine, area
from jobs import atomic_json


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--assets', type=Path, required=True)
    parser.add_argument('--cache', type=Path, required=True)
    parser.add_argument('--photo', type=Path, required=True, help='Public reference image; never uploaded')
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--single-subject', action='store_true')
    parser.add_argument('--fp32', action='store_true', help='Use verified original PC FP32 models')
    parser.add_argument('--video', action='store_true', help='Also run a short actual neural video through checkpoints/FFmpeg')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp) / 'models'
        directory.mkdir()
        manifest = json.loads((args.assets / 'manifest.json').read_text())
        import hashlib
        from jobs import digest
        # Copy only a verified detector from the pinned InsightFace archive.
        expected = manifest['sources']['buffalo_l.zip']['sha256']
        if digest(args.cache / 'buffalo_l.zip') != expected:
            raise ValueError('Reference detector archive failed checksum')
        for name in manifest['files']:
            try:
                (directory / name).hardlink_to(args.assets / name)
            except OSError:
                shutil.copyfile(args.assets / name, directory / name)
        with zipfile.ZipFile(args.cache / 'buffalo_l.zip') as archive:
            detector = archive.read('det_10g.onnx')
        (directory / 'det_10g.onnx').write_bytes(detector)
        manifest['files']['det_10g.onnx'] = dict(sha256=hashlib.sha256(detector).hexdigest(), bytes=len(detector))
        atomic_json(directory / 'manifest.json', manifest)
        if args.fp32:
            cache = directory.parent / 'cache'
            cache.mkdir()
            for name in ['inswapper_128.onnx', 'w600k_r50.onnx']:
                try:
                    (cache / name).hardlink_to(args.cache / name)
                except OSError:
                    shutil.copyfile(args.cache / name, cache / name)
            from upgrade_precision import upgrade
            upgrade(directory.parent)
            manifest = json.loads((directory / 'manifest.json').read_text())
        engine = Engine(directory, cuda=False)
        photo = cv2.imread(str(args.photo))
        faces = sorted(engine.detect(photo), key=lambda f: f['box'][0])
        if len(faces) < 2:
            raise ValueError('Reference image must have at least two faces for identity swap test')
        def crop(face):
            x1, y1, x2, y2 = face['box']; side = max(x2-x1, y2-y1) * 1.8
            x, y = (x1+x2)/2, (y1+y2)/2
            return photo[max(0, int(y-side/2)):int(y+side/2), max(0, int(x-side/2)):int(x+side/2)].copy()
        source, target = crop(faces[0]), crop(faces[-1])
        engine.source(source)
        start = time.monotonic()
        output, changed = engine.process(target, dict(restore=True, strength=.5, semanticBlend=True, feather=6, singleSubject=args.single_subject))
        assert changed and output.shape == target.shape
        difference = float(np.abs(output.astype('float32')-target).mean())
        assert difference > .5
        args.report.parent.mkdir(parents=True, exist_ok=True)
        cv2.imwrite(str(args.report.with_suffix('.jpg')), np.concatenate([target, output], axis=1))
        atomic_json(args.report, dict(scope='CPU reference image and optional short video; not Windows CUDA or 1660 speed validation',
            provider='CPUExecutionProvider', image_inference_seconds=time.monotonic()-start, changed=changed,
            pixel_difference=difference, models=list(manifest['files']), shape=list(output.shape)))
        if args.video:
            import subprocess
            import threading
            from jobs import Store
            from processor import process
            store = Store(directory / 'jobs')
            identifier = store.create(dict(fps=5, preview=True, singleSubject=args.single_subject))['id']
            job = store.directory(identifier)
            cv2.imwrite(str(directory / 'source.png'), source)
            cv2.imwrite(str(directory / 'target.png'), target)
            (job / 'photo.bin').write_bytes((directory / 'source.png').read_bytes())
            subprocess.run(['ffmpeg', '-v', 'error', '-y', '-loop', '1', '-i', str(directory / 'target.png'),
                            '-vf', 'scale=216:230', '-t', '0.4', '-r', '5', '-c:v', 'libx264', '-threads', '1',
                            '-pix_fmt', 'yuv420p', str(directory / 'input.mp4')], check=True)
            shutil.copyfile(directory / 'input.mp4', job / 'video.bin')
            process(store, identifier, engine, threading.Event())
            value = store.get(identifier)
            assert value['state'] == 'done' and value['changed'] == 2 and value['frames'] == 2
            shutil.copyfile(job / 'result.mp4', args.report.with_suffix('.mp4'))
            report = json.loads(args.report.read_text())
            report['video'] = dict(frames=value['frames'], changed=value['changed'], state=value['state'], duration_seconds=.4)
            atomic_json(args.report, report)
        print(args.report.read_text())


if __name__ == '__main__':
    main()
