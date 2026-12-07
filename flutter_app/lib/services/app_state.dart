import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';

/// Estado compartido entre pestañas (trabajos, filtros, perfil, feed) + tiempo real.
class AppState extends ChangeNotifier {
  AppState._();
  static final AppState instance = AppState._();

  List<Map<String, dynamic>> jobs = [];
  List<Map<String, dynamic>> filters = [];
  Map<String, dynamic>? profile;
  bool loadingJobs = false;
  String? jobsError;
  String? filtersError;

  /// Feed cronológico de todos los usuarios.
  List<Map<String, dynamic>> posts = [];
  bool loadingFeed = false;
  bool feedHasMore = true;
  String? feedError;

  /// Mis publicaciones (grid del perfil).
  List<Map<String, dynamic>> myPosts = [];

  /// Ids de los usuarios que sigo (el Inicio muestra sus publicaciones y las mías).
  Set<String> followingIds = {};
  List<Map<String, dynamic>> followingUsers = [];

  /// Se activa si el refresh token también expiró: la UI vuelve al login.
  bool sessionExpired = false;

  /// true mientras la conexión de tiempo real (SSE) está abierta.
  bool live = false;

  /// Avisa a pantallas abiertas (p. ej. comentarios) de eventos en tiempo real.
  final StreamController<Map<String, dynamic>> _events = StreamController.broadcast();
  Stream<Map<String, dynamic>> get events => _events.stream;

  StreamSubscription? _sseSub;
  Timer? _reconnect;
  int _retry = 0;
  bool _sseWanted = false;

  void _check(ApiError e) {
    if (e.code == 'SESSION_EXPIRED') sessionExpired = true;
  }

  String? get myId => profile?['id'] as String?;
  List<Map<String, dynamic>> get completed => jobs.where((j) => j['status'] == 'COMPLETED').toList();
  int get failedCount => jobs.where((j) => j['status'] == 'FAILED').length;

  /// job_id -> post publicado (para saber si un resultado ya se publicó).
  Set<String> get publishedJobIds => myPosts.map((p) => '${p['job_id']}').toSet();

  String get displayName {
    final n = profile?['display_name'] as String?;
    if (n != null && n.trim().isNotEmpty) return n;
    return (ApiClient.instance.email ?? 'usuario').split('@').first;
  }

  Future<void> refreshJobs() async {
    if (loadingJobs) return;
    loadingJobs = true;
    jobsError = null;
    notifyListeners();
    try {
      jobs = (await ApiClient.instance.jobs()).cast<Map<String, dynamic>>();
    } on ApiError catch (e) {
      _check(e);
      jobsError = e.detail;
    } finally {
      loadingJobs = false;
      notifyListeners();
    }
  }

  Future<void> loadFilters() async {
    try {
      filters = (await ApiClient.instance.filters()).cast<Map<String, dynamic>>();
      filtersError = null;
    } on ApiError catch (e) {
      _check(e);
      filtersError = e.detail;
    }
    notifyListeners();
  }

  Future<void> loadProfile() async {
    try {
      profile = await ApiClient.instance.me();
    } on ApiError catch (e) {
      _check(e); // el perfil es opcional para la UI
    }
    notifyListeners();
  }

  /// Recarga el feed desde el inicio, o trae la siguiente página si [more].
  Future<void> loadFeed({bool more = false}) async {
    if (loadingFeed || (more && !feedHasMore)) return;
    loadingFeed = true;
    feedError = null;
    notifyListeners();
    try {
      final before = more && posts.isNotEmpty ? posts.last['created_at'] as String? : null;
      final page = (await ApiClient.instance.feed(before: before, scope: 'following')).cast<Map<String, dynamic>>();
      posts = more ? [...posts, ...page] : page;
      feedHasMore = page.length >= 20;
    } on ApiError catch (e) {
      _check(e);
      feedError = e.detail;
    } finally {
      loadingFeed = false;
      notifyListeners();
    }
  }

  Future<void> loadMyPosts() async {
    final id = myId;
    if (id == null) return;
    try {
      myPosts = (await ApiClient.instance.feed(userId: id, limit: 50)).cast<Map<String, dynamic>>();
      notifyListeners();
    } on ApiError catch (e) {
      _check(e);
    }
  }

  Future<void> loadFollowing() async {
    final id = myId;
    if (id == null) return;
    try {
      final l = (await ApiClient.instance.connections(id, followers: false)).cast<Map<String, dynamic>>();
      followingUsers = l;
      followingIds = {for (final u in l) '${u['id']}'};
      notifyListeners();
    } on ApiError catch (e) {
      _check(e);
    }
  }

  Future<void> loadAll() async {
    await Future.wait([refreshJobs(), loadFilters(), loadProfile(), loadFeed()]);
    await Future.wait([loadMyPosts(), loadFollowing()]);
    startLive();
  }

  /// Seguir / dejar de seguir (optimista). Devuelve el nuevo número de seguidores de ese usuario.
  Future<num?> follow(String userId, bool on) async {
    final before = Set.of(followingIds);
    followingIds = on ? {...followingIds, userId} : (Set.of(followingIds)..remove(userId));
    _bumpMe('following_count', on ? 1 : -1);
    notifyListeners();
    try {
      final r = await ApiClient.instance.setFollow(userId, on);
      loadFeed(); // el Inicio cambia: aparecen o desaparecen sus publicaciones
      loadFollowing();
      return r['followers_count'] as num?;
    } on ApiError {
      followingIds = before;
      _bumpMe('following_count', on ? -1 : 1);
      notifyListeners();
      rethrow;
    }
  }

  void _bumpMe(String key, int d) {
    if (profile == null) return;
    profile = {...profile!, key: (((profile![key] as num?) ?? 0) + d).clamp(0, 1 << 30)};
  }

  /// Refleja en mi perfil un cambio hecho en "Editar perfil".
  void setProfile(Map<String, dynamic> p) {
    profile = {...?profile, ...p};
    notifyListeners();
  }

  // ---------- acciones sociales ----------

  Future<Map<String, dynamic>> publish(String jobId, String caption) async {
    final p = await ApiClient.instance.createPost(jobId, caption);
    _upsert(p);
    _bumpMe('posts_count', 1);
    return p;
  }

  Future<void> editCaption(String id, String caption) async {
    final p = await ApiClient.instance.updatePost(id, caption);
    _replace(id, (_) => p);
  }

  Future<void> deletePost(String id) async {
    await ApiClient.instance.deletePost(id);
    _remove(id);
    _bumpMe('posts_count', -1);
  }

  /// Like optimista: se refleja al instante y se corrige con la respuesta del servidor.
  Future<void> toggleLike(Map<String, dynamic> post) async {
    final id = '${post['id']}';
    final on = post['liked_by_me'] != true;
    _replace(id, (p) => {...p, 'liked_by_me': on, 'like_count': ((p['like_count'] as num?) ?? 0) + (on ? 1 : -1)});
    try {
      final r = await ApiClient.instance.setLike(id, on);
      _replace(id, (p) => {...p, 'liked_by_me': r['liked'], 'like_count': r['like_count']});
    } on ApiError {
      _replace(id, (p) => {...p, 'liked_by_me': !on, 'like_count': ((p['like_count'] as num?) ?? 0) + (on ? -1 : 1)});
      rethrow;
    }
  }

  // ---------- tiempo real (SSE) ----------

  void startLive() {
    _sseWanted = true;
    if (_sseSub != null) return;
    _sseSub = ApiClient.instance.events().listen(
      (e) {
        if (!live) {
          live = true;
          _retry = 0;
          notifyListeners();
        }
        _onEvent(e);
      },
      onError: (Object e) async {
        if (e is ApiError && e.status == 401) {
          if (!await ApiClient.instance.refreshSession()) {
            sessionExpired = true;
            notifyListeners();
            return;
          }
        }
        _scheduleReconnect();
      },
      onDone: _scheduleReconnect,
      cancelOnError: true,
    );
  }

  void _scheduleReconnect() {
    _sseSub = null;
    if (live) {
      live = false;
      notifyListeners();
    }
    if (!_sseWanted) return;
    _retry = (_retry + 1).clamp(1, 6);
    _reconnect?.cancel();
    _reconnect = Timer(Duration(seconds: 1 << _retry), () {
      if (_sseWanted) {
        // Al reconectar se recarga el feed para no perder eventos ocurridos sin conexión.
        loadFeed();
        startLive();
      }
    });
  }

  void stopLive() {
    _sseWanted = false;
    _reconnect?.cancel();
    _sseSub?.cancel();
    _sseSub = null;
    live = false;
  }

  Future<void> _onEvent(Map<String, dynamic> e) async {
    final id = '${e['post_id']}';
    switch (e['type']) {
      case 'like':
        _replace(id, (p) => {
              ...p,
              'like_count': e['like_count'],
              if (e['user_id'] == myId) 'liked_by_me': e['liked'],
            });
      case 'comment_created':
        _replace(id, (p) => {...p, 'comment_count': ((p['comment_count'] as num?) ?? 0) + 1});
      case 'comment_deleted':
        _replace(id, (p) => {...p, 'comment_count': (((p['comment_count'] as num?) ?? 1) - 1).clamp(0, 1 << 30)});
      case 'post_updated':
        _replace(id, (p) => {...p, 'caption': e['caption']});
      case 'post_deleted':
        _remove(id);
      case 'follow':
        if (e['following_id'] == myId) {
          profile = {...?profile, 'followers_count': e['followers_count']};
          notifyListeners();
        }
      case 'post_created':
        // Solo entra al Inicio si es mía o de alguien que sigo.
        final author = '${e['user_id']}';
        if ((author == myId || followingIds.contains(author)) && !posts.any((p) => '${p['id']}' == id)) {
          try {
            _upsert(await ApiClient.instance.post(id));
          } on ApiError catch (_) {}
        }
    }
    _events.add(e);
  }

  void _upsert(Map<String, dynamic> p) {
    final id = '${p['id']}';
    if (posts.any((x) => '${x['id']}' == id)) {
      _replace(id, (_) => p);
      return;
    }
    posts = [p, ...posts];
    if (p['is_mine'] == true || p['user_id'] == myId) myPosts = [p, ...myPosts];
    notifyListeners();
  }

  void _replace(String id, Map<String, dynamic> Function(Map<String, dynamic>) f) {
    List<Map<String, dynamic>> apply(List<Map<String, dynamic>> l) =>
        [for (final p in l) '${p['id']}' == id ? f(p) : p];
    posts = apply(posts);
    myPosts = apply(myPosts);
    notifyListeners();
  }

  void _remove(String id) {
    posts = posts.where((p) => '${p['id']}' != id).toList();
    myPosts = myPosts.where((p) => '${p['id']}' != id).toList();
    notifyListeners();
  }

  void reset() {
    stopLive();
    jobs = [];
    filters = [];
    profile = null;
    posts = [];
    myPosts = [];
    followingIds = {};
    followingUsers = [];
    feedHasMore = true;
    jobsError = null;
    filtersError = null;
    feedError = null;
    sessionExpired = false;
    notifyListeners();
  }
}
