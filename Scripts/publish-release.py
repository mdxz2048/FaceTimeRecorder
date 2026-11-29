#!/usr/bin/env python3
"""Prepare a signed latest-only Sparkle release; --deploy publishes to the Pi.

The update private key stays on this Mac. Never send it to the web server.
"""
import argparse
import hashlib
import html
import json
import plistlib
import re
import shlex
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = 'https://facetimerecorder.mddxz.top'
KEY = Path.home() / 'Library/Application Support/FaceTime Recorder/ReleaseSigning/ed25519.key'
SSH_CONFIG = ROOT/'Scripts/ssh-release.conf'
SSH = ['ssh', '-F', str(SSH_CONFIG), 'facetime-origin']
SCP = ['scp', '-F', str(SSH_CONFIG)]
NS = {'s': 'http://www.andymatuschak.org/xml-namespaces/sparkle'}


def run(args, **kw):
    return subprocess.run([str(a) for a in args], check=True, text=True, **kw)


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def validate_version(version, build):
    if not re.fullmatch(r'\d+(?:\.\d+){1,3}', version):
        raise ValueError('Release version must be numeric, such as 1.4.0')
    if not re.fullmatch(r'[1-9]\d*', str(build)):
        raise ValueError('CFBundleVersion must be an increasing positive integer')


def validate_distribution_signature(signing):
    if not re.search(r'^Authority=Developer ID Application:', signing, re.M):
        raise ValueError('Public releases require a Developer ID Application certificate; Apple Development is for local testing')
    if not re.search(r'^TeamIdentifier=(?!not set)\S+', signing, re.M):
        raise ValueError('Missing signing team')
    if not re.search(r'flags=.*\([^\n]*\bruntime\b', signing):
        raise ValueError('Hardened Runtime must be enabled')
    if not re.search(r'^Timestamp=', signing, re.M):
        raise ValueError('A secure signing timestamp is required')


def prepare_distribution(app, stage, profile=None):
    """Work on a private copy; never modify a user's installed/downloaded app."""
    run(['codesign', '--verify', '--deep', '--strict', app])
    signing = run(['codesign', '-dv', '--verbose=4', app], capture_output=True).stderr
    validate_distribution_signature(signing)
    entitlements = run(['codesign', '-d', '--entitlements', ':-', app], capture_output=True).stdout
    if entitlements and plistlib.loads(entitlements.encode()).get('com.apple.security.get-task-allow'):
        raise ValueError('Debugging entitlement get-task-allow is forbidden in public releases')
    distribution = stage/'application'/app.name
    distribution.parent.mkdir()
    run(['ditto', app, distribution])
    if profile:
        submission = stage/'notary-submission.zip'
        run(['ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', distribution, submission])
        response = run(['xcrun', 'notarytool', 'submit', submission,
                        '--keychain-profile', profile, '--wait', '--timeout', '20m',
                        '--output-format', 'json'], capture_output=True)
        result = json.loads(response.stdout)
        if result.get('status') != 'Accepted':
            raise ValueError('Apple notarization not accepted: '+json.dumps(result))
        log = stage/'notarization-log.json'
        run(['xcrun', 'notarytool', 'log', result['id'], '--keychain-profile', profile, log])
        if log.exists():
            issues = json.loads(log.read_text()).get('issues')
            if issues:
                raise ValueError('Review Apple notarization issues before publishing: '+json.dumps(issues))
        print('Apple notarization accepted:', result.get('id'), flush=True)
        run(['xcrun', 'stapler', 'staple', distribution])
    # These gates apply even without --notary-profile, for an app already
    # notarized in Xcode. There is deliberately no skip/force publishing flag.
    run(['xcrun', 'stapler', 'validate', distribution])
    run(['codesign', '--verify', '--deep', '--strict', distribution])
    run(['spctl', '--assess', '--type', 'execute', '--verbose=4', distribution])
    return distribution


def validate_feed(feed, version, build, archive):
    items = ET.parse(feed).findall('./channel/item')
    if len(items) != 1:
        raise ValueError('The public feed must advertise exactly one latest release')
    item = items[0]
    enclosure = item.find('enclosure')
    if enclosure is None:
        raise ValueError('Missing signed download')
    attrs = enclosure.attrib
    feed_build = item.findtext('s:version', namespaces=NS) or attrs.get('{'+NS['s']+'}version')
    short = item.findtext('s:shortVersionString', namespaces=NS) or attrs.get('{'+NS['s']+'}shortVersionString')
    if feed_build != str(build) or short != version:
        raise ValueError('The feed and application versions differ')
    if attrs.get('url') != BASE + '/downloads/' + archive.name:
        raise ValueError('Unexpected download origin/path')
    if int(attrs.get('length', '-1')) != archive.stat().st_size:
        raise ValueError('Archive size differs from signed feed')
    signature = attrs.get('{'+NS['s']+'}edSignature')
    if not signature:
        raise ValueError('Unsigned archive cannot be published')
    return signature


REMOTE_COMMIT = r'''
import fcntl, hashlib, json, os, shutil, sys, xml.etree.ElementTree as ET
from pathlib import Path
stage=Path(sys.argv[1]); root=Path('/opt/sites/facetimerecorder')
assert stage.parent == Path('/tmp') and stage.name.startswith('fr-release-')
manifest=json.loads((stage/'release.json').read_text())
name=manifest['file']; assert Path(name).name==name and name.endswith('.zip')
archive=stage/'downloads'/name
h=hashlib.sha256()
with archive.open('rb') as f:
 for chunk in iter(lambda:f.read(1048576),b''): h.update(chunk)
actual=h.hexdigest()
assert actual==manifest['sha256'] and archive.stat().st_size==manifest['bytes']
with (root/'.publish.lock').open('a') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX)
 previous=json.loads((root/'release.json').read_text()) if (root/'release.json').exists() else {'build':'0'}
 old=int(previous['build']); new=int(manifest['build'])
 if new<old: raise RuntimeError('Refusing to publish an older build')
 if new==old:
  if previous.get('sha256')!=actual: raise RuntimeError('Same build number has different content')
 else:
  (root/'downloads').mkdir(mode=0o755,exist_ok=True); (root/'updates').mkdir(mode=0o755,exist_ok=True)
  # Download first, signed feed second, homepage pointer last. Never expose a
  # feed that refers to a partially uploaded or missing download.
  for source,target in [(archive,root/'downloads'/name),(stage/'updates/appcast.xml',root/'updates/appcast.xml'),(stage/'release.json',root/'release.json')]:
   # /tmp and /opt can be different filesystems; copy beside target, fsync,
   # then atomically rename inside the destination filesystem.
   temp=target.with_name('.'+target.name+'.publishing')
   shutil.copyfile(source,temp)
   temp.chmod(0o644)
   with temp.open('rb') as f: os.fsync(f.fileno())
   os.replace(temp,target)
   fd=os.open(target.parent,os.O_RDONLY)
   try: os.fsync(fd)
   finally: os.close(fd)
shutil.rmtree(stage)
print('Published build',manifest['build'],'to',root)
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--notes', required=True, type=Path, help='Plain text release notes')
    parser.add_argument('--deploy', action='store_true')
    parser.add_argument('--notary-profile', help='Keychain profile for Apple notarytool; omit only for an already stapled app')
    args = parser.parse_args()
    app = args.app.resolve()
    with (app/'Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    version, build = info['CFBundleShortVersionString'], str(info['CFBundleVersion'])
    validate_version(version, build)
    if info['CFBundleIdentifier'] != 'com.mdxz.facetime.recorder':
        raise ValueError('Wrong application bundle identifier')
    # Fail before preparing or uploading any release when only a development
    # certificate is installed, rather than publishing a Gatekeeper-blocked app.
    validate_distribution_signature(run(['codesign', '-dv', '--verbose=4', app], capture_output=True).stderr)
    if not KEY.is_file() or KEY.stat().st_mode & 0o077:
        raise ValueError('A private signing key with owner-only permissions is required')
    public = run(['swift', ROOT/'Scripts/update-public-key.swift', KEY], capture_output=True).stdout.strip()
    if info.get('SUPublicEDKey') != public or info.get('SUFeedURL') != BASE+'/updates/appcast.xml':
        raise ValueError('Application update key/feed does not match this publisher')
    if not info.get('SURequireSignedFeed') or not info.get('SUVerifyUpdateBeforeExtraction'):
        raise ValueError('Required update signature checks are disabled')
    tools = ROOT/'build/SourcePackages/artifacts/sparkle/Sparkle/bin'
    if not (tools/'generate_appcast').is_file():
        raise ValueError('Resolve the Sparkle package dependencies first')
    release = ROOT/'dist'/f'{version}-{build}'
    release.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='fr-release-') as temp:
        stage = Path(temp)
        distribution = prepare_distribution(app, stage, args.notary_profile)
        archives = stage/'downloads'; archives.mkdir()
        archive = archives/f'FaceTimeRecorder-{version}-{build}.zip'
        run(['ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', distribution, archive])
        notes = html.escape(args.notes.read_text()).replace('\n', '<br>\n')
        archive.with_suffix('.html').write_text('<h2>'+html.escape(version)+'</h2><p>'+notes+'</p>')
        (stage/'updates').mkdir()
        feed = stage/'updates/appcast.xml'
        run([tools/'generate_appcast', '--ed-key-file', KEY,
             '--download-url-prefix', BASE+'/downloads/', '--link', BASE+'/',
             '--maximum-versions', '1', '--maximum-deltas', '0', '--embed-release-notes',
             '-o', feed, archives])
        signature = validate_feed(feed, version, build, archive)
        run([tools/'sign_update', '--verify', '--ed-key-file', KEY, archive, signature])
        run([tools/'sign_update', '--verify', '--ed-key-file', KEY, feed])
        executable = app/'Contents/MacOS'/info['CFBundleExecutable']
        archs = run(['lipo', '-archs', executable], capture_output=True).stdout.split()
        manifest = dict(name='FaceTime Recorder', version=version, build=build, date=date.today().isoformat(),
                        file=archive.name, bytes=archive.stat().st_size, sha256=digest(archive),
                        min_macos=info.get('LSMinimumSystemVersion','15.0'),
                        arch='universal' if len(archs)>1 else archs[0], preview=False, available=True, auto_update=True,
                        notarized=True)
        (stage/'release.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2)+'\n')
        # Copy only public artifacts, never private keys or the build tree.
        import shutil
        shutil.copy2(archive, release/archive.name)
        shutil.copy2(feed, release/'appcast.xml')
        shutil.copy2(stage/'release.json', release/'release.json')
        if (stage/'notarization-log.json').exists():
            shutil.copy2(stage/'notarization-log.json', release/'notarization-log.json')
        print('Prepared signed release:', release)
        if args.deploy:
            remote_stage = '/tmp/'+stage.name
            run(SSH + ['mkdir -m 700 '+shlex.quote(remote_stage)])
            # Only these files belong in the server staging area.
            payload = stage/'payload'; (payload/'downloads').mkdir(parents=True); (payload/'updates').mkdir()
            shutil.copy2(archive, payload/'downloads'/archive.name)
            shutil.copy2(feed, payload/'updates/appcast.xml')
            shutil.copy2(stage/'release.json', payload/'release.json')
            run(SCP + ['-r', str(payload)+'/.', 'facetime-origin:'+remote_stage+'/'])
            run(SSH + ['python3 - '+shlex.quote(remote_stage)], input=REMOTE_COMMIT)
            published = json.loads(run(['curl', '--fail', '--silent', '--show-error',
                                        '--location', '--max-time', '30',
                                        BASE+'/release.json'], capture_output=True).stdout)
            if published.get('sha256') != manifest['sha256'] or published.get('build') != build:
                raise ValueError('Public website verification failed; inspect caches before publishing again')
            print('Public release verified:', BASE+'/downloads/'+archive.name)


if __name__ == '__main__':
    main()
