import 'package:material_ui/material_ui.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../social.dart';
import '../widgets.dart';
import 'people.dart';
import 'search_tab.dart';

/// Inicio: historias con las personas que sigues + publicaciones tuyas y de quienes sigues.
class FeedTab extends StatefulWidget {
  final VoidCallback onCreate;
  final VoidCallback onSearch;
  const FeedTab({super.key, required this.onCreate, required this.onSearch});

  @override
  State<FeedTab> createState() => _FeedTabState();
}

class _FeedTabState extends State<FeedTab> {
  List<Map<String, dynamic>> _suggested = [];

  @override
  void initState() {
    super.initState();
    _loadSuggestions();
  }

  Future<void> _loadSuggestions() async {
    try {
      final r = (await ApiClient.instance.searchUsers('')).cast<Map<String, dynamic>>();
      if (mounted) setState(() => _suggested = r);
    } on ApiError catch (_) {}
  }

  Future<void> _refresh() async {
    await AppState.instance.loadAll();
    await _loadSuggestions();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppState.instance,
      builder: (context, _) {
        final s = AppState.instance;
        final posts = s.posts;
        final noFollows = s.followingIds.isEmpty;
        return RefreshIndicator(
          onRefresh: _refresh,
          child: NotificationListener<ScrollNotification>(
            // Paginación: al acercarse al final se pide la siguiente página.
            onNotification: (n) {
              if (n.metrics.extentAfter < 600) s.loadFeed(more: true);
              return false;
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                _stories(s),
                const Divider(),
                if (s.feedError != null)
                  Padding(padding: const EdgeInsets.all(24), child: Text(s.feedError!, textAlign: TextAlign.center)),
                if (s.loadingFeed && posts.isEmpty)
                  const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())),
                if (!s.loadingFeed && s.feedError == null && posts.isEmpty) _welcome(),
                for (final p in posts) PostCard(key: ValueKey(p['id']), post: p),
                if (noFollows && posts.isNotEmpty && _suggested.isNotEmpty) _suggestions(),
                if (s.loadingFeed && posts.isNotEmpty)
                  const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                if (!s.feedHasMore && posts.isNotEmpty) _caughtUp(),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _stories(AppState s) {
    Widget bubble({required String label, required Widget avatar, required VoidCallback onTap}) => Padding(
          padding: const EdgeInsets.only(right: 12),
          child: GestureDetector(
            onTap: onTap,
            child: SizedBox(
              width: 72,
              child: Column(children: [
                avatar,
                const SizedBox(height: 4),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling, style: const TextStyle(fontSize: 12)),
              ]),
            ),
          ),
        );
    return SizedBox(
      height: 112,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          bubble(
            label: 'Crear',
            onTap: widget.onCreate,
            avatar: Stack(alignment: Alignment.bottomRight, children: [
              LetterAvatar.of(s.profile, size: 68),
              Container(
                decoration: BoxDecoration(color: igBlue, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2)),
                child: const Icon(Icons.add, size: 18, color: Colors.white),
              ),
            ]),
          ),
          for (final u in s.followingUsers)
            bubble(
              label: (u['username'] as String?)?.isNotEmpty == true ? '${u['username']}' : displayNameOf(u),
              onTap: () => openProfile(context, u['id'] as String?),
              avatar: LetterAvatar.of(u, size: 68, ring: true),
            ),
          if (s.followingUsers.isEmpty)
            bubble(
              label: 'Buscar',
              onTap: widget.onSearch,
              avatar: Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: igBorder)),
                child: const Icon(Icons.person_search_outlined, size: 30),
              ),
            ),
        ],
      ),
    );
  }

  Widget _welcome() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(children: [
        const Text('Bienvenido a UPSGlam', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 32),
          child: Text('Sigue a personas para ver sus fotos aquí, o comparte la tuya con un filtro.',
              textAlign: TextAlign.center, style: TextStyle(color: igGrey)),
        ),
        const SizedBox(height: 16),
        if (_suggested.isNotEmpty) _suggestions(header: false),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 16, 32, 0),
          child: FilledButton(onPressed: widget.onCreate, child: const Text('Crear mi primera publicación')),
        ),
      ]),
    );
  }

  Widget _suggestions({bool header = true}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (header)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Row(children: [
            const Expanded(child: Text('Sugerencias para ti', style: TextStyle(fontWeight: FontWeight.w700))),
            TextButton(onPressed: widget.onSearch, child: const Text('Ver todo', style: TextStyle(color: igBlue))),
          ]),
        ),
      SizedBox(
        height: 196,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          children: [for (final u in _suggested) SuggestionCard(user: u)],
        ),
      ),
      const SizedBox(height: 12),
    ]);
  }

  Widget _caughtUp() => const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Column(children: [
          Icon(Icons.check_circle_outline, size: 48, color: igGrey),
          SizedBox(height: 8),
          Text('Estás al día', style: TextStyle(fontWeight: FontWeight.w600)),
          Text('Ya viste todas las publicaciones recientes.', style: TextStyle(color: igGrey)),
        ]),
      );
}
