"""Use verified original FP32 models on PC; reuse downloads, leave phone assets intact."""
from pathlib import Path
import json
import shutil
from jobs import atomic_json, digest

IDENTITY_SHA = '4c06341c33c2ca1f86781dab0e829f88ad5b64be9fba56e56bc9ebdefc619e43'
SWAP_SHA = 'e4a3f08c753cb72d04e10aa0f7dbe3deebbf39567d4ead6dce08e98aa49e16af'


def upgrade(root=None):
    root = Path(root or Path(__file__).resolve().parent / 'private')
    cache, models = root / 'cache', root / 'models'
    path = models / 'manifest.json'
    manifest = json.loads(path.read_text(encoding='utf-8'))
    originals = [('inswapper_128.onnx', 'swapper-fp32.onnx', SWAP_SHA),
                 ('w600k_r50.onnx', 'identity-fp32.onnx', IDENTITY_SHA)]
    # Verify all originals before changing anything; no downloads or conversions needed.
    for source, _, expected in originals:
        file = cache / source
        if not file.exists():
            raise RuntimeError(f'缺少原始模型 {file.name}；请先完成 prepare.py，勿删除 cache')
        if digest(file) != expected:
            raise RuntimeError(f'原始模型校验失败：{file.name}')
    for source, target, expected in originals:
        print(f'Preparing PC FP32 model: {target}', flush=True)
        destination = models / target
        temporary = destination.with_suffix('.part')
        shutil.copyfile(cache / source, temporary)
        if digest(temporary) != expected:
            raise RuntimeError(f'复制后校验失败：{target}')
        temporary.replace(destination)
        manifest['files'][target] = dict(sha256=expected, bytes=destination.stat().st_size)
    manifest['files'].pop('swapper-fp16.onnx', None)
    manifest['files'].pop('identity-fp16.onnx', None)
    manifest['pc_precision'] = 'fp32'
    atomic_json(path, manifest)
    print('PC FP32 models ready. Restart server and create a new task; phone models unchanged.', flush=True)


if __name__ == '__main__':
    upgrade()
