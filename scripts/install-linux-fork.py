#!/usr/bin/env python3
"""Package and install the Linux fork's Zeron. Check-only without --prepare
(build the release folder only) or --apply (install it).

For a clean, committed change confined to apps/zgx/ui, --reuse-installed
selects and verifies the installed binaries. Otherwise build from this commit:
  apps/zgx:  cargo build --release --features beta          (the app)
  root:      ZERON_LINUX_FORK_BUNDLE=1 cargo build --release -p zeron --bin zeron-engine
             cargo build --release -p zeron-rpc --bin zeron-remote
             scripts/build-sandbox-helper.sh                (zeron-sandbox)
and take the app's native source manifest at build time (apps/zgx/src's
hashes). The release is laid out as upstream's Linux tarball is
(scripts/package-linux.sh): the app as `zeron`, `ui/` and `plugins-builtin/`
beside it, and `zeron-engine`, which runs its engine commands (`zeron
headless` for zeron-host.service, `zeron mcp`).

It goes into ~/.local/share/zeron-linux-fork/releases/, `current` switches
to it, ~/.local/bin/zeron becomes scripts/launch-zeron.py, and the desktop
entry is Zeron's. zeron-host.service gets the drop-in the engine needs to put
agents ahead of their builds and to protect memory (scripts/linux-safeguards).
With --apply --when-idle, run this installer outside Zeron. Save drafts
and close all windows. A supporting host waits for work to finish, then
the installer restarts the services and reopens a window if one was open.
For the first upgrade from a host without this capability, use the normal
manual restart. Without --when-idle restart zeron-host.service (the engine),
zeron-remote.service and the window, together, to run the new release.
From Zeron Beta: its window state (~/.local/share/zeron-beta) is copied to
the app's (~/.local/share/zeron) where that has none, and its launcher and
desktop entry go (kept in the backup).
"""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
BASE = HOME / '.local/share/zeron-linux-fork'
BETA = HOME / '.local/share/zeron-beta'
APP_DATA = HOME / '.local/share/zeron'
# What Zeron Beta kept for its window (zgx's app data, keyed by app id).
WINDOW_STATE = ['script-state', 'storage', 'localstorage', 'hsts-storage.sqlite',
                'databases', 'mediakeys', 'project-icons', 'wallpaper-restore']
# The previous release's local files the services run (not in the repository).
CARRIED = ['configure-muute-service.py', 'muute-database-service.sh', 'muute-redis.compose.yaml']
PLUGINS = ['linux-workbench', 'project-services', 'project-sandbox', 'windows-vm', 'zeron-git', 'pr-review']


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def atomic(path, data, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix='.' + path.name, dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as handle:
            handle.write(data)
            os.fchmod(handle.fileno(), mode)
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith(('ZERON_', 'CLAUDE', 'ANTHROPIC_'))}


def stage_plugins(root):
    shutil.copytree(ROOT / 'apps/zgx/plugins-builtin', root / 'plugins-builtin', ignore=shutil.ignore_patterns('.*'))
    for folder in (root / 'plugins-builtin').iterdir():
        if folder.is_dir():
            shutil.copy2(ROOT / 'apps/zgx/plugins-sdk/zeron.luau', folder / 'zeron.luau')
    subprocess.run(['python3', str(ROOT / 'apps/zgx/scripts/bundle-fork-plugins.py'), '--resources', str(root), '--apply'],
                   check=True, stdout=subprocess.DEVNULL)


def inventory(directory):
    return {path.relative_to(directory).as_posix(): sha(path)
            for path in sorted(directory.rglob('*')) if path.is_file()}


def builtin_digest(plugins):
    # Same canonical encoding as crates/engine/build.rs and package-linux.sh.
    digest = hashlib.sha256(b'zeron-builtins-v1\n')
    for plugin, files in sorted(plugins.items()):
        for path, checksum in sorted(files.items()):
            for field in (plugin, path, checksum):
                data = field.encode()
                digest.update(len(data).to_bytes(8, 'little'))
                digest.update(data)
    return digest.hexdigest()


def package_manifest(root, version):
    ui = inventory(root / 'ui')
    plugins = {p.name: inventory(p) for p in sorted((root / 'plugins-builtin').iterdir()) if p.is_dir()}
    return dict(engine_version=version, ui=list(ui), ui_sha256=ui,
                builtins={name: list(files) for name, files in plugins.items()}, builtins_sha256=plugins)


def verify_release(root, version, binaries):
    if any(sha(root / name) != checksum for name, checksum in binaries.items()):
        raise SystemExit('Packaged binaries differ from the build.')
    manifest = json.loads((root / 'package-manifest.json').read_text())
    if manifest != package_manifest(root, version):
        raise SystemExit('Packaged resources differ from the manifest.')
    expected = subprocess.check_output([str(root / 'zeron-engine'), '--builtin-plugins-digest'],
                                       env=clean_env(), text=True).strip()
    if builtin_digest(manifest['builtins_sha256']) != expected:
        raise SystemExit('Built-in plugins differ from engine. Rebuild with ZERON_LINUX_FORK_BUNDLE=1.')
    subprocess.run([str(root / 'zeron'), '--verify-package'], env=clean_env(), check=True)


def engine_groups(backup):
    """What the engine's resource groups need of zeron-host.service, read as it next starts. False: systemd didn't reload."""
    target = HOME / '.config/systemd/user/zeron-host.service.d/groups.conf'      # (linux-safeguards/install-user.py writes the same one)
    if target.is_file():
        shutil.copy2(target, backup / 'zeron-host-groups.conf')
    else:
        (backup / 'zeron-host-groups.absent').touch()
    atomic(target, (ROOT / 'scripts/linux-safeguards/zeron-host-groups.conf').read_bytes(), 0o644)
    try:
        return subprocess.run(['systemctl', '--user', 'daemon-reload'], check=False).returncode == 0
    except FileNotFoundError:
        return False


def installed_binaries(root, current, head):
    """Reuse only a known, clean package whose non-UI inputs are unchanged."""
    current = current.resolve(strict=True)
    metadata = json.loads((current / 'build.json').read_text())
    if metadata.get('source_files') != {} or (current / 'source-changes.patch').stat().st_size:
        raise SystemExit('Installed release has uncommitted inputs. Rebuild first.')
    revision = metadata.get('binary_revision', metadata['source_revision'])
    if not re.fullmatch('[0-9a-f]{40}', revision):
        raise SystemExit('Missing full binary revision. Rebuild first.')
    if subprocess.check_output(['git', 'status', '--porcelain', '-z'], cwd=root):
        raise SystemExit('Commit all changes before reusing a build.')
    changed = subprocess.check_output(
        ['git', 'diff', '--name-only', '--no-renames', '-z', revision, head, '--'], cwd=root)
    if any(not name.startswith(b'apps/zgx/ui/') for name in changed.split(b'\0') if name):
        raise SystemExit('Changes outside apps/zgx/ui require a full build.')
    names = ('zeron', 'zeron-engine', 'zeron-remote', 'zeron-sandbox')
    if set(metadata['binaries']) != set(names):
        raise SystemExit('Incomplete installed binary inventory.')
    verify_release(current, metadata['version'], metadata['binaries'])
    return revision, tuple(current / name for name in names)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--app', type=Path, help='apps/zgx release build (zeron-zgx)')
    parser.add_argument('--native-source', type=Path)
    parser.add_argument('--engine', type=Path, help='zeron-engine built from this commit')
    parser.add_argument('--remote', type=Path, help='zeron-remote built from this commit')
    parser.add_argument('--sandbox-helper', type=Path, help='zeron-sandbox from scripts/build-sandbox-helper.sh')
    parser.add_argument('--reuse-installed', action='store_true', help='reuse all verified binaries for UI-only changes')
    parser.add_argument('--label', default='fork', help='a word in the release folder name')
    parser.add_argument('--prepare', action='store_true', help='only build the release folder (to try it first)')
    parser.add_argument('--apply', action='store_true')
    parser.add_argument('--when-idle', action='store_true', help='wait for idle and restart after --apply')
    args = parser.parse_args()
    if args.when_idle and (not args.apply or args.prepare):
        parser.error('--when-idle requires --apply without --prepare')
    if os.uname().sysname != 'Linux':
        raise SystemExit('This installer is for Linux.')
    head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
    paths = (args.app, args.engine, args.remote, args.sandbox_helper)
    if args.reuse_installed:
        if any(paths) or args.native_source:
            parser.error('--reuse-installed cannot be combined with build inputs')
        revision, (app, engine, remote, helper) = installed_binaries(ROOT, BASE / 'current', head)
    else:
        if not all(paths) or not args.native_source:
            parser.error('supply --app, --engine, --remote, --sandbox-helper and --native-source, or --reuse-installed')
        revision = head
        app, engine, remote, helper = (p.resolve(strict=True) for p in paths)
        native = json.loads(args.native_source.read_text())
        actual = {str(p.relative_to(ROOT)): sha(p) for p in (ROOT / 'apps/zgx/src').rglob('*.rs')}
        if native != actual:
            raise SystemExit('The app\'s source changed since the supplied build manifest. Rebuild first.')
    if not re.search(r'static(-pie|ally) linked', subprocess.check_output(['file', str(helper)], text=True)):
        raise SystemExit(f'{helper} is not the static sandbox helper.')
    build_id = subprocess.check_output([str(engine), '--build-id'], env=clean_env(), text=True).strip()
    if not build_id.startswith(revision[:12]):
        raise SystemExit(f'The engine was built from {build_id}, expected {revision[:12]}. Rebuild it.')
    version = subprocess.check_output([str(app), '--version'], env=clean_env(), text=True).strip()
    if not re.fullmatch(r'zeron \d+\.\d+\.\d+', version):
        raise SystemExit(f'Expected the app\'s release version (zeron X.Y.Z): {version}')
    version = version.removeprefix('zeron ')
    engine_version = subprocess.check_output([str(engine), '--version'], env=clean_env(), text=True).strip()
    if engine_version != f'zeron-engine {version}':
        raise SystemExit(f'The engine is {engine_version}, the app {version}.')
    subprocess.run([str(remote), '--help'], env=clean_env(), check=True, stdout=subprocess.DEVNULL)
    for binary in [app, engine]:
        data = binary.read_bytes()
        if b'staging.zeron.sh' in data or b'client_01KWD0E9SYPV2WE4QN9TP9DP0W' in data:
            raise SystemExit(f'{binary.name} contains staging account configuration.')
    paths = subprocess.check_output(['git', 'ls-files', '-m', '-o', '--exclude-standard', '-z'], cwd=ROOT).decode().split('\0')
    sources = {p: sha(ROOT / p) for p in sorted(set(paths)) if p and (ROOT / p).is_file()}
    binaries = {'zeron': sha(app), 'zeron-engine': sha(engine), 'zeron-remote': sha(remote), 'zeron-sandbox': sha(helper)}
    fingerprint = hashlib.sha256(json.dumps({'sources': sources, 'binaries': binaries}, sort_keys=True).encode()).hexdigest()
    release = BASE / 'releases' / f'{version}-{args.label}-{head[:8]}-{fingerprint[:8]}'
    previous = (BASE / 'current').resolve() if (BASE / 'current').exists() else None
    plan = {'app': 'Zeron', 'version': version, 'release': str(release), 'previous': str(previous),
            'profile': str(HOME / '.zeron'), 'port': 27654, 'engine': 'zeron-host.service',
            'plugins': PLUGINS, 'stock_plugins_off': ['git', 'github'], 'automatic_updates': False,
            'binaries': binaries, 'engine_build_id': build_id, 'source_revision': head, 'binary_revision': revision,
            'source_fingerprint': fingerprint, 'applied': args.apply}
    print(json.dumps(plan, indent=2))
    if not args.apply and not args.prepare:
        return
    (BASE / 'releases').mkdir(parents=True, exist_ok=True, mode=0o700)
    if not release.exists():
        temporary = Path(tempfile.mkdtemp(prefix='.release-', dir=BASE / 'releases'))
        try:
            for name, source in [('zeron', app), ('zeron-engine', engine), ('zeron-remote', remote), ('zeron-sandbox', helper)]:
                shutil.copy2(source, temporary / name)
                (temporary / name).chmod(0o755)
            shutil.copytree(ROOT / 'apps/zgx/ui', temporary / 'ui', ignore=shutil.ignore_patterns('.zgx', 'tests', '.lock', '.DS_Store'))
            stage_plugins(temporary)
            shutil.copytree(ROOT / 'scripts/winvm', temporary / 'winvm', ignore=shutil.ignore_patterns('__pycache__'))
            shutil.copy2(ROOT / 'apps/zgx/plugins-fork/PORTING.md', temporary / 'FORK-PORTING.md')
            for name in ['LICENSE', 'THIRD_PARTY_NOTICES.md']:
                shutil.copy2(ROOT / name, temporary / name)
            (temporary / 'licenses/fonts').mkdir(parents=True)
            for licence in [*(ROOT / 'assets/fonts/licenses').iterdir(), *(ROOT / 'apps/zgx/fonts').glob('*-OFL.txt')]:
                shutil.copy2(licence, temporary / 'licenses/fonts' / licence.name)
            shutil.copy2(ROOT / 'crates/voice/NOTICE.md', temporary / 'licenses/speech-models.txt')
            shutil.copy2(ROOT / 'dist/zeron.png', temporary / 'zeron.png')
            for name in CARRIED:
                if previous and (previous / name).is_file():
                    shutil.copy2(previous / name, temporary / name)
            (temporary / 'source-changes.patch').write_bytes(subprocess.check_output(['git', 'diff', '--binary', 'HEAD'], cwd=ROOT))
            (temporary / 'source-files.json').write_text(json.dumps(sources, indent=2) + '\n')
            (temporary / 'rollback.txt').write_text('The installer backup records the previous release in previous-current.txt.\n'
                                                    'Check python3 scripts/rollback-linux-fork.py BACKUP first. Add --apply to switch.\n'
                                                    'If the host failed to start, use --apply --offline.\n'
                                                    'Use the backup path printed when installing this release.\n')
            metadata = dict(plan, built_at=datetime.now(timezone.utc).isoformat(), source_files=sources,
                            carried_from_previous=[n for n in CARRIED if (temporary / n).exists()],
                            native_features=['beta'], restart_required=['zeron-host.service', 'zeron-remote.service', 'the window'])
            (temporary / 'build.json').write_text(json.dumps(metadata, indent=2) + '\n')
            shutil.copy2(ROOT / 'dist/zeron.desktop', temporary / 'zeron.desktop')
            (temporary / 'zgx-package').write_text(version + '\n')
            (temporary / 'package-manifest.json').write_text(json.dumps(package_manifest(temporary, version)) + '\n')
            verify_release(temporary, version, binaries)
            os.rename(temporary, release)
        finally:
            if temporary.exists():
                shutil.rmtree(temporary)
    elif json.loads((release / 'build.json').read_text())['binaries'] != binaries:
        raise SystemExit('Existing immutable release differs; left untouched.')
    else:
        verify_release(release, version, binaries)
    if not args.apply:
        print(f'Prepared {release}; nothing else changed. Install it with --apply.')
        return

    if args.when_idle:
        import linux_update
        reopen = linux_update.queue(HOME, BASE / 'current', previous, release / 'zeron-engine', clean_env())

    # What changes outside the release, kept first.
    stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    backup = BASE / 'backups' / f'{stamp}-{args.label}'
    backup.mkdir(parents=True, mode=0o700)
    launcher = HOME / '.local/bin/zeron'
    entries = HOME / '.local/share/applications'
    vm_launcher = HOME / '.local/bin/winvm'
    for path in [launcher, vm_launcher, HOME / '.local/bin/zeron-beta', entries / 'zeron.desktop', entries / 'sh.zeron.beta.desktop']:
        if path.is_file():
            shutil.copy2(path, backup / path.name)
    (backup / 'previous-current.txt').write_text(f'{previous}\n')
    # A prepared release can be applied later over a different predecessor.
    (backup / 'installed-current.txt').write_text(f'{release.resolve(strict=True)}\n')
    if vm_launcher.is_symlink():
        (backup / 'previous-winvm-target.txt').write_text(os.readlink(vm_launcher) + '\n')

    # The profile: Zeron Git and the stock Git and GitHub plugins aren't
    # both on (a profile without decisions only).
    state = HOME / '.zeron/plugins/.state.json'
    if (HOME / '.zeron').is_dir() and not state.exists():
        decisions = {p: {'allowed': True, 'off': True} for p in ['git', 'github']}
        atomic(state, (json.dumps({'own': [], 'decisions': decisions}, indent=2) + '\n').encode())
    # Zeron Beta's window state, where the app has none of its own yet.
    copied = []
    for name in WINDOW_STATE:
        source, target = BETA / name, APP_DATA / name
        if source.exists() and not target.exists():
            APP_DATA.mkdir(parents=True, exist_ok=True, mode=0o700)
            if source.is_dir():
                shutil.copytree(source, target, symlinks=True)
            else:
                shutil.copy2(source, target)
            copied.append(name)

    current = BASE / 'current'
    if args.when_idle:
        if current.resolve(strict=True) != previous or linux_update.windows(HOME) or not linux_update.engine_idle(
                release / 'zeron-engine', clean_env()):
            raise SystemExit('Work resumed while preparing to switch. The release pointer is unchanged.')
    following = BASE / '.current-next'
    if following.is_symlink():
        following.unlink()
    following.symlink_to(release)
    os.replace(following, current)
    script = (ROOT / 'scripts/launch-zeron.py').read_text()
    assert script.count('\nINSTALLED = None\n') == 1
    script = script.replace('\nINSTALLED = None\n', f'\nINSTALLED = {str(BASE)!r}\n')
    atomic(launcher, script.encode(), 0o755)
    vm_following = vm_launcher.with_name('.winvm-next')
    if vm_following.is_symlink():
        vm_following.unlink()
    # Pin to the immutable release: rolling the app back to a release that
    # predates bundled VM tools must not break an already running VM.
    vm_following.symlink_to(release / 'winvm/winvm')
    os.replace(vm_following, vm_launcher)
    desktop = f'''[Desktop Entry]
Type=Application
Name=Zeron
GenericName=Coding Agent Controller
Comment=Multi-device controller for coding agents
Exec={launcher} %u
TryExec={launcher}
Icon={current}/zeron.png
Terminal=false
StartupNotify=true
Categories=Development;Utility;
Keywords=agent;claude;codex;ai;coding;
StartupWMClass=sh.zeron.app
MimeType=x-scheme-handler/zeron;
'''
    atomic(entries / 'zeron.desktop', desktop.encode(), 0o644)
    for path in [HOME / '.local/bin/zeron-beta', entries / 'sh.zeron.beta.desktop']:
        path.unlink(missing_ok=True)
    subprocess.run(['update-desktop-database', str(entries)], check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    reloaded = engine_groups(backup)
    print(json.dumps({'installed': str(release), 'previous': str(previous), 'backup': str(backup),
                      'window_state_copied': copied}, indent=2))
    if args.when_idle:
        try:
            linux_update.restart(HOME, release, reopen, clean_env())
        except (OSError, subprocess.SubprocessError, KeyboardInterrupt):
            print(f'Check recovery with python3 scripts/rollback-linux-fork.py "{backup}". '
                  'Use --apply --offline only if the host is stopped.')
            raise
        print('Installed Zeron and reconnected to the engine.')
        return
    print('Installed Zeron. Restart the app and the engine together (this stops running agents):\n'
          f'  zeron --stop; {"" if reloaded else "systemctl --user daemon-reload; "}systemctl --user restart zeron-host.service zeron-remote.service\n'
          'then open Zeron. Memory protection for agents and their builds only works in an engine started after this.')


if __name__ == '__main__':
    main()
