from pathlib import Path
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))

from extract_build_number import BUILD_SETTINGS_RE, extract_build_number
from hermes_version import hermes_version


class HermesVersionTests(unittest.TestCase):
    def test_shared_version_for_app_and_helper(self):
        hermes_version()
        project = (SCRIPTS.parents[1] / 'boringNotch.xcodeproj/project.pbxproj').read_text()
        app = 'theboringteam.boringnotch'
        helper = app + '.BoringNotchXPCHelper'
        self.assertEqual(extract_build_number(project, app), extract_build_number(project, helper))
        for bundle in (app, helper):
            blocks = [m['body'] for m in BUILD_SETTINGS_RE.finditer(project)
                      if f'PRODUCT_BUNDLE_IDENTIFIER = {bundle};' in m['body']]
            self.assertEqual(len(blocks), 2)
            for block in blocks:
                self.assertIn('MARKETING_VERSION = "$(UPSTREAM_VERSION)-r$(FORK_REVISION)";', block)

    def test_preserves_upstream_and_appends_revision(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / 'Hermes.xcconfig'
            for upstream, revision in [('2.8-rc.2', 1), ('2.8-rc.2', 12), ('2.8.0', 1)]:
                config.write_text(f'UPSTREAM_VERSION = {upstream}\nFORK_REVISION = {revision}\n')
                self.assertEqual(hermes_version(config), f'{upstream}-r{revision}')

    def test_invalid_or_ambiguous_revision(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / 'Hermes.xcconfig'
            for value in ('', '0', '01', '-1', 'r1', '1.0', '1\nFORK_REVISION = 2'):
                config.write_text(f'UPSTREAM_VERSION = 2.8-rc.2\nFORK_REVISION = {value}\n')
                with self.assertRaises(ValueError):
                    hermes_version(config)
