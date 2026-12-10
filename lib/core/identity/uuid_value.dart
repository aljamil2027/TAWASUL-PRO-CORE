import 'dart:math';

/// Small dependency-free UUID helper used by the encrypted local store.
class UuidValue {
  const UuidValue._();

  static String v4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return _format(bytes);
  }

  /// Stable UUID-shaped value for legacy integer rows during migration.
  static String stable(String seed) {
    final chunks = <String>[];
    for (var salt = 0; salt < 4; salt++) {
      var hash = 0x811c9dc5;
      for (final unit in '$seed#$salt'.codeUnits) {
        hash ^= unit;
        hash = (hash * 0x01000193) & 0xffffffff;
      }
      chunks.add(hash.toRadixString(16).padLeft(8, '0'));
    }
    final hex = chunks.join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-5${hex.substring(13, 16)}-8${hex.substring(17, 20)}-${hex.substring(20, 32)}';
  }

  static String _format(List<int> bytes) {
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
  }
}
