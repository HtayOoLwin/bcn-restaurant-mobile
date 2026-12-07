import 'package:bcn_restaurant_mobile/core/layout/adaptive_orientation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tablet detection uses logical display dimensions in either orientation', () {
    expect(isRestaurantTablet(const Size(540, 864)), isTrue);
    expect(isRestaurantTablet(const Size(864, 540)), isTrue);
    expect(isRestaurantTablet(const Size(600, 960)), isTrue);
    expect(isRestaurantTablet(const Size(430, 932)), isFalse);
  });
}
