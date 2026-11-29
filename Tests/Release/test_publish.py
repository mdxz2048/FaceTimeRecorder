import importlib.util
import plistlib
import tempfile
import unittest
from unittest.mock import patch
from subprocess import CompletedProcess, CalledProcessError
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('publisher', ROOT/'Scripts/publish-release.py')
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)


class ReleaseTests(unittest.TestCase):
    distribution_signature = '''Authority=Developer ID Application: Example (TEAM)
TeamIdentifier=TEAM
CodeDirectory v=20500 flags=0x10000(runtime)
Timestamp=Nov 29, 2026 at 09:00:00
'''

    def test_public_signature_rejects_development_missing_timestamp_and_runtime(self):
        publisher.validate_distribution_signature(self.distribution_signature)
        for invalid in [
            self.distribution_signature.replace('Developer ID Application:', 'Apple Development:'),
            self.distribution_signature.replace('Timestamp=', 'Signed Time='),
            self.distribution_signature.replace('0x10000(runtime)', '0x0(none)'),
            self.distribution_signature.replace('TeamIdentifier=TEAM', 'TeamIdentifier=not set'),
            'Signature=adhoc',
        ]:
            with self.assertRaises(ValueError):
                publisher.validate_distribution_signature(invalid)

    def test_notarization_must_be_accepted_before_stapling_and_assessment(self):
        for status in ['Invalid', 'Accepted']:
            with self.subTest(status=status), tempfile.TemporaryDirectory() as temp:
                calls = []
                def run(args, **kw):
                    calls.append([str(a) for a in args])
                    return CompletedProcess(args, 0,
                        stdout=('{"status":"'+status+'","id":"submission"}') if 'submit' in args else '',
                        stderr=self.distribution_signature if '-dv' in args else '')
                with patch.object(publisher, 'run', side_effect=run):
                    if status == 'Invalid':
                        with self.assertRaises(ValueError):
                            publisher.prepare_distribution(Path('/source/App.app'), Path(temp), 'profile')
                        self.assertFalse(any('stapler' in c or 'spctl' in c for c in calls))
                    else:
                        app = publisher.prepare_distribution(Path('/source/App.app'), Path(temp), 'profile')
                        self.assertEqual(app, Path(temp)/'application/App.app')
                        self.assertEqual([c[1:3] for c in calls if 'stapler' in c],
                                         [['stapler', 'staple'], ['stapler', 'validate']])
                        self.assertEqual(calls[-1][0], 'spctl')

    def test_unstapled_app_is_rejected_even_without_submission(self):
        with tempfile.TemporaryDirectory() as temp:
            def run(args, **kw):
                if 'stapler' in args:
                    raise CalledProcessError(65, args)
                return CompletedProcess(args, 0, stdout='',
                    stderr=self.distribution_signature if '-dv' in args else '')
            with patch.object(publisher, 'run', side_effect=run):
                with self.assertRaises(CalledProcessError):
                    publisher.prepare_distribution(Path('/source/App.app'), Path(temp))

    def test_debug_entitlement_is_rejected_before_copy_or_notarization(self):
        calls = []
        def run(args, **kw):
            calls.append(args)
            return CompletedProcess(args, 0,
                stdout=plistlib.dumps({'com.apple.security.get-task-allow': True}).decode() if '--entitlements' in args else '',
                stderr=self.distribution_signature if '-dv' in args else '')
        with tempfile.TemporaryDirectory() as temp, patch.object(publisher, 'run', side_effect=run):
            with self.assertRaisesRegex(ValueError, 'get-task-allow'):
                publisher.prepare_distribution(Path('/source/App.app'), Path(temp), 'profile')
        self.assertFalse(any(c[0] == 'ditto' or 'notarytool' in c for c in calls))

    def test_gatekeeper_rejection_blocks_distribution(self):
        def run(args, **kw):
            if args[0] == 'spctl':
                raise CalledProcessError(3, args)
            return CompletedProcess(args, 0, stdout='',
                stderr=self.distribution_signature if '-dv' in args else '')
        with tempfile.TemporaryDirectory() as temp, patch.object(publisher, 'run', side_effect=run):
            with self.assertRaises(CalledProcessError):
                publisher.prepare_distribution(Path('/source/App.app'), Path(temp))

    def test_versions_require_increasing_integer_build_contract(self):
        publisher.validate_version('1.4.0', '8')
        for version, build in [('latest', '8'), ('1.4.0', '0'), ('1.4.0', '8.1'), ('1.4.0', '../8')]:
            with self.assertRaises(ValueError):
                publisher.validate_version(version, build)

    def test_feed_rejects_unsigned_wrong_origin_or_mismatched_build(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            archive = root/'FaceTimeRecorder-1.4.0-8.zip'
            archive.write_bytes(b'archive')
            template = '''<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
            <sparkle:version>{build}</sparkle:version><sparkle:shortVersionString>1.4.0</sparkle:shortVersionString>
            <enclosure url="{url}" length="7" {signature}/></item></channel></rss>'''
            feed = root/'appcast.xml'
            args = dict(build='8', url=publisher.BASE+'/downloads/'+archive.name, signature='sparkle:edSignature="example"')
            feed.write_text(template.format(**args))
            self.assertEqual(publisher.validate_feed(feed, '1.4.0', '8', archive), 'example')
            for changes in [dict(build='7'), dict(signature=''), dict(url='https://unrelated.example/other.zip')]:
                feed.write_text(template.format(**(args | changes)))
                with self.assertRaises(ValueError):
                    publisher.validate_feed(feed, '1.4.0', '8', archive)


if __name__ == '__main__':
    unittest.main()
