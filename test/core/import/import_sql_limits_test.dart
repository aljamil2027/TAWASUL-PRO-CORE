import 'package:flutter_test/flutter_test.dart';
import 'package:tawasul_pro/features/import/data/import_repository.dart';

void main() {
  test('500 and 600 row SQL plans stay below 900 bind variables', () {
    for (final rowCount in <int>[500, 600]) {
      final rows = List<int>.generate(rowCount, (index) => index);
      final insertRowsPerStatement = ImportSqlLimits.rowsPerInsertStatement(10, rowCount);
      final insertChunks = ImportSqlLimits
          .chunkValues(rows, maxItems: insertRowsPerStatement)
          .toList(growable: false);
      final insertBindCounts = insertChunks.map((chunk) => chunk.length * 10).toList(growable: false);

      expect(insertChunks.expand((chunk) => chunk), orderedEquals(rows));
      expect(insertBindCounts, everyElement(lessThanOrEqualTo(900)));
      expect(
        insertBindCounts,
        everyElement(lessThanOrEqualTo(ImportSqlLimits.maxBindVariablesPerStatement)),
      );

      final inClauseChunks = ImportSqlLimits.chunkValues(rows).toList(growable: false);
      final inClauseBindCounts = inClauseChunks
          // Rollback journal updates add one fixed state placeholder to the
          // values in the IN clause.
          .map((chunk) => chunk.length + 1)
          .toList(growable: false);
      expect(inClauseChunks.expand((chunk) => chunk), orderedEquals(rows));
      expect(inClauseChunks, hasLength(rowCount == 500 ? 1 : 2));
      expect(inClauseBindCounts, everyElement(lessThanOrEqualTo(900)));
      expect(inClauseBindCounts, everyElement(lessThanOrEqualTo(800)));
    }
  });
}
