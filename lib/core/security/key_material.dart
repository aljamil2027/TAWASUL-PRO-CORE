import 'dart:convert';
import 'dart:math';

/// The raw material used as a SQLCipher database key.
///
/// This class deliberately contains no persistence code. Persistence is owned
/// by [DatabaseKeyStore], which delegates protection to Android Keystore via
/// `flutter_secure_storage`.
class KeyMaterial {
  static const byteLength = 32;

  const KeyMaterial._();

  /// Generates 256 bits from Dart's platform-backed secure random source.
  static String generateEncoded() {
    final random = Random.secure();
    final bytes = List<int>.generate(
      byteLength,
      (_) => random.nextInt(256),
      growable: false,
    );
    return base64UrlEncode(bytes);
  }

  /// Decodes and validates a persisted key without logging or exposing it.
  static List<int> decodeAndValidate(String encoded) {
    try {
      final bytes = base64Url.decode(base64Url.normalize(encoded));
      if (bytes.length != byteLength) {
        throw const InvalidKeyMaterialException();
      }
      return bytes;
    } on FormatException {
      throw const InvalidKeyMaterialException();
    }
  }

  static bool isValid(String encoded) {
    try {
      decodeAndValidate(encoded);
      return true;
    } on InvalidKeyMaterialException {
      return false;
    }
  }
}

class InvalidKeyMaterialException implements Exception {
  const InvalidKeyMaterialException();

  @override
  String toString() => 'The stored database key is invalid.';
}
