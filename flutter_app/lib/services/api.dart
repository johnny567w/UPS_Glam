import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// URL por defecto del backend (dominio propio vía túnel de Cloudflare). Se puede cambiar en Ajustes sin recompilar.
const String defaultApiUrl = 'https://upsglam.unrealsunset.win';

class ApiError implements Exception {
  final int status;
  final String code;
  final String detail;
  ApiError(this.status, this.code, this.detail);
  @override
  String toString() => detail;
}

class ApiClient {
  ApiClient._();
  static final ApiClient instance = ApiClient._();

  late SharedPreferences _prefs;
  String baseUrl = defaultApiUrl;
  String? _access;
  String? _refresh;
  String? email;

  bool get loggedIn => _access != null;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    baseUrl = _prefs.getString('api_url') ?? defaultApiUrl;
    _access = _prefs.getString('access_token');
    _refresh = _prefs.getString('refresh_token');
    email = _prefs.getString('email');
  }

  Future<void> setBaseUrl(String url) async {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    baseUrl = u;
    await _prefs.setString('api_url', u);
  }

  Future<void> _saveSession(Map<String, dynamic> s) async {
    _access = s['access_token'] as String?;
    _refresh = s['refresh_token'] as String?;
    email = (s['user'] as Map?)?['email'] as String?;
    if (_access != null) await _prefs.setString('access_token', _access!);
    if (_refresh != null) await _prefs.setString('refresh_token', _refresh!);
    if (email != null) await _prefs.setString('email', email!);
  }

  Future<void> _clearSession() async {
    _access = null;
    _refresh = null;
    email = null;
    await _prefs.remove('access_token');
    await _prefs.remove('refresh_token');
    await _prefs.remove('email');
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, dynamic> _decode(http.Response r) {
    final body = utf8.decode(r.bodyBytes);
    dynamic json;
    try {
      json = body.isEmpty ? {} : jsonDecode(body);
    } catch (_) {
      json = {};
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      return json is Map<String, dynamic> ? json : {'data': json};
    }
    final m = json is Map ? json : {};
    throw ApiError(r.statusCode, (m['error'] ?? 'HTTP_${r.statusCode}').toString(),
        (m['detail'] ?? m['message'] ?? 'Error ${r.statusCode}').toString());
  }

  /// Envía con el token; si responde 401 intenta refrescar la sesión una vez.
  Future<http.Response> _authed(Future<http.Response> Function(Map<String, String> h) send) async {
    Future<http.Response> go() => send({'Authorization': 'Bearer ${_access ?? ''}'});
    var r = await go().timeout(const Duration(seconds: 90));
    if (r.statusCode == 401 && _refresh != null) {
      try {
        final rr = await http
            .post(_uri('/api/auth/refresh'),
                headers: {'Content-Type': 'application/json'}, body: jsonEncode({'refreshToken': _refresh}))
            .timeout(const Duration(seconds: 20));
        await _saveSession(_decode(rr));
        r = await go().timeout(const Duration(seconds: 90));
      } catch (_) {
        await _clearSession();
        throw ApiError(401, 'SESSION_EXPIRED', 'Sesión expirada, inicia sesión de nuevo');
      }
    }
    return r;
  }

  Future<T> _guard<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on ApiError {
      rethrow;
    } on TimeoutException {
      throw ApiError(0, 'TIMEOUT', 'Sin respuesta de $baseUrl. Revisa tu conexión a Internet y la URL en Ajustes.');
    } on http.ClientException catch (e) {
      throw ApiError(0, 'NETWORK', 'No se pudo conectar con $baseUrl: ${e.message}');
    } catch (e) {
      throw ApiError(0, 'NETWORK', 'Error de red: $e');
    }
  }

  // ---------- auth ----------
  Future<String?> register(String email, String password, String name) => _guard(() async {
        final r = await http.post(_uri('/api/auth/register'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email, 'password': password, 'displayName': name}))
            .timeout(const Duration(seconds: 25));
        final j = _decode(r);
        if (j['access_token'] != null) {
          await _saveSession(j);
          return null;
        }
        return (j['message'] ?? 'Registro creado').toString();
      });

  Future<void> login(String email, String password) => _guard(() async {
        final r = await http.post(_uri('/api/auth/login'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email, 'password': password}))
            .timeout(const Duration(seconds: 25));
        await _saveSession(_decode(r));
      });

  Future<void> logout() async {
    try {
      await _authed((h) => http.post(_uri('/api/auth/logout'), headers: h));
    } catch (_) {}
    await _clearSession();
  }

  // ---------- datos ----------
  Future<List<dynamic>> filters() => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/filters'), headers: h));
        return (_decode(r)['data'] as List?) ?? [];
      });

  Future<Map<String, dynamic>> process(Uint8List bytes, String filename, String filter, Map<String, num> params) =>
      _guard(() async {
        final r = await _authed((h) async {
          final req = http.MultipartRequest('POST', _uri('/api/jobs'))
            ..headers.addAll(h)
            ..fields['filter'] = filter
            ..fields['params'] = jsonEncode(params)
            ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
          return http.Response.fromStream(await req.send());
        });
        return _decode(r);
      });

  Future<Map<String, dynamic>> me() => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/me'), headers: h));
        return _decode(r);
      });

  Future<List<dynamic>> jobs() => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/jobs?limit=50'), headers: h));
        return (_decode(r)['data'] as List?) ?? [];
      });

  /// Detalle de un trabajo propio (incluye URL firmada temporal de la imagen original).
  Future<Map<String, dynamic>> job(String id) => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/jobs/$id'), headers: h));
        return _decode(r);
      });

  Future<Map<String, dynamic>> updateProfile({String? displayName, String? username, String? bio}) => _guard(() async {
        final r = await _authed((h) => http.put(_uri('/api/me'),
            headers: {...h, 'Content-Type': 'application/json'},
            body: jsonEncode({'displayName': ?displayName, 'username': ?username, 'bio': ?bio})));
        return _decode(r);
      });

  Future<Map<String, dynamic>> uploadAvatar(Uint8List bytes, String filename) => _guard(() async {
        final r = await _authed((h) async {
          final req = http.MultipartRequest('POST', _uri('/api/me/avatar'))
            ..headers.addAll(h)
            ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
          return http.Response.fromStream(await req.send());
        });
        return _decode(r);
      });

  // ---------- usuarios / seguidores ----------
  Future<List<dynamic>> searchUsers(String q) => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/users').replace(queryParameters: {'q': q}), headers: h));
        return (_decode(r)['data'] as List?) ?? [];
      });

  Future<Map<String, dynamic>> user(String id) => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/users/$id'), headers: h));
        return _decode(r);
      });

  Future<Map<String, dynamic>> setFollow(String id, bool on) => _guard(() async {
        final r = await _authed((h) => on
            ? http.post(_uri('/api/users/$id/follow'), headers: h)
            : http.delete(_uri('/api/users/$id/follow'), headers: h));
        return _decode(r);
      });

  Future<List<dynamic>> connections(String id, {required bool followers}) => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/users/$id/${followers ? 'followers' : 'following'}'), headers: h));
        return (_decode(r)['data'] as List?) ?? [];
      });

  // ---------- social ----------
  Future<List<dynamic>> feed({String? before, String? userId, String scope = 'all', int limit = 20}) => _guard(() async {
        final q = {'limit': '$limit', 'before': ?before, 'userId': ?userId, 'scope': scope};
        final r = await _authed((h) => http.get(_uri('/api/feed').replace(queryParameters: q), headers: h));
        return (_decode(r)['data'] as List?) ?? [];
      });

  Future<Map<String, dynamic>> post(String id) => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/posts/$id'), headers: h));
        return _decode(r);
      });

  Future<Map<String, dynamic>> createPost(String jobId, String caption) => _guard(() async {
        final r = await _authed((h) => http.post(_uri('/api/posts'),
            headers: {...h, 'Content-Type': 'application/json'}, body: jsonEncode({'jobId': jobId, 'caption': caption})));
        return _decode(r);
      });

  Future<Map<String, dynamic>> updatePost(String id, String caption) => _guard(() async {
        final r = await _authed((h) => http.put(_uri('/api/posts/$id'),
            headers: {...h, 'Content-Type': 'application/json'}, body: jsonEncode({'caption': caption})));
        return _decode(r);
      });

  Future<void> deletePost(String id) => _guard(() async {
        _decode(await _authed((h) => http.delete(_uri('/api/posts/$id'), headers: h)));
      });

  Future<Map<String, dynamic>> setLike(String postId, bool on) => _guard(() async {
        final r = await _authed((h) => on
            ? http.post(_uri('/api/posts/$postId/like'), headers: h)
            : http.delete(_uri('/api/posts/$postId/like'), headers: h));
        return _decode(r);
      });

  Future<List<dynamic>> comments(String postId) => _guard(() async {
        final r = await _authed((h) => http.get(_uri('/api/posts/$postId/comments'), headers: h));
        return (_decode(r)['data'] as List?) ?? [];
      });

  Future<Map<String, dynamic>> addComment(String postId, String content) => _guard(() async {
        final r = await _authed((h) => http.post(_uri('/api/posts/$postId/comments'),
            headers: {...h, 'Content-Type': 'application/json'}, body: jsonEncode({'content': content})));
        return _decode(r);
      });

  Future<void> deleteComment(String id) => _guard(() async {
        _decode(await _authed((h) => http.delete(_uri('/api/comments/$id'), headers: h)));
      });

  /// Descarga bytes de una URL pública (para guardar el resultado en la galería).
  Future<Uint8List> download(String url) => _guard(() async {
        final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 60));
        if (r.statusCode != 200) throw ApiError(r.statusCode, 'DOWNLOAD_FAILED', 'No se pudo descargar la imagen');
        return r.bodyBytes;
      });

  /// Tiempo real: abre el stream SSE del backend y emite cada evento como mapa.
  /// Termina cuando la conexión se cierra; quien escucha se encarga de reconectar.
  Stream<Map<String, dynamic>> events() async* {
    final client = http.Client();
    try {
      final req = http.Request('GET', _uri('/api/events'))
        ..headers['Authorization'] = 'Bearer ${_access ?? ''}'
        ..headers['Accept'] = 'text/event-stream';
      final res = await client.send(req).timeout(const Duration(seconds: 20));
      if (res.statusCode == 401) throw ApiError(401, 'UNAUTHORIZED', 'Token vencido');
      if (res.statusCode != 200) throw ApiError(res.statusCode, 'SSE_ERROR', 'Error ${res.statusCode}');
      final data = StringBuffer();
      await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.startsWith('data:')) {
          data.write(line.substring(5).trimLeft());
        } else if (line.isEmpty && data.isNotEmpty) {
          try {
            final j = jsonDecode(data.toString());
            if (j is Map<String, dynamic>) yield j;
          } catch (_) {}
          data.clear();
        }
      }
    } finally {
      client.close();
    }
  }

  /// Fuerza la renovación del token (lo usa el stream SSE cuando recibe 401).
  Future<bool> refreshSession() async {
    if (_refresh == null) return false;
    try {
      final rr = await http
          .post(_uri('/api/auth/refresh'),
              headers: {'Content-Type': 'application/json'}, body: jsonEncode({'refreshToken': _refresh}))
          .timeout(const Duration(seconds: 20));
      await _saveSession(_decode(rr));
      return true;
    } catch (_) {
      return false;
    }
  }
}
