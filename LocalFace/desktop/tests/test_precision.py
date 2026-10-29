import hashlib
import json
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import pytest
import upgrade_precision as precision


def test_upgrade_verifies_both_sources_before_manifest_change(tmp_path, monkeypatch):
    (tmp_path / 'cache').mkdir();(tmp_path / 'models').mkdir()
    manifest = tmp_path / 'models/manifest.json'
    manifest.write_text(json.dumps({'files': {'swapper-fp16.onnx': {}, 'identity-fp16.onnx': {}}}))
    (tmp_path / 'cache/inswapper_128.onnx').write_bytes(b'swap')
    (tmp_path / 'cache/w600k_r50.onnx').write_bytes(b'identity')
    monkeypatch.setattr(precision, 'SWAP_SHA', hashlib.sha256(b'swap').hexdigest())
    monkeypatch.setattr(precision, 'IDENTITY_SHA', hashlib.sha256(b'identity').hexdigest())
    precision.upgrade(tmp_path)
    data = json.loads(manifest.read_text())
    assert data['pc_precision'] == 'fp32'
    assert set(data['files']) == {'swapper-fp32.onnx', 'identity-fp32.onnx'}
    assert (tmp_path / 'models/swapper-fp32.onnx').read_bytes() == b'swap'
    original = manifest.read_bytes()
    (tmp_path / 'cache/w600k_r50.onnx').write_bytes(b'corrupt')
    with pytest.raises(RuntimeError, match='校验失败'):
        precision.upgrade(tmp_path)
    assert manifest.read_bytes() == original


def test_windows_dll_directories_persist_for_lazy_cudnn(tmp_path, monkeypatch):
    import runtime
    from types import SimpleNamespace
    folder = tmp_path / 'Lib/site-packages/nvidia/cudnn/bin'
    folder.mkdir(parents=True)
    (folder / 'cudnn64_9.dll').touch()
    (folder / 'cudnn_engines_tensor_ir64_9.dll').touch()
    handles = []
    monkeypatch.setattr(runtime, 'sys', SimpleNamespace(platform='win32', prefix=str(tmp_path)))
    fake_os = SimpleNamespace(environ={'PATH': 'original-path'}, pathsep=';', add_dll_directory=lambda path: handles.append(path) or object())
    monkeypatch.setattr(runtime, 'os', fake_os)
    monkeypatch.setattr(runtime, '_DLL_HANDLES', [])
    runtime.configure_dlls()
    assert handles == [str(folder.resolve())]
    assert len(runtime._DLL_HANDLES) == 1
    assert fake_os.environ['PATH'] == str(folder.resolve()) + ';original-path'
