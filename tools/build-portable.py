#!/usr/bin/env python3
"""Build a portable x64 desktop release with validated original packs and public assets."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    with path.open('rb') as stream:
        sha = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            sha.update(block)
        return sha.hexdigest()


def write_json(path, value):
    path.write_bytes((json.dumps(value, ensure_ascii=False, indent=2) + '\n').encode())


def command_output(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def compile_runtime(work, windows, version, dart, csc, offline):
    # Build from source without replacing either platform's live .dart_tool
    # package configuration. Keep generated metadata and debug files out of the payload.
    core = work / 'core'
    core.mkdir()
    shutil.copytree(ROOT / 'core/lib', core / 'lib')
    # The Dart compiler records the entry point's source URI in stack traces.
    # Put the identical CLI source under lib in this snapshot so its compiled URI
    # is package:lanlet_core/portable_cli/lanlet.dart on both target platforms.
    shutil.copytree(ROOT / 'core/bin', core / 'lib/portable_cli')
    for name in ('pubspec.yaml', 'pubspec.lock'):
        shutil.copyfile(ROOT / 'core' / name, core / name)
    if not dart:
        sdk = Path.home() / '.local/opt/flutter/bin/cache/dart-sdk/bin/dart'
        if windows:
            dart = shutil.which('dart.exe')
            flutter = shutil.which('dart.bat')
            if not dart and flutter:
                sdk = Path(flutter).parent / 'cache/dart-sdk/bin/dart.exe'
                dart = sdk if sdk.is_file() else None
        else:
            dart = sdk if sdk.is_file() else shutil.which('dart')
    if not dart:
        raise ValueError('Set --dart to the native Dart SDK executable for the target')
    platform = 'windows_x64' if windows else 'linux_x64'
    if platform not in command_output(dart, '--version', stderr=subprocess.STDOUT):
        raise ValueError(f'Target requires the {platform} Dart SDK')
    subprocess.run([dart, 'pub', 'get', '--enforce-lockfile', *(['--offline'] if offline else [])],
                   cwd=core, check=True)
    runtime = work / 'runtime'
    (runtime / 'desktop').mkdir(parents=True)
    exe = 'lanlet.exe' if windows else 'lanlet'
    subprocess.run([dart, 'compile', 'exe', '-DLANLET_DESKTOP_VERSION=' + version,
                    'lib/portable_cli/lanlet.dart', '-o', '../runtime/' + exe], cwd=core, check=True)
    if windows:
        shutil.copyfile(ROOT / 'desktop/windows/Lanlet.cs', runtime / 'Lanlet.cs')
        shutil.copyfile(ROOT / 'desktop/windows/lanlet.ico', runtime / 'lanlet.ico')
        for mode, name in [('winexe', 'Lanlet.Tray.exe'), ('exe', 'desktop/Lanlet.Native.exe')]:
            subprocess.run([csc, '/nologo', '/optimize+', '/platform:x64', '/target:' + mode,
                            '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll',
                            '/r:System.Web.Extensions.dll', '/r:System.Security.dll','/r:System.Management.dll',
                            '/win32icon:lanlet.ico', '/out:' + name, 'Lanlet.cs'],
                           cwd=runtime, check=True)
    return runtime


def stage(runtime, bundle, platform, version):
    # Do not recursively import a build tree. Earlier runs may have left other
    # packs, user configuration, logs or even executable helpers beside it.
    assets = json.loads((ROOT / 'desktop/release-assets.json').read_bytes())
    public = {**assets['common'], **assets.get(platform, {})}
    files = {name: ROOT / source for name, source in public.items()}
    binaries = ('lanlet.exe', 'Lanlet.Tray.exe', 'desktop/Lanlet.Native.exe') if platform == 'windows' else ('lanlet',)
    files.update({name: runtime / name for name in binaries})
    for name, source in files.items():
        target = bundle / name
        target.parent.mkdir(parents=True, exist_ok=True)
        if not source.is_file():
            raise ValueError(f'Missing runtime or release asset: {source}')
        shutil.copy(source, target)
        if name.endswith('.exe') or name == 'lanlet':
            with target.open('rb') as binary:
                header = binary.read(64)
                if platform == 'windows':
                    binary.seek(int.from_bytes(header[60:64], 'little'))
                    x64 = header[:2] == b'MZ' and binary.read(6) == b'PE\0\0\x64\x86'
                else:
                    x64 = header[:6] == b'\x7fELF\x02\x01' and header[18:20] == b'\x3e\x00'
                if not x64:
                    raise ValueError(f'Expected a native x64 binary for {platform}: {source}')
    write_json(bundle / 'desktop/distribution.json', {
        'product': 'Lanlet', 'version': version, 'platform': platform, 'architecture': 'x64',
    })


def add_packs(bundle, platform, sources, first_launch, defaults):
    pack_dir = bundle / 'desktop/packs'
    pack_dir.mkdir()
    cli = bundle / ('lanlet.exe' if platform == 'windows' else 'lanlet')
    entries = []
    ids = set()
    for index, source in enumerate(sources):
        target = pack_dir / f'{index:03d}.zip'
        shutil.copyfile(source, target)
        # Check exactly the bytes that will be shipped, using the target runtime.
        answer = command_output(cli, 'check', target.name, cwd=pack_dir)
        pack_id, version, algorithm, sha = answer.split()
        if algorithm != 'sha256' or sha != digest(target):
            raise ValueError(f'Pack digest mismatch: {source.name}')
        if pack_id in ids:
            raise ValueError(f'Duplicate preload ID: {pack_id}')
        ids.add(pack_id)
        if defaults is not None and (pack_id, version, sha) != defaults[index]:
            raise ValueError(f'Standard pack does not match mobile manifest: {source.name}')
        entries.append(dict(asset='assets/packs/' + target.name, id=pack_id,
                            version=version, digest=sha, fallbackName=source.name))
    if first_launch is not None and first_launch not in ids:
        raise ValueError('--first-launch must name a selected preload ID')
    write_json(pack_dir / 'preloads.json', dict(schema=1, firstLaunch=first_launch, packs=entries))


def make_exe(bundle, work, target, version, csc):
    zip_path = work / 'payload.zip'
    manifest = []
    with zipfile.ZipFile(zip_path, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(bundle.rglob('*')):
            if path.is_file():
                name = path.relative_to(bundle).as_posix()
                archive.write(path, name)
                manifest.append(f'{digest(path)}  {name}\n')
    (work / 'files.sha256').write_bytes(''.join(manifest).encode('ascii'))
    shutil.copyfile(ROOT / 'desktop/windows/Portable.cs', work / 'Portable.cs')
    shutil.copyfile(ROOT / 'desktop/windows/lanlet.ico', work / 'lanlet.ico')
    (work / 'Version.cs').write_text(
        'using System.Reflection;\n'
        f'[assembly: AssemblyVersion("{version}")]\n'
        f'[assembly: AssemblyFileVersion("{version}")]\n'
        f'[assembly: AssemblyInformationalVersion("{version}")]\n', encoding='ascii')
    # Real CLR manifest resources are covered by Authenticode and do not depend
    # on a fixed footer position when a publisher later signs the final EXE.
    subprocess.run([
        csc, '/nologo', '/optimize+', '/target:winexe', '/platform:x64',
        '/win32icon:lanlet.ico', '/r:System.IO.Compression.dll',
        '/r:System.Windows.Forms.dll', '/resource:payload.zip,Lanlet.Payload',
        '/resource:files.sha256,Lanlet.Files', '/out:' + target.name,
        'Portable.cs', 'Version.cs',
    ], check=True, cwd=work)


def make_tar(bundle, target, version):
    # Different compositions at the same version extract into separate folders.
    manifest = bundle / 'desktop/packs/preloads.json'
    prefix = f'Lanlet-{version}-{digest(manifest)[:12]}'
    with target.open('wb') as raw, gzip.GzipFile(filename='', mode='wb', fileobj=raw, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode='w') as archive:
            for path in sorted(bundle.rglob('*')):
                if path.is_file():
                    name = path.relative_to(bundle).as_posix()
                    info = tarfile.TarInfo(f'{prefix}/{name}')
                    info.size = path.stat().st_size
                    info.mode = 0o755 if name in ('lanlet', 'lanlet-service', 'Launch-Lanlet') else 0o644
                    with path.open('rb') as stream:
                        archive.addfile(info, stream)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', required=True, choices=('windows', 'linux'))
    parser.add_argument('--version', required=True, help='Numeric release version, e.g. 0.4.5')
    parser.add_argument('--runtime', type=Path, help='Reuse an existing native build of this version')
    parser.add_argument('--dart', help='Dart executable for a native source build')
    parser.add_argument('--offline', action='store_true', help='Restore locked build dependencies from cache')
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument('--pack', action='append', type=Path, help='Repeat for each ZIP/.lanlet; replaces standard set')
    selection.add_argument('--no-packs', action='store_true', help='Build an empty starting library')
    parser.add_argument('--first-launch', help='Pack ID to open when the Windows EXE is launched, or on first use of a fresh Linux profile')
    parser.add_argument('--output', type=Path, help='Destination .exe or .tar.gz')
    args = parser.parse_args()
    if not re.fullmatch(r'(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2,3}', args.version
                        ) or max(map(int, args.version.split('.'))) > 65534:
        parser.error('Expected three or four version fields between 0 and 65534')
    windows = args.platform == 'windows'
    label = 'Windows-x64.exe' if windows else 'Linux-x64.tar.gz'
    variant = 'Custom-' if args.pack or args.no_packs else ''
    output = (args.output or ROOT / 'build/portable' / f'Lanlet-{variant}{label}').resolve()
    if not output.name.lower().endswith('.exe' if windows else '.tar.gz'):
        parser.error('Output must have a platform-appropriate .exe or .tar.gz suffix')
    sources = args.pack or []
    defaults = None
    if args.pack is None and not args.no_packs:
        folder = ROOT / 'mobile/assets/packs'
        config = json.loads((folder / 'preloads.json').read_bytes())
        if config.get('schema') != 1 or not isinstance(config.get('packs'), list):
            parser.error('Invalid official preload manifest')
        defaults = []
        for entry in config['packs']:
            if not re.fullmatch(r'assets/packs/[a-zA-Z0-9_-]+\.zip', entry['asset']):
                parser.error('Invalid asset name in official preload manifest')
            sources.append(folder / Path(entry['asset']).name)
            defaults.append((entry['id'], entry['version'], entry['digest']))
    if any(not source.is_file() for source in sources):
        parser.error('All selected pack files must exist')
    work_parent = None
    csc = None
    if windows:
        if os.name == 'nt':
            win = Path(os.environ['WINDIR'])
        elif shutil.which('wslpath') and shutil.which('powershell.exe'):
            # Run native compiler and pack validator on NTFS, including paths with spaces.
            locations = command_output('powershell.exe', '-NoProfile', '-NonInteractive', '-Command',
                                       '$env:WINDIR; [IO.Path]::GetTempPath()').splitlines()
            win, work_parent = [Path(command_output('wslpath', '-u', name)) for name in locations]
        else:
            parser.error('Windows builds require Windows or WSL with Windows interop')
        csc = win / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='lanlet-build-', dir=work_parent) as temporary:
        work = Path(temporary)
        bundle = work / 'bundle'
        runtime = (args.runtime.resolve() if args.runtime else
                   compile_runtime(work, windows, args.version, args.dart, csc, args.offline))
        stage(runtime, bundle, args.platform, args.version)
        cli = bundle / ('lanlet.exe' if windows else 'lanlet')
        if command_output(cli, 'version', cwd=bundle).split()[-1] != args.version:
            raise ValueError(f'Native runtime version does not match {args.version}')
        add_packs(bundle, args.platform, sources, args.first_launch, defaults)
        target = work / output.name
        if windows:
            make_exe(bundle, work, target, args.version, csc)
        else:
            make_tar(bundle, target, args.version)
        # Atomic replacement also works when compiler scratch is on another drive.
        with tempfile.TemporaryDirectory(prefix='.lanlet-output-', dir=output.parent) as final:
            completed = Path(final) / output.name
            shutil.copyfile(target, completed)
            completed.replace(output)
    print(f'{digest(output)}  {output}')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f'Lanlet packaging: {error}')
