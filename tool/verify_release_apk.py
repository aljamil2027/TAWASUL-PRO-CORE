#!/usr/bin/env python3
"""Verify an Android release APK's signature, pinned SHA-256, and SQLCipher ABI library.

Only non-sensitive metadata (ABI names, library presence/size, and matched public
signer certificate SHA-256 digest lines) is emitted to notice files/annotations.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path
from zipfile import ZipFile

DEFAULT_PINNED_SHA256 = '44c9d67696f55b10b7359d6e62d6e6a0baa8b7d8b0b051b77269e30c4b5cee1a'
DIGEST_LINE_RE = re.compile(
    r'^(?:(?:V\d+(?:\.\d+)?\s+)?Signer(?:\s+#\d+)?:?)\s+certificate SHA-256 digest:\s*([0-9a-fA-F:]+)\s*$',
    re.MULTILINE,
)
FORBIDDEN_PATTERNS = (
    re.compile(r'BEGIN\s+[A-Z0-9 ]*KEY'),
    re.compile(r'BEGIN\s+CERTIFICATE'),
    re.compile(r'-----BEGIN'),
    re.compile(r'password', re.IGNORECASE),
)
SECRET_ENV_NAMES = (
    'TAWASUL_RELEASE_KEYSTORE_B64',
    'TAWASUL_RELEASE_KEYSTORE_PATH',
    'TAWASUL_RELEASE_KEYSTORE_ALIAS',
    'TAWASUL_RELEASE_STORE_PASSWORD',
    'TAWASUL_RELEASE_KEY_PASSWORD',
)


def _escape_annotation(text: str) -> str:
    return text.replace('%', '%25').replace('\r', '%0D').replace('\n', '%0A')


def _sanitize_or_fail(text: str) -> str:
    for name in SECRET_ENV_NAMES:
        value = os.environ.get(name)
        if value and value in text:
            raise SystemExit(f'Refusing to emit annotation containing {name}.')
    for pattern in FORBIDDEN_PATTERNS:
        if pattern.search(text):
            raise SystemExit(f'Refusing to emit annotation matching forbidden pattern: {pattern.pattern}')
    return text


def _version_key(path: Path) -> list[tuple[int, str]]:
    parts = re.split(r'([0-9]+)', path.parent.name)
    key: list[tuple[int, str]] = []
    for part in parts:
        if part.isdigit():
            key.append((int(part), ''))
        elif part:
            key.append((-1, part))
    return key


def _find_apksigner(explicit: str | None) -> str:
    if explicit:
        candidate = Path(explicit)
        if not candidate.is_file() or not os.access(candidate, os.X_OK):
            raise SystemExit(f'apksigner is not executable: {explicit}')
        return str(candidate)
    sdk_root = Path(os.environ.get('ANDROID_SDK_ROOT') or os.environ.get('ANDROID_HOME') or '/usr/local/lib/android/sdk')
    build_tools = sdk_root / 'build-tools'
    candidates = [p for p in build_tools.glob('*/apksigner') if p.is_file() and os.access(p, os.X_OK)]
    if not candidates:
        raise SystemExit(f'Unable to locate executable apksigner under {build_tools}')
    candidates.sort(key=_version_key)
    return str(candidates[-1])


def _verify_signature(apksigner: str, apk: Path, expected_sha256: str) -> tuple[str, list[str]]:
    result = subprocess.run(
        [apksigner, 'verify', '--verbose', '--print-certs', str(apk)],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors='replace',
    )
    output = result.stdout
    print(output, end='' if output.endswith('\n') else '\n')
    if result.returncode != 0:
        raise SystemExit(f'apksigner verify failed with exit code {result.returncode}.')
    if not re.search(r'^Verifies\s*$', output, re.MULTILINE):
        raise SystemExit('APK signature verification did not report Verifies.')
    signer_counts = re.findall(r'^Number of signers:[ \t]*(.*)$', output, re.MULTILINE)
    if any(count.strip() != '1' for count in signer_counts):
        raise SystemExit('Expected exactly one APK signer.')

    matches = list(DIGEST_LINE_RE.finditer(output))
    if not matches:
        raise SystemExit('Expected at least one APK signer certificate SHA-256 digest.')

    expected = expected_sha256.strip().lower().replace(':', '')
    normalized_digests: list[str] = []
    verbatim_lines: list[str] = []
    for match in matches:
        digest = match.group(1).strip().lower().replace(':', '')
        if digest != expected:
            raise SystemExit('APK signer SHA-256 digest does not match the pinned certificate.')
        normalized_digests.append(digest)
        line = match.group(0).strip()
        if line not in verbatim_lines:
            verbatim_lines.append(line)

    if len(set(normalized_digests)) != 1:
        raise SystemExit('APK signer SHA-256 digests were inconsistent.')
    return normalized_digests[0], verbatim_lines


def _verify_native_lib(apk: Path, required_lib: str) -> tuple[list[str], int]:
    with ZipFile(apk) as archive:
        entries = {info.filename: info.file_size for info in archive.infolist()}

    so_entries = sorted(name for name in entries if name.startswith('lib/') and name.endswith('.so'))
    abis = sorted({name.split('/')[1] for name in so_entries if len(name.split('/')) >= 3})
    print(f'Native libraries in {apk.name}: abis={abis}')
    for name in so_entries:
        print(f'  {name} ({entries[name]} bytes)')

    if required_lib not in entries:
        raise SystemExit(f'Required native library missing from APK: {required_lib}')
    size = entries[required_lib]
    if size <= 0:
        raise SystemExit(f'Required native library is empty in APK: {required_lib}')
    return abis, size


def main() -> int:
    parser = argparse.ArgumentParser(description='Verify release APK signature and SQLCipher native library.')
    parser.add_argument('--apk', required=True, help='Path to the release APK.')
    parser.add_argument('--required-lib', required=True, help='Required ZIP entry, e.g. lib/arm64-v8a/libsqlcipher.so.')
    parser.add_argument('--expected-sha256', default=DEFAULT_PINNED_SHA256, help='Pinned signer certificate SHA-256.')
    parser.add_argument('--label', required=True, help='Short label for output lines (e.g. arm64, candidate-x86_64).')
    parser.add_argument('--apksigner', default=None, help='Optional explicit path to apksigner.')
    parser.add_argument('--digest-out', default=None, help='Optional file to write normalized SHA-256 digest.')
    parser.add_argument('--notice-out', default=None, help='Optional file to append sanitized summary lines.')
    parser.add_argument('--notice-title', default=None, help='Optional GitHub Actions ::notice title to emit.')
    args = parser.parse_args()

    apk = Path(args.apk)
    if not apk.is_file():
        raise SystemExit(f'APK not found: {apk}')

    apksigner = _find_apksigner(args.apksigner)
    digest, verbatim_lines = _verify_signature(apksigner, apk, args.expected_sha256)
    abis, lib_size = _verify_native_lib(apk, args.required_lib)

    summary_lines = [
        f'apk={args.label} file={apk.name} abis={",".join(abis) or "none"} '
        f'{args.required_lib}=present bytes={lib_size} verifies=true',
    ]
    for line in verbatim_lines:
        summary_lines.append(f'apk={args.label} {line}')

    body = _sanitize_or_fail('\n'.join(summary_lines))
    print(body)

    if args.digest_out:
        Path(args.digest_out).write_text(digest + '\n', encoding='utf-8')
    if args.notice_out:
        with Path(args.notice_out).open('a', encoding='utf-8') as handle:
            handle.write(body + '\n')
    if args.notice_title:
        print(f'::notice title={_escape_annotation(args.notice_title)}::{_escape_annotation(body)}')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except SystemExit as exc:
        if isinstance(exc.code, str):
            safe = exc.code.replace('%', '%25').replace('\r', '%0D').replace('\n', '%0A')
            print(f'::error title=Release APK verification failed::{safe}', file=sys.stderr)
            raise SystemExit(1)
        raise
