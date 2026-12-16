import '../security/key_manager.dart';
import '../security/key_material.dart';

/// Non-sensitive startup stage codes and their Arabic-only error categories.
///
/// Stages [restoreMarkers] (`S2`) and [pendingRestore] (`S4`) are reserved for
/// staged restore handling in a later change.
enum StartupStage {
  dbPath('S1', 'تعذر تحديد مسار قاعدة البيانات المحلية'),
  restoreMarkers('S2', 'تعذر فحص حالة الاستعادة المعلّقة'),
  key('S3', 'تعذر الوصول إلى مفتاح التشفير المحلي'),
  pendingRestore('S4', 'تعذر إكمال عملية الاستعادة المعلّقة'),
  open('S5', 'تعذر فتح قاعدة البيانات المشفّرة'),
  schema('S6', 'تعذر تهيئة بنية قاعدة البيانات'),
  header('S7', 'تعذر التحقق من ترويسة ملف التشفير');

  final String code;
  final String arabicCategory;

  const StartupStage(this.code, this.arabicCategory);
}

/// Wraps a startup failure with its non-sensitive [StartupStage].
///
/// [toString] deliberately omits [cause] so error reporters cannot leak file
/// paths, encryption keys, database contents, or stack traces.
class StartupFailure implements Exception {
  final StartupStage stage;
  final Object cause;
  final StackTrace? stackTrace;

  const StartupFailure(this.stage, this.cause, [this.stackTrace]);

  @override
  String toString() => 'StartupFailure(${stage.code})';
}

/// Disables automatic provider retries on startup so errors remain visible and
/// only re-run when the user explicitly requests a retry.
Duration? noStartupRetry(int retryCount, Object error) => null;

/// Runs [action] inside [stage], wrapping any thrown error without losing its
/// stack trace or mutating stored data.
Future<T> runStartupStage<T>(
  StartupStage stage,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } on StartupFailure {
    rethrow;
  } catch (error, stackTrace) {
    Error.throwWithStackTrace(
      StartupFailure(stage, error, stackTrace),
      stackTrace,
    );
  }
}

/// Maps any error raised during startup to a safe [StartupStage] without
/// inspecting raw exception text or runtime type names.
StartupStage resolveStartupStage(Object error) {
  if (error is StartupFailure) {
    return error.stage;
  }
  if (error is DatabaseKeyUnavailableException ||
      error is InvalidKeyMaterialException) {
    return StartupStage.key;
  }
  return StartupStage.open;
}
