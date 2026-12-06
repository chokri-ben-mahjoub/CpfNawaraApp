import 'package:flutter_test/flutter_test.dart';
import 'package:puitstrack/core/plant/plant_catalog.dart';

void main() {
  test('paramètre calculé renommé par un administrateur : reste calculé (pas de champ à saisir)', () {
    PlantCustomCatalog.params = {
      for (final k in ['hc_mass', 'hc_mass_t', 'hc_volume'])
        k: PlantParam(k, 'plantParamHcMass', 'kg/d', hidden: false),
    };
    addTearDown(() => PlantCustomCatalog.params = const {});
    final all = withHydrocarbonCalc([const PlantParam('tph', 'plantParamTph', 'mg/L')]);
    for (final k in ['hc_mass', 'hc_mass_t', 'hc_volume']) {
      expect(all.firstWhere((p) => p.key == k).computed, isTrue, reason: k);
    }
  });

  test('pertes de condensat : kg/j, t/j, L/j', () {
    final r = plantComputedValues({'water_flow': 371.0, 'tph': 950.0, 'cond_density': 755.0});
    expect(r['hc_mass'], closeTo(352.45, 1e-9));
    expect(r['hc_mass_t'], closeTo(0.35245, 1e-9));
    expect(r['hc_volume'], closeTo(466.82, 0.01));
  });
}
