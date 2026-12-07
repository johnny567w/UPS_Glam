import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../social.dart';
import '../widgets.dart';

/// Abre el perfil de un usuario (el propio también, en modo solo lectura de la pestaña Perfil).
void openProfile(BuildContext context, String? userId) {
  if (userId == null) return;
  Navigator.push(context, MaterialPageRoute(builder: (_) => UserProfileScreen(userId: userId)));
}

/// Botón Seguir / Siguiendo, sincronizado con el estado global.
class FollowButton extends StatefulWidget {
  final String userId;
  final bool compact;
  final void Function(num? followers)? onChanged;
  const FollowButton({super.key, required this.userId, this.compact = false, this.onChanged});

  @override
  State<FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends State<FollowButton> {
  bool _busy = false;

  Future<void> _toggle(bool following) async {
    if (_busy) return;
    if (following) {
      final ok = await showModalBottomSheet<bool>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 16),
            const Text('¿Dejar de seguir?', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            ListTile(
              title: const Text('Dejar de seguir', textAlign: TextAlign.center, style: TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
              onTap: () => Navigator.pop(ctx, true),
            ),
            ListTile(title: const Text('Cancelar', textAlign: TextAlign.center), onTap: () => Navigator.pop(ctx, false)),
          ]),
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      final n = await AppState.instance.follow(widget.userId, !following);
      widget.onChanged?.call(n);
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppState.instance,
      builder: (context, _) {
        if (widget.userId == AppState.instance.myId) return const SizedBox.shrink();
        final following = AppState.instance.followingIds.contains(widget.userId);
        final style = following
            ? FilledButton.styleFrom(backgroundColor: const Color(0xFFEFEFEF), foregroundColor: Colors.black)
            : FilledButton.styleFrom(backgroundColor: igBlue, foregroundColor: Colors.white);
        final size = widget.compact ? const Size(96, 32) : const Size.fromHeight(36);
        return FilledButton(
          style: style.copyWith(
            minimumSize: WidgetStatePropertyAll(size),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
          ),
          onPressed: _busy ? null : () => _toggle(following),
          child: Text(following ? 'Siguiendo' : 'Seguir', style: const TextStyle(fontWeight: FontWeight.w600)),
        );
      },
    );
  }
}

/// Fila de usuario: avatar, nombre, @usuario y botón Seguir.
class UserTile extends StatelessWidget {
  final Map<String, dynamic> user;
  const UserTile({super.key, required this.user});

  @override
  Widget build(BuildContext context) {
    final username = user['username'] as String?;
    final bio = user['bio'] as String?;
    return ListTile(
      onTap: () => openProfile(context, user['id'] as String?),
      leading: LetterAvatar.of(user, size: 48),
      title: Text(displayNameOf(user), style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        username != null && username.isNotEmpty ? '@$username' : (bio ?? ''),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: igGrey),
      ),
      trailing: FollowButton(userId: '${user['id']}', compact: true),
    );
  }
}

/// Cabecera de perfil estilo Instagram: avatar, contadores, nombre, @usuario y biografía.
class ProfileHeader extends StatelessWidget {
  final Map<String, dynamic> user;
  final Widget actions;
  const ProfileHeader({super.key, required this.user, required this.actions});

  @override
  Widget build(BuildContext context) {
    final id = '${user['id']}';
    Widget stat(dynamic n, String label, [VoidCallback? onTap]) => Expanded(
          child: InkWell(
            onTap: onTap,
            child: Column(children: [
              Text('${n ?? 0}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              Text(label, style: const TextStyle(fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling),
            ]),
          ),
        );
    final username = user['username'] as String?;
    final bio = user['bio'] as String?;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          LetterAvatar.of(user, size: 86, ring: true),
          const SizedBox(width: 8),
          stat(user['posts_count'], 'Publicaciones'),
          stat(user['followers_count'], 'Seguidores', () => _list(context, id, true)),
          stat(user['following_count'], 'Seguidos', () => _list(context, id, false)),
        ]),
        const SizedBox(height: 10),
        Text(displayNameOf(user), style: const TextStyle(fontWeight: FontWeight.w700)),
        if (username != null && username.isNotEmpty) Text('@$username', style: const TextStyle(color: igGrey)),
        if (bio != null && bio.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(bio)),
        const SizedBox(height: 12),
        actions,
      ]),
    );
  }

  void _list(BuildContext context, String id, bool followers) => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => FollowListScreen(userId: id, followers: followers, title: displayNameOf(user))),
      );
}

/// Grid 3 columnas de publicaciones.
class PostGrid extends StatelessWidget {
  final List<Map<String, dynamic>> posts;
  const PostGrid({super.key, required this.posts});

  @override
  Widget build(BuildContext context) {
    return SliverGrid.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
      itemCount: posts.length,
      itemBuilder: (_, i) {
        final p = posts[i];
        final url = p['result_url'] as String?;
        return GestureDetector(
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: p))),
          child: url == null
              ? Container(color: const Color(0xFFEFEFEF))
              : Image.network(url, fit: BoxFit.cover, cacheWidth: 400,
                  errorBuilder: (_, _, _) => Container(color: const Color(0xFFEFEFEF), child: const Icon(Icons.broken_image))),
        );
      },
    );
  }
}

/// Una publicación sola. Usa la copia del estado global si existe (para likes en tiempo real).
class PostDetailScreen extends StatelessWidget {
  final Map<String, dynamic> post;
  const PostDetailScreen({super.key, required this.post});

  @override
  Widget build(BuildContext context) {
    final id = '${post['id']}';
    return Scaffold(
      appBar: AppBar(title: const Text('Publicación', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
      body: ListenableBuilder(
        listenable: AppState.instance,
        builder: (context, _) {
          final s = AppState.instance;
          final live = [...s.myPosts, ...s.posts].where((x) => '${x['id']}' == id).firstOrNull;
          final deleted = live == null && post['is_mine'] == true && s.myPosts.isNotEmpty;
          if (deleted) return const Center(child: Text('Publicación eliminada', style: TextStyle(color: igGrey)));
          return ListView(children: [PostCard(post: live ?? post)]);
        },
      ),
    );
  }
}

/// Perfil de otro usuario (o el propio si se abre desde un enlace).
class UserProfileScreen extends StatefulWidget {
  final String userId;
  const UserProfileScreen({super.key, required this.userId});

  @override
  State<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends State<UserProfileScreen> {
  Map<String, dynamic>? _user;
  List<Map<String, dynamic>> _posts = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([
        ApiClient.instance.user(widget.userId),
        ApiClient.instance.feed(userId: widget.userId, limit: 50),
      ]);
      if (!mounted) return;
      setState(() {
        _user = r[0] as Map<String, dynamic>;
        _posts = (r[1] as List).cast<Map<String, dynamic>>();
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = _user;
    final username = u?['username'] as String?;
    return Scaffold(
      appBar: AppBar(
        title: Text(u == null ? '' : (username != null && username.isNotEmpty ? username : displayNameOf(u)),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
      ),
      body: u == null
          ? Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!, textAlign: TextAlign.center))
          : RefreshIndicator(
              onRefresh: _load,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: ProfileHeader(
                      user: u,
                      actions: u['is_me'] == true
                          ? const SizedBox.shrink()
                          : FollowButton(
                              userId: widget.userId,
                              onChanged: (n) => setState(() => _user = {...u, 'followers_count': n ?? u['followers_count']}),
                            ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: Divider()),
                  if (_posts.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.photo_camera_outlined, size: 56),
                          SizedBox(height: 8),
                          Text('Aún no hay publicaciones', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w300)),
                        ]),
                      ),
                    )
                  else
                    PostGrid(posts: _posts),
                ],
              ),
            ),
    );
  }
}

/// Lista de seguidores o seguidos.
class FollowListScreen extends StatefulWidget {
  final String userId;
  final bool followers;
  final String title;
  const FollowListScreen({super.key, required this.userId, required this.followers, required this.title});

  @override
  State<FollowListScreen> createState() => _FollowListScreenState();
}

class _FollowListScreenState extends State<FollowListScreen> {
  List<Map<String, dynamic>>? _users;
  String? _error;

  @override
  void initState() {
    super.initState();
    ApiClient.instance.connections(widget.userId, followers: widget.followers).then((l) {
      if (mounted) setState(() => _users = l.cast<Map<String, dynamic>>());
    }).catchError((Object e) {
      if (mounted) setState(() => _error = e is ApiError ? friendlyError(e) : '$e');
    });
  }

  @override
  Widget build(BuildContext context) {
    final u = _users;
    return Scaffold(
      appBar: AppBar(title: Text(widget.followers ? 'Seguidores' : 'Seguidos', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
      body: u == null
          ? Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!))
          : u.isEmpty
              ? Center(
                  child: Text(widget.followers ? 'Todavía no tiene seguidores' : 'Todavía no sigue a nadie',
                      style: const TextStyle(color: igGrey)),
                )
              : ListView(children: [for (final x in u) UserTile(user: x)]),
    );
  }
}

/// Editar perfil: foto, nombre, usuario y biografía.
class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({super.key});

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  late final Map<String, dynamic> _p = Map.of(AppState.instance.profile ?? {});
  late final _name = TextEditingController(text: displayNameOf(_p) == 'usuario' ? '' : '${_p['display_name'] ?? ''}');
  late final _user = TextEditingController(text: '${_p['username'] ?? ''}');
  late final _bio = TextEditingController(text: '${_p['bio'] ?? ''}');
  bool _saving = false;
  bool _uploading = false;

  @override
  void dispose() {
    _name.dispose();
    _user.dispose();
    _bio.dispose();
    super.dispose();
  }

  Future<void> _changePhoto() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 800, maxHeight: 800, imageQuality: 85);
    if (x == null) return;
    setState(() => _uploading = true);
    try {
      final p = await ApiClient.instance.uploadAvatar(await x.readAsBytes(), x.name);
      AppState.instance.setProfile(p);
      if (mounted) setState(() => _p['avatar_url'] = p['avatar_url']);
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final p = await ApiClient.instance.updateProfile(
        displayName: _name.text.trim().isEmpty ? null : _name.text.trim(),
        username: _user.text.trim(),
        bio: _bio.text.trim(),
      );
      AppState.instance.setProfile(p);
      AppState.instance.loadFeed();
      AppState.instance.loadMyPosts();
      if (mounted) Navigator.pop(context);
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration dec(String label, {String? prefix, String? helper}) =>
        InputDecoration(labelText: label, prefixText: prefix, helperText: helper, border: const UnderlineInputBorder());
    return Scaffold(
      appBar: AppBar(
        title: const Text('Editar perfil', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Listo', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: igBlue)),
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Center(
          child: Stack(alignment: Alignment.center, children: [
            LetterAvatar.of(_p, size: 96),
            if (_uploading) const CircularProgressIndicator(),
          ]),
        ),
        TextButton(onPressed: _uploading ? null : _changePhoto, child: const Text('Cambiar foto de perfil', style: TextStyle(color: igBlue))),
        const SizedBox(height: 8),
        TextField(controller: _name, maxLength: 50, decoration: dec('Nombre')),
        TextField(
          controller: _user,
          maxLength: 30,
          decoration: dec('Usuario', prefix: '@', helper: 'Minúsculas, números, punto o guion bajo. Así te encuentran en Buscar.'),
        ),
        const SizedBox(height: 8),
        TextField(controller: _bio, maxLength: 150, minLines: 1, maxLines: 4, decoration: dec('Biografía')),
      ]),
    );
  }
}
