"""Shared Hermes version for the signed app check and GitHub release metadata."""
from pathlib import Path
import re

CONFIG = Path(__file__).resolve().parents[2] / 'Configuration/Hermes.xcconfig'


def hermes_version(config=CONFIG):
    versions = re.findall(r'^\s*HERMES_VERSION\s*=\s*(\S+)\s*$', config.read_text(), re.M)
    if len(versions) != 1 or not re.fullmatch(r'(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}', versions[0]):
        raise ValueError(f'Expected one numeric HERMES_VERSION (major.minor.patch) in {config}')
    return versions[0]


if __name__ == '__main__':
    print(hermes_version())
