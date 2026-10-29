"""Register NVIDIA wheel DLLs, including cuDNN's lazily loaded engine sublibraries."""
import os
from pathlib import Path
import sys

_DLL_HANDLES = []


def configure_dlls():
    if sys.platform != 'win32':
        return
    site = Path(sys.prefix) / 'Lib/site-packages/nvidia'
    folders = sorted({path.parent.resolve() for path in site.glob('**/*.dll')})
    if not folders:
        return
    os.environ['PATH'] = os.pathsep.join(map(str, folders)) + os.pathsep + os.environ.get('PATH', '')
    for folder in folders:
        # Handles must stay alive throughout inference, not only initial model loading.
        _DLL_HANDLES.append(os.add_dll_directory(str(folder)))
