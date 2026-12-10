import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/security/key_material.dart';

void main() {
  test('generates a 256-bit key and round-trips it', () {
    final encoded = KeyMaterial.generateEncoded();
    final bytes = KeyMaterial.decodeAndValidate(encoded);

    expect(bytes, hasLength(KeyMaterial.byteLength));
    expect(base64Url.encode(bytes), encoded);
  });

  test('does not accept malformed or short key material', () {
    expect(() => KeyMaterial.decodeAndValidate('not-a-key'),
        throwsA(isA<InvalidKeyMaterialException>()));
    expect(() => KeyMaterial.decodeAndValidate(base64UrlEncode(<int>[1, 2])),
        throwsA(isA<InvalidKeyMaterialException>()));
    expect(KeyMaterial.isValid(''), isFalse);
  });

  test('two generated keys are not reused', () {
    expect(
      KeyMaterial.generateEncoded(),
      isNot(equals(KeyMaterial.generateEncoded())),
    );
  });
}
