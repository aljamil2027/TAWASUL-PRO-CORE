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
    # Patch only the generated release build type. Reject unfamiliar templates
    # instead of silently retaining Flutter's debug signing configuration.
    signing_marker = '// TAWASUL permanent release signing'
    if signing_marker not in text:
        if name.endswith('.kts'):
            preamble = """// TAWASUL permanent release signing
val tawasulProperties = Properties()
val tawasulPropertiesFile = rootProject.file("key.properties")
if (tawasulPropertiesFile.isFile) {
    tawasulPropertiesFile.inputStream().use { tawasulProperties.load(it) }
}
fun tawasulValue(envName: String, propertyName: String): String? =
    (System.getenv(envName)?.takeIf { it.isNotBlank() }
        ?: tawasulProperties.getProperty(propertyName)?.takeIf { it.isNotBlank() })
val tawasulStore = tawasulValue("TAWASUL_RELEASE_KEYSTORE_PATH", "storeFile")
val tawasulAlias = tawasulValue("TAWASUL_RELEASE_KEYSTORE_ALIAS", "keyAlias")
val tawasulStorePassword = tawasulValue("TAWASUL_RELEASE_STORE_PASSWORD", "storePassword")
val tawasulKeyPassword = tawasulValue("TAWASUL_RELEASE_KEY_PASSWORD", "keyPassword")
if (tawasulStorePassword != null && tawasulKeyPassword != null && tawasulStorePassword != tawasulKeyPassword) {
    throw GradleException("PKCS12 store password and key password must match.")
}
gradle.taskGraph.whenReady {
    if (allTasks.any { it.name.contains("release", ignoreCase = true) }) {
        if (listOf(tawasulStore, tawasulAlias, tawasulStorePassword, tawasulKeyPassword).any { it == null })
            throw GradleException("Release signing requires keystore path, alias, store password and key password.")
        if (!rootProject.file(tawasulStore!!).isFile)
            throw GradleException("Release signing keystore file is missing.")
    }
}

"""
            config = """    signingConfigs {
        create("release") {
            storeType = "pkcs12"
            if (tawasulStore != null) storeFile = rootProject.file(tawasulStore)
            keyAlias = tawasulAlias
            storePassword = tawasulStorePassword
            keyPassword = tawasulKeyPassword
        }
    }
"""
            assignment = 'signingConfig = signingConfigs.getByName("release")'
        else:
            preamble = """// TAWASUL permanent release signing
 def tawasulProperties = new java.util.Properties()
 def tawasulPropertiesFile = rootProject.file('key.properties')
 if (tawasulPropertiesFile.isFile()) tawasulPropertiesFile.withInputStream { tawasulProperties.load(it) }
 def tawasulValue = { envName, propertyName ->
     def value = System.getenv(envName)
     value?.trim() ? value : (tawasulProperties.getProperty(propertyName)?.trim() ? tawasulProperties.getProperty(propertyName) : null)
 }
 def tawasulStore = tawasulValue('TAWASUL_RELEASE_KEYSTORE_PATH', 'storeFile')
 def tawasulAlias = tawasulValue('TAWASUL_RELEASE_KEYSTORE_ALIAS', 'keyAlias')
 def tawasulStorePassword = tawasulValue('TAWASUL_RELEASE_STORE_PASSWORD', 'storePassword')
 def tawasulKeyPassword = tawasulValue('TAWASUL_RELEASE_KEY_PASSWORD', 'keyPassword')
 if (tawasulStorePassword != null && tawasulKeyPassword != null && tawasulStorePassword != tawasulKeyPassword)
     throw new GradleException('PKCS12 store password and key password must match.')
 gradle.taskGraph.whenReady { graph ->
     if (graph.allTasks.any { it.name.toLowerCase(java.util.Locale.ROOT).contains('release') }) {
         if ([tawasulStore, tawasulAlias, tawasulStorePassword, tawasulKeyPassword].any { it == null })
             throw new GradleException('Release signing requires keystore path, alias, store password and key password.')
         if (!rootProject.file(tawasulStore).isFile())
             throw new GradleException('Release signing keystore file is missing.')
     }
 }

"""
            config = """    signingConfigs {
        create('release') {
            storeType = 'pkcs12'
            if (tawasulStore != null) storeFile = rootProject.file(tawasulStore)
            keyAlias = tawasulAlias
            storePassword = tawasulStorePassword
            keyPassword = tawasulKeyPassword
        }
    }
"""
            assignment = 'signingConfig signingConfigs.release'
        if name.endswith('.kts'):
            text = 'import java.util.Properties\n\n' + text
        if text.count('android {') != 1 or not re.search(r'(?m)^\s*buildTypes\s*\{', text):
            raise SystemExit(f'Unrecognized Android Gradle template: {name}')
        text = text.replace('android {', preamble + 'android {\n' + config, 1)
        # Replace the template's signing assignment, or add it if absent.
        release = re.search(r'(?m)^(        release \{\n)(.*?)(?=^        \})', text, re.DOTALL)
        if not release:
            raise SystemExit(f'No recognizable release build type in {name}')
        body = release.group(2)
        body = re.sub(r'(?m)^\s*signingConfig\s*(?:=\s*)?[^\n]*\n', '', body)
        body = '            ' + assignment + '\n' + body
        text = text[:release.start(2)] + body + text[release.end(2):]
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
        closing = '/>' if application_tag.rstrip().endswith('/>') else '>'
        replacement = application_tag[:-len(closing)].rstrip() + ''.join(f'\n        {attribute}' for attribute in missing) + closing
        text = text.replace(application_tag, replacement, 1)
    # Extend, rather than replace, existing package visibility declarations.
    if not re.search(r'<queries\b', text):
        text = text.replace('</manifest>', '    <queries>\n    </queries>\n</manifest>', 1)
    text = re.sub(r'<queries\s*/>', '<queries>\n    </queries>', text)
    match = re.search(r'<queries\b[^>]*>(.*?)</queries>', text, re.DOTALL)
    if match is None:
        raise SystemExit('Unable to extend Android package visibility queries.')
    queries = match.group(1)
    additions = []
    for package in ('com.whatsapp', 'com.whatsapp.w4b', 'org.telegram.messenger', 'org.thoughtcrime.securesms'):
        if not re.search(r'<package\b[^>]*android:name=["\']' + re.escape(package) + r'["\']', queries):
            additions.append(f'        <package android:name="{package}" />')
    for action, scheme in (('DIAL', 'tel'), ('SENDTO', 'smsto')):
        present = any(
            f'android.intent.action.{action}' in intent and f'android:scheme="{scheme}"' in intent
            for intent in re.findall(r'<intent\b.*?</intent>', queries, re.DOTALL)
        )
        if not present:
            additions.append(f'        <intent><action android:name="android.intent.action.{action}" /><data android:scheme="{scheme}" /></intent>')
    if additions:
        text = text[:match.end(1)] + '\n' + '\n'.join(additions) + '\n    ' + text[match.end(1):]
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

# Add the native bridges used when Android permanently denies
# READ_CONTACTS and for the fast direct ContactsContract import path. It is
# generated rather than committed because this repository intentionally
# bootstraps the Android host on CI and on clean checkouts.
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
    main_activity = '''__PACKAGE_LINE__

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openAppSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.parse("package:" + packageName)
                        }
                        try {
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, COMMUNICATION_CHANNEL)
            .setMethodCallHandler { call, result ->
                val channel = call.argument<String>("channel").orEmpty()
                when (call.method) {
                    "isAvailable" -> result.success(channelAvailable(channel))
                    "open" -> {
                        val value = call.argument<String>("uri").orEmpty()
                        result.success(openCommunication(channel, value))
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CONTACTS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "permissionStatus" -> result.success(permissionStatus())
                    "requestPermission" -> requestReadContactsPermission(result)
                    "getContacts" -> {
                        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
                            result.error("PERMISSION_DENIED", "READ_CONTACTS is not granted", null)
                        } else {
                            try {
                                result.success(readDeviceContacts())
                            } catch (error: Exception) {
                                result.error("CONTACTS_QUERY_FAILED", error.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun packageInstalled(name: String): Boolean = try {
        packageManager.getPackageInfo(name, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    private fun channelPackage(channel: String): String? = when (channel) {
        "whatsapp" -> listOf("com.whatsapp", "com.whatsapp.w4b").firstOrNull { packageInstalled(it) }
        "telegram" -> "org.telegram.messenger".takeIf { packageInstalled(it) }
        "signal" -> "org.thoughtcrime.securesms".takeIf { packageInstalled(it) }
        else -> null
    }

    private fun channelAvailable(channel: String): Boolean = when (channel) {
        "call" -> Intent(Intent.ACTION_DIAL, Uri.parse("tel:123")).resolveActivity(packageManager) != null
        "sms" -> Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:123")).resolveActivity(packageManager) != null
        "whatsapp", "telegram", "signal" -> channelPackage(channel) != null
        else -> false
    }

    private fun openCommunication(channel: String, value: String): Boolean {
        val uri = Uri.parse(value)
        val intent = when (channel) {
            "call" -> if (uri.scheme == "tel") Intent(Intent.ACTION_DIAL, uri) else return false
            "sms" -> if (uri.scheme == "smsto") Intent(Intent.ACTION_SENDTO, uri) else return false
            "whatsapp", "telegram", "signal" -> {
                val host = when (channel) {
                    "whatsapp" -> "wa.me"
                    "telegram" -> "t.me"
                    else -> "signal.me"
                }
                if (uri.scheme != "https" || uri.host != host) return false
                val target = channelPackage(channel) ?: return false
                Intent(Intent.ACTION_VIEW, uri).setPackage(target)
            }
            else -> return false
        }
        return try {
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun requestReadContactsPermission(result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED) {
            result.success("granted")
            return
        }
        if (pendingPermissionResult != null) {
            result.error("PERMISSION_REQUEST_IN_PROGRESS", "A READ_CONTACTS request is already active", null)
            return
        }
        pendingPermissionResult = result
        requestPermissions(arrayOf(Manifest.permission.READ_CONTACTS), REQUEST_READ_CONTACTS)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_READ_CONTACTS) {
            return
        }
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        if (pending == null) {
            return
        }
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        pending.success(if (granted) "granted" else permissionStatus())
    }

    private fun permissionStatus(): String {
        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED) {
            return "granted"
        }
        return if (shouldShowRequestPermissionRationale(Manifest.permission.READ_CONTACTS)) {
            "denied"
        } else {
            "permanently_denied"
        }
    }

    private fun readDeviceContacts(): List<Map<String, Any?>> {
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.TYPE,
        )
        val byContact = LinkedHashMap<String, DeviceContact>()
        contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            projection,
            null,
            null,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC",
        )?.use { cursor ->
            val contactIdIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.CONTACT_ID)
            val displayNameIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
            val numberIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            val typeIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.TYPE)
            while (cursor.moveToNext()) {
                val contactId = cursor.getString(contactIdIndex) ?: continue
                val displayName = cursor.getString(displayNameIndex) ?: ""
                val number = cursor.getString(numberIndex)?.trim().orEmpty()
                if (number.isEmpty()) {
                    continue
                }
                val type = cursor.getInt(typeIndex)
                val contact = byContact.getOrPut(contactId) { DeviceContact(displayName) }
                if (!contact.seenNumbers.add(number)) {
                    continue
                }
                contact.phones.add(
                    mapOf<String, Any?>(
                        "number" to number,
                        // CommonDataKinds.Phone.TYPE_WORK == 2. Avoid importing
                        // additional AndroidX dependencies for a label lookup.
                        "label" to if (type == 2) "work" else "mobile",
                    ),
                )
            }
        }
        return byContact.values
            .filter { it.phones.isNotEmpty() }
            .map {
                mapOf<String, Any?>(
                    "displayName" to it.displayName,
                    "phones" to it.phones,
                )
            }
    }

    private class DeviceContact(val displayName: String) {
        val phones = mutableListOf<Map<String, Any?>>()
        val seenNumbers = mutableSetOf<String>()
    }

    companion object {
        private const val SYSTEM_CHANNEL = "com.tawasulpro/system"
        private const val CONTACTS_CHANNEL = "com.tawasulpro/device_contacts"
        private const val COMMUNICATION_CHANNEL = "com.tawasulpro/communication"
        private const val REQUEST_READ_CONTACTS = 4101
    }
}
'''
    path.write_text(main_activity.replace('__PACKAGE_LINE__', package_line))
PY

echo 'Android host bootstrapped with TAWASUL PRO adaptive identity.'
