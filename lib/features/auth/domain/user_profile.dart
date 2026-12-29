// lib/features/auth/domain/user_profile.dart
//
// Local domain model – decoupled from Supabase.
// Maps directly to GET /api/auth/me response.

class UserProfile {
  const UserProfile({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.parishId,
    this.parishName,
    this.diocese,
    this.createdAt,
  });

  final String id;
  final String name;
  final String email;
  final String role; // 'platform_operator' | 'admin' | 'user'
  final String? parishId;
  final String? parishName;
  final String? diocese; // Local display preference; not supplied by the API.
  final DateTime? createdAt;

  /// Compatibility aliases used by existing Flutter screens.
  String get uid => id;
  String? get parish => parishName;

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString();
    final name = json['name']?.toString();
    final email = json['email']?.toString();
    final role = json['role']?.toString();
    final parishId = json['parishId']?.toString();
    final parishName = json['parishName']?.toString();

    if (id == null || !_isUuid(id) || name == null || name.isEmpty ||
        email == null || email.isEmpty ||
        !const {'platform_operator', 'admin', 'user'}.contains(role)) {
      throw const FormatException('The server returned an incomplete user profile.');
    }
    if (role == 'platform_operator') {
      if (parishId != null || parishName != null) {
        throw const FormatException('The server returned an invalid operator profile.');
      }
    } else if (!_isUuid(parishId) ||
        parishName == null || parishName.isEmpty) {
      throw const FormatException('The server returned incomplete parish membership.');
    }

    return UserProfile(
      id: id,
      name: name,
      email: email,
      role: role!,
      parishId: parishId,
      parishName: parishName,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }

  static bool _isUuid(String? value) => value != null && RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      ).hasMatch(value);

  UserProfile copyWith({
    String? name,
    String? diocese,
  }) =>
      UserProfile(
        id: id,
        name: name ?? this.name,
        email: email,
        role: role,
        parishId: parishId,
        parishName: parishName,
        diocese: diocese ?? this.diocese,
        createdAt: createdAt,
      );

  bool get isAdmin => role == 'admin';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'email': email,
        'role': role,
        'parishId': parishId,
        'parishName': parishName,
        'createdAt': createdAt?.toIso8601String(),
      };
}
