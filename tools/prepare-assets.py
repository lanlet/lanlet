#!/usr/bin/env python3
"""Regenerate the source edition's neutral graphics and synthetic test catalog.

Copyright (c) 2026 Lanlet contributors. MIT, see LICENSE.
Run from the extracted project root. Existing files at these names are replaced.
The frozen files are ready to build; Pillow is needed only to regenerate them.
"""
import hashlib
import io
import json
from pathlib import Path
import zipfile

from PIL import Image, ImageDraw


def save(path, data):
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)


def document(value):
    return (json.dumps(value, ensure_ascii=False, indent=2) + '\n').encode()


def square(size, *, test=False):
    image = Image.new('RGB', (size, size), '#4b5967')
    ImageDraw.Draw(image).rectangle(
        (size // 4, size // 4, 3 * size // 4, 3 * size // 4),
        fill='#ffddaa' if test else '#ffffff',
    )
    return image


def encoded(image, format, **options):
    buffer = io.BytesIO()
    image.save(buffer, format=format, **options)
    return buffer.getvalue()


def artwork():
    svg = b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" fill="#4b5967"/><rect x="16" y="16" width="32" height="32" fill="#fff"/></svg>\n'
    for name in ('favicon', 'lockup-en', 'lockup-en-dark', 'mark', 'mark-dark'):
        save(f'desktop/brand/identity/{name}.svg', svg)
    save('desktop/linux/hicolor/scalable/apps/lanlet.svg', svg)
    for size in (16, 24, 32, 48, 64, 128, 256, 512):
        save(f'desktop/linux/hicolor/{size}x{size}/apps/lanlet.png', encoded(square(size), 'PNG'))
    save('desktop/windows/lanlet.ico', encoded(square(48).convert('RGBA'), 'ICO',
                                               sizes=[(16, 16), (32, 32), (48, 48)], bitmap_format='bmp'))
    res = 'mobile/android/app/src/main/res'
    for density, size in (('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)):
        for name in ('ic_launcher', 'ic_launcher_round'):
            save(f'{res}/mipmap-{density}/{name}.png', encoded(square(size), 'PNG'))
    for name in ('file-album', 'gomoku', 'live-im', 'pig-wash', 'snake-solo'):
        save(f'mobile/assets/pack-icons/{name}.png', encoded(square(64), 'PNG'))


def archive(entries):
    out = io.BytesIO()
    with zipfile.ZipFile(out, 'w') as result:
        for name, data in entries.items():
            info = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            result.writestr(info, data)
    return out.getvalue()


def pack(pack_id, name, version='1.0.0', body='<p>Test fixture</p>', icon=None):
    manifest = dict(id=pack_id, name=name, version=version, entry='index.html')
    entries = {'index.html': body}
    if icon:
        manifest['icon'] = 'assets/custom.png'
        entries[manifest['icon']] = icon
    entries['manifest.json'] = document(manifest)
    return archive(entries)


def fixtures():
    image = square(32, test=True)
    png = encoded(image, 'PNG')
    save('core/test/fixtures/icons/custom.png', png)
    save('core/test/fixtures/icons/custom.jpg', encoded(image, 'JPEG', quality=95))
    save('core/test/fixtures/icons/custom.webp', encoded(image, 'WEBP', lossless=True))
    save('core/test/fixtures/manifest-icon.lanlet', pack('custom.artwork', 'Custom artwork', icon=png))
    for version in ('1.0.0', '1.1.0'):
        save(f'mobile/test/fixtures/confirm-{version}.zip', pack('test.confirm', '确认测试', version))
    save('mobile/test/fixtures/confirm-same-version.zip',
         pack('test.confirm', '内容不同', '1.1.0', '<p>Different test fixture</p>'))
    save('mobile/test/fixtures/plain-web.zip', archive({'index.html': '<p>Hello</p>'}))

    # These IDs exercise the older installed/removed state migrations and UI labels.
    # Only the generated HTML above is used; no game archive or asset is an input.
    catalog = []
    for pack_id, name in [('file-album', 'Sample files'), ('gomoku', '局域网五子棋'),
                          ('live-im', 'Sample chat'), ('snake-solo', 'Sample list'),
                          ('example.reader', 'Sample reader')]:
        filename = f'{pack_id}.zip'
        data = pack(pack_id, name)
        save(f'tests/fixtures/catalog/packs/{filename}', data)
        catalog.append(dict(id=pack_id, version='1.0.0', asset=f'assets/packs/{filename}',
                            digest=hashlib.sha256(data).hexdigest()))
    save('tests/fixtures/catalog/packs/preloads.json', document(dict(schema=1, firstLaunch=None, packs=catalog)))


if __name__ == '__main__':
    artwork()
    fixtures()
