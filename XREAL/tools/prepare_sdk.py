"""Stage a developer-supplied XREAL SDK. Does not fetch code or install an app."""
from pathlib import Path
import hashlib
import json
import shutil
import sys
import tarfile

project = Path(__file__).resolve().parents[1] / 'UnityProject'
target = project / 'com.xreal.xr.tar.gz'
name = 'nractivitylife_6-release.aar'
plugin = project / 'Assets' / 'Plugins' / 'Android' / name

def main():
    if len(sys.argv) > 2:
        raise SystemExit('Usage: python3 tools/prepare_sdk.py [path to XREAL SDK 3.1.0 tar.gz]')
    source = Path(sys.argv[1]).expanduser().resolve() if len(sys.argv)==2 else target
    if not source.is_file():
        raise SystemExit('Supply the Unity package from XREAL SDK 3.1.0. See XREAL/README.md.')
    with tarfile.open(source, 'r:gz') as sdk:
        def read(filename, limit):
            entry = sdk.getmember('package/' + filename)
            if not entry.isfile() or not (0 < entry.size <= limit):
                raise SystemExit('Unexpected package member: ' + filename)
            return sdk.extractfile(entry).read()
        info = json.loads(read('package.json', 1024**2))
        if (info['name'], info['version']) != ('com.xreal.xr', '3.1.0'):
            raise SystemExit('Expected com.xreal.xr 3.1.0')
        blob = read('Runtime/Plugins/Android/' + name, 1024**2)
        if hashlib.sha256(blob).hexdigest() != '6a3ac050a08118be1132f6f26191c07b4bed4c665e01440e8c90a554b8d1799b':
            raise SystemExit('Unexpected Android lifecycle bridge. Check SDK version.')
    if source != target.resolve():
        if target.exists():
            raise SystemExit('An SDK archive already exists. Run without an argument to verify it.')
        shutil.copyfile(source, target)
    if plugin.is_file() and plugin.read_bytes() != blob:
        raise SystemExit('A different Android bridge exists. Check it before replacing it.')
    if not plugin.exists():
        plugin.write_bytes(blob)
    print('XREAL SDK 3.1.0 and Unity 6 Android bridge ready.')

if __name__ == '__main__':
    main()
