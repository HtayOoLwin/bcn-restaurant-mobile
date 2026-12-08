import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('item summary displays transaction UOM on desktop and mobile', () {
    final source = File('lib/features/cashier/presentation/cashier_sales_summary_screen.dart').readAsStringSync();
    expect(source, contains("'Item Name', 'UOM', 'Rate', 'Qty'"));
    expect(source, contains("row['uom']"));
    expect(source, contains('Qty / UOM'));
    expect(source, isNot(contains('Quantity by UOM')));
  });
}
