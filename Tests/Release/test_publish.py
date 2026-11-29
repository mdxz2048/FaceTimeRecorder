import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('publisher', ROOT/'Scripts/publish-release.py')
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)


class ReleaseTests(unittest.TestCase):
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
