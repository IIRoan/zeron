#!/usr/bin/env python3
"""Export a locked Zeron desktop viewer build for an offline Windows machine."""

import argparse
import ipaddress
import json
from pathlib import Path
import ssl
import subprocess
import tarfile
import tempfile
import tomllib


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'apps/zgx'
UPSTREAM = 'https://github.com/zeronsh/zgx'
INPUTS = ('Cargo.toml', 'Cargo.lock', '.cargo', 'crates', 'dist/windows',
          'apps/zgx', 'apps/zeron', 'assets', 'LICENSE', 'THIRD_PARTY_NOTICES.md')


def export_build_script():
    # The Windows VM has no Linux checkout. Check ancestry here, then
    # require the same pair of commits when the exported project builds.
    manifest = tomllib.loads((APP / 'Cargo.toml').read_text())
    pin = manifest['dependencies']['zgx']['rev']
    fork = manifest['patch'][UPSTREAM]['zgx']
    repo = fork['git'].removeprefix('file://')
    rev = fork['rev']
    subprocess.run(['git', '-C', repo, 'merge-base', '--is-ancestor', pin, rev], check=True)
    source = (APP / 'build.rs').read_text()
    start = source.index('    let contains = std::process::Command::new("git")')
    end = source.index('    assert!(', start)
    checked = f'    let contains = pin == "{pin}" && fork == "{rev}";\n'
    script = source[:start] + checked + source[end:]
    return script.replace('fn main() {', '''fn main() {
    println!("cargo:rerun-if-changed=../../instance.json");
    let instance = std::fs::read_to_string("../../instance.json").unwrap();
    println!("cargo:rustc-env=ZERON_ZGX_DIRECT_INSTANCE={}", instance.trim());''')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--address', required=True, help='LAN IPv4 address and desktop TLS port')
    parser.add_argument('--ca', type=Path, required=True, help='Public CA certificate in PEM format')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    host, _, port = args.address.partition(':')
    address = ipaddress.IPv4Address(host)
    if not address.is_private or not port.isdecimal() or not 1 <= int(port) <= 65535:
        parser.error('Expected a private IPv4 address and port')
    der = ssl.PEM_cert_to_DER_cert(args.ca.read_text())
    instance = json.dumps({'address': f'{address}:{int(port)}', 'ca': list(der)}, separators=(',', ':'))
    build = export_build_script()
    version = tomllib.loads((ROOT / 'Cargo.toml').read_text())['workspace']['package']['version'] + '-2.0'
    batch = rf"""@echo off
cd /d "%~dp0apps\zgx"
set ZERON_BETA_VERSION={version}
set CARGO_BUILD_JOBS=5
set CARGO_PROFILE_RELEASE_LTO=off
set CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
set CARGO_PROFILE_RELEASE_OPT_LEVEL=2
set CARGO_PROFILE_RELEASE_DEBUG=0
cargo build --frozen --release --features beta
exit /b %errorlevel%
"""
    tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', *INPUTS], cwd=ROOT)
    with tempfile.TemporaryDirectory(dir=args.output.resolve().parent) as tmp:
        stage = Path(tmp)
        vendor = stage / 'vendor'
        config = subprocess.check_output(
            ['cargo', 'vendor', '--locked', '--versioned-dirs', str(vendor)], cwd=APP, text=True)
        cargo = (APP / '.cargo/config.toml').read_text() + '\n' + config.replace(str(vendor), '../../vendor')
        generated = {'apps/zgx/.cargo/config.toml': cargo, 'apps/zgx/build.rs': build,
                     'instance.json': instance, 'build.cmd': batch.replace('\n', '\r\n')}
        with tarfile.open(args.output, 'x:gz', compresslevel=1) as archive:
            for name in sorted(set(tracked.decode().rstrip('\0').split('\0')) - generated.keys()):
                archive.add(ROOT / name, arcname=name, recursive=False)
            for name, contents in generated.items():
                file = stage / name
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(contents)
                archive.add(file, arcname=name)
            archive.add(vendor, arcname='vendor')
    print(f'Exported {version} to {args.output}')


if __name__ == '__main__':
    main()
