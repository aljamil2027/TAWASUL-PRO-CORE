import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/core/app_providers.dart';
import 'package:tawasul_pro/core/backup/backup_provider_refresh.dart';

void main() {
  test('refreshes an observed dashboard count after restore', () async {
    var count = 1;
    final container = ProviderContainer(
      overrides: [
        dashboardContactCountProvider.overrideWith((ref) async => count),
      ],
    );
    final subscription = container.listen(
      dashboardContactCountProvider,
      (previous, next) {},
    );
    expect(await container.read(dashboardContactCountProvider.future), 1);
    count = 4280;
    refreshProvidersAfterRestore(container);
    expect(await container.read(dashboardContactCountProvider.future), 4280);
    subscription.close();
    container.dispose();
    // ignore: avoid_print
    print('PR10_TEST_PASS backup_validation_and_refresh');
  });
}
