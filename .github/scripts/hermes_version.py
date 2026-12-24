"""Read the Boring Notch version shared by the signed app and release metadata."""
from pathlib import Path
import re

CONFIG = Path(__file__).resolve().parents[2] / 'Configuration/Hermes.xcconfig'


def hermes_version(config=CONFIG):
    text = config.read_text()

    def setting(key, pattern):
        values = re.findall(rf'^[ \t]*{key}[ \t]*=(.*)$', text, re.M)
        if len(values) != 1 or not re.fullmatch(pattern, values[0].strip()):
            raise ValueError(f'Expected one valid {key} in {config}')
        return values[0].strip()

    upstream = setting('UPSTREAM_VERSION', r'[0-9]+\.[0-9]+(?:\.[0-9]+)?(?:-[a-zA-Z]+(?:\.[0-9]+)?)?')
    revision = setting('FORK_REVISION', r'[1-9][0-9]*')
    return f'{upstream}-r{revision}'


if __name__ == '__main__':
    print(hermes_version())
