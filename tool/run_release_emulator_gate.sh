#!/usr/bin/env bash
set -eu

# Boots a non-Play Google-APIs x86_64 emulator (reusing the proven setup from
# tool/run_android_proof.sh), verifies a signed candidate release APK reaches
# the Arabic home screen with zero fatal exceptions, and (when --baseline-apk
# is provided) verifies an in-place upgrade preserves the encrypted database.

usage() {
  cat >&2 <<'EOF'
Usage: tool/run_release_emulator_gate.sh --candidate-apk <path> [--baseline-apk <path>] [--signer-same <true|false>] [--package <id>] [--activity <name>] [--summary-out <path>]
EOF
  exit 2
}

candidate_apk=''
baseline_apk=''
signer_same='false'
package='com.tawasulpro.tawasul_pro'
activity='.MainActivity'
db_file_name='tawasul_pro.sqlite'
summary_out=''

while [[ $# -gt 0 ]]; do
  case "$1" in
    --candidate-apk)
      candidate_apk="${2:-}"
      shift 2
      ;;
    --baseline-apk)
      baseline_apk="${2:-}"
      shift 2
      ;;
    --signer-same)
      signer_same="${2:-}"
      shift 2
      ;;
    --package)
      package="${2:-}"
      shift 2
      ;;
    --activity)
      activity="${2:-}"
      shift 2
      ;;
    --summary-out)
      summary_out="${2:-}"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      ;;
  esac
done

if [[ -z "$candidate_apk" || ! -f "$candidate_apk" ]]; then
  echo "Candidate APK is required and must exist: ${candidate_apk}" >&2
  usage
fi

if [[ -n "$baseline_apk" ]]; then
  if [[ ! -f "$baseline_apk" ]]; then
    echo "Baseline APK does not exist: ${baseline_apk}" >&2
    usage
  fi
  if [[ "$signer_same" != 'true' ]]; then
    echo 'Baseline upgrade test requires --signer-same true (verified prior to launch).' >&2
    exit 2
  fi
fi

api_level="${TAWASUL_ANDROID_API_LEVEL:-29}"
avd_name="${TAWASUL_AVD_NAME:-tawasul-release-gate}"
emulator_port="${ANDROID_EMULATOR_PORT:-5554}"
avd_data_size="${TAWASUL_AVD_DATA_SIZE:-2G}"
android_arch="${TAWASUL_ANDROID_ARCH:-x86_64}"
launch_timeout="${TAWASUL_LAUNCH_TIMEOUT_SECONDS:-60}"
system_image="system-images;android-${api_level};default;${android_arch}"
serial="emulator-${emulator_port}"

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

current_stage='init'
error_emitted=0
last_err_line=0

emit_error_annotation() {
  local title="$1"
  local body="${2:-}"
  error_emitted=1
  if [[ -z "$body" ]]; then
    body="(no diagnostic output; stage=${current_stage})"
  fi
  body="$(printf '%s' "$body" | python3 -c '
import re, sys
text = sys.stdin.read()
lines = [l for l in text.splitlines() if "password" not in l.lower() and "-----begin" not in l.lower() and "BEGIN " not in l]
joined = "\n".join(lines[-50:])
if not joined.strip():
    joined = "(empty after sanitization)"
if len(joined) > 6000:
    joined = joined[-6000:]
print(joined.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"), end="")
')"
  printf '::error title=%s::%s\n' "$title" "$body"
}

record_summary() {
  local line="$1"
  printf '%s\n' "$line"
  if [[ -n "$summary_out" ]]; then
    printf '%s\n' "$line" >> "$summary_out"
  fi
}

export ANDROID_HOME="$sdk_root"
export ANDROID_SDK_ROOT="$sdk_root"
export ANDROID_SDK_HOME="$HOME/.android"
export ANDROID_AVD_HOME="$ANDROID_SDK_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"

sdkmanager="$(find_sdk_tool sdkmanager)"
avdmanager="$(find_sdk_tool avdmanager)"
export PATH="$(dirname "$sdkmanager"):$sdk_root/platform-tools:$sdk_root/emulator:$PATH"

printf 'system image: %s\n' "$system_image"
printf 'package: %s/%s\n' "$package" "$activity"
printf 'launch timeout: %ss\n' "$launch_timeout"

# Keep pipefail off while feeding yes to sdkmanager --licenses.
yes 2>/dev/null | "$sdkmanager" --licenses >/dev/null 2>/tmp/tawasul-gate-licenses.log
set -o pipefail

sdk_log="${TMPDIR:-/tmp}/tawasul-gate-sdkmanager.log"
set +e
"$sdkmanager" --install \
  'platform-tools' \
  'emulator' \
  "platforms;android-${api_level}" \
  "$system_image" \
  >"$sdk_log" 2>&1
sdk_status=$?
set -e
if [[ "$sdk_status" -ne 0 ]]; then
  echo "sdkmanager install failed with exit code ${sdk_status}." >&2
  tail -n 60 "$sdk_log" >&2 || true
  emit_error_annotation 'Emulator SDK install failed' "$(tail -n 40 "$sdk_log" 2>/dev/null || true)"
  exit "$sdk_status"
fi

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
  echo 'adb or emulator binary not available after SDK installation.' >&2
  exit 2
fi

kvm_info="$(ls -la /dev/kvm 2>&1 || true)"
printf 'KVM device check: %s\n' "$kvm_info"
if [[ -e /dev/kvm && ( ! -r /dev/kvm || ! -w /dev/kvm ) ]]; then
  if command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
    echo 'Enabling /dev/kvm access via sudo chmod 666...'
    sudo -n chmod 666 /dev/kvm || true
    kvm_info="$(ls -la /dev/kvm 2>&1 || true)"
    printf 'KVM device after chmod: %s\n' "$kvm_info"
  fi
fi

if [[ -r /dev/kvm && -w /dev/kvm ]]; then
  echo 'KVM acceleration: available'
  kvm_mode='kvm'
  emulator_acceleration=()
else
  echo 'KVM acceleration: unavailable; using software acceleration'
  kvm_mode='tcg'
  export ANDROID_I_WANT_MY_TCG=yes
  emulator_acceleration=(-accel off)
fi

avd_log="${TMPDIR:-/tmp}/tawasul-gate-avdmanager.log"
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
  echo "avdmanager create failed with exit code ${avd_status}." >&2
  tail -n 60 "$avd_log" >&2 || true
  emit_error_annotation 'AVD creation failed' "$(tail -n 40 "$avd_log" 2>/dev/null || true)"
  exit "$avd_status"
fi

avd_config="$ANDROID_AVD_HOME/${avd_name}.avd/config.ini"
if grep -q '^disk.dataPartition.size=' "$avd_config"; then
  sed -i "s/^disk.dataPartition.size=.*/disk.dataPartition.size=${avd_data_size}/" "$avd_config"
else
  printf 'disk.dataPartition.size=%s\n' "$avd_data_size" >> "$avd_config"
fi

emulator_log="${TMPDIR:-/tmp}/tawasul-gate-emulator.log"
rm -f "$emulator_log"
emulator_pid=''
cleanup() {
  local rc=$?
  set +e
  if [[ "$rc" -ne 0 && "$error_emitted" -eq 0 ]]; then
    local summary_text='(none)'
    if [[ -n "$summary_out" && -f "$summary_out" ]]; then
      summary_text="$(cat "$summary_out" 2>/dev/null || echo '(unreadable)')"
    fi
    local dev_text='(adb unavailable)'
    if [[ -n "${adb:-}" ]]; then
      dev_text="$(timeout 10s "$adb" devices -l 2>&1 | tr -d '\r' || echo '(adb devices failed)')"
    fi
    emit_error_annotation "Release emulator gate exited ${rc}" \
      "stage=${current_stage} line=${last_err_line} rc=${rc}"$'\n'"summary:"$'\n'"${summary_text}"$'\n'"adb_devices:"$'\n'"${dev_text}"
  fi
  if [[ -n "${adb:-}" ]]; then
    timeout 10s "$adb" -s "$serial" emu kill >/dev/null 2>&1 || true
  fi
  if [[ -n "$emulator_pid" ]]; then
    kill "$emulator_pid" >/dev/null 2>&1 || true
    wait "$emulator_pid" >/dev/null 2>&1 || true
  fi
}
trap 'last_err_line=$LINENO' ERR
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
package_manager_ready=''
package_service_checks=0
for _ in $(seq 1 240); do
  if ! kill -0 "$emulator_pid" >/dev/null 2>&1; then
    echo 'Emulator exited before boot completed.' >&2
    tail -n 60 "$emulator_log" >&2 || true
    emit_error_annotation 'Emulator exited early' "$(tail -n 40 "$emulator_log" 2>/dev/null || true)"
    exit 1
  fi

  booted="$("$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
  device_boot_complete="$("$adb" -s "$serial" shell getprop dev.bootcomplete 2>/dev/null | tr -d '\r' || true)"
  boot_animation="$("$adb" -s "$serial" shell getprop init.svc.bootanim 2>/dev/null | tr -d '\r' || true)"
  if [[ "$booted" == '1' && "$device_boot_complete" == '1' \
    && ( -z "$boot_animation" || "$boot_animation" == 'stopped' ) ]] \
    && "$adb" -s "$serial" shell pm path android >/dev/null 2>&1 \
    && "$adb" -s "$serial" shell cmd package list packages >/dev/null 2>&1 \
    && "$adb" -s "$serial" shell settings get global device_provisioned >/dev/null 2>&1 \
    && "$adb" -s "$serial" shell settings get secure user_setup_complete >/dev/null 2>&1; then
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
  echo 'Timed out waiting for Android emulator boot.' >&2
  tail -n 60 "$emulator_log" >&2 || true
  emit_error_annotation 'Emulator boot timeout' "$(tail -n 40 "$emulator_log" 2>/dev/null || true)"
  exit 1
fi
sleep 10

"$adb" -s "$serial" shell settings put global window_animation_scale 0
"$adb" -s "$serial" shell settings put global transition_animation_scale 0
"$adb" -s "$serial" shell settings put global animator_duration_scale 0
"$adb" -s "$serial" shell settings put global verifier_verify_adb_installs 0 >/dev/null 2>&1 || true
"$adb" -s "$serial" shell settings put global package_verifier_enable 0 >/dev/null 2>&1 || true
"$adb" -s "$serial" shell svc power stayon true >/dev/null 2>&1 || true
"$adb" -s "$serial" shell wm dismiss-keyguard >/dev/null 2>&1 || true
"$adb" -s "$serial" shell input keyevent 82 >/dev/null 2>&1 || true
echo 'Emulator booted and ready.'

get_app_pid() {
  local pid
  pid="$("$adb" -s "$serial" shell pidof "$package" 2>/dev/null | tr -d '\r' | awk '{print $1}' || true)"
  if [[ -z "$pid" ]]; then
    pid="$("$adb" -s "$serial" shell ps -A 2>/dev/null | tr -d '\r' | awk -v p="$package" '$NF==p {print $2; exit}' || true)"
  fi
  printf '%s' "$pid"
}

install_apk() {
  local label="$1"
  local apk_path="$2"
  local mode="${3:-fresh}"
  local install_log="${TMPDIR:-/tmp}/tawasul-install-${label}.log"
  local attempt=1
  local max_attempts=2
  local status=0

  local apk_bytes
  apk_bytes="$(wc -c < "$apk_path" | tr -d ' ')"

  while [[ "$attempt" -le "$max_attempts" ]]; do
    rm -f "$install_log"
    echo "Installing ${label} APK (${mode}, bytes=${apk_bytes}, attempt ${attempt}/${max_attempts})..."
    # Use --no-streaming (push then pm install) to avoid API 29 streamed-install
    # deadlocks when system_server/installd is busy under software emulation.
    set +e
    if [[ "$mode" == 'replace' ]]; then
      timeout --foreground --kill-after=15s 360s "$adb" -s "$serial" install -r --no-streaming "$apk_path" >"$install_log" 2>&1
    else
      timeout --foreground --kill-after=15s 360s "$adb" -s "$serial" install --no-streaming "$apk_path" >"$install_log" 2>&1
    fi
    status=$?
    set -e
    cat "$install_log"
    if [[ "$status" -eq 0 ]]; then
      return 0
    fi
    if [[ "$attempt" -lt "$max_attempts" ]] \
      && { [[ "$status" -eq 124 ]] || grep -Eiq 'Can.t find service: package|Failure calling service package|Broken pipe|closed|device offline' "$install_log"; }; then
      echo "Transient install error (status=${status}) for ${label}; retrying after 15s..." >&2
      timeout 15s "$adb" reconnect offline >/dev/null 2>&1 || true
      sleep 15
      attempt=$((attempt + 1))
      continue
    fi
    local fail_body pm_log pm_path_out
    fail_body="$(cat "$install_log" 2>/dev/null || true)"
    if [[ -z "${fail_body//[$' \t\r\n']/}" ]]; then
      fail_body="status=${status} bytes=${apk_bytes} image=${system_image} accel=${kvm_mode} kvm=${kvm_info} (empty install log)"
    else
      fail_body="status=${status} bytes=${apk_bytes} image=${system_image} accel=${kvm_mode} kvm=${kvm_info}"$'\n'"${fail_body}"
    fi
    pm_path_out="$(timeout 10s "$adb" -s "$serial" shell pm path "$package" 2>&1 | tr -d '\r' || true)"
    fail_body+=$'\n'"--- pm path ---"$'\n'"${pm_path_out:-(not installed)}"
    fail_body+=$'\n'"--- adb devices ---"$'\n'"$(timeout 10s "$adb" devices -l 2>&1 | tr -d '\r' || true)"
    fail_body+=$'\n'"--- df ---"$'\n'"$(timeout 10s "$adb" -s "$serial" shell df -h /data /data/local/tmp 2>&1 | tr -d '\r' || true)"
    pm_log="$(timeout 10s "$adb" -s "$serial" logcat -d -v brief 2>/dev/null | grep -iE 'PackageManager|PackageInstaller|installd|dex2oat|DexOpt|DexInv|Verifier|SystemServer|Fatal|ANR in' | grep -vF 'Cannot whitelist unknown permission' | tail -n 30 || true)"
    fail_body+=$'\n'"--- install logcat ---"$'\n'"${pm_log:-(none)}"
    emit_error_annotation "APK install failed (${label})" "$fail_body"
    return "$status"
  done
}

dump_failure_diagnostics() {
  local phase="$1"
  local reason="$2"
  local extra="${3:-}"
  local logcat_file="${TMPDIR:-/tmp}/tawasul-logcat-${phase}.txt"
  local dump_file="${TMPDIR:-/tmp}/tawasul-dump-${phase}.xml"
  local diag_file="${TMPDIR:-/tmp}/tawasul-diag-${phase}.txt"

  "$adb" -s "$serial" logcat -d -v brief >"$logcat_file" 2>/dev/null || true
  {
    echo "phase=${phase} reason=${reason} ${extra}"
    echo "pid=$(get_app_pid || true)"
    echo '--- focus ---'
    "$adb" -s "$serial" shell "dumpsys window displays 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>/dev/null | tr -d '\r' | head -n 4 || true
    "$adb" -s "$serial" shell "dumpsys activity activities 2>/dev/null | grep -E 'mResumedActivity|topResumedActivity'" 2>/dev/null | tr -d '\r' | head -n 4 || true
    echo '--- ui nodes ---'
    python3 - "$dump_file" "$package" <<'PYUI' || true
from pathlib import Path
import sys
import xml.etree.ElementTree as ET
p = Path(sys.argv[1])
target_pkg = sys.argv[2]
if not p.is_file() or p.stat().st_size == 0:
    print('(no dump xml)')
    raise SystemExit(0)
try:
    root = ET.fromstring(p.read_bytes())
except Exception as exc:
    print(f'(xml parse error: {exc})')
    raise SystemExit(0)
count = 0
for node in root.iter('node'):
    text = (node.attrib.get('text') or '').strip()
    desc = (node.attrib.get('content-desc') or '').strip()
    pkg = (node.attrib.get('package') or '').strip()
    cls = (node.attrib.get('class') or '').split('.')[-1]
    if text or desc or pkg == target_pkg:
        print(f'[{pkg}] {cls} text={text!r} desc={desc!r}')
        count += 1
        if count >= 25:
            break
if count == 0:
    print('(no matching nodes)')
PYUI
    echo '--- filtered logcat (synthetic CI data only) ---'
    grep -E "AndroidRuntime|FATAL|Fatal signal|ANR in|uiautomator|flutter|sqlcipher|SQLCipher|SQLite|zetetic|KeyStore|SecureStorage|${package}|UnsatisfiedLinkError|NoClassDefFoundError|ClassNotFoundException|MissingPluginException" "$logcat_file" | tail -n 60 || echo '(no matching logcat lines)'
  } >"$diag_file"

  cat "$diag_file" >&2
  emit_error_annotation "Release emulator gate failed (${phase})" "$(cat "$diag_file")"
}

check_logcat_fatal() {
  local logcat_file="$1"
  local pid="$2"
  python3 - "$logcat_file" "$package" "$pid" <<'PYFAT'
from pathlib import Path
import sys
log_path, pkg, pid = sys.argv[1], sys.argv[2], sys.argv[3]
lines = Path(log_path).read_text(encoding='utf-8', errors='replace').splitlines()
for idx, line in enumerate(lines):
    if 'FATAL EXCEPTION' in line:
        window = '\n'.join(lines[idx:idx + 8])
        if f'Process: {pkg}' in window or (pid and f'PID: {pid}' in window):
            print('FATAL_FOUND')
            print('\n'.join(lines[idx:idx + 20]))
            raise SystemExit(1)
    if 'Fatal signal' in line and (pkg in line or (pid and f'pid {pid}' in line)):
        print('NATIVE_FATAL_FOUND')
        print('\n'.join(lines[max(0, idx - 2):idx + 12]))
        raise SystemExit(1)
raise SystemExit(0)
PYFAT
}

inspect_ui_dump() {
  local dump_file="$1"
  python3 - "$dump_file" <<'PYDUMP'
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

p = Path(sys.argv[1])
if not p.is_file() or p.stat().st_size == 0:
    print('STATE=EMPTY')
    raise SystemExit(0)

raw = p.read_bytes().decode('utf-8', errors='replace')
chunks = [raw]
try:
    root = ET.fromstring(raw.encode('utf-8'))
    for node in root.iter('node'):
        t = (node.attrib.get('text') or '').strip()
        d = (node.attrib.get('content-desc') or '').strip()
        if t:
            chunks.append(t)
        if d:
            chunks.append(d)
except Exception:
    pass

combined = '\n'.join(chunks)
if 'تعذر فتح المخزن المحلي بأمان' in combined:
    stage = re.search(r'\bS[1-7]\b', combined)
    print(f'STATE=ERROR stage={stage.group(0) if stage else "unknown"}')
    raise SystemExit(0)

home_markers = ['التواصل الذكي', 'لوحة التحكم', 'الرئيسية', 'يحتاج قرارك']
matched = [m for m in home_markers if m in combined]
if 'التواصل الذكي' in matched or 'لوحة التحكم' in matched:
    print('STATE=HOME matched=' + ','.join(matched))
    raise SystemExit(0)

print('STATE=PENDING matched=' + ','.join(matched))
PYDUMP
}

launch_and_verify_home() {
  local phase="$1"
  local logcat_file="${TMPDIR:-/tmp}/tawasul-logcat-${phase}.txt"
  local dump_file="${TMPDIR:-/tmp}/tawasul-dump-${phase}.xml"
  local remote_dump='/data/local/tmp/tawasul_window_dump.xml'
  local start_ts deadline display_deadline now pid dump_out ui_state saw_pid
  local last_dump_status='none' last_dump_out='none' dump_attempts=0 dump_status=0

  echo "=== Launching ${package}/${activity} (${phase}) ==="
  "$adb" -s "$serial" logcat -c >/dev/null 2>&1 || true
  "$adb" -s "$serial" shell wm dismiss-keyguard >/dev/null 2>&1 || true
  "$adb" -s "$serial" shell am start -n "${package}/${activity}"

  start_ts=$SECONDS
  deadline=$((start_ts + launch_timeout))
  display_deadline=$((start_ts + 25))
  saw_pid=''
  rm -f "$dump_file" "$logcat_file"

  # Let the activity finish its initial draw before spawning uiautomator's
  # app_process JVM, which otherwise competes with cold start under TCG.
  while (( SECONDS <= display_deadline )); do
    sleep 2
    pid="$(get_app_pid)"
    if [[ -n "$pid" ]]; then
      saw_pid="$pid"
    fi
    "$adb" -s "$serial" logcat -d -v brief >"$logcat_file" 2>/dev/null || true
    if ! check_logcat_fatal "$logcat_file" "$pid"; then
      dump_failure_diagnostics "$phase" 'fatal_exception_in_logcat'
      return 1
    fi
    if grep -Fq "Displayed ${package}/" "$logcat_file"; then
      echo "[t=$((SECONDS - start_ts))s] Activity displayed (pid=${pid:-none}); waiting 3s for startup settle."
      sleep 3
      break
    fi
    if [[ -n "$saw_pid" && -z "$pid" ]]; then
      dump_failure_diagnostics "$phase" 'process_died_before_display'
      return 1
    fi
  done

  while (( SECONDS <= deadline )); do
    now=$((SECONDS - start_ts))
    pid="$(get_app_pid)"
    if [[ -n "$pid" ]]; then
      saw_pid="$pid"
    fi

    "$adb" -s "$serial" logcat -d -v brief >"$logcat_file" 2>/dev/null || true
    if ! check_logcat_fatal "$logcat_file" "$pid"; then
      dump_failure_diagnostics "$phase" 'fatal_exception_in_logcat'
      return 1
    fi

    dump_attempts=$((dump_attempts + 1))
    "$adb" -s "$serial" shell rm -f "$remote_dump" >/dev/null 2>&1 || true
    set +e
    dump_out="$(timeout --foreground --kill-after=5s 45s "$adb" -s "$serial" shell uiautomator dump "$remote_dump" 2>&1 | tr -d '\r')"
    dump_status=$?
    set -e
    last_dump_status="$dump_status"
    last_dump_out="${dump_out//$'\n'/ | }"

    if [[ "$dump_status" -eq 0 ]]; then
      "$adb" -s "$serial" exec-out cat "$remote_dump" >"$dump_file" 2>/dev/null || true
      ui_state="$(inspect_ui_dump "$dump_file")"
      echo "[t=${now}s] attempt=${dump_attempts} pid=${pid:-none} dump_bytes=$(wc -c < "$dump_file" | tr -d ' ') ${ui_state}"
      if [[ "$ui_state" == STATE=HOME* ]]; then
        # Confirm process is still alive and logcat remains free of fatal exceptions.
        pid="$(get_app_pid)"
        if [[ -z "$pid" ]]; then
          dump_failure_diagnostics "$phase" 'process_exited_after_home_marker'
          return 1
        fi
        "$adb" -s "$serial" logcat -d -v brief >"$logcat_file" 2>/dev/null || true
        if ! check_logcat_fatal "$logcat_file" "$pid"; then
          dump_failure_diagnostics "$phase" 'fatal_exception_after_home_marker'
          return 1
        fi
        echo "Home marker verified for ${phase} at t=${now}s (pid=${pid})."
        return 0
      fi
      if [[ "$ui_state" == STATE=ERROR* ]]; then
        dump_failure_diagnostics "$phase" "startup_error_screen_${ui_state}"
        return 1
      fi
    else
      echo "[t=${now}s] attempt=${dump_attempts} pid=${pid:-none} uiautomator dump status=${dump_status}: ${last_dump_out}"
    fi

    if [[ -n "$saw_pid" && -z "$pid" ]]; then
      dump_failure_diagnostics "$phase" 'process_died_before_home_marker'
      return 1
    fi
    sleep 3
  done

  dump_failure_diagnostics "$phase" "timeout_after_${launch_timeout}s" "attempts=${dump_attempts} last_dump_status=${last_dump_status} last_dump_out=${last_dump_out}"
  return 1
}

ensure_adb_root() {
  local uid root_out state elapsed start_ts devs
  uid="$(timeout 10s "$adb" -s "$serial" shell id -u 2>/dev/null | tr -d '\r' || true)"
  if [[ "$uid" == '0' ]]; then
    return 0
  fi
  echo 'Enabling adb root on non-Play Google-APIs emulator...'
  set +e
  root_out="$(timeout --foreground --kill-after=5s 30s "$adb" -s "$serial" root 2>&1 | tr -d '\r')"
  set -e
  echo "adb root output: ${root_out}"
  if grep -Eiq 'cannot run as root' <<<"$root_out"; then
    emit_error_annotation 'adb root unavailable' "output=${root_out}"
    return 1
  fi
  sleep 3
  start_ts=$SECONDS
  local did_reconnect_30=0 did_reconnect_60=0 did_restart_90=0 did_reconnect_120=0 did_reconnect_150=0
  while (( SECONDS - start_ts < 180 )); do
    elapsed=$((SECONDS - start_ts))
    state="$(timeout 10s "$adb" -s "$serial" get-state 2>/dev/null | tr -d '\r' || true)"
    if [[ "$state" == 'device' ]]; then
      uid="$(timeout 10s "$adb" -s "$serial" shell id -u 2>/dev/null | tr -d '\r' || true)"
      if [[ "$uid" == '0' ]]; then
        echo "adb root active (uid=0) after ${elapsed}s."
        return 0
      fi
    else
      if (( elapsed >= 30 && did_reconnect_30 == 0 )); then
        did_reconnect_30=1
        echo "[adb root +${elapsed}s] state=${state:-none}; running adb reconnect offline..."
        timeout 15s "$adb" reconnect offline >/dev/null 2>&1 || true
      elif (( elapsed >= 60 && did_reconnect_60 == 0 )); then
        did_reconnect_60=1
        echo "[adb root +${elapsed}s] state=${state:-none}; running adb reconnect offline..."
        timeout 15s "$adb" reconnect offline >/dev/null 2>&1 || true
      elif (( elapsed >= 90 && did_restart_90 == 0 )); then
        did_restart_90=1
        echo "[adb root +${elapsed}s] state=${state:-none}; restarting adb server..."
        timeout 15s "$adb" kill-server >/dev/null 2>&1 || true
        timeout 15s "$adb" start-server >/dev/null 2>&1 || true
      elif (( elapsed >= 120 && did_reconnect_120 == 0 )); then
        did_reconnect_120=1
        echo "[adb root +${elapsed}s] state=${state:-none}; running adb reconnect offline..."
        timeout 15s "$adb" reconnect offline >/dev/null 2>&1 || true
      elif (( elapsed >= 150 && did_reconnect_150 == 0 )); then
        did_reconnect_150=1
        echo "[adb root +${elapsed}s] state=${state:-none}; running adb reconnect offline..."
        timeout 15s "$adb" reconnect offline >/dev/null 2>&1 || true
      fi
    fi
    sleep 3
  done
  devs="$(timeout 10s "$adb" devices -l 2>&1 | tr -d '\r' || true)"
  emit_error_annotation 'adb root failed' \
    "Expected uid=0 after adb root within 180s. root_out=${root_out:-empty} state=${state:-none} uid=${uid:-unknown}"$'\n'"adb_devices:"$'\n'"${devs}"
  return 1
}

inspect_encrypted_db() {
  local phase="$1"
  local db_dir="/data/user/0/${package}/databases"
  local db_path="${db_dir}/${db_file_name}"
  local header_bin="${TMPDIR:-/tmp}/tawasul-db-header-${phase}.bin"
  local db_size header_sha256

  if ! "$adb" -s "$serial" shell "test -f '${db_path}'" >/dev/null 2>&1; then
    local listing
    listing="$("$adb" -s "$serial" shell "ls -la '${db_dir}'" 2>&1 | tr -d '\r' || true)"
    emit_error_annotation "Missing database (${phase})" "Expected ${db_path}. Directory listing: ${listing}"
    return 1
  fi

  db_size="$("$adb" -s "$serial" shell "stat -c %s '${db_path}'" | tr -d '\r')"
  if [[ ! "$db_size" =~ ^[0-9]+$ || "$db_size" -lt 16 ]]; then
    emit_error_annotation "Invalid database size (${phase})" "file=${db_file_name} size=${db_size}"
    return 1
  fi

  rm -f "$header_bin"
  "$adb" -s "$serial" exec-out "dd if='${db_path}' bs=1 count=16 2>/dev/null" >"$header_bin"
  header_sha256="$(python3 - "$header_bin" <<'PYHDR'
import hashlib
from pathlib import Path
import sys
data = Path(sys.argv[1]).read_bytes()
if len(data) != 16:
    raise SystemExit(f'Expected 16 header bytes, read {len(data)}.')
if data.hex() == '53514c69746520666f726d6174203300':
    raise SystemExit('Database starts with plaintext SQLite header (53514c69746520666f726d6174203300)!')
print(hashlib.sha256(data).hexdigest())
PYHDR
)"
  rm -f "$header_bin"
  if [[ -z "$header_sha256" ]]; then
    emit_error_annotation "Database header check failed (${phase})" "Failed to hash first 16 bytes of ${db_file_name}"
    return 1
  fi

  printf 'DB_INSPECT phase=%s file=%s size=%s header_sha256=%s plaintext_header=false\n' \
    "$phase" "$db_file_name" "$db_size" "$header_sha256" >&2
  printf '%s %s\n' "$db_size" "$header_sha256"
}

# A.1: Clean install release smoke test on candidate APK.
record_summary "EMULATOR_ENV image=${system_image} accel=${kvm_mode}"
current_stage='clean_uninstall'
"$adb" -s "$serial" uninstall "$package" >/dev/null 2>&1 || true
current_stage='clean_install'
install_apk 'candidate-clean' "$candidate_apk" 'fresh'
current_stage='clean_launch'
launch_and_verify_home 'clean'
record_summary 'RELEASE_SMOKE clean=ok'

# A.2: In-place upgrade test (baseline -> adb install -r candidate).
if [[ -n "$baseline_apk" ]]; then
  echo '=== Starting A.2 in-place upgrade test ==='
  current_stage='baseline_uninstall'
  "$adb" -s "$serial" shell am force-stop "$package" >/dev/null 2>&1 || true
  "$adb" -s "$serial" uninstall "$package"
  remaining_pkg="$("$adb" -s "$serial" shell pm path "$package" 2>/dev/null | tr -d '\r' || true)"
  if [[ -n "$remaining_pkg" ]]; then
    emit_error_annotation 'Uninstall check failed' "Package still present before baseline install: ${remaining_pkg}"
    exit 1
  fi

  current_stage='baseline_install'
  install_apk 'baseline' "$baseline_apk" 'fresh'
  current_stage='baseline_launch'
  launch_and_verify_home 'baseline'
  "$adb" -s "$serial" shell am force-stop "$package"
  sleep 2

  current_stage='pre_upgrade_root'
  ensure_adb_root
  current_stage='pre_upgrade_db'
  pre_info="$(inspect_encrypted_db 'pre_upgrade')"
  read -r pre_size pre_header_sha256 <<< "$pre_info"

  current_stage='upgrade_install'
  install_apk 'candidate-upgrade' "$candidate_apk" 'replace'
  current_stage='upgrade_launch'
  launch_and_verify_home 'upgrade_candidate'
  "$adb" -s "$serial" shell am force-stop "$package"
  sleep 2

  current_stage='post_upgrade_root'
  ensure_adb_root
  current_stage='post_upgrade_db'
  post_info="$(inspect_encrypted_db 'post_upgrade')"
  read -r post_size post_header_sha256 <<< "$post_info"

  if [[ "$pre_header_sha256" != "$post_header_sha256" ]]; then
    emit_error_annotation 'Upgrade DB header mismatch' \
      "file=${db_file_name} pre_sha256=${pre_header_sha256} post_sha256=${post_header_sha256}"
    exit 1
  fi

  record_summary "UPGRADE_DB file=${db_file_name} pre_size=${pre_size} post_size=${post_size} header_sha256=${post_header_sha256} plaintext_header=false"
  record_summary 'UPGRADE_TEST signer_same=true db_preserved=true home_reached=true'
fi
current_stage='done'
