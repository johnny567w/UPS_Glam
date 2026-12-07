import 'dart:async';

import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';

import 'services/api.dart';
import 'screens/people.dart';
import 'services/app_state.dart';
import 'widgets.dart';

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
}

/// Descarga el resultado (URL pública) y lo guarda en la galería del teléfono.
Future<void> saveToGallery(BuildContext context, String? url) async {
  if (url == null) return;
  try {
    if (!await Gal.hasPermission(toAlbum: true) && !await Gal.requestPermission(toAlbum: true)) {
      if (context.mounted) toast(context, 'Permiso de galería denegado');
      return;
    }
    final bytes = await ApiClient.instance.download(url);
    await Gal.putImageBytes(bytes, name: 'upsglam_${DateTime.now().millisecondsSinceEpoch}', album: 'UPSGlam');
    if (context.mounted) toast(context, 'Guardada en la galería (álbum UPSGlam)');
  } on ApiError catch (e) {
    if (context.mounted) toast(context, friendlyError(e));
  } on GalException catch (e) {
    if (context.mounted) toast(context, 'No se pudo guardar: ${e.type.message}');
  }
}

/// Pide el pie de foto. Devuelve null si se cancela.
Future<String?> askCaption(BuildContext context, {String initial = '', String title = 'Nueva publicación', String action = 'Compartir'}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLength: 2200,
        maxLines: 4,
        minLines: 1,
        decoration: const InputDecoration(hintText: 'Escribe un pie de foto…'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
          onPressed: () => Navigator.pop(ctx, c.text.trim()),
          child: Text(action),
        ),
      ],
    ),
  );
}

/// Publica un procesamiento completado en el feed.
Future<bool> publishJob(BuildContext context, String jobId) async {
  final caption = await askCaption(context);
  if (caption == null || !context.mounted) return false;
  try {
    await AppState.instance.publish(jobId, caption);
    if (context.mounted) toast(context, 'Publicado en el feed');
    return true;
  } on ApiError catch (e) {
    if (context.mounted) toast(context, friendlyError(e));
    return false;
  }
}

/// Publicación estilo Instagram: cabecera, imagen (doble toque = like), acciones, pie y contadores.
class PostCard extends StatefulWidget {
  final Map<String, dynamic> post;
  const PostCard({super.key, required this.post});

  @override
  State<PostCard> createState() => _PostCardState();
}

class _PostCardState extends State<PostCard> {
  bool _heart = false;

  Map<String, dynamic> get p => widget.post;

  Future<void> _like({bool onlyOn = false}) async {
    if (onlyOn) {
      setState(() => _heart = true);
      Timer(const Duration(milliseconds: 700), () {
        if (mounted) setState(() => _heart = false);
      });
      if (p['liked_by_me'] == true) return;
    }
    try {
      await AppState.instance.toggleLike(p);
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  Future<void> _menu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.download_outlined), title: const Text('Guardar en la galería'), onTap: () => Navigator.pop(ctx, 'save')),
          ListTile(leading: const Icon(Icons.query_stats), title: const Text('Ver métricas GPU'), onTap: () => Navigator.pop(ctx, 'metrics')),
          if (p['is_mine'] == true) ...[
            ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Editar pie de foto'), onTap: () => Navigator.pop(ctx, 'edit')),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: const Text('Eliminar', style: TextStyle(color: Colors.red)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ]),
      ),
    );
    if (!mounted || choice == null) return;
    final id = '${p['id']}';
    try {
      switch (choice) {
        case 'save':
          await saveToGallery(context, p['result_url'] as String?);
        case 'metrics':
          _showMetrics();
        case 'edit':
          final c = await askCaption(context, initial: '${p['caption'] ?? ''}', title: 'Editar publicación', action: 'Guardar');
          if (c != null) await AppState.instance.editCaption(id, c);
        case 'delete':
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('¿Eliminar publicación?'),
              content: const Text('Se quitará del feed. El procesamiento seguirá en tu historial.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
                TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar', style: TextStyle(color: Colors.red))),
              ],
            ),
          );
          if (ok == true) await AppState.instance.deletePost(id);
      }
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  void _showMetrics() {
    final job = Map<String, dynamic>.from((p['job'] as Map?) ?? {})..['status'] = 'COMPLETED';
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Métricas de la GPU', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          MetricsCard(job: job),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final author = (p['author'] as Map?) ?? {};
    final name = displayNameOf(author);
    final job = (p['job'] as Map?) ?? {};
    final filter = (job['filters'] as Map?)?['display_name'] ?? 'Filtro';
    final w = (job['width'] as num?)?.toDouble() ?? 1;
    final h = (job['height'] as num?)?.toDouble() ?? 1;
    final ratio = (w / h).clamp(0.8, 1.91).toDouble();
    final url = p['result_url'] as String?;
    final likes = (p['like_count'] as num?) ?? 0;
    final comments = (p['comment_count'] as num?) ?? 0;
    final liked = p['liked_by_me'] == true;
    final caption = p['caption'] as String?;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
          child: Row(children: [
            GestureDetector(
              onTap: () => openProfile(context, author['id'] as String?),
              child: LetterAvatar.of(author, size: 36, ring: true),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                onTap: () => openProfile(context, author['id'] as String?),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('Filtro $filter', style: const TextStyle(fontSize: 12, color: igGrey)),
                ]),
              ),
            ),
            IconButton(icon: const Icon(Icons.more_horiz), onPressed: _menu),
          ]),
        ),
        GestureDetector(
          onDoubleTap: () => _like(onlyOn: true),
          child: AspectRatio(
            aspectRatio: ratio,
            child: Stack(fit: StackFit.expand, children: [
              url == null
                  ? Container(color: const Color(0xFFEFEFEF))
                  : Image.network(
                      url,
                      fit: BoxFit.cover,
                      loadingBuilder: (_, child, pr) => pr == null ? child : Container(color: const Color(0xFFEFEFEF)),
                      errorBuilder: (_, _, _) => Container(color: const Color(0xFFEFEFEF), child: const Icon(Icons.broken_image)),
                    ),
              AnimatedOpacity(
                opacity: _heart ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: const Center(child: Icon(Icons.favorite, color: Colors.white, size: 96)),
              ),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(children: [
            IconButton(
              icon: Icon(liked ? Icons.favorite : Icons.favorite_border, size: 28, color: liked ? Colors.red : null),
              onPressed: _like,
            ),
            IconButton(
              icon: const Icon(Icons.chat_bubble_outline, size: 26),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CommentsScreen(post: p))),
            ),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.download_outlined, size: 28),
              tooltip: 'Guardar en la galería',
              onPressed: () => saveToGallery(context, url),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$likes Me gusta', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (caption != null && caption.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text.rich(TextSpan(children: [
                TextSpan(text: '$name ', style: const TextStyle(fontWeight: FontWeight.w600)),
                TextSpan(text: caption),
              ])),
            ],
            if (comments > 0)
              GestureDetector(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CommentsScreen(post: p))),
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(comments == 1 ? 'Ver 1 comentario' : 'Ver los $comments comentarios', style: const TextStyle(color: igGrey)),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              '${timeAgo(p['created_at'])}${p['updated_at'] != null ? ' · EDITADO' : ''} · ${job['gpu_time_ms'] ?? '—'} MS EN GPU',
              style: const TextStyle(fontSize: 10, color: igGrey),
            ),
            const SizedBox(height: 16),
          ]),
        ),
      ],
    );
  }
}

/// Comentarios de una publicación, con actualización en tiempo real.
class CommentsScreen extends StatefulWidget {
  final Map<String, dynamic> post;
  const CommentsScreen({super.key, required this.post});

  @override
  State<CommentsScreen> createState() => _CommentsScreenState();
}

class _CommentsScreenState extends State<CommentsScreen> {
  final _text = TextEditingController();
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  bool _sending = false;
  String? _error;
  StreamSubscription? _sub;

  String get _postId => '${widget.post['id']}';

  @override
  void initState() {
    super.initState();
    _load();
    _sub = AppState.instance.events.listen((e) {
      if ('${e['post_id']}' != _postId || !mounted) return;
      if (e['type'] == 'comment_created' && e['comment'] is Map) {
        final c = Map<String, dynamic>.from(e['comment'] as Map);
        if (!_items.any((x) => x['id'] == c['id'])) setState(() => _items = [..._items, c]);
      } else if (e['type'] == 'comment_deleted') {
        setState(() => _items = _items.where((x) => x['id'] != e['comment_id']).toList());
      } else if (e['type'] == 'post_deleted') {
        Navigator.pop(context);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = (await ApiClient.instance.comments(_postId)).cast<Map<String, dynamic>>();
      if (mounted) setState(() => _items = r);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.detail);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final c = await ApiClient.instance.addComment(_postId, t);
      _text.clear();
      if (mounted && !_items.any((x) => x['id'] == c['id'])) setState(() => _items = [..._items, c]);
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    try {
      await ApiClient.instance.deleteComment('${c['id']}');
      if (mounted) setState(() => _items = _items.where((x) => x['id'] != c['id']).toList());
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = AppState.instance.myId;
    final caption = widget.post['caption'] as String?;
    final author = (widget.post['author'] as Map?) ?? {};
    return Scaffold(
      appBar: AppBar(title: const Text('Comentarios', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
      body: Column(children: [
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(children: [
                  if (caption != null && caption.isNotEmpty) ...[
                    _row(author, caption, widget.post['created_at']),
                    const Divider(),
                  ],
                  if (_error != null) Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)),
                  if (_items.isEmpty && _error == null)
                    const Padding(
                      padding: EdgeInsets.all(40),
                      child: Text('Aún no hay comentarios.\nSé el primero en comentar.', textAlign: TextAlign.center, style: TextStyle(color: igGrey)),
                    ),
                  for (final c in _items)
                    _row(
                      c['author'] as Map?,
                      '${c['content']}',
                      c['created_at'],
                      onDelete: c['user_id'] == me ? () => _delete(c) : null,
                    ),
                ]),
        ),
        const Divider(),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
            child: Row(children: [
              LetterAvatar.of(AppState.instance.profile, size: 36),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _text,
                  maxLength: 500,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(hintText: 'Agrega un comentario…', border: InputBorder.none, counterText: ''),
                ),
              ),
              TextButton(
                onPressed: _sending ? null : _send,
                child: _sending
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Publicar', style: TextStyle(fontWeight: FontWeight.w700, color: igBlue)),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _row(Map? user, String text, dynamic at, {VoidCallback? onDelete}) {
    final name = displayNameOf(user);
    return ListTile(
      onTap: () => openProfile(context, user?['id'] as String?),
      leading: LetterAvatar.of(user, size: 36),
      title: Text.rich(TextSpan(children: [
        TextSpan(text: '$name ', style: const TextStyle(fontWeight: FontWeight.w600)),
        TextSpan(text: text),
      ])),
      subtitle: Text(timeAgo(at).toLowerCase(), style: const TextStyle(fontSize: 12, color: igGrey)),
      trailing: onDelete == null ? null : IconButton(icon: const Icon(Icons.delete_outline, size: 20), onPressed: onDelete),
    );
  }
}
