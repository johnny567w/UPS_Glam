import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/api.dart';
import '../widgets.dart';
import 'people.dart';

/// Buscar: personas por nombre o @usuario. Sin texto muestra sugerencias y Explorar
/// (las publicaciones más recientes de toda la comunidad).
class SearchTab extends StatefulWidget {
  const SearchTab({super.key});

  @override
  State<SearchTab> createState() => SearchTabState();
}

class SearchTabState extends State<SearchTab> {
  final _q = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  List<Map<String, dynamic>>? _results;
  List<Map<String, dynamic>> _suggested = [];
  List<Map<String, dynamic>> _explore = [];
  bool _searching = false;
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    try {
      final r = await Future.wait([ApiClient.instance.searchUsers(''), ApiClient.instance.feed(scope: 'all', limit: 45)]);
      if (!mounted) return;
      setState(() {
        _suggested = r[0].cast<Map<String, dynamic>>();
        _explore = r[1].cast<Map<String, dynamic>>();
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    if (text.trim().isEmpty) {
      setState(() {
        _results = null;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(text.trim()));
  }

  Future<void> _search(String q) async {
    final seq = ++_seq; // descarta respuestas viejas si el usuario siguió escribiendo
    try {
      final r = (await ApiClient.instance.searchUsers(q)).cast<Map<String, dynamic>>();
      if (mounted && seq == _seq) setState(() => _results = r);
    } on ApiError catch (e) {
      if (mounted && seq == _seq) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted && seq == _seq) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: TextField(
          controller: _q,
          focusNode: _focus,
          onChanged: _onChanged,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Buscar personas',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _q.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.cancel, size: 18),
                    onPressed: () {
                      _q.clear();
                      _onChanged('');
                      _focus.unfocus();
                    },
                  ),
            filled: true,
            fillColor: const Color(0xFFEFEFEF),
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
          ),
        ),
      ),
      Expanded(child: _q.text.trim().isEmpty ? _discover() : _searchResults()),
    ]);
  }

  Widget _searchResults() {
    if (_searching && _results == null) return const Center(child: CircularProgressIndicator());
    final r = _results ?? [];
    if (r.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text('No encontramos a nadie con "${_q.text.trim()}"', textAlign: TextAlign.center, style: const TextStyle(color: igGrey)),
        ),
      );
    }
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [for (final u in r) UserTile(user: u)],
    );
  }

  Widget _discover() {
    return RefreshIndicator(
      onRefresh: refresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_error != null)
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center))),
          if (_suggested.isNotEmpty) ...[
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text('Sugerencias para ti', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 196,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  children: [for (final u in _suggested) SuggestionCard(user: u)],
                ),
              ),
            ),
          ],
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('Explorar', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            ),
          ),
          if (_explore.isEmpty && _error == null)
            const SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Aún no hay publicaciones', style: TextStyle(color: igGrey)))),
            )
          else
            PostGrid(posts: _explore),
        ],
      ),
    );
  }
}

/// Tarjeta de sugerencia (como "Sugerencias para ti" de Instagram).
class SuggestionCard extends StatelessWidget {
  final Map<String, dynamic> user;
  const SuggestionCard({super.key, required this.user});

  @override
  Widget build(BuildContext context) {
    final username = user['username'] as String?;
    return GestureDetector(
      onTap: () => openProfile(context, user['id'] as String?),
      child: Container(
        width: 150,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(border: Border.all(color: igBorder), borderRadius: BorderRadius.circular(8)),
        child: Column(children: [
          LetterAvatar.of(user, size: 72),
          const SizedBox(height: 8),
          Text(displayNameOf(user), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(username != null && username.isNotEmpty ? '@$username' : ' ',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: igGrey, fontSize: 12)),
          const Spacer(),
          FollowButton(userId: '${user['id']}', compact: true),
        ]),
      ),
    );
  }
}
