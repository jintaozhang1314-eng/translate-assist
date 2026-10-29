"""Download only at setup, with pinned checksums. Processing has no download path."""
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def main():
    spec = importlib.util.spec_from_file_location('prepare_models', ROOT / 'tools/prepare_models.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    # Reuse the Android's locked, verified model preparation without changing its defaults.
    import sys
    sys.argv = ['prepare_models', '--cache', str(HERE / 'private/cache')]
    module.main()
    output = HERE / 'private/models'
    output.mkdir(parents=True, exist_ok=True)
    assets = ROOT / 'app/src/main/assets/models'
    manifest = json.loads((assets / 'manifest.json').read_text())
    for name in manifest['files']:
        shutil.copyfile(assets / name, output / name)
    with zipfile.ZipFile(HERE / 'private/cache/buffalo_l.zip') as archive:
        data = archive.read('det_10g.onnx')
    # The containing archive is SHA-256 verified by prepare_models before extraction.
    (output / 'det_10g.onnx').write_bytes(data)
    manifest['files']['det_10g.onnx'] = {'sha256': hashlib.sha256(data).hexdigest(), 'bytes': len(data)}
    (output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    from upgrade_precision import upgrade
    upgrade(HERE / 'private')
    print('Models ready. Network is not needed for processing.')


if __name__ == '__main__':
    main()
