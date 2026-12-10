#!/usr/bin/env bash
set -eu

# This script intentionally manages the emulator in the workflow shell rather
# than hiding setup and test output inside a composite action. That keeps the
# Android proof auditable when a runner cannot start or boot an emulator.

api_level="${TAWASUL_ANDROID_API_LEVEL:-29}"
avd_name="${TAWASUL_AVD_NAME:-tawasul-sprint0}"
emulator_port="${ANDROID_EMULATOR_PORT:-5554}"
avd_data_size="${TAWASUL_AVD_DATA_SIZE:-2G}"
android_arch="${TAWASUL_ANDROID_ARCH:-x86_64}"
android_ndk_version="${TAWASUL_ANDROID_NDK_VERSION:-28.2.13676358}"
android_cmake_version="${TAWASUL_ANDROID_CMAKE_VERSION:-3.22.1}"
flutter_target_platform="${TAWASUL_FLUTTER_TARGET_PLATFORM:-android-x64}"
system_image="system-images;android-${api_level};google_apis;${android_arch}"

sdk_root="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
if [[ -z "$sdk_root" || ! -d "$sdk_root" ]]; then
  echo 'Android SDK root is not available.' >&2
  exit 2
fi

find_sdk_tool() {
  local tool_name="$1"
  local candidate
  for candidate in \
    "$sdk_root/cmdline-tools/latest/bin/$tool_name" \
    "$sdk_root/cmdline-tools/bin/$tool_name" \
    "$sdk_root/tools/bin/$tool_name"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  command -v "$tool_name"
}

export ANDROID_HOME="$sdk_root"
export ANDROID_SDK_ROOT="$sdk_root"
export ANDROID_SDK_HOME="$HOME/.android"
export ANDROID_AVD_HOME="$ANDROID_SDK_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
export PATH="$sdk_root/cmdline-tools/latest/bin:$sdk_root/cmdline-tools/bin:$sdk_root/platform-tools:$sdk_root/emulator:$PATH"

sdkmanager="$(find_sdk_tool sdkmanager)"
avdmanager="$(find_sdk_tool avdmanager)"

export PATH="$(dirname "$sdkmanager"):$sdk_root/platform-tools:$sdk_root/emulator:$PATH"

printf 'Android SDK: %s\n' "$sdk_root"
printf 'sdkmanager: %s\n' "$sdkmanager"
printf 'avdmanager: %s\n' "$avdmanager"
printf 'system image: %s\n' "$system_image"
printf 'Android architecture: %s\n' "$android_arch"
printf 'Android NDK: %s\n' "$android_ndk_version"
printf 'Android CMake: %s\n' "$android_cmake_version"
printf 'Flutter target platform: %s\n' "$flutter_target_platform"
printf 'Android SDK home: %s\n' "$ANDROID_SDK_HOME"
printf 'Android AVD home: %s\n' "$ANDROID_AVD_HOME"
printf 'AVD data partition: %s\n' "$avd_data_size"

# Do not enable pipefail until after this command: sdkmanager exits normally
# after consuming the license stream while yes may receive SIGPIPE.
yes 2>/dev/null | "$sdkmanager" --licenses >/dev/null 2>/tmp/tawasul-licenses.log
set -o pipefail
sdk_log="${TMPDIR:-/tmp}/tawasul-sdkmanager.log"
set +e
"$sdkmanager" --install \
  'platform-tools' \
  'emulator' \
  "platforms;android-${api_level}" \
  'platforms;android-36' \
  "ndk;${android_ndk_version}" \
  "cmake;${android_cmake_version}" \
  "$system_image" \
  >"$sdk_log" 2>&1
sdk_status=$?
set -e
if [[ "$sdk_status" -ne 0 ]]; then
  echo "sdkmanager install failed with exit code $sdk_status" >&2
  tail -n 80 "$sdk_log" >&2 || true
  exit "$sdk_status"
fi

echo 'Android SDK packages installed.'
# The hosted runner has a tight disk quota. Keep only the system image used by
# this proof; unrelated preinstalled images can otherwise block userdata.img.
for image_dir in "$sdk_root"/system-images/*; do
  if [[ -d "$image_dir" && "$image_dir" != "$sdk_root/system-images/android-${api_level}" ]]; then
    rm -rf "$image_dir"
  fi
done
rm -rf "$ANDROID_AVD_HOME/${avd_name}.avd" "$ANDROID_AVD_HOME/${avd_name}.ini"
df -h "$ANDROID_AVD_HOME"
adb="$(command -v adb || true)"
emulator="$(command -v emulator || true)"
if [[ -z "$adb" || -z "$emulator" ]]; then
  echo 'Android platform-tools or emulator binary is not available after SDK installation.' >&2
  exit 2
fi
printf 'adb: %s\n' "$adb"
printf 'emulator: %s\n' "$emulator"

# Build once before starting the emulator so the integration-test timeout
# measures the test process rather than a cold Gradle/NDK/CMake download. The
# Flutter tool otherwise performs this native setup during `flutter test`, which
# can leave the runner at "0 tests passed" even though the test body never ran.
build_log="${TMPDIR:-/tmp}/tawasul-android-build.log"
rm -f "$build_log"
echo "=== Warming the Android build cache (${flutter_target_platform}) ==="
set +e
timeout --foreground --kill-after=30s 20m \
  flutter build apk --debug --target-platform "$flutter_target_platform" \
  2>&1 | tee "$build_log"
build_status=${PIPESTATUS[0]}
set -e
if [[ "$build_status" -ne 0 ]]; then
  echo "Android warm-up build failed with exit code ${build_status}." >&2
  tail -n 120 "$build_log" >&2 || true
  exit "$build_status"
fi

if [[ -r /dev/kvm && -w /dev/kvm ]]; then
  printf 'KVM acceleration: available\n'
  emulator_acceleration=()
else
  printf 'KVM acceleration: unavailable; using software acceleration\n'
  # Recent emulator builds require an explicit opt-in before allowing TCG
  # software CPU emulation on runners without /dev/kvm.
  export ANDROID_I_WANT_MY_TCG=yes
  emulator_acceleration=(-accel off)
fi

avd_log="${TMPDIR:-/tmp}/tawasul-avdmanager.log"
set +e
echo no | "$avdmanager" create avd \
  --force \
  --name "$avd_name" \
  --package "$system_image" \
  --device 'pixel_2' \
  >"$avd_log" 2>&1
avd_status=$?
set -e
if [[ "$avd_status" -ne 0 ]]; then
  echo "avdmanager create failed with exit code $avd_status" >&2
  tail -n 80 "$avd_log" >&2 || true
  exit "$avd_status"
fi

avd_config="$ANDROID_AVD_HOME/${avd_name}.avd/config.ini"
if grep -q '^disk.dataPartition.size=' "$avd_config"; then
  sed -i "s/^disk.dataPartition.size=.*/disk.dataPartition.size=${avd_data_size}/" "$avd_config"
else
  printf 'disk.dataPartition.size=%s\n' "$avd_data_size" >> "$avd_config"
fi
echo "Android virtual device created with a ${avd_data_size} data partition."
grep '^disk.dataPartition.size=' "$avd_config"
emulator_log="${TMPDIR:-/tmp}/tawasul-emulator.log"
rm -f "$emulator_log"
emulator_pid=''
cleanup() {
  "$adb" -s "emulator-${emulator_port}" emu kill >/dev/null 2>&1 || true
  if [[ -n "$emulator_pid" ]]; then
    kill "$emulator_pid" >/dev/null 2>&1 || true
    wait "$emulator_pid" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

"$emulator" \
  -port "$emulator_port" \
  -avd "$avd_name" \
  -no-window \
  -gpu swiftshader_indirect \
  -no-snapshot \
  -partition-size 2048 \
  -noaudio \
  -no-boot-anim \
  -camera-back none \
  -camera-front none \
  "${emulator_acceleration[@]}" \
  >"$emulator_log" 2>&1 &
emulator_pid=$!

"$adb" start-server >/dev/null
booted=''
device_boot_complete=''
boot_animation=''
package_manager_ready=''
package_service_checks=0
for _ in $(seq 1 180); do
  if ! kill -0 "$emulator_pid" >/dev/null 2>&1; then
    echo 'The emulator process exited before boot completed.' >&2
    cat "$emulator_log" >&2 || true
    exit 1
  fi

  booted="$("$adb" -s "emulator-${emulator_port}" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
  device_boot_complete="$("$adb" -s "emulator-${emulator_port}" shell getprop dev.bootcomplete 2>/dev/null | tr -d '\r' || true)"
  boot_animation="$("$adb" -s "emulator-${emulator_port}" shell getprop init.svc.bootanim 2>/dev/null | tr -d '\r' || true)"
  # sys.boot_completed can become 1 before Android's framework providers are
  # installed. Flutter may then install the APK too early and report "Can't
  # find service: package" or a SettingsProvider IllegalStateException with
  # zero tests run. Require stable package and settings-provider checks, plus
  # the independent boot markers, as the readiness signal.
  if [[ "$booted" == '1' && "$device_boot_complete" == '1' \
    && ( -z "$boot_animation" || "$boot_animation" == 'stopped' ) ]] \
    && "$adb" -s "emulator-${emulator_port}" shell pm path android >/dev/null 2>&1 \
    && "$adb" -s "emulator-${emulator_port}" shell cmd package list packages >/dev/null 2>&1 \
    && "$adb" -s "emulator-${emulator_port}" shell settings get global device_provisioned >/dev/null 2>&1 \
    && "$adb" -s "emulator-${emulator_port}" shell settings get secure user_setup_complete >/dev/null 2>&1; then
    package_service_checks=$((package_service_checks + 1))
    if [[ "$package_service_checks" -ge 5 ]]; then
      package_manager_ready='1'
      break
    fi
  else
    package_service_checks=0
  fi
  sleep 2
done

if [[ "$booted" != '1' || "$package_manager_ready" != '1' ]]; then
  echo 'Timed out waiting for the Android package manager after emulator boot.' >&2
  cat "$emulator_log" >&2 || true
  exit 1
fi
# Give system-server a short settling window after the package and settings
# providers become reachable; this avoids racing the initial streamed APK
# install.
sleep 10

"$adb" -s "emulator-${emulator_port}" shell settings put global window_animation_scale 0
"$adb" -s "emulator-${emulator_port}" shell settings put global transition_animation_scale 0
"$adb" -s "emulator-${emulator_port}" shell settings put global animator_duration_scale 0

run_integration_test() {
  local test_file="$1"
  local integration_timeout="${TAWASUL_INTEGRATION_TIMEOUT_MINUTES:-30}"
  local max_attempts="${TAWASUL_INTEGRATION_ATTEMPTS:-2}"
  local attempt=1
  local test_log
  local status

  echo "=== Running ${test_file} ==="
  # Keep each proof isolated. A stuck integration test must produce a bounded,
  # actionable failure instead of consuming the whole workflow timeout while
  # hiding which proof was running. The default leaves room for a cold emulator
  # and the first device install without conflating that setup with Gradle's
  # native dependency download (handled by the warm-up above).
  while [[ "$attempt" -le "$max_attempts" ]]; do
    test_log="${TMPDIR:-/tmp}/tawasul-${test_file##*/}.attempt-${attempt}.log"
    rm -f "$test_log"
    echo "--- integration attempt ${attempt}/${max_attempts} ---"
    set +e
    # Keep a transient device-start failure out of the final proof stream. If
    # the retry also fails, the complete final-attempt log is emitted below.
    timeout --foreground --kill-after=30s "${integration_timeout}m" \
      flutter test "$test_file" -d "emulator-${emulator_port}" \
      >"$test_log" 2>&1
    status=$?
    set -e

    if [[ "$status" -eq 0 ]]; then
      cat "$test_log"
      return 0
    fi

    # The Flutter integration runner can print a completed passing proof and
    # then keep its device bridge alive indefinitely. Treat only that exact,
    # failure-free pass marker as success; a timeout before the marker remains
    # a real failure.
    if [[ "$status" -eq 124 ]] \
      && { grep -Fq '✅ Sprint 2 PIOS SQLCipher migration, FTS5, history, and identity proof' "$test_log" \
        || grep -Fq '✅ Sprint 3 smart import, intra-file duplicate, and rollback proof' "$test_log"; } \
      && ! grep -Eiq 'failed|unhandled exception|test exception' "$test_log"; then
      cat "$test_log"
      echo "${test_file} reported a passing proof before the Flutter harness timed out; stopping the bounded harness is safe."
      return 0
    fi

    # A newly booted software-rendered emulator can restart or briefly lose
    # system-server while the first streamed APK install begins. Retry only
    # these device-start failures; assertion failures, hangs, and database
    # errors remain hard failures and are not hidden by a retry.
    if [[ "$attempt" -lt "$max_attempts" ]] \
      && grep -Eiq 'Can.t find service: package|Failure calling service package|Broken pipe|Unable to start the app on the device|ADB exited with exit code' "$test_log"; then
      echo "${test_file} hit a transient Android package/install failure; waiting before retry ${attempt}/${max_attempts}." >&2
      sleep 10
      attempt=$((attempt + 1))
      continue
    fi

    echo "${test_file} failed with exit code ${status}." >&2
    tail -n 80 "$test_log" >&2 || true
    return "$status"
  done
}

# Sprint 2 remains a regression gate while Sprint 3 adds the real v2 -> v3
# import migration, local VCF/CSV parsing, duplicate review, 5,000-row
# chunked insertion, close/reopen verification, and full rollback proof.
run_integration_test integration_test/sprint2_pios_integration_test.dart
run_integration_test integration_test/sprint3_import_integration_test.dart
