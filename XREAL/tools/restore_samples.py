"""Resolve Unity dependencies and restore the nested camera prefabs referenced by the XREAL rig."""
from pathlib import Path
import json
import shutil
import subprocess
from tempfile import TemporaryDirectory

REQUIRED = (
    ('com.unity.xr.hands', '1.7.3', ('HandVisualizer',)),
    ('com.unity.xr.interaction.toolkit', '2.6.5', ('Starter Assets', 'Hands Interaction Demo')),
)


def restore(project: Path, editor: Path, log: Path):
    cache = project / 'Library' / 'PackageCache'
    assets = project / 'Assets' / 'Samples'

    def package(name, version):
        for manifest in cache.glob(name + '@*/package.json'):
            info = json.loads(manifest.read_text(encoding='utf-8-sig'))
            if info['version'] == version and info['name'] == name:
                return manifest.parent, info

    if any(package(name, version) is None for name, version, _ in REQUIRED):
        subprocess.run([str(editor), '-batchmode', '-quit', '-projectPath', str(project),
                        '-buildTarget', 'Android', '-logFile', str(log)], check=True, cwd=project)
    for name, version, samples in REQUIRED:
        result = package(name, version)
        if not result:
            raise RuntimeError(f'Package {name}@{version} unavailable. Check {log}')
        root, info = result
        paths = {s['displayName']: s['path'] for s in info['samples']}
        for sample in samples:
            source = root / paths[sample]
            dest = assets / info['displayName'] / version / sample
            if dest.exists():
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            with TemporaryDirectory(dir=dest.parent) as tmp:
                temp = Path(tmp) / sample
                shutil.copytree(source, temp)
                temp.rename(dest)
            print('Restored', dest.relative_to(project))
