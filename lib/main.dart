import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'firebase_options.dart';
import 'package:flutter/services.dart';

const String teacherSecret = "PROF123";
const String inspectorSecret = "BOSS777";
const String backendBaseUrl = 'https://rfict.up.railway.app';
final DateTime semesterStartDate = DateTime(DateTime.now().year, 2, 9);

class RegisterStudentRequest {
  RegisterStudentRequest({
    required this.fullname,
    required this.email,
    required this.password,
    required this.course,
    required this.group,
    required this.uid,
  });

  final String fullname;
  final String email;
  final String password;
  final int course;
  final String group;
  final String uid;

  Map<String, dynamic> toJson() => {
        'fullname': fullname,
        'email': email,
        'password': password,
        'course': course,
        'group': group,
        'uid': uid,
      };
}

class LoginRequest {
  LoginRequest({required this.email, required this.password});

  final String email;
  final String password;

  Map<String, dynamic> toJson() => {
        'email': email,
        'password': password,
      };
}

class AuthTokenResponse {
  AuthTokenResponse({
    required this.accessToken,
    required this.refreshToken,
    required this.tokenType,
    required this.expiresAt,
    required this.refreshExpiresAt,
    required this.expiresIn,
    required this.refreshExpiresIn,
    required this.userId,
    required this.email,
    required this.role,
  });

  final String accessToken;
  final String refreshToken;
  final String tokenType;
  final DateTime expiresAt;
  final DateTime refreshExpiresAt;
  final int expiresIn;
  final int refreshExpiresIn;
  final int userId;
  final String email;
  final String role;

  factory AuthTokenResponse.fromJson(Map<String, dynamic> json) {
    return AuthTokenResponse(
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String,
      tokenType: json['token_type'] as String? ?? 'Bearer',
      expiresAt: DateTime.parse(json['expires_at'] as String).toUtc(),
      refreshExpiresAt:
          DateTime.parse(json['refresh_expires_at'] as String).toUtc(),
      expiresIn: json['expires_in'] as int? ?? 0,
      refreshExpiresIn: json['refresh_expires_in'] as int? ?? 0,
      userId: json['user_id'] as int,
      email: json['email'] as String,
      role: json['role'] as String,
    );
  }
}

class ErrorResponse {
  ErrorResponse({required this.status, required this.error, this.message});

  final int status;
  final String error;
  final String? message;

  factory ErrorResponse.fromJson(int status, Map<String, dynamic> json) {
    return ErrorResponse(
      status: status,
      error: json['error']?.toString() ?? 'HTTP $status',
      message: json['message']?.toString(),
    );
  }
}

class AuthApiException implements Exception {
  AuthApiException(this.error);

  final ErrorResponse error;

  @override
  String toString() => error.message ?? error.error;
}

String userFacingError(Object error) {
  if (error is AuthApiException) return error.toString();
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status == null) {
      return 'Не удалось подключиться к серверу. Проверьте интернет.';
    }
    return 'Ошибка запроса: HTTP $status';
  }
  return error.toString().replaceFirst('Exception: ', '');
}

String userFacingNfcError(Object error) {
  final text = error.toString().toLowerCase();
  if (text.contains('disabled') ||
      text.contains('not available') ||
      text.contains('unavailable') ||
      text.contains('nfc')) {
    return 'NFC недоступен или выключен. Включите NFC в настройках телефона и попробуйте снова.';
  }
  if (text.contains('session') || text.contains('already')) {
    return 'Сканер NFC уже был запущен. Попробуйте ещё раз.';
  }
  return 'Ошибка NFC. Проверьте, что NFC включён, и попробуйте снова.';
}

Future<void> stopNfcQuietly() async {
  try {
    await NfcManager.instance.stopSession();
  } on Object {
    // NFC session may already be closed.
  }
}

class TokenStore {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _storageVersion = 'jwt-rotation-v1';
  static String? accessToken;
  static String? refreshToken;
  static DateTime? expiresAt;
  static DateTime? refreshExpiresAt;
  static String? email;
  static String? role;
  static int? userId;

  static Future<void> init() async {
    final version = await _storage.read(key: 'auth_storage_version');
    if (version != _storageVersion) {
      await clear();
      await _storage.write(key: 'auth_storage_version', value: _storageVersion);
      return;
    }

    accessToken = await _storage.read(key: 'access_token');
    refreshToken = await _storage.read(key: 'refresh_token');
    role = await _storage.read(key: 'role');
    email = await _storage.read(key: 'email');

    final userIdText = await _storage.read(key: 'user_id');
    userId = userIdText == null ? null : int.tryParse(userIdText);

    final expiresAtText = await _storage.read(key: 'expires_at');
    expiresAt = expiresAtText == null
        ? null
        : DateTime.tryParse(expiresAtText)?.toUtc();

    final refreshExpiresAtText = await _storage.read(key: 'refresh_expires_at');
    refreshExpiresAt = refreshExpiresAtText == null
        ? null
        : DateTime.tryParse(refreshExpiresAtText)?.toUtc();
  }

  static bool isAccessTokenAlive() {
    final token = accessToken;
    final expiry = expiresAt;
    if (token == null || expiry == null) return false;

    return DateTime.now().toUtc().isBefore(
          expiry.subtract(const Duration(seconds: 45)),
        );
  }

  static bool isRefreshTokenAlive() {
    final token = refreshToken;
    final expiry = refreshExpiresAt;
    if (token == null || expiry == null) return false;

    return DateTime.now().toUtc().isBefore(
          expiry.subtract(const Duration(seconds: 45)),
        );
  }

  static bool isTokenAlive() => isAccessTokenAlive();

  static Future<void> save(AuthTokenResponse response) async {
    accessToken = response.accessToken;
    refreshToken = response.refreshToken;
    expiresAt = response.expiresAt;
    refreshExpiresAt = response.refreshExpiresAt;
    email = response.email;
    role = response.role;
    userId = response.userId;

    await _storage.write(key: 'access_token', value: response.accessToken);
    await _storage.write(key: 'refresh_token', value: response.refreshToken);
    await _storage.write(
        key: 'expires_at', value: response.expiresAt.toIso8601String());
    await _storage.write(
        key: 'refresh_expires_at',
        value: response.refreshExpiresAt.toIso8601String());
    await _storage.write(key: 'role', value: response.role);
    await _storage.write(key: 'email', value: response.email);
    await _storage.write(key: 'user_id', value: response.userId.toString());
    await _storage.write(key: 'auth_storage_version', value: _storageVersion);
  }

  static Future<void> clear() async {
    accessToken = null;
    refreshToken = null;
    expiresAt = null;
    refreshExpiresAt = null;
    email = null;
    role = null;
    userId = null;

    await _storage.delete(key: 'access_token');
    await _storage.delete(key: 'refresh_token');
    await _storage.delete(key: 'expires_at');
    await _storage.delete(key: 'refresh_expires_at');
    await _storage.delete(key: 'role');
    await _storage.delete(key: 'email');
    await _storage.delete(key: 'user_id');
  }

  static String? get authorizationHeader {
    final token = accessToken;
    if (token == null) return null;
    return 'Bearer $token';
  }
}

class LocalCardEmailStore {
  static const MethodChannel _channel =
      MethodChannel('student_attendance/local_store');
  static final Map<String, String> _memoryFallback = {};

  static String _key(String uid) => 'student_card_email_$uid';

  static Future<void> saveEmailForUid(String uid, String email) async {
    _memoryFallback[_key(uid)] = email;
    try {
      await _channel.invokeMethod('setString', {
        'key': _key(uid),
        'value': email,
      });
    } on MissingPluginException {
      // Non-Android fallback for development only.
    }
  }

  static Future<String?> emailForUid(String uid) async {
    try {
      final value = await _channel.invokeMethod<String>('getString', {
        'key': _key(uid),
      });
      return value ?? _memoryFallback[_key(uid)];
    } on MissingPluginException {
      return _memoryFallback[_key(uid)];
    }
  }
}

class StudentAttendanceRecord {
  StudentAttendanceRecord({
    required this.sessionId,
    required this.room,
    required this.source,
    required this.subject,
    required this.course,
    required this.group,
    required this.pair,
    required this.lessonType,
    required this.teacher,
    required this.date,
    required this.present,
    this.startedAt,
    this.finishedAt,
    this.scannedAt,
  });

  final String sessionId;
  final String room;
  final String source;
  final String subject;
  final String course;
  final String group;
  final String pair;
  final String lessonType;
  final String teacher;
  final String date;
  final bool present;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final DateTime? scannedAt;

  factory StudentAttendanceRecord.fromJson(Map<String, dynamic> json) {
    return StudentAttendanceRecord(
      sessionId: json['session_id']?.toString() ?? '-',
      room: json['room']?.toString() ?? '-',
      source: json['source']?.toString() ?? '-',
      subject: json['subject']?.toString() ?? '-',
      course: json['course']?.toString() ?? '-',
      group: json['group']?.toString() ?? '-',
      pair: json['pair']?.toString() ?? '-',
      lessonType: json['lesson_type']?.toString() ?? '-',
      teacher: json['teacher']?.toString() ?? '-',
      date: json['date']?.toString() ?? '-',
      present: json['present'] == true,
      startedAt: _parseUtcDate(json['started_at']),
      finishedAt: _parseUtcDate(json['finished_at']),
      scannedAt: _parseUtcDate(json['scanned_at']),
    );
  }

  static DateTime? _parseUtcDate(dynamic value) {
    if (value == null) return null;
    return DateTime.tryParse(value.toString())?.toLocal();
  }
}

class StudentAttendanceSummary {
  StudentAttendanceSummary({
    required this.totalSessions,
    required this.presentCount,
    required this.absentCount,
    required this.attendancePercent,
  });

  final int totalSessions;
  final int presentCount;
  final int absentCount;
  final num attendancePercent;

  factory StudentAttendanceSummary.fromJson(Map<String, dynamic> json) {
    return StudentAttendanceSummary(
      totalSessions: _intFromJson(json['total_sessions']),
      presentCount: _intFromJson(json['present_count']),
      absentCount: _intFromJson(json['absent_count']),
      attendancePercent: _numFromJson(json['attendance_percent']),
    );
  }

  static int _intFromJson(dynamic value) {
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static num _numFromJson(dynamic value) {
    if (value is num) return value;
    return num.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class StudentAttendanceResponse {
  StudentAttendanceResponse({
    required this.status,
    required this.studentId,
    required this.summary,
    required this.records,
  });

  final String status;
  final int studentId;
  final StudentAttendanceSummary summary;
  final List<StudentAttendanceRecord> records;

  factory StudentAttendanceResponse.fromJson(Map<String, dynamic> json) {
    final rawRecords =
        json['records'] is List ? json['records'] as List : const [];
    return StudentAttendanceResponse(
      status: json['status']?.toString() ?? '',
      studentId: StudentAttendanceSummary._intFromJson(json['student_id']),
      summary: StudentAttendanceSummary.fromJson(
        json['summary'] is Map
            ? Map<String, dynamic>.from(json['summary'] as Map)
            : const {},
      ),
      records: rawRecords
          .whereType<Map>()
          .map((item) =>
              StudentAttendanceRecord.fromJson(Map<String, dynamic>.from(item)))
          .toList(),
    );
  }
}

class TeacherSubject {
  TeacherSubject({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;

  factory TeacherSubject.fromJson(Map<String, dynamic> json) {
    return TeacherSubject(
      id: json['name']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
    );
  }
}

class AdminUser {
  AdminUser({
    required this.id,
    required this.email,
    required this.role,
    required this.isActive,
  });

  final int id;
  final String email;
  final String role;
  final bool isActive;

  factory AdminUser.fromJson(Map<String, dynamic> json) {
    return AdminUser(
      id: StudentAttendanceSummary._intFromJson(json['id']),
      email: json['email']?.toString() ?? '',
      role: json['role']?.toString() ?? '',
      isActive: json['is_active'] != false,
    );
  }
}

class AuthService {
  AuthService() {
    final baseUri = Uri.parse(backendBaseUrl);
    if (baseUri.scheme != 'https') {
      throw StateError('Backend API must use HTTPS');
    }

    dio = Dio(BaseOptions(
      baseUrl: backendBaseUrl,
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 20),
      contentType: Headers.jsonContentType,
    ));

    dio.interceptors.add(QueuedInterceptorsWrapper(
      onRequest: (options, handler) {
        if (options.extra['skipAuth'] != true &&
            TokenStore.accessToken != null) {
          options.headers['Authorization'] = TokenStore.authorizationHeader;
        }
        handler.next(options);
      },
      onError: (error, handler) async {
        final statusCode = error.response?.statusCode;
        final alreadyRetried = error.requestOptions.extra['retried'] == true;

        if (statusCode == 401 &&
            !alreadyRetried &&
            error.requestOptions.extra['skipAuth'] != true) {
          final refreshed = await refreshTokens();
          if (refreshed) {
            final retryOptions = error.requestOptions;
            retryOptions.extra['retried'] = true;
            retryOptions.headers['Authorization'] =
                TokenStore.authorizationHeader;

            try {
              final response = await dio.fetch(retryOptions);
              handler.resolve(response);
              return;
            } on DioException catch (retryError) {
              handler.next(retryError);
              return;
            }
          }

          await TokenStore.clear();
          _sendToLogin();
        }

        handler.next(error);
      },
    ));
  }

  late final Dio dio;

  Future<AuthTokenResponse> registerStudent(
      RegisterStudentRequest request) async {
    final response = await _authPost(
      '/auth/register/student',
      request.toJson(),
    );
    return _saveTokenResponse(response);
  }

  Future<AuthTokenResponse> loginStudent(LoginRequest request) async {
    final response = await _authPost('/auth/login', request.toJson());
    return _saveTokenResponse(response);
  }

  Future<bool> refreshTokens() async {
    if (!TokenStore.isRefreshTokenAlive()) {
      await TokenStore.clear();
      return false;
    }

    try {
      final response = await _authPost('/auth/refresh', {
        'refresh_token': TokenStore.refreshToken,
      });
      await _saveTokenResponse(response);
      return true;
    } on AuthApiException {
      await TokenStore.clear();
      return false;
    } on DioException {
      await TokenStore.clear();
      return false;
    }
  }

  Future<void> revoke() async {
    final refresh = TokenStore.refreshToken;
    if (refresh != null) {
      try {
        await _authPost('/auth/revoke', {'refresh_token': refresh});
      } on Object {
        // Logout must always clear local tokens even if revoke failed remotely.
      }
    }

    await TokenStore.clear();
  }

  Future<Response<dynamic>> authenticatedGet(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) {
    return dio.get(path, queryParameters: queryParameters);
  }

  Future<List<StudentAttendanceRecord>> fetchStudentAttendance({
    String? from,
    String? to,
  }) async {
    try {
      final response = await authenticatedGet(
        '/api/v1/student/me/attendance',
        queryParameters: {
          if (from != null) 'from': from,
          if (to != null) 'to': to,
        },
      );
      final data = response.data;
      debugPrint('attendance raw json: $data');
      if (data is! Map) {
        debugPrint('attendance mapped records.length=0, present=[]');
        return const [];
      }
      final attendanceResponse =
          StudentAttendanceResponse.fromJson(Map<String, dynamic>.from(data));
      final records = attendanceResponse.records;
      debugPrint(
        'attendance mapped records.length=${records.length}, present=${records.map((record) => record.present).toList()}',
      );

      return records;
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<List<TeacherSubject>> fetchTeacherSubjects() async {
    try {
      final response = await authenticatedGet('/api/v1/subjects');
      final data = response.data;
      debugPrint('subjects raw json: $data');
      final rawItems = data is Map && data['subjects'] is List
          ? data['subjects'] as List
          : const [];

      final subjects = rawItems
          .whereType<Map>()
          .map((item) =>
              TeacherSubject.fromJson(Map<String, dynamic>.from(item)))
          .where((subject) => subject.name.isNotEmpty)
          .toList();
      debugPrint(
        'subjects mapped count=${subjects.length}, names=${subjects.map((subject) => subject.name).toList()}',
      );
      return subjects;
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<List<String>> fetchGroupsForCourse(String course) async {
    try {
      final response = await authenticatedGet(
        '/api/v1/groups',
        queryParameters: {'course': course},
      );
      final data = response.data;
      debugPrint('groups selected course: $course');
      debugPrint('groups raw json: $data');
      final rawGroups = data is Map && data['groups'] is List
          ? data['groups'] as List
          : const [];

      final groups = rawGroups
          .whereType<Map>()
          .map((item) => (item['name'] ?? item['id'])?.toString())
          .whereType<String>()
          .where((group) => group.trim().isNotEmpty)
          .toSet()
          .toList()
        ..sort((a, b) => a.compareTo(b));
      debugPrint('groups mapped count=${groups.length}, groups=$groups');
      return groups;
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<List<String>> fetchRooms() async {
    try {
      final response = await authenticatedGet('/api/v1/rooms');
      final data = response.data;
      debugPrint('rooms raw json: $data');
      final rawItems = data is Map && data['rooms'] is List
          ? data['rooms'] as List
          : const [];
      final rooms = rawItems
          .whereType<Map>()
          .map((item) => item['name']?.toString())
          .whereType<String>()
          .where((room) => room.trim().isNotEmpty)
          .toList()
        ..sort((a, b) => a.compareTo(b));
      debugPrint('rooms mapped count=${rooms.length}, rooms=$rooms');
      return rooms;
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<List<String>> fetchTeachersCatalog() async {
    try {
      final response = await authenticatedGet('/api/v1/teachers');
      final data = response.data;
      debugPrint('teachers raw json: $data');
      final rawItems = data is Map && data['teachers'] is List
          ? data['teachers'] as List
          : const [];
      final teachers = rawItems
          .whereType<Map>()
          .map((item) => item['post_full_name']?.toString())
          .whereType<String>()
          .where((teacher) => teacher.trim().isNotEmpty)
          .toList()
        ..sort((a, b) => a.compareTo(b));
      debugPrint(
          'teachers mapped count=${teachers.length}, teachers=$teachers');
      return teachers;
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<List<AdminUser>> fetchAdminUsers({
    String? role,
    String? email,
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      final response = await authenticatedGet(
        '/admin/users',
        queryParameters: {
          if (role != null && role.isNotEmpty) 'role': role,
          if (email != null && email.isNotEmpty) 'email': email,
          'limit': limit,
          'offset': offset,
        },
      );
      final data = response.data;
      debugPrint('admin/users raw json: $data');
      final rawItems = data is List
          ? data
          : data is Map && data['users'] is List
              ? data['users'] as List
              : data is Map && data['items'] is List
                  ? data['items'] as List
                  : const [];
      final users = rawItems
          .whereType<Map>()
          .map((item) => AdminUser.fromJson(Map<String, dynamic>.from(item)))
          .toList();
      debugPrint(
        'admin/users mapped count=${users.length}, users=${users.map((user) => '${user.id}:${user.email}:${user.role}:${user.isActive}').toList()}',
      );
      return users;
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<void> createAdminUser({
    required String email,
    required String password,
    required String role,
  }) async {
    try {
      await dio.post('/admin/users', data: {
        'email': email,
        'password': password,
        'role': role,
      });
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<void> updateAdminUserRole(int id, String role) async {
    try {
      await dio.patch('/admin/users/$id/role', data: {'role': role});
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<void> updateAdminUserActive(int id, bool isActive) async {
    try {
      await dio.patch('/admin/users/$id/active', data: {'is_active': isActive});
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<void> createAttendanceSession({
    required TeacherSubject subject,
    required int lesson,
    required String room,
    required Map<String, DateTime> scans,
    required DateTime startedAt,
    required DateTime finishedAt,
  }) async {
    try {
      await dio.post(
        '/api/v1/attendance/sessions',
        data: {
          'room': room,
          'source': 'manual',
          'started_at': isoWithLocalOffset(startedAt),
          'finished_at': isoWithLocalOffset(finishedAt),
          'data': dateKey(startedAt),
          'scans': scans.entries
              .map((entry) => {
                    'card_uid': entry.key,
                    'scanned_at': isoWithLocalOffset(entry.value),
                  })
              .toList(),
        },
      );
    } on DioException catch (e) {
      throw _toAuthException(e);
    }
  }

  Future<Response<dynamic>> _authPost(
      String path, Map<String, dynamic> data) async {
    try {
      return await dio.post(
        path,
        data: data,
        options: Options(extra: {'skipAuth': true}),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        await TokenStore.clear();
      }
      throw _toAuthException(e);
    }
  }

  Future<AuthTokenResponse> _saveTokenResponse(
      Response<dynamic> response) async {
    final data = Map<String, dynamic>.from(response.data as Map);
    final token = AuthTokenResponse.fromJson(data);
    if (token.tokenType.toLowerCase() != 'bearer') {
      throw AuthApiException(ErrorResponse(
        status: response.statusCode ?? 500,
        error: 'Unsupported token type',
        message: 'Backend returned unsupported token type',
      ));
    }
    await TokenStore.save(token);
    return token;
  }

  AuthApiException _toAuthException(DioException e) {
    final data = e.response?.data;
    final status = e.response?.statusCode ?? 500;
    if (data is Map) {
      return AuthApiException(
        ErrorResponse.fromJson(status, Map<String, dynamic>.from(data)),
      );
    }

    return AuthApiException(ErrorResponse(
      status: status,
      error: 'HTTP $status',
      message: _messageForStatus(status),
    ));
  }

  String _messageForStatus(int status) {
    switch (status) {
      case 400:
        return 'Ошибка параметров или даты';
      case 401:
        return 'Сессия истекла, войдите снова';
      case 403:
        return 'Доступ разрешен только студентам';
      case 404:
        return 'Профиль студента не найден';
      case 409:
        return 'Пользователь уже существует';
      case 500:
        return 'Ошибка сервера';
      default:
        return 'Ошибка запроса';
    }
  }
}

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();
final AuthService authService = AuthService();

void _sendToLogin() {
  final navigator = appNavigatorKey.currentState;
  if (navigator == null) return;

  navigator.pushAndRemoveUntil(
    MaterialPageRoute(builder: (context) => const WelcomeScreen()),
    (route) => false,
  );
}

String? extractNfcId(NfcTag tag) {
  final data = tag.data;

  // Пытаемся достать идентификатор из разных техник (стандартов)
  // Для Белкарт приоритет на iso7816 или nfca
  final List<int>? identifier = data['nfca']?['identifier'] ??
      data['iso7816']?['identifier'] ??
      data['mifareultralight']?['identifier'] ??
      data['id'];

  if (identifier == null) return null;

  // Превращаем массив байт в красивую строку HEX (например, A1B2C3D4)
  return identifier
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

Future<void> saveCardLogin(String cardId, String userId, String role) {
  return FirebaseFirestore.instance.collection('card_logins').doc(cardId).set({
    'userId': userId,
    'role': role,
    'updatedAt': FieldValue.serverTimestamp(),
  });
}

int compareAttendanceByTimestampDesc(
    QueryDocumentSnapshot a, QueryDocumentSnapshot b) {
  final aTimestamp = a['timestamp'];
  final bTimestamp = b['timestamp'];

  final aDate = aTimestamp is Timestamp ? aTimestamp.toDate() : DateTime(0);
  final bDate = bTimestamp is Timestamp ? bTimestamp.toDate() : DateTime(0);

  return bDate.compareTo(aDate);
}

List<String> groupsForCourse(String course) {
  if (course == '1') {
    return List.generate(10, (i) => (i + 1).toString());
  }

  return const ['1', '2', '3', '4', '5', '601', '602', '8'];
}

String dateKey(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

String readableDate(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day.$month.${date.year}';
}

String readableTime(DateTime? date) {
  if (date == null) return '-';
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

String isoWithLocalOffset(DateTime value) {
  final local = value.toLocal();
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final absOffset = offset.abs();
  final offsetHours = absOffset.inHours.toString().padLeft(2, '0');
  final offsetMinutes = (absOffset.inMinutes % 60).toString().padLeft(2, '0');
  final date =
      '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  final time =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}:${local.second.toString().padLeft(2, '0')}';
  return '${date}T$time$sign$offsetHours:$offsetMinutes';
}

DateTime startOfWeek(DateTime date) {
  final normalized = DateTime(date.year, date.month, date.day);
  return normalized.subtract(Duration(days: normalized.weekday - 1));
}

DateTime endOfWeek(DateTime date) {
  return startOfWeek(date).add(const Duration(days: 6));
}

DateTime? attendanceRecordDate(String value) {
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return null;
  return DateTime(parsed.year, parsed.month, parsed.day);
}

DateTime weekStartDate(int week) {
  return semesterStartDate.add(Duration(days: (week - 1) * 7));
}

List<DateTime> datesForSemesterWeek(int week) {
  final start = weekStartDate(week);
  return List.generate(7, (i) => start.add(Duration(days: i)));
}

int currentSemesterWeek() {
  final now = DateTime.now();
  final normalizedToday = DateTime(now.year, now.month, now.day);
  if (normalizedToday.isBefore(semesterStartDate)) return 1;

  return normalizedToday.difference(semesterStartDate).inDays ~/ 7 + 1;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await TokenStore.init();
  runApp(const AttendanceApp());
}

class AttendanceApp extends StatelessWidget {
  const AttendanceApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          useMaterial3: true),
      home: const AuthGate(),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final Future<Widget> _initialScreen = _resolveInitialScreen();

  Widget _screenForTokenRole() {
    if (TokenStore.role == 'student') {
      return StudentDashboard(studentId: TokenStore.userId?.toString());
    }
    if (TokenStore.role == 'teacher') {
      return const TeacherDashboard();
    }
    if (TokenStore.role == 'admin') {
      return const AdminDashboard();
    }
    return const WelcomeScreen();
  }

  Future<Widget> _resolveInitialScreen() async {
    if (TokenStore.isAccessTokenAlive()) {
      return _screenForTokenRole();
    }

    if (TokenStore.isRefreshTokenAlive()) {
      final refreshed = await authService.refreshTokens();
      if (refreshed) {
        return _screenForTokenRole();
      }
    }

    await TokenStore.clear();
    return const WelcomeScreen();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Widget>(
      future: _initialScreen,
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        return snapshot.data!;
      },
    );
  }
}

// --- 1. ЭКРАН ПРИВЕТСТВИЯ ---
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.account_balance, size: 100, color: Colors.indigo),
            const SizedBox(height: 30),
            const Text('СИСТЕМА ПОСЕЩАЕМОСТИ',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 50),
            ElevatedButton(
              style: ElevatedButton.styleFrom(minimumSize: const Size(250, 50)),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (context) => const LoginScreen())),
              child: const Text('ВОЙТИ'),
            ),
            const SizedBox(height: 15),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(250, 50)),
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (context) => const RegisterScreen())),
              child: const Text('РЕГИСТРАЦИЯ'),
            ),
          ],
        ),
      ),
    );
  }
}

// --- 2. ЭКРАН РЕГИСТРАЦИИ ---
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});
  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _fioController = TextEditingController();
  bool _isAgreed = false;
  bool _isPasswordVisible = false;
  String _selectedCourse = '1';
  String? _selectedGroup;
  List<String> _loadedGroups = [];
  bool _isLoadingGroups = false;
  bool _isRegistering = false;
  String? _groupsError;
  bool _groupsLoaded = false;
  String? _scannedCardId;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _fioController.dispose();
    super.dispose();
  }

  Future<void> _loadGroups() async {
    setState(() {
      _isLoadingGroups = true;
      _groupsError = null;
      _groupsLoaded = false;
      _loadedGroups = [];
      _selectedGroup = null;
    });

    try {
      final groups = await authService.fetchGroupsForCourse(_selectedCourse);
      if (!mounted) return;
      setState(() {
        _loadedGroups = groups;
        _groupsLoaded = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _groupsError = userFacingError(e);
        _groupsLoaded = false;
      });
    } finally {
      if (mounted) setState(() => _isLoadingGroups = false);
    }
  }

  // --- УЛУЧШЕННЫЙ МЕТОД ИЗВЛЕЧЕНИЯ ID ---
  String? _extractId(NfcTag tag) {
    final data = tag.data;

    // Ищем идентификатор в разных стандартах (IsoDep идеален для банковских карт)
    final List<int>? identifier = data['isodep']?['identifier'] ??
        data['nfca']?['identifier'] ??
        data['iso7816']?['identifier'] ??
        data['id'];

    if (identifier == null) return null;

    return identifier
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  // --- МЕТОД СКАНИРОВАНИЯ ---
  Future<void> _scanCard() async {
    debugPrint("--- [NFC] Нажата кнопка сканирования ---");

    bool isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      debugPrint("--- [NFC] Железо NFC недоступно или выключено ---");
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Включите NFC в настройках телефона!')),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('Поднесите карту к камере (задней крышке)...')),
    );

    await stopNfcQuietly();
    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443, // Стандарт для банковских карт
          NfcPollingOption.iso15693,
        },
        onDiscovered: (NfcTag tag) async {
          debugPrint("--- [NFC] Чип обнаружен! Данные: ${tag.data} ---");

          final id = _extractId(tag);
          debugPrint("--- [NFC] Извлеченный ID: $id ---");

          if (id == null) {
            debugPrint("--- [NFC] Не удалось получить ID из этой карты ---");
            return;
          }

          HapticFeedback.heavyImpact();

          setState(() {
            _scannedCardId = id;
          });

          await stopNfcQuietly();
          debugPrint("--- [NFC] Сессия успешно завершена ---");
        },
        onError: (e) async {
          debugPrint("--- [NFC] Ошибка сессии: $e ---");
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(userFacingNfcError(e))),
            );
          }
        },
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userFacingNfcError(e))),
        );
      }
    }
  }

  Future<void> _register() async {
    if (_isRegistering) return;

    if (!_isAgreed) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Нужно согласие на ОПД')));
      return;
    }

    if (_scannedCardId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Сначала приложите карту')));
      return;
    }

    if (!_groupsLoaded || _selectedGroup == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Выберите группу из загруженного списка')));
      return;
    }

    try {
      setState(() => _isRegistering = true);
      final response = await authService.registerStudent(
        RegisterStudentRequest(
          fullname: _fioController.text.trim(),
          email: _emailController.text.trim(),
          password: _passwordController.text.trim(),
          course: int.parse(_selectedCourse),
          group: _selectedGroup!,
          uid: _scannedCardId!,
        ),
      );
      await TokenStore.save(response);
      await LocalCardEmailStore.saveEmailForUid(
        _scannedCardId!,
        response.email,
      );

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) =>
                StudentDashboard(studentId: response.userId.toString()),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: ${userFacingError(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _isRegistering = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Регистрация')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(30),
        child: Column(
          children: [
            TextField(
                controller: _fioController,
                decoration: const InputDecoration(labelText: 'ФИО')),
            TextField(
                controller: _emailController,
                decoration: const InputDecoration(labelText: 'Email')),
            TextField(
                controller: _passwordController,
                obscureText: !_isPasswordVisible,
                decoration: InputDecoration(
                  labelText: 'Пароль',
                  suffixIcon: IconButton(
                    tooltip: _isPasswordVisible
                        ? 'Скрыть пароль'
                        : 'Показать пароль',
                    onPressed: () => setState(
                        () => _isPasswordVisible = !_isPasswordVisible),
                    icon: Icon(_isPasswordVisible
                        ? Icons.visibility_off
                        : Icons.visibility),
                  ),
                )),
            const SizedBox(height: 20),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.school),
              title: Text('Регистрация студента'),
              subtitle: Text(
                  'Преподавателей создаёт администратор, вход только по email и паролю.'),
            ),
            const SizedBox(height: 20),

            DropdownButtonFormField(
              value: _selectedCourse,
              decoration: const InputDecoration(labelText: 'Курс'),
              items: ['1', '2', '3', '4']
                  .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                  .toList(),
              onChanged: (v) => setState(() {
                _selectedCourse = v!;
                _selectedGroup = null;
                _loadedGroups = [];
                _groupsLoaded = false;
                _groupsError = null;
              }),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isLoadingGroups ? null : _loadGroups,
              icon: _isLoadingGroups
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download),
              label:
                  Text(_isLoadingGroups ? 'Загрузка...' : 'Загрузить группы'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: _selectedGroup,
              decoration: const InputDecoration(labelText: 'Группа'),
              items: _loadedGroups
                  .map((group) =>
                      DropdownMenuItem(value: group, child: Text(group)))
                  .toList(),
              onChanged:
                  !_groupsLoaded || _isLoadingGroups || _loadedGroups.isEmpty
                      ? null
                      : (value) => setState(() => _selectedGroup = value),
            ),
            if (_isLoadingGroups)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
            if (_groupsLoaded && _loadedGroups.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Для выбранного курса группы не найдены'),
              ),
            if (_groupsError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Ошибка загрузки групп: $_groupsError',
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                    TextButton.icon(
                      onPressed: _isLoadingGroups ? null : _loadGroups,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Повторить загрузку'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 20),

            // Кнопка сканирования
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 50),
                backgroundColor:
                    _scannedCardId == null ? Colors.indigo : Colors.green,
              ),
              onPressed: _scanCard,
              icon: Icon(_scannedCardId == null ? Icons.nfc : Icons.check,
                  color: Colors.white),
              label: Text(
                _scannedCardId == null
                    ? 'ПРИВЯЗАТЬ КАРТУ БГУ'
                    : 'КАРТА ПРИВЯЗАНА ($_scannedCardId)',
                style: const TextStyle(color: Colors.white),
              ),
            ),
            const Text(
              'Используйте вашу карту Белкарт (пропуск БГУ)',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),

            const SizedBox(height: 20),
            CheckboxListTile(
                value: _isAgreed,
                onChanged: _isRegistering
                    ? null
                    : (v) => setState(() => _isAgreed = v!),
                title: const Text('Согласен на обработку персональных данных')),
            const SizedBox(height: 20),
            ElevatedButton(
                style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 50)),
                onPressed: _isRegistering ? null : _register,
                child: _isRegistering
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('СОЗДАТЬ АККАУНТ')),
          ],
        ),
      ),
    );
  }
}

// --- 3. ЭКРАН ВХОДА ---
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isCardLoginScanning = false;
  bool _isLoggingIn = false;
  bool _isPasswordVisible = false;

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _login() async {
    if (_isLoggingIn) return;

    try {
      setState(() => _isLoggingIn = true);
      final response = await authService.loginStudent(
        LoginRequest(
          email: _emailController.text.trim(),
          password: _passwordController.text.trim(),
        ),
      );
      await TokenStore.save(response);

      if (response.role == 'student') {
        await _offerCardBinding(response);
        if (mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (context) =>
                  StudentDashboard(studentId: response.userId.toString()),
            ),
          );
        }
        return;
      }

      if (response.role == 'teacher') {
        if (mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (context) => const TeacherDashboard()),
          );
        }
        return;
      }

      if (response.role == 'admin') {
        if (mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (context) => const AdminDashboard()),
          );
        }
        return;
      }
    } catch (e) {
      _showMessage('Ошибка: ${userFacingError(e)}');
    } finally {
      if (mounted) setState(() => _isLoggingIn = false);
    }
  }

  Future<void> _offerCardBinding(AuthTokenResponse response) async {
    final shouldBind = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Привязать карту'),
        content:
            const Text('Приложите карту, чтобы в следующий раз войти по NFC.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Позже'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Привязать'),
          ),
        ],
      ),
    );

    if (shouldBind != true) return;

    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона!');
      return;
    }

    _showMessage('Поднесите карту студента...');
    final completer = Completer<void>();

    await stopNfcQuietly();
    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
        },
        onDiscovered: (tag) async {
          final uid = extractNfcId(tag);
          await stopNfcQuietly();

          if (uid == null) {
            if (!completer.isCompleted) completer.complete();
            _showMessage('Не удалось прочитать ID карты');
            return;
          }

          await LocalCardEmailStore.saveEmailForUid(uid, response.email);

          HapticFeedback.heavyImpact();
          _showMessage('Карта привязана', backgroundColor: Colors.green);
          if (!completer.isCompleted) completer.complete();
        },
        onError: (e) async {
          _showMessage(userFacingNfcError(e));
          if (!completer.isCompleted) completer.complete();
        },
      );
    } catch (e) {
      _showMessage(userFacingNfcError(e));
      if (!completer.isCompleted) completer.complete();
    }

    await completer.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () async {
        await stopNfcQuietly();
      },
    );
  }

  Future<String?> _askPasswordForEmail(String email) {
    final controller = TextEditingController();
    bool visible = false;

    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Введите пароль'),
          content: TextField(
            controller: controller,
            obscureText: !visible,
            decoration: InputDecoration(
              labelText: email,
              suffixIcon: IconButton(
                tooltip: visible ? 'Скрыть пароль' : 'Показать пароль',
                onPressed: () => setDialogState(() => visible = !visible),
                icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('Войти'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _loginWithCard() async {
    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона!');
      return;
    }

    setState(() => _isCardLoginScanning = true);
    _showMessage('Поднесите карту студента к телефону...');

    await stopNfcQuietly();
    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
        },
        onDiscovered: (tag) async {
          final cardId = extractNfcId(tag);
          await stopNfcQuietly();

          if (cardId == null) {
            if (mounted) {
              setState(() => _isCardLoginScanning = false);
              _showMessage('Не удалось прочитать ID карты');
            }
            return;
          }

          try {
            final email = await LocalCardEmailStore.emailForUid(cardId);
            if (email == null) {
              throw Exception(
                  'Карта неизвестна. Войдите по email и привяжите ее.');
            }

            if (TokenStore.isTokenAlive() &&
                TokenStore.email == email &&
                TokenStore.role == 'student' &&
                TokenStore.userId != null) {
              if (mounted) {
                setState(() => _isCardLoginScanning = false);
                Navigator.pushReplacement(
                  context,
                  MaterialPageRoute(
                    builder: (context) => StudentDashboard(
                        studentId: TokenStore.userId.toString()),
                  ),
                );
              }
              return;
            }

            if (TokenStore.isRefreshTokenAlive()) {
              final refreshed = await authService.refreshTokens();
              if (refreshed &&
                  TokenStore.email == email &&
                  TokenStore.role == 'student' &&
                  TokenStore.userId != null) {
                if (mounted) {
                  setState(() => _isCardLoginScanning = false);
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (context) => StudentDashboard(
                          studentId: TokenStore.userId.toString()),
                    ),
                  );
                }
                return;
              }
            }

            final password = await _askPasswordForEmail(email);
            if (password == null || password.isEmpty) {
              if (mounted) setState(() => _isCardLoginScanning = false);
              return;
            }

            final response = await authService.loginStudent(
              LoginRequest(email: email, password: password),
            );
            await TokenStore.save(response);
            await LocalCardEmailStore.saveEmailForUid(cardId, response.email);

            HapticFeedback.heavyImpact();

            if (mounted) {
              setState(() => _isCardLoginScanning = false);
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(
                  builder: (context) =>
                      StudentDashboard(studentId: response.userId.toString()),
                ),
              );
            }
          } catch (e) {
            if (mounted) {
              setState(() => _isCardLoginScanning = false);
              _showMessage('Ошибка входа по карте: ${userFacingError(e)}');
            }
          }
        },
        onError: (e) async {
          if (mounted) {
            setState(() => _isCardLoginScanning = false);
            _showMessage(userFacingNfcError(e));
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isCardLoginScanning = false);
        _showMessage(userFacingNfcError(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Вход')),
      body: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          children: [
            TextField(
                controller: _emailController,
                decoration: const InputDecoration(labelText: 'Email')),
            TextField(
                controller: _passwordController,
                obscureText: !_isPasswordVisible,
                decoration: InputDecoration(
                  labelText: 'Пароль',
                  suffixIcon: IconButton(
                    tooltip: _isPasswordVisible
                        ? 'Скрыть пароль'
                        : 'Показать пароль',
                    onPressed: () => setState(
                        () => _isPasswordVisible = !_isPasswordVisible),
                    icon: Icon(_isPasswordVisible
                        ? Icons.visibility_off
                        : Icons.visibility),
                  ),
                )),
            ElevatedButton(
              onPressed: _isLoggingIn ? null : _login,
              child: _isLoggingIn
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('ВОЙТИ'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed:
                  _isCardLoginScanning || _isLoggingIn ? null : _loginWithCard,
              icon:
                  Icon(_isCardLoginScanning ? Icons.hourglass_top : Icons.nfc),
              label: Text(_isCardLoginScanning
                  ? 'ОЖИДАНИЕ КАРТЫ...'
                  : 'ВОЙТИ ПО КАРТЕ'),
            ),
          ],
        ),
      ),
    );
  }
}

// --- 4. ЭКРАН СТУДЕНТА ---
class StudentDashboard extends StatefulWidget {
  const StudentDashboard({super.key, this.studentId});

  final String? studentId;

  @override
  State<StudentDashboard> createState() => _StudentDashboardState();
}

class _StudentDashboardState extends State<StudentDashboard> {
  String? get _studentId => widget.studentId ?? TokenStore.userId?.toString();
  late Future<List<StudentAttendanceRecord>> _attendanceFuture;
  bool _weekMode = true;
  DateTime _selectedDate = DateTime.now();
  String _attendanceStatusFilter = 'all';

  String get _attendanceLoadFrom {
    return dateKey(DateTime.now().subtract(const Duration(days: 60)));
  }

  String get _attendanceLoadTo {
    return dateKey(DateTime.now());
  }

  @override
  void initState() {
    super.initState();
    _attendanceFuture = _loadAttendance();
  }

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _reloadAttendance() async {
    setState(() {
      _attendanceFuture = _loadAttendance();
    });
    await _attendanceFuture;
  }

  Future<List<StudentAttendanceRecord>> _loadAttendance() {
    return authService.fetchStudentAttendance(
      from: _attendanceLoadFrom,
      to: _attendanceLoadTo,
    );
  }

  List<StudentAttendanceRecord> _filterAttendanceRecords(
    List<StudentAttendanceRecord> records,
  ) {
    final from = _weekMode ? startOfWeek(_selectedDate) : _selectedDate;
    final to = _weekMode ? endOfWeek(_selectedDate) : _selectedDate;
    final normalizedFrom = DateTime(from.year, from.month, from.day);
    final normalizedTo = DateTime(to.year, to.month, to.day);

    return records.where((record) {
      final recordDate = attendanceRecordDate(record.date);
      if (recordDate == null) return false;
      final inDateRange = !recordDate.isBefore(normalizedFrom) &&
          !recordDate.isAfter(normalizedTo);
      if (!inDateRange) return false;
      if (_attendanceStatusFilter == 'present') return record.present;
      if (_attendanceStatusFilter == 'absent') return !record.present;
      return true;
    }).toList();
  }

  Future<void> _pickAttendanceDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null && mounted) {
      setState(() {
        _selectedDate = picked;
      });
    }
  }

  Widget _buildAttendanceSummary(List<StudentAttendanceRecord> records) {
    final total = records.length;
    final present = records.where((record) => record.present).length;
    final absent = total - present;
    final percent = total == 0 ? 0 : (present * 100 / total).round();

    Widget item(String label, String value) {
      return Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 2),
            Text(value, style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              item('Всего', '$total'),
              item('Присутствовал', '$present'),
              item('Отсутствовал', '$absent'),
              item('%', '$percent%'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAttendanceToolbar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: true,
                  label: Text('Неделя'),
                  icon: Icon(Icons.view_week),
                ),
                ButtonSegment(
                  value: false,
                  label: Text('День'),
                  icon: Icon(Icons.today),
                ),
              ],
              selected: {_weekMode},
              onSelectionChanged: (value) => setState(() {
                _weekMode = value.first;
              }),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _pickAttendanceDate,
              icon: const Icon(Icons.calendar_today),
              label: Text(
                _weekMode
                    ? '${readableDate(startOfWeek(_selectedDate))} - ${readableDate(endOfWeek(_selectedDate))}'
                    : readableDate(_selectedDate),
              ),
            ),
            const SizedBox(width: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'all',
                  label: Text('Все'),
                  icon: Icon(Icons.list),
                ),
                ButtonSegment(
                  value: 'present',
                  label: Text('Присутствовал'),
                  icon: Icon(Icons.check_circle),
                ),
                ButtonSegment(
                  value: 'absent',
                  label: Text('Отсутствовал'),
                  icon: Icon(Icons.cancel),
                ),
              ],
              selected: {_attendanceStatusFilter},
              onSelectionChanged: (value) => setState(() {
                _attendanceStatusFilter = value.first;
              }),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAttendanceCard(StudentAttendanceRecord record) {
    final statusText = record.present ? 'Присутствовал' : 'Отсутствовал';
    final statusColor = record.present ? Colors.green : Colors.red;
    final pairTime =
        '${readableTime(record.startedAt)} - ${readableTime(record.finishedAt)}';

    Widget infoRow(IconData icon, String label, String value) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 8),
            SizedBox(
              width: 108,
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
            Expanded(
              child: Text(
                value.isEmpty ? '-' : value,
                softWrap: true,
                overflow: TextOverflow.visible,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Chip(
                  label: Text(
                    statusText,
                    style: TextStyle(
                      color: statusColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  avatar: Icon(
                    record.present ? Icons.check_circle : Icons.cancel,
                    size: 18,
                    color: statusColor,
                  ),
                  side: BorderSide(color: statusColor),
                  backgroundColor: statusColor.withValues(alpha: 0.08),
                ),
                Chip(
                  label: Text(record.date),
                  avatar: const Icon(Icons.calendar_today, size: 18),
                ),
                Chip(
                  label: Text(pairTime),
                  avatar: const Icon(Icons.schedule, size: 18),
                ),
              ],
            ),
            infoRow(Icons.menu_book, 'Предмет', record.subject),
            infoRow(Icons.groups, 'Группа', record.group),
            infoRow(Icons.person, 'Преподаватель', record.teacher),
            infoRow(Icons.meeting_room, 'Аудитория', record.room),
            infoRow(Icons.class_, 'Пара', record.pair),
            infoRow(Icons.category, 'Тип', record.lessonType),
            infoRow(Icons.input, 'Источник', record.source),
            infoRow(
              Icons.nfc,
              'Сканирование',
              record.scannedAt == null
                  ? 'не сканировался'
                  : readableTime(record.scannedAt),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _scanAndSaveCard() async {
    final studentId = _studentId;
    if (studentId == null) {
      _showMessage('Не удалось определить студента');
      return;
    }

    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона!');
      return;
    }

    _showMessage('Поднесите карту, которую нужно привязать...');

    await stopNfcQuietly();
    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
        },
        onDiscovered: (tag) async {
          final cardId = extractNfcId(tag);
          await stopNfcQuietly();

          if (cardId == null) {
            _showMessage('Не удалось прочитать ID карты');
            return;
          }

          try {
            final userRef =
                FirebaseFirestore.instance.collection('users').doc(studentId);
            final userSnapshot = await userRef.get();
            final oldCardId = userSnapshot.data()?['cardId'] as String?;
            final email =
                userSnapshot.data()?['email'] as String? ?? TokenStore.email;

            final existingCard = await FirebaseFirestore.instance
                .collection('users')
                .where('cardId', isEqualTo: cardId)
                .limit(1)
                .get();

            if (existingCard.docs.isNotEmpty &&
                existingCard.docs.first.id != studentId) {
              throw Exception('Эта карта уже привязана к другому пользователю');
            }

            await userRef.update({'cardId': cardId});
            await saveCardLogin(cardId, studentId, 'Студент');
            if (email != null) {
              await LocalCardEmailStore.saveEmailForUid(cardId, email);
            }

            if (oldCardId != null &&
                oldCardId.isNotEmpty &&
                oldCardId != cardId) {
              await FirebaseFirestore.instance
                  .collection('card_logins')
                  .doc(oldCardId)
                  .delete();
            }

            HapticFeedback.heavyImpact();
            _showMessage('Карта привязана: $cardId',
                backgroundColor: Colors.green);
          } catch (e) {
            _showMessage('Ошибка привязки карты: ${userFacingError(e)}');
          }
        },
        onError: (e) async => _showMessage(userFacingNfcError(e)),
      );
    } catch (e) {
      _showMessage(userFacingNfcError(e));
    }
  }

  Future<void> _logout(BuildContext context) async {
    await authService.revoke();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = _studentId;

    if (uid == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Мои посещения')),
        body: const Center(child: Text('Студент не найден')),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Мои посещения'),
        actions: [
          IconButton(
            onPressed: () => _logout(context),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Column(
        children: [
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance
                .collection('users')
                .doc(uid)
                .snapshots(),
            builder: (context, snapshot) {
              final data = snapshot.data?.data();
              final fio = data?['fio'] as String? ?? 'Студент';
              final cardId = data?['cardId'] as String?;
              final course = data?['course'] as String?;
              final group = data?['group'] as String?;
              final studentGroupText = course != null && group != null
                  ? 'Курс: $course | Группа: $group\n'
                  : '';

              return ListTile(
                leading: const Icon(Icons.badge),
                title: Text(fio),
                subtitle: Text(
                  '$studentGroupText${cardId == null || cardId.isEmpty ? 'Карта не привязана' : 'Карта: $cardId'}',
                ),
                trailing: IconButton(
                  onPressed: _scanAndSaveCard,
                  icon: const Icon(Icons.nfc),
                  tooltip: 'Привязать карту',
                ),
              );
            },
          ),
          const Divider(height: 1),
          Expanded(
            child: FutureBuilder<List<StudentAttendanceRecord>>(
              future: _attendanceFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (snapshot.hasError) {
                  return Center(
                      child:
                          Text('Ошибка: ${userFacingError(snapshot.error!)}'));
                }

                final allRecords = snapshot.data ?? const [];
                final records =
                    _filterAttendanceRecords(snapshot.data ?? const []);

                return RefreshIndicator(
                  onRefresh: _reloadAttendance,
                  child: ListView(
                    children: [
                      _buildAttendanceSummary(allRecords),
                      _buildAttendanceToolbar(),
                      if (records.isEmpty) ...[
                        const SizedBox(height: 120),
                        const Center(child: Text('Нет данных')),
                      ] else
                        ...records.map(_buildAttendanceCard),
                      const SizedBox(height: 12),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// --- 5. ЭКРАН ПРЕПОДАВАТЕЛЯ ---
class TeacherDashboard extends StatefulWidget {
  const TeacherDashboard({super.key});

  @override
  State<TeacherDashboard> createState() => _TeacherDashboardState();
}

class _TeacherDashboardState extends State<TeacherDashboard> {
  final _roomController = TextEditingController();
  final _subjectController = TextEditingController();
  late Future<List<TeacherSubject>> _subjectsFuture;
  late Future<List<String>> _roomsFuture;
  TeacherSubject? _selectedSubject;
  String? _selectedRoom;
  int _selectedLesson = 1;
  bool _isScanning = false;
  bool _isSubmitting = false;
  DateTime? _startedAt;
  final Map<String, DateTime> _scans = {};

  @override
  void initState() {
    super.initState();
    _subjectsFuture = authService.fetchTeacherSubjects();
    _roomsFuture = authService.fetchRooms();
  }

  @override
  void dispose() {
    _roomController.dispose();
    _subjectController.dispose();
    if (_isScanning) {
      stopNfcQuietly();
    }
    super.dispose();
  }

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _logout(BuildContext context) async {
    await authService.revoke();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  Future<void> _startScanning() async {
    if (_selectedSubject == null) {
      _showMessage('Выберите предмет');
      return;
    }
    if (_selectedRoom == null) {
      _showMessage('Укажите аудиторию');
      return;
    }

    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;
    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона');
      return;
    }

    await stopNfcQuietly();
    setState(() {
      _isScanning = true;
      _startedAt = DateTime.now();
      _scans.clear();
    });

    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
        },
        onDiscovered: (tag) async {
          final uid = extractNfcId(tag);
          if (uid == null) {
            _showMessage('Не удалось прочитать карту');
            return;
          }
          HapticFeedback.heavyImpact();
          if (mounted) {
            setState(() => _scans[uid] = DateTime.now());
            _showMessage('Карта считана: $uid', backgroundColor: Colors.green);
          }
        },
        onError: (e) async {
          if (mounted) {
            setState(() => _isScanning = false);
            _showMessage(userFacingNfcError(e));
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isScanning = false);
        _showMessage(userFacingNfcError(e));
      }
    }
  }

  Future<void> _stopAndSubmit() async {
    final subject = _selectedSubject;
    final startedAt = _startedAt;
    if (subject == null || startedAt == null) return;

    setState(() {
      _isSubmitting = true;
      _isScanning = false;
    });
    await stopNfcQuietly();

    try {
      await authService.createAttendanceSession(
        subject: subject,
        lesson: _selectedLesson,
        room: _selectedRoom!,
        scans: Map<String, DateTime>.from(_scans),
        startedAt: startedAt,
        finishedAt: DateTime.now(),
      );
      if (mounted) {
        setState(() {
          _scans.clear();
          _startedAt = null;
        });
        _showMessage('Отметка отправлена', backgroundColor: Colors.green);
      }
    } catch (e) {
      if (mounted) _showMessage('Ошибка отправки: ${userFacingError(e)}');
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Панель преподавателя'),
        actions: [
          IconButton(
            onPressed: () => _logout(context),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: FutureBuilder<List<TeacherSubject>>(
        future: _subjectsFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(child: Text('Ошибка справочника: ${snapshot.error}'));
          }

          final subjects = snapshot.data ?? const [];
          if (subjects.isEmpty) {
            return const Center(child: Text('Нет доступных предметов'));
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('Начать отметку',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 16),
              Autocomplete<TeacherSubject>(
                displayStringForOption: (subject) => subject.name,
                optionsBuilder: (value) {
                  final query = value.text.trim().toLowerCase();
                  if (query.isEmpty) return subjects;
                  return subjects.where(
                    (subject) => subject.name.toLowerCase().contains(query),
                  );
                },
                onSelected: (subject) => setState(() {
                  _selectedSubject = subject;
                  _subjectController.text = subject.name;
                }),
                fieldViewBuilder:
                    (context, controller, focusNode, onFieldSubmitted) {
                  if (controller.text != _subjectController.text) {
                    controller.text = _subjectController.text;
                  }
                  return TextField(
                    controller: controller,
                    focusNode: focusNode,
                    enabled: !_isScanning,
                    decoration: const InputDecoration(labelText: 'Предмет'),
                    onChanged: (value) => setState(() {
                      _subjectController.text = value;
                      if (_selectedSubject?.name != value) {
                        _selectedSubject = null;
                      }
                    }),
                  );
                },
              ),
              if (_subjectController.text.isNotEmpty &&
                  _selectedSubject == null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Вариант не найден, обратитесь к администратору',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      value: _selectedLesson,
                      decoration: const InputDecoration(labelText: 'Пара'),
                      items: List.generate(10, (i) => i + 1)
                          .map((lesson) => DropdownMenuItem(
                                value: lesson,
                                child: Text('$lesson'),
                              ))
                          .toList(),
                      onChanged: _isScanning
                          ? null
                          : (value) =>
                              setState(() => _selectedLesson = value ?? 1),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FutureBuilder<List<String>>(
                      future: _roomsFuture,
                      builder: (context, roomSnapshot) {
                        if (roomSnapshot.connectionState !=
                            ConnectionState.done) {
                          return const TextField(
                            enabled: false,
                            decoration: InputDecoration(labelText: 'Аудитория'),
                          );
                        }
                        final rooms = roomSnapshot.data ?? const [];
                        if (rooms.isEmpty) {
                          return const TextField(
                            enabled: false,
                            decoration: InputDecoration(
                              labelText: 'Аудитория',
                              helperText: 'Нет аудиторий',
                            ),
                          );
                        }
                        return Autocomplete<String>(
                          optionsBuilder: (value) {
                            final query = value.text.trim().toLowerCase();
                            if (query.isEmpty) return rooms;
                            return rooms.where(
                                (room) => room.toLowerCase().contains(query));
                          },
                          onSelected: (room) => setState(() {
                            _selectedRoom = room;
                            _roomController.text = room;
                          }),
                          fieldViewBuilder:
                              (context, controller, focusNode, onSubmit) {
                            if (controller.text != _roomController.text) {
                              controller.text = _roomController.text;
                            }
                            return TextField(
                              controller: controller,
                              focusNode: focusNode,
                              enabled: !_isScanning,
                              decoration:
                                  const InputDecoration(labelText: 'Аудитория'),
                              onChanged: (value) => setState(() {
                                _roomController.text = value;
                                if (_selectedRoom != value) {
                                  _selectedRoom = null;
                                }
                              }),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _isSubmitting
                    ? null
                    : _isScanning
                        ? _stopAndSubmit
                        : _startScanning,
                icon: Icon(_isScanning ? Icons.cloud_upload : Icons.nfc),
                label: Text(
                    _isScanning ? 'Завершить и отправить' : 'Начать отметку'),
              ),
              const SizedBox(height: 16),
              ListTile(
                leading: const Icon(Icons.credit_card),
                title: Text('Считано карт: ${_scans.length}'),
                subtitle: Text(_isScanning
                    ? 'Подносите карты студентов'
                    : 'Выберите пару и начните сканирование'),
              ),
              ..._scans.entries.map(
                (entry) => ListTile(
                  dense: true,
                  leading: const Icon(Icons.check_circle, color: Colors.green),
                  title: Text(entry.key),
                  subtitle: Text('Сканирование: ${readableTime(entry.value)}'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class AdminDashboard extends StatefulWidget {
  const AdminDashboard({super.key});

  @override
  State<AdminDashboard> createState() => _AdminDashboardState();
}

class _AdminDashboardState extends State<AdminDashboard> {
  final _emailFilterController = TextEditingController();
  final _newEmailController = TextEditingController();
  final _newPasswordController = TextEditingController();
  String _roleFilter = '';
  String _newRole = 'teacher';
  late Future<List<AdminUser>> _usersFuture = _loadUsers();

  @override
  void dispose() {
    _emailFilterController.dispose();
    _newEmailController.dispose();
    _newPasswordController.dispose();
    super.dispose();
  }

  Future<List<AdminUser>> _loadUsers() {
    return authService.fetchAdminUsers(
      role: _roleFilter,
      email: _emailFilterController.text.trim(),
    );
  }

  void _reloadUsers() {
    setState(() => _usersFuture = _loadUsers());
  }

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _logout(BuildContext context) async {
    await authService.revoke();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  Future<void> _createUser() async {
    if (_newEmailController.text.trim().isEmpty ||
        _newPasswordController.text.isEmpty) {
      _showMessage('Введите email и пароль');
      return;
    }

    try {
      await authService.createAdminUser(
        email: _newEmailController.text.trim(),
        password: _newPasswordController.text,
        role: _newRole,
      );
      _newEmailController.clear();
      _newPasswordController.clear();
      _showMessage('Пользователь создан', backgroundColor: Colors.green);
      _reloadUsers();
    } catch (e) {
      _showMessage('Ошибка создания: ${userFacingError(e)}');
    }
  }

  Future<void> _updateRole(AdminUser user, String role) async {
    try {
      await authService.updateAdminUserRole(user.id, role);
      _showMessage('Роль обновлена', backgroundColor: Colors.green);
      _reloadUsers();
    } catch (e) {
      _showMessage('Ошибка роли: ${userFacingError(e)}');
    }
  }

  Future<void> _updateActive(AdminUser user, bool isActive) async {
    try {
      await authService.updateAdminUserActive(user.id, isActive);
      _showMessage('Активность обновлена', backgroundColor: Colors.green);
      _reloadUsers();
    } catch (e) {
      _showMessage('Ошибка активности: ${userFacingError(e)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Админ-панель'),
        actions: [
          IconButton(
            tooltip: 'Начать отметку',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (context) => const TeacherDashboard()),
            ),
            icon: const Icon(Icons.nfc),
          ),
          IconButton(
            onPressed: () => _logout(context),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => _reloadUsers(),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Создать пользователя',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _newEmailController,
              decoration: const InputDecoration(labelText: 'Email'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _newPasswordController,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Пароль'),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _newRole,
              decoration: const InputDecoration(labelText: 'Роль'),
              items: const [
                DropdownMenuItem(value: 'teacher', child: Text('teacher')),
                DropdownMenuItem(value: 'admin', child: Text('admin')),
              ],
              onChanged: (value) =>
                  setState(() => _newRole = value ?? 'teacher'),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _createUser,
              icon: const Icon(Icons.person_add),
              label: const Text('Создать'),
            ),
            const Divider(height: 32),
            Text('Пользователи',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _emailFilterController,
                    decoration:
                        const InputDecoration(labelText: 'Email фильтр'),
                    onSubmitted: (_) => _reloadUsers(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: _roleFilter,
                    decoration: const InputDecoration(labelText: 'Роль'),
                    items: const [
                      DropdownMenuItem(value: '', child: Text('Все')),
                      DropdownMenuItem(
                          value: 'student', child: Text('student')),
                      DropdownMenuItem(
                          value: 'teacher', child: Text('teacher')),
                      DropdownMenuItem(value: 'admin', child: Text('admin')),
                    ],
                    onChanged: (value) {
                      setState(() => _roleFilter = value ?? '');
                      _reloadUsers();
                    },
                  ),
                ),
                IconButton(
                  onPressed: _reloadUsers,
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
            FutureBuilder<List<AdminUser>>(
              future: _usersFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (snapshot.hasError) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('Ошибка: ${userFacingError(snapshot.error!)}'),
                  );
                }
                final users = snapshot.data ?? const [];
                if (users.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('Пользователи не найдены')),
                  );
                }
                return Column(
                  children: users.map(
                    (user) {
                      final roleValue =
                          ['student', 'teacher', 'admin'].contains(user.role)
                              ? user.role
                              : 'teacher';
                      final canEditRole = user.role != 'student';

                      return ListTile(
                        leading: const Icon(Icons.person),
                        title: Text(user.email),
                        subtitle: Text('ID: ${user.id} | Роль: ${user.role}'),
                        trailing: Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            DropdownButton<String>(
                              value: roleValue,
                              items: const [
                                DropdownMenuItem(
                                    value: 'student', child: Text('student')),
                                DropdownMenuItem(
                                    value: 'teacher', child: Text('teacher')),
                                DropdownMenuItem(
                                    value: 'admin', child: Text('admin')),
                              ],
                              onChanged: canEditRole
                                  ? (role) {
                                      if (role != null &&
                                          role != 'student' &&
                                          role != user.role) {
                                        _updateRole(user, role);
                                      }
                                    }
                                  : null,
                            ),
                            Switch(
                              value: user.isActive,
                              onChanged: (value) => _updateActive(user, value),
                            ),
                          ],
                        ),
                      );
                    },
                  ).toList(),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class TeacherScheduleScreen extends StatefulWidget {
  const TeacherScheduleScreen({
    super.key,
    required this.teacherId,
    required this.subject,
    required this.courses,
  });

  final String teacherId;
  final String subject;
  final List<String> courses;

  @override
  State<TeacherScheduleScreen> createState() => _TeacherScheduleScreenState();
}

class _TeacherScheduleScreenState extends State<TeacherScheduleScreen> {
  late String _course = widget.courses.first;
  int _week = currentSemesterWeek();
  int _dayIndex = 0;
  String _lesson = '1';

  Future<void> _saveSchedule() async {
    final date = datesForSemesterWeek(_week)[_dayIndex];

    await FirebaseFirestore.instance.collection('teacher_schedules').add({
      'teacherId': widget.teacherId,
      'subject': widget.subject,
      'course': _course,
      'week': _week,
      'date': dateKey(date),
      'lesson': _lesson,
      'createdAt': FieldValue.serverTimestamp(),
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Пара добавлена в расписание')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final weekDates = datesForSemesterWeek(_week);

    return Scaffold(
      appBar: AppBar(title: const Text('Расписание предмета')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(children: [
              Expanded(
                child: DropdownButtonFormField(
                  value: _course,
                  decoration: const InputDecoration(labelText: 'Курс'),
                  items: widget.courses
                      .map((course) =>
                          DropdownMenuItem(value: course, child: Text(course)))
                      .toList(),
                  onChanged: (v) => setState(() => _course = v!),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField(
                  value: _week,
                  decoration: const InputDecoration(labelText: 'Неделя'),
                  items: List.generate(24, (i) => i + 1)
                      .map((week) =>
                          DropdownMenuItem(value: week, child: Text('$week')))
                      .toList(),
                  onChanged: (v) => setState(() => _week = v!),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: DropdownButtonFormField(
                  value: _dayIndex,
                  decoration: const InputDecoration(labelText: 'День'),
                  items: List.generate(7, (i) {
                    final date = weekDates[i];
                    return DropdownMenuItem(
                      value: i,
                      child: Text(readableDate(date)),
                    );
                  }),
                  onChanged: (v) => setState(() => _dayIndex = v!),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField(
                  value: _lesson,
                  decoration: const InputDecoration(labelText: 'Пара'),
                  items: List.generate(10, (i) => (i + 1).toString())
                      .map((lesson) =>
                          DropdownMenuItem(value: lesson, child: Text(lesson)))
                      .toList(),
                  onChanged: (v) => setState(() => _lesson = v!),
                ),
              ),
            ]),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _saveSchedule,
              icon: const Icon(Icons.add),
              label: Text('Добавить: ${widget.subject}'),
            ),
            const SizedBox(height: 20),
            StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('teacher_schedules')
                  .where('teacherId', isEqualTo: widget.teacherId)
                  .snapshots(),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final docs = snapshot.data!.docs.where((doc) {
                  return doc['course'] == _course && doc['week'] == _week;
                }).toList()
                  ..sort((a, b) => '${a['date']}${a['lesson']}'
                      .compareTo('${b['date']}${b['lesson']}'));

                if (docs.isEmpty) {
                  return const Text('На этой неделе расписание не заполнено');
                }

                return ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: docs.length,
                  itemBuilder: (context, i) => ListTile(
                    leading: const Icon(Icons.event_note),
                    title: Text('${docs[i]['subject']}'),
                    subtitle:
                        Text('${docs[i]['date']} | ${docs[i]['lesson']} пара'),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class TeacherAbsencesScreen extends StatefulWidget {
  const TeacherAbsencesScreen({
    super.key,
    required this.teacherId,
    required this.subject,
    required this.courses,
  });

  final String teacherId;
  final String subject;
  final List<String> courses;

  @override
  State<TeacherAbsencesScreen> createState() => _TeacherAbsencesScreenState();
}

class _TeacherAbsencesScreenState extends State<TeacherAbsencesScreen> {
  late String _course = widget.courses.first;
  int _week = currentSemesterWeek();
  int _dayIndex = 0;

  @override
  Widget build(BuildContext context) {
    final selectedDate = datesForSemesterWeek(_week)[_dayIndex];
    final selectedDateKey = dateKey(selectedDate);

    return Scaffold(
      appBar: AppBar(title: const Text('Пропуски по предмету')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField(
                      value: _course,
                      decoration: const InputDecoration(labelText: 'Курс'),
                      items: widget.courses
                          .map((course) => DropdownMenuItem(
                              value: course, child: Text(course)))
                          .toList(),
                      onChanged: (v) => setState(() => _course = v!),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField(
                      value: _week,
                      decoration: const InputDecoration(labelText: 'Неделя'),
                      items: List.generate(24, (i) => i + 1)
                          .map((week) => DropdownMenuItem(
                              value: week, child: Text('$week')))
                          .toList(),
                      onChanged: (v) => setState(() => _week = v!),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                DropdownButtonFormField(
                  value: _dayIndex,
                  decoration: const InputDecoration(labelText: 'День недели'),
                  items: List.generate(7, (i) {
                    final date = datesForSemesterWeek(_week)[i];
                    return DropdownMenuItem(
                      value: i,
                      child: Text(readableDate(date)),
                    );
                  }),
                  onChanged: (v) => setState(() => _dayIndex = v!),
                ),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: _loadAbsences(selectedDateKey),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final absences = snapshot.data!;

                if (absences.isEmpty) {
                  return const Center(child: Text('Пропусков не найдено'));
                }

                return ListView.builder(
                  itemCount: absences.length,
                  itemBuilder: (context, i) {
                    final item = absences[i];
                    return ListTile(
                      leading: const Icon(Icons.person_off),
                      title: Text('${item['fio']}'),
                      subtitle: Text(
                          'Группа: ${item['group']} | Пара: ${item['lesson']}'),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> _loadAbsences(
      String selectedDateKey) async {
    final schedules = await FirebaseFirestore.instance
        .collection('teacher_schedules')
        .where('teacherId', isEqualTo: widget.teacherId)
        .get();

    final lessons = schedules.docs
        .where((doc) =>
            doc['course'] == _course &&
            doc['date'] == selectedDateKey &&
            doc['subject'] == widget.subject)
        .map((doc) => '${doc['lesson']}')
        .toSet();

    if (lessons.isEmpty) return [];

    final students = await FirebaseFirestore.instance
        .collection('users')
        .where('role', isEqualTo: 'Студент')
        .get();

    final attendance = await FirebaseFirestore.instance
        .collection('attendance')
        .where('date', isEqualTo: selectedDateKey)
        .get();

    final presentByLesson = <String, Set<String>>{};
    for (final doc in attendance.docs) {
      if (doc['course'] != _course) continue;
      if (doc.data().containsKey('subject') &&
          doc['subject'] != widget.subject) {
        continue;
      }
      final lesson = '${doc['lesson'] ?? ''}';
      if (!lessons.contains(lesson)) continue;
      presentByLesson.putIfAbsent(lesson, () => {}).add('${doc['studentId']}');
    }

    final result = <Map<String, dynamic>>[];
    for (final student in students.docs) {
      final data = student.data();
      if (data['course'] != _course) continue;

      for (final lesson in lessons) {
        final present = presentByLesson[lesson]?.contains(student.id) ?? false;
        if (!present) {
          result.add({
            'fio': data['fio'] ?? 'Студент',
            'group': data['group'] ?? '-',
            'lesson': lesson,
          });
        }
      }
    }

    result.sort((a, b) => '${a['group']}${a['fio']}${a['lesson']}'
        .compareTo('${b['group']}${b['fio']}${b['lesson']}'));
    return result;
  }
}

// --- 6. ЭКРАН ПРОВЕРЯЮЩЕГО ---
class InspectorDashboard extends StatefulWidget {
  const InspectorDashboard({super.key});

  @override
  State<InspectorDashboard> createState() => _InspectorDashboardState();
}

class _InspectorDashboardState extends State<InspectorDashboard> {
  final _roomController = TextEditingController();
  final _subjectController = TextEditingController();
  String _selectedCourse = '1';
  Set<String> _selectedGroups = {'1'};
  String _selectedLesson = '1';
  DateTime _selectedDate = DateTime.now();

  Future<void> _logout(BuildContext context) async {
    await FirebaseAuth.instance.signOut();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  void _openScanner() {
    if (_roomController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введите аудиторию')),
      );
      return;
    }

    if (_subjectController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введите предмет')),
      );
      return;
    }

    if (_selectedGroups.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выберите хотя бы одну группу')),
      );
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => InspectorScanScreen(
          room: _roomController.text.trim(),
          subject: _subjectController.text.trim(),
          course: _selectedCourse,
          groups: _selectedGroups.toList()..sort(),
          lesson: _selectedLesson,
          attendanceDate: _selectedDate,
        ),
      ),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupOptions = groupsForCourse(_selectedCourse);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Кабинет проверяющего'),
          bottom: const TabBar(tabs: [
            Tab(icon: Icon(Icons.nfc), text: 'Проверка'),
            Tab(icon: Icon(Icons.history), text: 'История'),
          ]),
          actions: [
            IconButton(
              onPressed: () => _logout(context),
              icon: const Icon(Icons.logout),
            )
          ],
        ),
        body: TabBarView(
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  TextField(
                    controller: _roomController,
                    decoration: const InputDecoration(
                      labelText: 'Номер аудитории',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _subjectController,
                    decoration: const InputDecoration(
                      labelText: 'Предмет',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickDate,
                        icon: const Icon(Icons.calendar_today),
                        label: Text(readableDate(_selectedDate)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DropdownButtonFormField(
                        value: _selectedLesson,
                        decoration: const InputDecoration(labelText: 'Пара'),
                        items: List.generate(10, (i) => (i + 1).toString())
                            .map((lesson) => DropdownMenuItem(
                                value: lesson, child: Text(lesson)))
                            .toList(),
                        onChanged: (v) => setState(() => _selectedLesson = v!),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  DropdownButtonFormField(
                    value: _selectedCourse,
                    decoration: const InputDecoration(labelText: 'Курс'),
                    items: ['1', '2', '3', '4']
                        .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: (v) => setState(() {
                      _selectedCourse = v!;
                      _selectedGroups = {
                        groupsForCourse(_selectedCourse).first
                      };
                    }),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Группы',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: groupOptions.map((group) {
                      final isSelected = _selectedGroups.contains(group);
                      return FilterChip(
                        label: Text(group),
                        selected: isSelected,
                        onSelected: (selected) => setState(() {
                          if (selected) {
                            _selectedGroups.add(group);
                          } else {
                            _selectedGroups.remove(group);
                          }
                        }),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 64),
                      backgroundColor: Colors.indigo,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _openScanner,
                    icon: const Icon(Icons.nfc),
                    label: const Text('ПЕРЕЙТИ К СКАНИРОВАНИЮ'),
                  ),
                  const SizedBox(height: 24),
                  StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance
                        .collection('attendance')
                        .where('date', isEqualTo: dateKey(_selectedDate))
                        .snapshots(),
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      final docs = snapshot.data!.docs
                          .where((doc) =>
                              doc['course'] == _selectedCourse &&
                              _selectedGroups.contains(doc['group']))
                          .toList()
                        ..sort(compareAttendanceByTimestampDesc);

                      if (docs.isEmpty) {
                        return const Text(
                            'Пока нет отметок по выбранным группам');
                      }

                      return ListView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: docs.length,
                        itemBuilder: (context, i) => ListTile(
                          leading: const Icon(Icons.person),
                          title: Text('${docs[i]['studentName']}'),
                          subtitle: Text(
                              'Предмет: ${docs[i]['subject'] ?? '-'} | Группа: ${docs[i]['group']} | Пара: ${docs[i]['lesson'] ?? '-'} | Аудитория: ${docs[i]['room']}'),
                          trailing: const Text('Был',
                              style: TextStyle(color: Colors.green)),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const InspectorHistoryTab(),
          ],
        ),
      ),
    );
  }
}

class InspectorHistoryTab extends StatefulWidget {
  const InspectorHistoryTab({super.key});

  @override
  State<InspectorHistoryTab> createState() => _InspectorHistoryTabState();
}

class _InspectorHistoryTabState extends State<InspectorHistoryTab> {
  DateTime _selectedDate = DateTime.now();

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedDateKey = dateKey(_selectedDate);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.calendar_today),
            label: Text(readableDate(_selectedDate)),
          ),
        ),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('attendance')
                .where('date', isEqualTo: selectedDateKey)
                .snapshots(),
            builder: (context, snapshot) {
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              final docs = snapshot.data!.docs.toList()
                ..sort(compareAttendanceByTimestampDesc);
              final courses = docs
                  .map((doc) => '${doc['course']}')
                  .toSet()
                  .toList()
                ..sort();

              if (courses.isEmpty) {
                return const Center(child: Text('За эту дату отметок нет'));
              }

              return ListView.builder(
                itemCount: courses.length,
                itemBuilder: (context, i) {
                  final course = courses[i];
                  final count =
                      docs.where((doc) => '${doc['course']}' == course).length;

                  return ListTile(
                    leading: const Icon(Icons.school),
                    title: Text('$course курс'),
                    subtitle: Text('Отметок: $count'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => CourseHistoryScreen(
                          date: _selectedDate,
                          course: course,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class CourseHistoryScreen extends StatelessWidget {
  const CourseHistoryScreen({
    super.key,
    required this.date,
    required this.course,
  });

  final DateTime date;
  final String course;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${readableDate(date)}, $course курс')),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('attendance')
            .where('date', isEqualTo: dateKey(date))
            .snapshots(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final docs = snapshot.data!.docs.toList()
            ..removeWhere((doc) => '${doc['course']}' != course)
            ..sort(compareAttendanceByTimestampDesc);
          final rooms = docs.map((doc) => '${doc['room']}').toSet().toList()
            ..sort();

          if (rooms.isEmpty) {
            return const Center(child: Text('Кабинетов за эту дату нет'));
          }

          return ListView.builder(
            itemCount: rooms.length,
            itemBuilder: (context, i) {
              final room = rooms[i];
              final count =
                  docs.where((doc) => '${doc['room']}' == room).length;

              return ListTile(
                leading: const Icon(Icons.meeting_room),
                title: Text('Кабинет $room'),
                subtitle: Text('Отметок: $count'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => RoomHistoryScreen(
                      date: date,
                      course: course,
                      room: room,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class RoomHistoryScreen extends StatelessWidget {
  const RoomHistoryScreen({
    super.key,
    required this.date,
    required this.course,
    required this.room,
  });

  final DateTime date;
  final String course;
  final String room;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: Text('${readableDate(date)}, $course курс, каб. $room')),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('attendance')
            .where('date', isEqualTo: dateKey(date))
            .snapshots(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final docs = snapshot.data!.docs.toList()
            ..removeWhere((doc) =>
                '${doc['course']}' != course || '${doc['room']}' != room)
            ..sort(compareAttendanceByTimestampDesc);

          if (docs.isEmpty) {
            return const Center(child: Text('В этом кабинете отметок нет'));
          }

          return ListView.builder(
            itemCount: docs.length,
            itemBuilder: (context, i) => ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: Text('${docs[i]['studentName']}'),
              subtitle: Text(
                  'Предмет: ${docs[i]['subject'] ?? '-'} | Группа: ${docs[i]['group']} | Пара: ${docs[i]['lesson'] ?? '-'}'),
            ),
          );
        },
      ),
    );
  }
}

class InspectorScanScreen extends StatefulWidget {
  const InspectorScanScreen({
    super.key,
    required this.room,
    required this.subject,
    required this.course,
    required this.groups,
    required this.lesson,
    required this.attendanceDate,
  });

  final String room;
  final String subject;
  final String course;
  final List<String> groups;
  final String lesson;
  final DateTime attendanceDate;

  @override
  State<InspectorScanScreen> createState() => _InspectorScanScreenState();
}

class _InspectorScanScreenState extends State<InspectorScanScreen> {
  bool _isScanning = false;
  bool _isProcessing = false;
  String _lastStatus = 'Нажмите старт и поднесите карту студента';

  Future<void> _startScanner() async {
    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона');
      return;
    }

    setState(() {
      _isScanning = true;
      _lastStatus = 'Сканер запущен. Поднесите карту...';
    });

    await stopNfcQuietly();
    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
        },
        onDiscovered: (tag) async {
          if (_isProcessing) return;
          _isProcessing = true;

          final cardId = extractNfcId(tag);
          if (cardId == null) {
            _showMessage('Не удалось прочитать карту');
            _isProcessing = false;
            return;
          }

          await _handleCard(cardId);
          await Future.delayed(const Duration(seconds: 2));
          if (mounted && _isScanning) {
            setState(() => _lastStatus = 'Готов к следующей карте');
          }
          _isProcessing = false;
        },
        onError: (e) async {
          if (mounted) {
            setState(() => _isScanning = false);
            _showMessage(userFacingNfcError(e));
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isScanning = false);
        _showMessage(userFacingNfcError(e));
      }
    }
  }

  Future<void> _stopScanner() async {
    await stopNfcQuietly();
    if (mounted) {
      setState(() {
        _isScanning = false;
        _lastStatus = 'Сканер остановлен';
      });
    }
  }

  Future<void> _handleCard(String cardId) async {
    try {
      final users = await FirebaseFirestore.instance
          .collection('users')
          .where('cardId', isEqualTo: cardId)
          .limit(1)
          .get();

      if (users.docs.isEmpty) {
        HapticFeedback.vibrate();
        if (mounted) {
          setState(() => _lastStatus = 'Карта не найдена: $cardId');
          await _showRegisterStudentDialog(cardId);
        }
        return;
      }

      final student = users.docs.first;
      final studentGroup = student.data()['group'] as String?;
      if (studentGroup != null && !widget.groups.contains(studentGroup)) {
        HapticFeedback.vibrate();
        if (mounted) {
          setState(() => _lastStatus =
              'Студент из другой группы: ${student.data()['fio']} ($studentGroup)');
          _showMessage('Студент из другой группы: $studentGroup');
        }
        return;
      }

      await _markAttendance(student.id, student.data());
    } catch (e) {
      _showMessage('Ошибка сканирования: $e');
    }
  }

  Future<void> _markAttendance(
      String studentId, Map<String, dynamic> data) async {
    final fio = data['fio'] as String? ?? 'Студент';
    final group = data['group'] as String? ?? widget.groups.first;

    await FirebaseFirestore.instance.collection('attendance').add({
      'studentName': fio,
      'studentId': studentId,
      'room': widget.room,
      'subject': widget.subject,
      'course': widget.course,
      'group': group,
      'lesson': widget.lesson,
      'date': dateKey(widget.attendanceDate),
      'timestamp': FieldValue.serverTimestamp(),
    });

    HapticFeedback.heavyImpact();
    if (mounted) {
      setState(() => _lastStatus = 'Отмечен: $fio');
      _showMessage('Отмечен: $fio', backgroundColor: Colors.green);
    }
  }

  Future<void> _showRegisterStudentDialog(String cardId) async {
    final fioController = TextEditingController();
    String course = widget.course;
    String group = widget.groups.first;

    final created = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Новая карта'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: fioController,
                      decoration: const InputDecoration(labelText: 'ФИО'),
                    ),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                        child: DropdownButtonFormField(
                          value: course,
                          decoration: const InputDecoration(labelText: 'Курс'),
                          items: [widget.course]
                              .map((c) =>
                                  DropdownMenuItem(value: c, child: Text(c)))
                              .toList(),
                          onChanged: null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField(
                          value: group,
                          decoration:
                              const InputDecoration(labelText: 'Группа'),
                          items: widget.groups
                              .map((g) =>
                                  DropdownMenuItem(value: g, child: Text(g)))
                              .toList(),
                          onChanged: (v) => setDialogState(() => group = v!),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Отмена'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Зарегистрировать'),
                ),
              ],
            );
          },
        );
      },
    );

    if (created != true || fioController.text.trim().isEmpty) return;

    final userRef = FirebaseFirestore.instance.collection('users').doc();
    final studentData = {
      'fio': fioController.text.trim(),
      'role': 'Студент',
      'cardId': cardId,
      'email': null,
      'course': course,
      'group': group,
      'createdBy': FirebaseAuth.instance.currentUser?.uid,
      'createdAt': FieldValue.serverTimestamp(),
    };

    await userRef.set(studentData);
    await saveCardLogin(cardId, userRef.id, 'Студент');
    await _markAttendance(userRef.id, studentData);
  }

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  void dispose() {
    stopNfcQuietly();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
            '${readableDate(widget.attendanceDate)}, ${widget.lesson} пара'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.meeting_room),
              title: Text('${widget.subject} | Аудитория: ${widget.room}'),
              subtitle: Text(
                  '${widget.course} курс: ${widget.groups.join(', ')}\n$_lastStatus'),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 80),
                backgroundColor: _isScanning ? Colors.red : Colors.indigo,
                foregroundColor: Colors.white,
              ),
              onPressed: _isScanning ? _stopScanner : _startScanner,
              icon: Icon(_isScanning ? Icons.stop : Icons.play_arrow),
              label: Text(
                  _isScanning ? 'ОСТАНОВИТЬ СКАНЕР' : 'НАЧАТЬ СКАНИРОВАНИЕ'),
            ),
            const SizedBox(height: 20),
            Expanded(
              child: StreamBuilder<QuerySnapshot>(
                stream: FirebaseFirestore.instance
                    .collection('attendance')
                    .where('date', isEqualTo: dateKey(widget.attendanceDate))
                    .snapshots(),
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  final docs = snapshot.data!.docs
                      .where((doc) =>
                          doc['course'] == widget.course &&
                          widget.groups.contains(doc['group']))
                      .toList()
                    ..sort(compareAttendanceByTimestampDesc);

                  if (docs.isEmpty) {
                    return const Center(child: Text('Еще никто не отмечен'));
                  }

                  return ListView.builder(
                    itemCount: docs.length,
                    itemBuilder: (context, i) => ListTile(
                      leading:
                          const Icon(Icons.check_circle, color: Colors.green),
                      title: Text('${docs[i]['studentName']}'),
                      subtitle: Text(
                          'Предмет: ${docs[i]['subject'] ?? '-'} | Группа: ${docs[i]['group']} | Пара: ${docs[i]['lesson'] ?? '-'} | Аудитория: ${docs[i]['room']}'),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
