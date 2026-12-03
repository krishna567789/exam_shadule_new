class OperatorProfileResponse {
  final bool status;
  final bool profileCompleted;
  final OperatorProfileData? data;

  OperatorProfileResponse({
    required this.status,
    required this.profileCompleted,
    this.data,
  });

  factory OperatorProfileResponse.fromJson(Map<String, dynamic> json) {
    return OperatorProfileResponse(
      status: json['status'] ?? false,
      profileCompleted: json['profileCompleted'] ?? false,
      data: json['data'] != null ? OperatorProfileData.fromJson(json['data']) : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'status': status,
      'profileCompleted': profileCompleted,
      'data': data?.toJson(),
    };
  }
}

class OperatorProfileData {
  final OperatorProfile? profile;

  OperatorProfileData({this.profile});

  factory OperatorProfileData.fromJson(Map<String, dynamic> json) {
    return OperatorProfileData(
      profile: json['profile'] != null ? OperatorProfile.fromJson(json['profile']) : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'profile': profile?.toJson(),
    };
  }
}

class OperatorProfile {
  final String id;
  final String registrarId;
  final String operatorId;
  final String name;
  final String fatherName;
  final String mobileNumber;
  final String email;
  final String address;
  final String role;
  final String state;
  final String city;
  final String aadharFront;
  final String aadharBack;
  final String photo;
  final String createdAt;
  final String updatedAt;

  OperatorProfile({
    this.id = '',
    this.registrarId = '',
    this.operatorId = '',
    this.name = '',
    this.fatherName = '',
    this.mobileNumber = '',
    this.email = '',
    this.address = '',
    this.role = '',
    this.state = '',
    this.city = '',
    this.aadharFront = '',
    this.aadharBack = '',
    this.photo = '',
    this.createdAt = '',
    this.updatedAt = '',
  });

  factory OperatorProfile.fromJson(Map<String, dynamic> json) {
    String cleanStr(dynamic val) {
      if (val == null) return '';
      final s = val.toString().trim();
      return (s.isNotEmpty && s.toLowerCase() != 'null') ? s : '';
    }

    final parsedRole = cleanStr(
      json['role'] ?? json['userType'] ?? json['user_type'] ?? json['type'],
    );

    return OperatorProfile(
      id: cleanStr(json['id']).isNotEmpty ? cleanStr(json['id']) : cleanStr(json['_id']),
      registrarId: cleanStr(json['registrarId']),
      operatorId: cleanStr(json['operatorId']),
      name: cleanStr(json['name']),
      fatherName: cleanStr(json['fatherName']),
      mobileNumber: cleanStr(json['mobileNumber']),
      email: cleanStr(json['email']),
      address: cleanStr(json['address']),
      role: parsedRole.isNotEmpty ? parsedRole : 'operator',
      state: cleanStr(json['state']),
      city: cleanStr(json['city']),
      aadharFront: cleanStr(json['aadharFront']),
      aadharBack: cleanStr(json['aadharBack']),
      photo: cleanStr(json['photo']),
      createdAt: cleanStr(json['createdAt']),
      updatedAt: cleanStr(json['updatedAt']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'registrarId': registrarId,
      'operatorId': operatorId,
      'name': name,
      'fatherName': fatherName,
      'mobileNumber': mobileNumber,
      'email': email,
      'address': address,
      'role': role,
      'state': state,
      'city': city,
      'aadharFront': aadharFront,
      'aadharBack': aadharBack,
      'photo': photo,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
    };
  }
}
