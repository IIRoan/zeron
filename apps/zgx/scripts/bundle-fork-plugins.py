#!/usr/bin/env python3
"""Bundle independent fork plugins into a new release (the folder holding ui/).

Check-only unless --apply is given. Existing, different plugin folders are
left untouched; build a new release directory to retain a rollback.
"""
import argparse
import hashlib
import json
import shutil
from pathlib import Path


def files(directory):
    return {
        str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in directory.rglob('*') if path.is_file()
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--resources', type=Path, required=True)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1] / 'plugins-fork'
    icons = source.parent / 'ui/assets/icons'
    # Shared parts that draw a picture file run in the plugin's VM: its path
    # must exist inside the plugin's snapshot, alongside its scripts.
    pictures = {
        'zeron-git': {f'files/{name}': digest for name, digest in files(icons / 'files').items()},
        'windows-vm': {name: digest for name, digest in files(icons).items() if '/' not in name and '-mark' in name},
    }
    shared = {}
    for line in (source / 'shared-files.txt').read_text().splitlines():
        src, *targets = line.split()
        path = source.parent / src
        if not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(source.parent):
            raise SystemExit(f'Invalid shared module: {src}')
        for target in targets:
            plugin, _, folder = target.partition('/')
            if not (source / plugin / 'zeron-plugin.json').is_file() or folder not in ('', 'ui'):
                raise SystemExit(f'Invalid plugin destination: {target}')
            shared.setdefault(plugin, {})[str(Path(folder) / path.name)] = path
    planned = []
    for folder in sorted(source.iterdir()):
        manifest = folder / 'zeron-plugin.json'
        if not manifest.is_file():
            continue
        plugin = json.loads(manifest.read_text())
        if plugin['id'] != folder.name:
            raise SystemExit(f'Plugin id differs from its folder: {folder.name}')
        destination = args.resources / 'plugins-builtin' / plugin['id']
        expected = files(folder)
        modules = shared.get(plugin['id'], {})
        for name, path in modules.items():
            if name in expected:
                raise SystemExit(f'Remove duplicate shared file: {folder / name}')
            expected[name] = hashlib.sha256(path.read_bytes()).hexdigest()
        drawn = pictures.get(plugin['id'], {})
        expected.update({f'assets/icons/{name}': digest for name, digest in drawn.items()})
        changed = not destination.exists() or expected != files(destination)
        if changed and destination.exists():
            raise SystemExit(f'Use a new release directory; preserve {destination}')
        planned.append({'id': plugin['id'], 'name': plugin['name'], 'copy': changed})
        if args.apply and changed:
            shutil.copytree(folder, destination)
            for name, path in modules.items():
                shutil.copy2(path, destination / name)
            for name in drawn:
                target = destination / 'assets/icons' / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(icons / name, target)
    print(json.dumps({'applied': args.apply, 'plugins': planned,
                      'disable_stock_plugins': ['git', 'github']}, indent=2))


if __name__ == '__main__':
    main()
