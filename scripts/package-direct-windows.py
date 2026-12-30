#!/usr/bin/env python3
"""Package a Windows x64 direct viewer from a Zeron 2.0 build on either host."""

import argparse
import hashlib
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'apps/zgx'
README = """Zeron 2.0 for Windows x64

Extract the entire ZIP to a folder, then open Zeron.exe.
Keep the beta folder beside Zeron.exe.

Connect both computers to the same local network. Run zeron-zgx-pair
in a terminal on the Linux computer. Enter that one-time key in Zeron
on Windows within ten minutes. Keep it private. The paired Windows
account can control the Linux workspace, including its terminals.

Zeron remembers the pairing for this Windows account. To change it,
close Zeron and run Zeron.exe --pair from this folder.

This portable client uses the Linux engine for projects, chats, files
and terminals. It includes the 2.0 workbench. Host plugins and plugin
management are unavailable in this viewer. It does not update itself.
"""


def add_tree(archive, directory, prefix):
    for path in sorted(directory.rglob('*')):
        rel = path.relative_to(directory)
        if rel.parts[0] == 'tests' or any(n in ('.zgx', '.lock', '.DS_Store') for n in rel.parts):
            continue
        if path.is_file() and not path.is_symlink():
            archive.write(path, f'{prefix}/{rel.as_posix()}')


def windows_x64(data):
    if len(data) < 64 or not data.startswith(b'MZ'):
        return False
    offset = struct.unpack_from('<I', data, 60)[0]
    return data.startswith(bytes.fromhex('50 45 00 00 64 86'), offset)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--exe', type=Path, required=True)
    parser.add_argument('--version', required=True, help='ZERON_BETA_VERSION used for this build')
    parser.add_argument('--crt', type=Path, required=True, help='MSVC x64 redistributable CRT folder')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    version = args.version
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?', version):
        parser.error('Invalid build version')
    binary = args.exe.read_bytes()
    if not windows_x64(binary):
        parser.error('Expected an x64 Windows executable')
    if b'instance-pairing.dat' not in binary or version.encode() not in binary:
        parser.error('Expected a direct client compiled with the requested app version')
    del binary
    runtime = [args.crt / name for name in ('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')]
    for dll in runtime:
        data = dll.read_bytes()
        if not windows_x64(data):
            parser.error(f'Expected an x64 runtime library at {dll}')

    with tempfile.TemporaryDirectory(dir=args.output.resolve().parent) as tmp:
        subprocess.run([sys.executable, APP / 'scripts/bundle-fork-plugins.py',
                        '--resources', tmp, '--apply'], check=True, stdout=subprocess.DEVNULL)
        workbench = Path(tmp) / 'plugins-builtin/linux-workbench'
        if not (workbench / 'init.luau').is_file():
            raise SystemExit('Missing bundled workbench')
        with zipfile.ZipFile(args.output, 'x', zipfile.ZIP_DEFLATED, compresslevel=6) as z:
            z.write(args.exe, 'Zeron.exe')
            for dll in runtime:
                z.write(dll, dll.name)
            z.writestr('README.txt', README.replace('\n', '\r\n'))
            z.write(ROOT / 'LICENSE', 'LICENSE')
            z.write(ROOT / 'THIRD_PARTY_NOTICES.md', 'THIRD_PARTY_NOTICES.md')
            z.write(ROOT / 'crates/voice/NOTICE.md', 'licenses/speech-models.txt')
            add_tree(z, ROOT / 'assets/fonts/licenses', 'licenses/fonts')
            add_tree(z, APP / 'ui', f'beta/{version}/ui')
            add_tree(z, workbench, f'beta/{version}/plugins-builtin/linux-workbench')
    with args.output.open('rb') as f:
        print(hashlib.file_digest(f, 'sha256').hexdigest(), args.output.name, sep='  ')


if __name__ == '__main__':
    main()
