"""Keep matching build symbols separate from public application packages."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import zipfile


def sha256(path):
    with path.open('rb') as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
        return digest.hexdigest()


def archive(root, platform, architecture=None):
    root = Path(root).resolve()
    architecture = architecture or ('x64' if platform == 'windows' else 'arm64')
    if platform not in {'android', 'windows', 'ios'} or architecture not in {'x64', 'arm64'}:
        raise ValueError('Unsupported symbol target')
    if platform != 'windows' and architecture != 'arm64':
        raise ValueError('Mobile release symbols must use arm64')
    match = re.search(r'^version:\s*(\d+\.\d+\.\d+\+\d+)\s*$', (root / 'pubspec.yaml').read_text(encoding='utf-8'), re.M)
    if not match:
        raise ValueError('Invalid application version')
    version = match.group(1)
    if platform == 'windows':
        base = root / 'build/windows' / architecture
        candidates = list(base.rglob('*.pdb'))
        binaries = list((base / 'runner/Release').glob('*.exe')) + list((base / 'runner/Release').glob('*.dll'))
        binaries += list((base / 'runner/Release/data').glob('app.so'))
    elif platform == 'android':
        base = root / 'build'
        candidates = list(base.glob('app/outputs/mapping/release/mapping.txt'))
        candidates += list(base.glob('app/outputs/native-debug-symbols/release/*.zip'))
        candidates += list(base.glob('asterlink-xcrash/intermediates/cxx/RelWithDebInfo/**/obj/arm64-v8a/*.so'))
        binaries = list(base.glob('app/intermediates/merged_native_libs/release/**/arm64-v8a/*.so'))
    else:
        base = root / 'build/ios'
        candidates = [p for folder in base.rglob('*.dSYM') for p in folder.rglob('*') if p.is_file()]
        binaries = [p for p in base.glob('iphoneos/Runner.app/Frameworks/*.framework/*') if p.is_file() and not p.suffix]
        binaries += list(base.glob('iphoneos/Runner.app/Runner'))
    if not any(p.is_file() for p in candidates):
        raise ValueError(f'No {platform} symbols found; native symbols are required')
    base = root / 'build'
    dart = list((base / 'symbols' / f'{platform}-{architecture}').glob('*.symbols'))
    if not dart:
        raise ValueError('Dart symbols are missing; use the existing platform build script')
    candidates += dart
    selected = sorted({p.resolve() for p in candidates if p.is_file() and not p.is_symlink()})
    if not selected:
        raise ValueError(f'No {platform} symbols found; do not publish an untraceable build')
    for path in selected + binaries:
        if not path.resolve().is_relative_to(base.resolve()):
            raise ValueError('Symbol path escapes the build directory')
    commit = subprocess.check_output(['git', '-C', str(root), 'rev-parse', 'HEAD'], text=True).strip()
    dirty = bool(subprocess.check_output(['git', '-C', str(root), 'status', '--porcelain', '--untracked-files=no'], text=True).strip())
    metadata = {'version': version, 'commit': commit, 'dirty': dirty, 'platform': platform,
                'architecture': architecture, 'runId': os.environ.get('GITHUB_RUN_ID', 'local'),
                'attempt': os.environ.get('GITHUB_RUN_ATTEMPT', ''),
                'symbols': {p.relative_to(base).as_posix(): sha256(p) for p in selected},
                'binaries': {p.relative_to(base).as_posix(): sha256(p) for p in binaries},
                'note': 'Prebuilt third-party libraries may lack symbols; match their build IDs and versions separately.'}
    output = root / '.local/symbols'
    output.mkdir(parents=True, exist_ok=True)
    target = output / f'{platform}-{architecture}-{version}.zip'
    with zipfile.ZipFile(target, 'w', compression=zipfile.ZIP_DEFLATED) as archive_file:
        for path in selected:
            archive_file.write(path, path.relative_to(base).as_posix())
        archive_file.writestr('build.json', json.dumps(metadata, ensure_ascii=False, indent=2))
    print(f'Saved {len(selected)} symbol files: {target}')
    return target


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', required=True, choices=['android', 'windows', 'ios'])
    parser.add_argument('--architecture', choices=['x64', 'arm64'])
    args = parser.parse_args()
    archive(Path(__file__).resolve().parents[1], args.platform, args.architecture)
