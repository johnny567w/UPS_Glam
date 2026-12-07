import 'package:material_ui/material_ui.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../social.dart';
import '../widgets.dart';
import 'people.dart';
import 'settings_screen.dart';

/// Mi perfil: cabecera con contadores (publicaciones, seguidores, seguidos), editar perfil
/// y dos pestañas: publicaciones / historial de procesamientos en la GPU.
class ProfileTab extends StatefulWidget {
  const ProfileTab({super.key});

  @override
  State<ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends State<ProfileTab> {
  bool _history = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppState.instance,
      builder: (context, _) {
        final s = AppState.instance;
        final me = {...?s.profile, 'posts_count': s.myPosts.length};
        return RefreshIndicator(
          onRefresh: s.loadAll,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: ProfileHeader(
                  user: me,
                  actions: Row(children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const EditProfileScreen())),
                        child: const Text('Editar perfil'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
                        child: const Text('Ajustes'),
                      ),
                    ),
                  ]),
                ),
              ),
              SliverToBoxAdapter(child: _tabs()),
              if (_history) ..._historyGrid(context, s) else ..._postGrid(s),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _postGrid(AppState s) => s.myPosts.isEmpty
      ? [
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.photo_camera_outlined, size: 56),
                SizedBox(height: 8),
                Text('Comparte tu primera foto', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w300)),
                SizedBox(height: 4),
                Text('Cuando publiques, aparecerá aquí.', style: TextStyle(color: igGrey)),
              ]),
            ),
          ),
        ]
      : [PostGrid(posts: s.myPosts)];

  List<Widget> _historyGrid(BuildContext context, AppState s) => s.jobs.isEmpty
      ? [
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Aún no has procesado fotos', style: TextStyle(color: igGrey))),
          ),
        ]
      : [
          SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
            itemCount: s.jobs.length,
            itemBuilder: (_, i) => _jobTile(context, s.jobs[i]),
          ),
        ];

  Widget _tabs() {
    Widget tab(IconData icon, String tip, bool selected, VoidCallback onTap) => Expanded(
          child: Tooltip(
            message: tip,
            child: InkWell(
              onTap: onTap,
              child: Container(
                height: 44,
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: selected ? Colors.black : igBorder, width: selected ? 1.5 : 0.5)),
                ),
                child: Icon(icon, color: selected ? Colors.black : igGrey),
              ),
            ),
          ),
        );
    return Row(children: [
      tab(Icons.grid_on, 'Publicaciones', !_history, () => setState(() => _history = false)),
      tab(Icons.memory, 'Historial GPU', _history, () => setState(() => _history = true)),
    ]);
  }

  Widget _jobTile(BuildContext context, Map<String, dynamic> j) {
    final ok = j['status'] == 'COMPLETED';
    final url = j['result_url'] as String?;
    return GestureDetector(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => JobDetailScreen(job: j))),
      child: ok && url != null
          ? Image.network(url, fit: BoxFit.cover, cacheWidth: 400,
              errorBuilder: (_, _, _) => Container(color: const Color(0xFFEFEFEF), child: const Icon(Icons.broken_image)))
          : Container(color: const Color(0xFFFFEBEE), child: const Icon(Icons.error_outline, color: Colors.red)),
    );
  }
}

/// Detalle de un procesamiento: comparar original vs. resultado, métricas, guardar y publicar.
class JobDetailScreen extends StatefulWidget {
  final Map<String, dynamic> job;
  const JobDetailScreen({super.key, required this.job});

  @override
  State<JobDetailScreen> createState() => _JobDetailScreenState();
}

class _JobDetailScreenState extends State<JobDetailScreen> {
  late Map<String, dynamic> _job = widget.job;
  bool _original = false;

  @override
  void initState() {
    super.initState();
    // El detalle trae la URL firmada (temporal) de la imagen original, que es privada.
    ApiClient.instance.job('${widget.job['id']}').then((j) {
      if (mounted) setState(() => _job = j);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final ok = _job['status'] == 'COMPLETED';
    final filter = (_job['filters'] as Map?)?['display_name'] ?? 'Filtro';
    final url = _job['result_url'] as String?;
    final orig = _job['original_url'] as String?;
    final shown = _original ? orig : url;
    return ListenableBuilder(
      listenable: AppState.instance,
      builder: (context, _) {
        final published = AppState.instance.publishedJobIds.contains('${_job['id']}');
        return Scaffold(
          appBar: AppBar(title: Text('$filter · ${timeAgo(_job['created_at']).toLowerCase()}', style: const TextStyle(fontSize: 16))),
          body: ListView(children: [
            if (shown != null)
              AspectRatio(
                aspectRatio: 1,
                child: Container(
                  color: const Color(0xFFFAFAFA),
                  child: Image.network(shown, fit: BoxFit.contain, errorBuilder: (_, _, _) => const Icon(Icons.broken_image)),
                ),
              ),
            if (ok && orig != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  ChoiceChip(label: const Text('Resultado'), selected: !_original, onSelected: (_) => setState(() => _original = false)),
                  const SizedBox(width: 8),
                  ChoiceChip(label: const Text('Original'), selected: _original, onSelected: (_) => setState(() => _original = true)),
                ]),
              ),
            if (ok)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: published ? null : () => publishJob(context, '${_job['id']}'),
                      child: Text(published ? 'Publicado ✓' : 'Publicar'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: OutlinedButton(onPressed: () => saveToGallery(context, url), child: const Text('Guardar'))),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                MetricsCard(job: _job),
                if (_job['params'] is Map && (_job['params'] as Map).isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('Parámetros: ${_job['params']}', style: const TextStyle(color: igGrey)),
                ],
                if (_job['error'] != null) ...[
                  const SizedBox(height: 12),
                  Text('${_job['error']}', style: const TextStyle(color: Colors.red)),
                ],
              ]),
            ),
          ]),
        );
      },
    );
  }
}
