"""Builds the app for the stores, after checking that it is the real app.

  python scripts/build_release.py android   # the file for Google Play
  python scripts/build_release.py phone     # a file for your own Android phone
  python scripts/build_release.py ios       # on a Mac
  python scripts/build_release.py android --check   # only check the settings

Without a settings file Flutter builds the preview with example data and does
not warn. This reads config/production.json, or config/production-ios.json for
iOS, and stops when something is missing. See docs/go-live.md.
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

from backend_setup import SetupError, load_live_config

ROOT = Path(__file__).resolve().parent.parent
BUILDS = {
    'android': (['appbundle'], 'build/app/outputs/bundle/release/app-release.aab'),
    'phone': (['apk'], 'build/app/outputs/flutter-apk/app-release.apk'),
    'ios': (['ipa'], 'build/ios/ipa'),
}
FIREBASE = ('FIREBASE_API_KEY', 'FIREBASE_APP_ID', 'FIREBASE_SENDER_ID', 'FIREBASE_PROJECT_ID')


def problems(target, path, signing):
    """What is wrong with the settings, and what the owner should know."""
    if not path.is_file():
        return [f'{path.name} is missing in the config folder. Copy config/production.example.json and fill it in.'], []
    try:
        load_live_config(path)
    except SetupError as error:
        return [f'{path.name}: {error}'], []
    config = json.loads(path.read_text(encoding='utf-8-sig'))
    wrong, notes = [], []
    if urlsplit(config['SUPABASE_URL']).scheme != 'https':
        wrong.append('SUPABASE_URL must be the https address of the production project.')
    if config['AUTH_CALLBACK_BASE'] != 'dev.bakequote.mobile://auth':
        wrong.append('AUTH_CALLBACK_BASE must be dev.bakequote.mobile://auth, or email links do not open the app.')
    for name in ('TERMS_URL', 'PRIVACY_URL'):
        address = urlsplit(str(config.get(name) or ''))
        if address.scheme != 'https' or not address.hostname:
            wrong.append(f'{name} must be the https address of a published page. Both stores ask for it.')
    page = urlsplit(str(config.get('BAKERY_PAGE') or ''))
    if not config.get('BAKERY_PAGE'):
        notes.append('No BAKERY_PAGE: bakers can share a code, but no link to tap.')
    elif page.scheme != 'https' or not page.hostname or page.fragment:
        wrong.append('BAKERY_PAGE must be the https address of site/bakery.html on your website.')
    given = [name for name in FIREBASE if config.get(name)]
    if not given:
        notes.append('No Firebase values: this build cannot receive push notifications.')
    elif len(given) < len(FIREBASE):
        wrong.append('Fill in all four FIREBASE values or none.')
    elif f':{"ios" if target == "ios" else "android"}:' not in config['FIREBASE_APP_ID']:
        wrong.append('FIREBASE_APP_ID belongs to the other kind of phone.')
    if target == 'android' and not signing.is_file():
        wrong.append('android/key.properties is missing. Google Play refuses a file without your own signature.')
    if target == 'phone' and not signing.is_file():
        notes.append('No android/key.properties: fine for trying the app, but Google Play refuses this file.')
    return wrong, notes


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('target', choices=BUILDS)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    settings = ROOT / 'config' / ('production-ios.json' if args.target == 'ios' else 'production.json')
    wrong, notes = problems(args.target, settings, ROOT / 'android' / 'key.properties')
    for line in [*wrong, *notes]:
        print('- ' + line)
    if wrong:
        print('Nothing was built.')
        return 1
    version = re.search(r'^version: *(\S+)', (ROOT / 'pubspec.yaml').read_text(encoding='utf-8'), re.M).group(1)
    print(f'Settings are fine. Version {version}. The number after the + must be higher for every upload to a store.')
    if args.check:
        return 0
    kind, result = BUILDS[args.target]
    flutter = shutil.which('flutter')  # flutter.bat on Windows
    if not flutter:
        print('flutter was not found. Open a terminal where "flutter --version" works.')
        return 1
    done = subprocess.run([flutter, 'build', *kind, '--release', f'--dart-define-from-file={settings}'], cwd=ROOT)
    if done.returncode == 0:
        print(f'Finished: {result}')
    return done.returncode


if __name__ == '__main__':
    sys.exit(main())
