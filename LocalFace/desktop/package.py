"""Build a source-only PC distribution; never include private data, weights or keys."""
from pathlib import Path
import zipfile

root = Path(__file__).resolve().parents[1]
output = root / 'build/LocalFace-PC.zip'
output.parent.mkdir(parents=True, exist_ok=True)
paths = list((root / 'desktop').glob('*.py')) + list((root / 'desktop').glob('*.bat')) + list((root / 'desktop').glob('*.txt'))
paths += list((root / 'desktop/tests').glob('*.py'))
paths += [root / 'desktop/.gitignore', root / '.gitignore', root / 'desktop/README.md', root / 'tools/prepare_models.py',
          root / 'app/src/main/assets/models/manifest.json', root / 'MODEL_LICENSES.md']
# Include the complete licenses, including bundled third-party notices.
paths += list((root / 'app/src/main/assets/licenses').rglob('*'))
with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED) as archive:
    for path in paths:
        if path.is_file():
            archive.write(path, Path('LocalFace') / path.relative_to(root))
print(output)
