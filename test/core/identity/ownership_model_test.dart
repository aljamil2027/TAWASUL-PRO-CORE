import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/identity/identity_models.dart';

void main() {
  test('ownership history preserves occurred and recorded timestamps separately', () {
    const record = PhoneOwnershipHistoryRecord(
      id: '8d0f7f1c-2c92-4f03-a6ea-3fb7d0b43d2e',
      normalizedE164: '+967777123456',
      entityId: '2e2f1f7d-2dc9-44e5-ae7e-9d42cde1f891',
      previousDisplayName: 'أحمد',
      newDisplayName: 'سارة',
      changeType: PhoneChangeType.ownershipTransfer,
      changedAtUtc: '2024-01-02T03:04:05.000Z',
      occurredAtUtc: '2024-01-02T03:04:05.000Z',
      recordedAtUtc: '2024-01-02T03:05:06.000Z',
      reason: 'تأكيد المستخدم',
    );

    expect(record.changeType, PhoneChangeType.ownershipTransfer);
    expect(record.occurredAtUtc, isNot(record.recordedAtUtc));
    expect(record.normalizedE164, startsWith('+967'));
  });
}
