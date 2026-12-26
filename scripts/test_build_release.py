import json
import tempfile
import unittest
from pathlib import Path

from build_release import problems

GOOD = {
    'APP_MODE': 'live', 'SUPABASE_URL': 'https://example.supabase.co', 'SUPABASE_PUBLISHABLE_KEY': 'sb_publishable_synthetic',
    'AUTH_CALLBACK_BASE': 'dev.bakequote.mobile://auth', 'TERMS_URL': 'https://example.test/terms', 'PRIVACY_URL': 'https://example.test/privacy',
    'BAKERY_PAGE': 'https://example.test/bakery.html',
}
PUSH = {'FIREBASE_API_KEY': 'a', 'FIREBASE_APP_ID': '1:2:android:3', 'FIREBASE_SENDER_ID': '2', 'FIREBASE_PROJECT_ID': 'p'}


class ReleaseSettingsTest(unittest.TestCase):
    def look(self, target='android', signed=True, **changes):
        with tempfile.TemporaryDirectory() as folder:
            path, key = Path(folder) / 'production.json', Path(folder) / 'key.properties'
            if changes.get('missing') is None:
                path.write_text(json.dumps({**GOOD, **changes}), encoding='utf-8')
            if signed:
                key.touch()
            return problems(target, path, key)

    def test_good_settings(self):
        self.assertEqual(self.look(**PUSH), ([], []))
        self.assertEqual(self.look('ios', **{**PUSH, 'FIREBASE_APP_ID': '1:2:ios:3'}), ([], []))
        wrong, notes = self.look('phone', signed=False)
        self.assertEqual((wrong, len(notes)), ([], 2))

    def test_never_builds_the_wrong_app(self):
        for changes in (
            {'missing': True}, {'APP_MODE': 'preview'}, {'SUPABASE_URL': 'http://127.0.0.1:54321'},
            {'SUPABASE_PUBLISHABLE_KEY': 'sb_secret_synthetic'}, {'AUTH_CALLBACK_BASE': 'http://localhost:7357/auth'},
            {'TERMS_URL': ''}, {'PRIVACY_URL': 'http://example.test/privacy'}, {'signed': False},
            {'BAKERY_PAGE': 'example.test/bakery.html'}, {'FIREBASE_API_KEY': 'a'}, {**PUSH, 'FIREBASE_APP_ID': '1:2:ios:3'},
        ):
            with self.subTest(changes):
                self.assertEqual(len(self.look(**changes)[0]), 1)


if __name__ == '__main__':
    unittest.main()
