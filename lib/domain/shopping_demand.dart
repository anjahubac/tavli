import '../ai/ai_units.dart';
import 'food_conversion.dart';
import 'food_matcher.dart';
import 'recipe.dart';
import 'shopping_sync.dart';

/// Količine se porede u fiksnoj preciznosti od šest decimala: kao ceo broj
/// milionitih delova osnovne jedinice (g, ml, kom...).
const microsPerUnit = 1000000;

/// Porcije unosa plana i pripreme su 1–20, kao pri pravljenju recepta.
const minServings = 1;
const maxServings = 20;

/// Grupa jedinica za sastojak bez poznate količine; uvek ide na proveru.
const unknownGroup = 'unknown';

/// Pretvara količinu u milionite delove. Negativna i nekonačna vrednost nije
/// potvrđena količina, pa baca [ArgumentError].
int toMicros(double quantity) {
  if (!quantity.isFinite || quantity < 0) {
    throw ArgumentError.value(quantity, 'quantity', 'Neispravna količina');
  }
  return (quantity * microsPerUnit).round();
}

double fromMicros(int micros) => micros / microsPerUnit;

typedef NormalizedUnit = ({String group, String base, int factor});

const _units = <String, NormalizedUnit>{
  'g': (group: 'mass', base: 'g', factor: 1),
  'dkg': (group: 'mass', base: 'g', factor: 10),
  'kg': (group: 'mass', base: 'g', factor: 1000),
  'ml': (group: 'volume', base: 'ml', factor: 1),
  'dl': (group: 'volume', base: 'ml', factor: 100),
  'l': (group: 'volume', base: 'ml', factor: 1000),
  'kom': (group: 'count:kom', base: 'kom', factor: 1),
};

/// Predložene podrazumevane zapremine; uobičajene mere su približne.
const _kitchenVolume = <String, int>{
  'čaša': 200,
  'šolja': 250,
  'kašika': 15,
  'kašičica': 5,
};

/// Da li je jedinica jedna od približnih kuhinjskih mera iz specifikacije 017.
bool isApproximateKitchenMeasure(String? unit) =>
    _kitchenVolume.containsKey(canonicalUnit(unit));

String _unitText(String? unit) =>
    (unit ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Jedinica se prepoznaje preko zajedničkog rečnika (`canonicalUnit`), pa
/// "gr", "dag", "kasika" i "čaše" imaju isti ključ kao i njihov kanonski
/// oblik. Nepoznata jedinica ostaje svoja grupa, tačno kako je napisana.
///
/// Kuhinjske mere su isključene dok se ne obezbedi verzionisanje podataka.
NormalizedUnit normalizeUnit(String? unit, {bool kitchenMeasures = false}) {
  final u = canonicalUnit(unit) ?? _unitText(unit);
  final kitchenFactor = kitchenMeasures ? _kitchenVolume[u] : null;
  if (kitchenFactor != null) {
    return (group: 'volume', base: 'ml', factor: kitchenFactor);
  }
  return _units[u] ?? (group: 'unit:$u', base: u, factor: 1);
}

void _checkServings(int value, String name, {bool upper = true}) {
  if (value < minServings || (upper && value > maxServings)) {
    throw ArgumentError.value(value, name, 'Porcije van opsega');
  }
}

/// Količina sastojka za [servings] porcija recepta pravljenog za
/// [baseServings]. Nepoznata količina ostaje nepoznata.
double? scaleQuantity(
  double? quantity, {
  required int baseServings,
  required int servings,
}) {
  _checkServings(baseServings, 'baseServings', upper: false);
  _checkServings(servings, 'servings');
  return quantity == null ? null : quantity * servings / baseServings;
}

/// Jedan izvor potražnje: planirani obrok ili samostalna priprema recepta,
/// sa odobrenim sastojcima i porcijama.
class DemandSource {
  const DemandSource({
    required this.id,
    required this.baseServings,
    required this.servings,
    required this.ingredients,
    this.kitchenMeasures = false,
    this.visibleFoods = const {},
    this.factors = const {},
    this.exactSupplyGroups = const {},
  });

  final String id;
  final int baseServings;
  final int servings;
  final List<Ingredient> ingredients;

  /// Catalog foods already verified as active and visible to this household.
  /// Recipe links are ignored unless their matched key still matches the text.
  final Map<String, FoodIdentity> visibleFoods;

  /// Resolved conversion factors by food id, for foods in [visibleFoods].
  /// A linked amount in another dimension than the food's base unit is
  /// converted with them; without a usable factor it stays in its own group.
  final Map<String, FoodConversionFactors> factors;

  /// A confirmed supply in the original unit group takes precedence over
  /// converting the demand. Allocations retain the stock's original unit.
  final Set<(String, String)> exactSupplyGroups;

  /// Ne uključivati u sačuvanim izvorima bez kompatibilnog zapisa konverzije.
  final bool kitchenMeasures;
}

/// Identitet potražnje: izvor + sastojak + grupa uporedivih jedinica. Isti
/// recept dva puta u planu ima dva izvora, pa i dve odvojene potrebe.
typedef DemandKey = ({String sourceId, String ingredient, String unitGroup});

class DemandLine {
  const DemandLine({
    required this.key,
    required this.name,
    required this.category,
    required this.micros,
    required this.baseUnit,
    this.notes = const [],
    this.approximate = false,
    this.unsupportedUnit = false,
  });

  final DemandKey key;
  final String name;
  final String category;

  /// Potrebna količina u [baseUnit]; `null` kad količina nije poznata.
  final int? micros;
  final String baseUnit;
  final List<String> notes;
  final bool approximate;
  final bool unsupportedUnit;

  bool get isUnknown => micros == null;

  /// Nepoznata količina ili nepodržana jedinica traže proveru.
  bool get needsReview => isUnknown || unsupportedUnit;
}

/// Potrebe jednog izvora, skalirane na njegove porcije. Redovi istog sastojka
/// se spajaju samo kad su jedinice uporedive.
List<DemandLine> demandFor(DemandSource source) {
  _checkServings(source.baseServings, 'baseServings', upper: false);
  _checkServings(source.servings, 'servings');
  final merged = <DemandKey, DemandLine>{};
  for (final i in source.ingredients) {
    final unit = normalizeUnit(i.unit, kitchenMeasures: source.kitchenMeasures);
    final link = i.link;
    final linkedFood = link != null && link.matchedKey == ingredientKey(i.name)
        ? source.visibleFoods[link.foodId]
        : null;
    final q = i.quantity;
    final known = q != null && q.isFinite && q >= 0;
    final ingredient = ingredientKey(linkedFood?.name ?? i.name);
    final exactSupply = source.exactSupplyGroups.contains((
      ingredient,
      unit.group,
    ));
    final converted = known && linkedFood != null && !exactSupply
        ? _toFoodBase(i, linkedFood, unit, source)
        : null;
    final key = (
      sourceId: source.id,
      // A verified link groups by the catalog name, so differently worded
      // ingredients merge and still meet pantry stock and items keyed by name.
      ingredient: ingredient,
      unitGroup: converted?.unit.group ?? (known ? unit.group : unknownGroup),
    );
    final micros = converted != null
        ? converted.result.micros
        : known
        ? _scale(
            toMicros(q) * unit.factor,
            source.servings,
            source.baseServings,
          )
        : null;
    final prev = merged[key];
    merged[key] = DemandLine(
      key: key,
      name: prev?.name ?? linkedFood?.name ?? i.name.trim(),
      category: prev?.category ?? linkedFood?.category ?? i.category,
      micros: prev == null
          ? micros
          : (micros == null ? null : prev.micros! + micros),
      baseUnit: prev?.baseUnit ?? converted?.unit.base ?? unit.base,
      notes: [...?prev?.notes, if (i.note != null) i.note!],
      unsupportedUnit:
          (prev?.unsupportedUnit ?? false) ||
          (source.kitchenMeasures &&
              unit.base.isNotEmpty &&
              unit.group.startsWith('unit:')),
      approximate:
          (prev?.approximate ?? false) ||
          (converted?.result.approximate ?? false) ||
          (known &&
              source.kitchenMeasures &&
              _kitchenVolume.containsKey(canonicalUnit(i.unit))),
    );
  }
  return merged.values.toList();
}

/// Display unit of a catalog base unit; its group is the one pantry stock
/// and existing items of that food already use.
const _foodBaseText = {
  FoodBaseUnit.gram: 'g',
  FoodBaseUnit.milliliter: 'ml',
  FoodBaseUnit.piece: 'kom',
};

/// A linked amount whose unit is not in the food's base dimension, converted
/// to that base after portion scaling (rounded once). null keeps the line in
/// its own group: same dimension already (exact path), or no usable factor.
({Converted result, NormalizedUnit unit})? _toFoodBase(
  Ingredient i,
  FoodIdentity food,
  NormalizedUnit unit,
  DemandSource source,
) {
  final base = normalizeUnit(_foodBaseText[food.baseUnit]);
  if (unit.group == base.group) return null;
  final result = convertQuantity(
    quantity: scaleQuantity(
      i.quantity,
      baseServings: source.baseServings,
      servings: source.servings,
    ),
    unit: i.unit,
    target: food.baseUnit,
    factors: source.factors[food.id] ?? const FoodConversionFactors(),
    kitchenMeasures: source.kitchenMeasures,
  );
  return result is Converted ? (result: result, unit: base) : null;
}

int _scale(int micros, int servings, int base) =>
    (micros * servings + base ~/ 2) ~/ base;

/// Zbir istih sastojaka iz više izvora za prikaz liste. Izvori ostaju
/// vidljivi; nepoznate količine se ne sabiraju sa poznatim.
class ShoppingNeed {
  const ShoppingNeed({
    required this.ingredient,
    required this.unitGroup,
    required this.name,
    required this.category,
    required this.micros,
    required this.baseUnit,
    required this.sourceIds,
    this.approximate = false,
    this.unsupportedUnit = false,
  });

  final String ingredient;
  final String unitGroup;
  final String name;
  final String category;
  final int? micros;
  final String baseUnit;
  final List<String> sourceIds;
  final bool approximate;
  final bool unsupportedUnit;

  bool get isUnknown => micros == null;
  bool get needsReview => isUnknown || unsupportedUnit;
}

List<ShoppingNeed> summarize(Iterable<DemandLine> lines) {
  final groups = <(String, String), List<DemandLine>>{};
  for (final l in lines) {
    groups.putIfAbsent((l.key.ingredient, l.key.unitGroup), () => []).add(l);
  }
  return [
    for (final MapEntry(key: (ingredient, group), value: ls) in groups.entries)
      ShoppingNeed(
        ingredient: ingredient,
        unitGroup: group,
        name: ls.first.name,
        category: ls.first.category,
        micros: group == unknownGroup
            ? null
            : ls.fold<int>(0, (sum, l) => sum + l.micros!),
        baseUnit: ls.first.baseUnit,
        sourceIds: {for (final l in ls) l.key.sourceId}.toList(),
        approximate: ls.any((l) => l.approximate),
        unsupportedUnit: ls.any((l) => l.unsupportedUnit),
      ),
  ];
}

/// Količina za prikaz: od 1000 g/ml naviše u kg/l.
({double quantity, String unit}) displayAmount(int micros, String baseUnit) {
  final q = fromMicros(micros);
  if (q >= 1000 && baseUnit == 'g') return (quantity: q / 1000, unit: 'kg');
  if (q >= 1000 && baseUnit == 'ml') return (quantity: q / 1000, unit: 'l');
  return (quantity: q, unit: baseUnit);
}
