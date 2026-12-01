#!/usr/bin/env python3
"""Build an APK from an isolated source and preload snapshot."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

PROJECT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pack', action='append', type=Path, help='Preload .lanlet/ZIP; repeat for multiple packs. Defaults to the empty source-edition manifest.')
    parser.add_argument('--first-launch', help='Pack ID to open once on a fresh installation after the local Host is ready.')
    parser.add_argument('--application-id', required=True, help='Third-party IDs require explicit independent signing credentials.')
    parser.add_argument('--build-number', type=int, help='Android versionCode; increment for subsequent APK releases.')
    parser.add_argument('--output', type=Path, default=PROJECT / 'build/apk/Lanlet.apk')
    args = parser.parse_args()
    if not re.fullmatch(r'[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)+', args.application_id):
        parser.error('Invalid application ID')
    if args.build_number is not None and args.build_number < 1:
        parser.error('Build number must be positive')
    env = os.environ.copy()
    env['LANLET_APPLICATION_ID'] = args.application_id
    signing_names = ['LANLET_RELEASE_KEYSTORE', 'LANLET_RELEASE_STORE_PASSWORD', 'LANLET_RELEASE_KEY_ALIAS', 'LANLET_RELEASE_KEY_PASSWORD']
    for name in signing_names:
        if not env.get(name, '').strip():
            env.pop(name, None)
    if not all(env.get(name) for name in signing_names):
        parser.error('Set all four LANLET_RELEASE signing variables for your own key')
    if args.application_id == 'dev.lanlet.app':
        parser.error('Choose an independent --application-id')
    key = Path(env[signing_names[0]]).expanduser().resolve()
    env[signing_names[0]] = str(key)
    alias, password = env[signing_names[2]], env[signing_names[1]]
    if not key.is_file():
        parser.error(f'Existing keystore required: {key}. Keys are never generated automatically.')
    certificate = run('keytool', '-exportcert', '-keystore', key, '-alias', alias,
                      '-storepass:env', 'LANLET_CERT_PASSWORD',
                      env=env | {'LANLET_CERT_PASSWORD': password},
                      stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout
    certificate_digest = hashlib.sha256(certificate).hexdigest()
    trial_digest = '7d728f8633ae20c5dbc0c6c7f758217f718b444e5d85d6edd49fa2a846becb74'
    if certificate_digest == trial_digest:
        parser.error('The official trial certificate cannot sign an independent build')
    standard = {}
    first_launch = args.first_launch
    if args.pack is None:
        pack_dir = PROJECT / 'mobile/assets/packs'
        manifest = json.loads((pack_dir / 'preloads.json').read_bytes())
        if manifest['schema'] != 1:
            parser.error('Unknown official preload manifest')
        requested = []
        for entry in manifest['packs']:
            asset = entry['asset']
            name = Path(asset).name
            source = (pack_dir / name).resolve()
            if asset != 'assets/packs/' + name or source.parent != pack_dir.resolve():
                parser.error(f'Invalid official preload path: {asset}')
            requested.append(source)
            standard[source] = entry
        if first_launch is None:
            first_launch = manifest.get('firstLaunch')
    else:
        requested = args.pack
    output = args.output.expanduser().resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    workspace_root = PROJECT / 'build/apk-workspaces'
    workspace_root.mkdir(parents=True, exist_ok=True)
    # Do not rewrite live assets/pubspec or consume a partially rebuilt pack.
    with tempfile.TemporaryDirectory(prefix='snapshot-', dir=workspace_root) as temporary:
        snapshot = Path(temporary)
        ignore = shutil.ignore_patterns('build', '.dart_tool', '.gradle', '.git', '.signing', '.avd', 'evidence', '__pycache__')
        def ignore_snapshot(directory, names):
            excluded = set(ignore(directory, names))
            if Path(directory) == PROJECT / 'mobile/assets':
                excluded.add('packs')
            return excluded
        for name in ('mobile', 'core'):
            shutil.copytree(PROJECT / name, snapshot / name, ignore=ignore_snapshot)
        mobile = snapshot / 'mobile'
        assets = mobile / 'assets/packs'
        assets.mkdir(parents=True)
        run('flutter', 'pub', 'get', '--enforce-lockfile', cwd=mobile, env=env)
        entries = []
        for index, source in enumerate(requested):
            source = source.expanduser().resolve()
            target = assets / f'{index:03d}.zip'
            shutil.copyfile(source, target)
            checked = run('dart', f'--packages={mobile}/.dart_tool/package_config.json', snapshot / 'core/bin/lanlet.dart', 'check', target, env=env, stdout=subprocess.PIPE, text=True).stdout.strip().split()
            pack_id, version, algorithm, digest = checked
            expected = standard.get(source)
            if expected and (algorithm != 'sha256' or (pack_id, version, digest) != (
                    expected['id'], expected['version'], expected['digest'])):
                parser.error(f'Pack differs from official preload manifest: {source.name}')
            if any(entry['id'] == pack_id for entry in entries):
                parser.error(f'Duplicate preload ID: {pack_id}')
            fallback_name = expected.get('fallbackName', source.name) if expected else source.name
            entries.append({'asset': f'assets/packs/{target.name}', 'id': pack_id, 'version': version, 'digest': digest, 'fallbackName': fallback_name})
        if first_launch is not None and first_launch not in [entry['id'] for entry in entries]:
            parser.error('--first-launch must name a selected preload ID')
        config = {'schema': 1, 'firstLaunch': first_launch, 'packs': entries}
        (assets / 'preloads.json').write_text(json.dumps(config, ensure_ascii=False, indent=2) + '\n')
        command = ['flutter', 'build', 'apk', '--release', '--no-pub']
        if args.build_number is not None:
            command += ['--build-number', str(args.build_number)]
        run(*command, cwd=mobile, env=env)
        apk = mobile / 'build/app/outputs/flutter-apk/app-release.apk'
        # Publish only a completed artifact; retain an adjacent reviewable manifest.
        staging = output.with_suffix('.apk.tmp')
        shutil.copyfile(apk, staging)
        staging.replace(output)
        version = re.search(r'^version:\s*(\S+)', (mobile / 'pubspec.yaml').read_text(), re.MULTILINE).group(1)
        name, code = version.split('+')
        metadata = {'versionName': name, 'versionCode': args.build_number or int(code), 'applicationId': args.application_id, 'certificateSha256': certificate_digest, 'sha256': hashlib.sha256(output.read_bytes()).hexdigest(), 'preloads': config}
        output.with_suffix('.apk.json').write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({'apk': str(output), **metadata}, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
