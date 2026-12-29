/// Parish-owned Mass Type returned by the authenticated backend API.
class MassType {
  final String id;
  final String name;
  final bool isDefault;

  const MassType({
    required this.id,
    required this.name,
    required this.isDefault,
  });

  factory MassType.fromJson(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Mass Type response must be an object.');
    }
    final id = value['id'];
    final name = value['name'];
    final isDefault = value['isDefault'];
    if (id is! String || !isValidUuid(id)) {
      throw const FormatException('Mass Type response has an invalid ID.');
    }
    if (name is! String) {
      throw const FormatException('Mass Type response has an invalid name.');
    }
    final normalizedName = name.trim();
    if (normalizedName.isEmpty || normalizedName.length > 100) {
      throw const FormatException('Mass Type response has an invalid name.');
    }
    if (isDefault is! bool) {
      throw const FormatException('Mass Type response has invalid default metadata.');
    }
    return MassType(id: id, name: normalizedName, isDefault: isDefault);
  }

  static bool isValidUuid(String value) => RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      ).hasMatch(value);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'isDefault': isDefault,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is MassType && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

/// Catalogue response plus provenance needed to keep offline data read-only.
class MassTypeCatalogue {
  MassTypeCatalogue({
    required this.parishId,
    required List<MassType> types,
    required this.isCached,
  }) : types = List.unmodifiable(types);

  final String parishId;
  final List<MassType> types;
  final bool isCached;
}
