#!/usr/bin/env bash
set -euo pipefail

if ! command -v flutter >/dev/null 2>&1; then
  echo 'Flutter SDK is required to bootstrap the Android host project.' >&2
  exit 2
fi

if [[ ! -d android ]]; then
  flutter create \
    --platforms=android \
    --org com.tawasulpro \
    --project-name tawasul_pro \
    --android-language kotlin \
    --no-pub \
    .
fi

# file_picker and the Android lifecycle libraries used by Flutter 3.50 now
# require compileSdk 36. Install that compile platform explicitly on hosted
# runners before patching the generated project; the emulator itself remains
# API 29 for a stable, reproducible proof.
sdk_root="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
sdkmanager="${sdk_root}/cmdline-tools/latest/bin/sdkmanager"
if [[ -x "$sdkmanager" ]]; then
  sdk_log="${TMPDIR:-/tmp}/tawasul-compile-sdk.log"
  set +e
  yes 2>/dev/null | "$sdkmanager" --install 'platforms;android-36' >"$sdk_log" 2>&1
  sdk_status=${PIPESTATUS[1]}
  set -e
  if [[ "$sdk_status" -ne 0 ]]; then
    echo "Unable to install Android compile SDK 36 (exit $sdk_status)." >&2
    tail -n 80 "$sdk_log" >&2 || true
    exit "$sdk_status"
  fi
fi

# TAWASUL PRO targets Android 10 (API 29) or newer. The generated template
# has changed between Flutter releases, so support both Gradle DSL variants.
python3 - <<'PY'
from pathlib import Path
import re

for name in ('android/app/build.gradle.kts', 'android/app/build.gradle'):
    path = Path(name)
    if not path.exists():
        continue
    text = path.read_text()
    text = text.replace('minSdk = flutter.minSdkVersion', 'minSdk = 29')
    text = text.replace('minSdkVersion flutter.minSdkVersion', 'minSdkVersion 29')
    text = text.replace('compileSdk = flutter.compileSdkVersion', 'compileSdk = 36')
    text = text.replace('compileSdkVersion flutter.compileSdkVersion', 'compileSdkVersion 36')
    if name.endswith('.kts') and 'proguard-rules.pro' not in text:
        text = text.replace(
            '        release {\n',
            '''        release {
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
''',
            1,
        )
    if name.endswith('.gradle') and 'proguard-rules.pro' not in text:
        text = text.replace(
            '        release {\n',
            '''        release {
            minifyEnabled true
            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'
''',
            1,
        )
    path.write_text(text)

# Flutter 3.50.2 currently templates Gradle 9.5.0, which emits the hosted
# runner warning "consider updating to the latest Gradle version". Keep the
# wrapper at a compatible patched version while leaving the Android Gradle
# plugin selected by Flutter unchanged.
wrapper = Path('android/gradle/wrapper/gradle-wrapper.properties')
if wrapper.exists():
    wrapper_text = wrapper.read_text()
    wrapper_text = re.sub(
        r'gradle-[0-9.]+-(?:bin|all)\.zip',
        'gradle-9.6.1-bin.zip',
        wrapper_text,
    )
    wrapper.write_text(wrapper_text)

proguard_path = Path('android/app/proguard-rules.pro')
required_rules = '''# TAWASUL PRO release shrinking rules.
# SQLCipher loads native/database classes through JNI and reflection.
-keep class net.sqlcipher.** { *; }
-keep class com.davidmartos96.sqflite_sqlcipher.** { *; }

# flutter_secure_storage's Android Keystore-backed implementation is reached
# through the Flutter plugin registration and cipher implementations.
-keep class com.it_nomads.fluttersecurestorage.** { *; }
'''
existing_rules = proguard_path.read_text() if proguard_path.exists() else ''
if existing_rules != required_rules:
    proguard_path.write_text(required_rules)
PY

# Keep the supplied TAWASUL identity in every generated Android host. This is
# intentionally an idempotent copy, not a flutter_launcher_icons invocation:
# running bootstrap in CI must never restore Flutter's default icon.
launcher_root='assets/android_launcher'
if [[ ! -f "$launcher_root/ic_launcher_foreground.png" ]]; then
  echo 'TAWASUL launcher assets are missing.' >&2
  exit 3
fi

res_root='android/app/src/main/res'
mkdir -p \
  "$res_root/drawable-nodpi" \
  "$res_root/mipmap-anydpi-v26" \
  "$res_root/mipmap-mdpi" \
  "$res_root/mipmap-hdpi" \
  "$res_root/mipmap-xhdpi" \
  "$res_root/mipmap-xxhdpi" \
  "$res_root/mipmap-xxxhdpi" \
  "$res_root/values" \
  "$res_root/values-ar"

cp "$launcher_root/ic_launcher_foreground.png" "$res_root/drawable-nodpi/ic_launcher_foreground.png"
cp "$launcher_root/ic_launcher_monochrome.png" "$res_root/drawable-nodpi/ic_launcher_monochrome.png"
for density in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
  cp "$launcher_root/$density/ic_launcher.png" "$res_root/mipmap-$density/ic_launcher.png"
  cp "$launcher_root/$density/ic_launcher_round.png" "$res_root/mipmap-$density/ic_launcher_round.png"
done

cat > "$res_root/values/colors.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#0D7A6F</color>
</resources>
EOF
cat > "$res_root/values/strings.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_name">TAWASUL PRO</string>
</resources>
EOF
cat > "$res_root/values-ar/strings.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_name">تواصل برو</string>
</resources>
EOF
cat > "$res_root/mipmap-anydpi-v26/ic_launcher.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />
</adaptive-icon>
EOF
cp "$res_root/mipmap-anydpi-v26/ic_launcher.xml" "$res_root/mipmap-anydpi-v26/ic_launcher_round.xml"

python3 - <<'PY'
from pathlib import Path
import re

manifest = Path('android/app/src/main/AndroidManifest.xml')
if manifest.exists():
    text = manifest.read_text()
    text = re.sub(r'android:label="[^"]+"', 'android:label="@string/app_name"', text, count=1)
    text = re.sub(r'android:icon="[^"]+"', 'android:icon="@mipmap/ic_launcher"', text, count=1)
    text = re.sub(r'android:roundIcon="[^"]+"', 'android:roundIcon="@mipmap/ic_launcher_round"', text, count=1)

    manifest_tag = re.search(r'<manifest\b[^>]*>', text)
    if manifest_tag is None:
        raise SystemExit('Generated AndroidManifest.xml has no manifest element.')
    permission = '<uses-permission android:name="android.permission.READ_CONTACTS" />'
    if permission not in text:
        text = text.replace(manifest_tag.group(0), f'{manifest_tag.group(0)}\n    {permission}', 1)

    application = re.search(r'<application\b[^>]*>', text)
    if application is None:
        raise SystemExit('Generated AndroidManifest.xml has no application element.')
    application_tag = application.group(0)
    missing = []
    for attribute, value in (
        ('android:label', '@string/app_name'),
        ('android:icon', '@mipmap/ic_launcher'),
        ('android:roundIcon', '@mipmap/ic_launcher_round'),
    ):
        if f'{attribute}="' not in application_tag:
            missing.append(f'{attribute}="{value}"')
    if missing:
        replacement = application_tag[:-1] + ''.join(f'\n        {attribute}' for attribute in missing) + '>'
        text = text.replace(application_tag, replacement, 1)
    manifest.write_text(text)

    final_manifest = manifest.read_text()
    for required in (
        'android:label="@string/app_name"',
        'android:icon="@mipmap/ic_launcher"',
        'android:roundIcon="@mipmap/ic_launcher_round"',
        'android.permission.READ_CONTACTS',
    ):
        if required not in final_manifest:
            raise SystemExit(f'Missing required launcher manifest attribute: {required}')
PY

# Add the small settings bridge used when Android permanently denies
# READ_CONTACTS. It is generated rather than committed because this repository
# intentionally bootstraps the Android host on CI and on clean checkouts.
python3 - <<'PY'
from pathlib import Path

activities = sorted(Path('android/app/src/main/kotlin').rglob('MainActivity.kt'))
if activities:
    path = activities[0]
    package_line = next(
        (line for line in path.read_text().splitlines() if line.startswith('package ')),
        None,
    )
    if package_line is None:
        raise SystemExit(f'Generated MainActivity has no package declaration: {path}')
    path.write_text(
        f'''{package_line}

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {{
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.tawasulpro/system")
            .setMethodCallHandler {{ call, result ->
                if (call.method == "openAppSettings") {{
                    val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {{
                        data = Uri.parse("package:$packageName")
                    }}
                    try {{
                        startActivity(intent)
                        result.success(true)
                    }} catch (_: Exception) {{
                        result.success(false)
                    }}
                }} else {{
                    result.notImplemented()
                }}
            }}
    }}
}}
''',
    )
PY

echo 'Android host bootstrapped with TAWASUL PRO adaptive identity.'
