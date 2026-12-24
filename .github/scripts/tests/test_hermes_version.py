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
                self.assertIn('MARKETING_VERSION = "$(HERMES_VERSION)";', block)

    def test_release_version_is_unambiguous(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / 'Hermes.xcconfig'
            config.write_text('HERMES_VERSION = 1.2.3\n')
            self.assertEqual(hermes_version(config), '1.2.3')
            for value in ('', '2.8-rc.2', '1.0', '1.0.1\nHERMES_VERSION = 1.0.2'):
                config.write_text(f'HERMES_VERSION = {value}\n')
                with self.assertRaises(ValueError):
                    hermes_version(config)
