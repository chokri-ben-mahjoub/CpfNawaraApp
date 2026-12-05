import 'package:flutter_test/flutter_test.dart';
import 'package:puitstrack/core/plant/plant_catalog.dart';

void main() {
  test('pertes de condensat : kg/j, t/j, L/j', () {
    final r = plantComputedValues({'water_flow': 371.0, 'tph': 950.0, 'cond_density': 755.0});
    expect(r['hc_mass'], closeTo(352.45, 1e-9));
    expect(r['hc_mass_t'], closeTo(0.35245, 1e-9));
    expect(r['hc_volume'], closeTo(466.82, 0.01));
  });
}
