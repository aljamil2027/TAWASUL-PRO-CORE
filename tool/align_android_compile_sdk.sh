#!/usr/bin/env bash
set -euo pipefail

# Some Flutter plugins keep their own Android library compileSdk instead of
# inheriting the application value. Flutter 3.50's lifecycle AAR requires API
# 36, so align the resolved file_picker library before any Android task runs.
# This only changes generated/cache metadata; no contact or import data is
# involved, and running the script repeatedly is safe.
pub_cache="${PUB_CACHE:-${HOME}/.pub-cache}"
python3 - "$pub_cache" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
paths = sorted(root.glob('hosted/pub.dev/file_picker-*/android/build.gradle'))
if not paths:
    raise SystemExit(f'No resolved file_picker Android build.gradle found below {root}')

changed = 0
for path in paths:
    text = path.read_text()
    updated, replacements = re.subn(
        r'(?m)^(\s*compileSdk(?:Version)?\s+)(\d+)\b',
        lambda match: f'{match.group(1)}36' if int(match.group(2)) < 36 else match.group(0),
        text,
    )
    if updated != text:
        path.write_text(updated)
        changed += replacements
        print(f'Aligned {path} to compileSdk 36.')
    else:
        print(f'Already aligned: {path}')

if changed == 0 and not any(
    re.search(r'(?m)^\s*compileSdk(?:Version)?\s+36\b', path.read_text())
    for path in paths
):
    raise SystemExit('Resolved file_picker has no compileSdk 36 declaration after alignment.')
PY
