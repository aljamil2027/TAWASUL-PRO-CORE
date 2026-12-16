#!/usr/bin/env python3
"""Run `flutter build apk --release` while redacting signing environment values."""

from __future__ import annotations

import argparse
import os
import subprocess
import sys

SECRET_ENV_NAMES = (
    'TAWASUL_RELEASE_KEYSTORE_B64',
    'TAWASUL_RELEASE_KEYSTORE_PATH',
    'TAWASUL_RELEASE_KEYSTORE_ALIAS',
    'TAWASUL_RELEASE_STORE_PASSWORD',
    'TAWASUL_RELEASE_KEY_PASSWORD',
)


def main() -> int:
    parser = argparse.ArgumentParser(description='Build a signed release APK with redacted output.')
    parser.add_argument('--target-platform', required=True, help='Flutter --target-platform value (e.g. android-x64).')
    parser.add_argument('--cwd', default='.', help='Working directory containing the Flutter project.')
    parser.add_argument('--label', default='release', help='Label for failure annotations.')
    args = parser.parse_args()

    result = subprocess.run(
        ['flutter', 'build', 'apk', '--release', '--target-platform', args.target_platform],
        cwd=args.cwd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors='replace',
    )
    output = result.stdout
    for name in SECRET_ENV_NAMES:
        value = os.environ.get(name)
        if value:
            output = output.replace(value, '***')
    print(output, end='' if output.endswith('\n') else '\n')
    if result.returncode:
        lines = [
            line for line in output.splitlines()
            if 'password' not in line.lower() and '-----begin' not in line.lower()
        ]
        details = '\n'.join(lines[-40:]).replace('%', '%25').replace('\r', '%0D').replace('\n', '%0A')
        print(f'::error title=Release build failure ({args.label})::{details}')
    return result.returncode


if __name__ == '__main__':
    raise SystemExit(main())
