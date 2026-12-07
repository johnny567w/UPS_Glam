import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../social.dart';
import '../widgets.dart';

/// Un filtro tal como se muestra en la tira (Don Bosco aparece como dos escenas).
class _Preset {
  final String key;
  final String filter;
  final String label;
  final Map<String, num> params; // fijos del preset (p. ej. la escena de Don Bosco)
  final List<Map<String, dynamic>> schema; // parámetros ajustables (catálogo de la BD)
  const _Preset(this.key, this.filter, this.label, [this.params = const {}, this.schema = const []]);

  /// Parámetros que el usuario puede ajustar (los fijos del preset no se muestran).
  List<Map<String, dynamic>> get adjustable => schema.where((p) => !params.containsKey(p['name'])).toList();
}

/// Nombres legibles de los parámetros del catálogo.
const _paramLabels = {
  'radius': 'Suavizado',
  'amount': 'Intensidad',
  'gain': 'Intensidad de bordes',
  'escala': 'Tamaño',
  'intensidad': 'Intensidad',
  'tono': 'Ajuste de tono',
};

/// Crear, como en Instagram: eliges la foto, tocas un filtro y se aplica al instante en la GPU con sus
/// valores por defecto; si vuelves a tocar el filtro elegido se abre "Ajustar" con sus parámetros
/// (rango validado por el catálogo). Mantener presionado compara con el original.
class CreateTab extends StatefulWidget {
  final VoidCallback onPublished;
  const CreateTab({super.key, required this.onPublished});

  @override
  State<CreateTab> createState() => _CreateTabState();
}

class _CreateTabState extends State<CreateTab> {
  final _picker = ImagePicker();
  Uint8List? _image;
  String _filename = 'image.jpg';
  String _selected = 'normal';
  String? _processing; // clave del filtro que se está procesando
  final Map<String, Map<String, dynamic>> _results = {}; // clave -> job completado
  final Map<String, Map<String, num>> _custom = {}; // clave -> parámetros elegidos en "Ajustar"
  bool _showOriginal = false;

  List<_Preset> get _presets {
    final out = <_Preset>[];
    for (final f in AppState.instance.filters) {
      final name = '${f['name']}';
      final label = '${f['display_name']}';
      final schema = ((f['params_schema'] as List?) ?? const []).cast<Map<String, dynamic>>();
      if (name == 'don_bosco') {
        out.add(_Preset('don_bosco_1', name, label, {'escena': 1}, schema));
        out.add(_Preset('don_bosco_2', name, '$label UPS', {'escena': 2}, schema));
      } else {
        out.add(_Preset(name, name, label, const {}, schema));
      }
    }
    return out;
  }

  Future<void> _pick(ImageSource source) async {
    // Como Instagram: la foto se reduce y comprime en el teléfono antes de subirla.
    final x = await _picker.pickImage(source: source, maxWidth: 2048, maxHeight: 2048, imageQuality: 90);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    setState(() {
      _image = bytes;
      _filename = x.name;
      _selected = 'normal';
      _results.clear();
      _custom.clear();
      _showOriginal = false;
    });
  }

  Future<void> _apply(_Preset p) async {
    if (_results.containsKey(p.key)) {
      // Segundo toque sobre el filtro ya elegido: abrir "Ajustar" (como Instagram).
      if (_selected == p.key && _processing == null && p.adjustable.isNotEmpty) {
        _adjust(p);
      } else {
        setState(() => _selected = p.key);
      }
      return;
    }
    await _run(p);
  }

  Future<void> _run(_Preset p) async {
    if (_processing != null || _image == null) return; // un filtro a la vez: evita envíos duplicados
    setState(() {
      _processing = p.key;
      _selected = p.key;
    });
    try {
      final params = {...?_custom[p.key], ...p.params};
      final job = await ApiClient.instance.process(_image!, _filename, p.filter, params);
      if (!mounted) return;
      setState(() => _results[p.key] = job);
      AppState.instance.refreshJobs();
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _selected = 'normal');
      toast(context, friendlyError(e));
      AppState.instance.refreshJobs();
    } finally {
      if (mounted) setState(() => _processing = null);
    }
  }

  /// Valor actual de un parámetro: el elegido por el usuario o el del job ya aplicado o el por defecto.
  num _current(_Preset p, Map<String, dynamic> spec) {
    final name = '${spec['name']}';
    final applied = (_results[p.key]?['params'] as Map?)?[name] as num?;
    return _custom[p.key]?[name] ?? applied ?? (spec['default'] as num? ?? 0);
  }

  Future<void> _adjust(_Preset p) async {
    final specs = p.adjustable;
    final values = {for (final s in specs) '${s['name']}': _current(p, s).toDouble()};
    final before = Map.of(values);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Ajustar ${p.label}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Los cambios se aplican de nuevo en la GPU', style: TextStyle(color: igGrey, fontSize: 12)),
              for (final s in specs) ...() {
                final name = '${s['name']}';
                final isInt = s['type'] == 'int';
                final min = (s['min'] as num).toDouble(), max = (s['max'] as num).toDouble();
                final v = values[name]!.clamp(min, max).toDouble();
                return [
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: Text(_paramLabels[name] ?? name, style: const TextStyle(fontWeight: FontWeight.w600))),
                    Text(isInt ? '${v.round()}' : v.toStringAsFixed(2), style: const TextStyle(color: igGrey)),
                  ]),
                  Slider(
                    value: v,
                    min: min,
                    max: max,
                    divisions: isInt ? (max - min).round() : 20,
                    onChanged: (x) => setSheet(() => values[name] = isInt ? x.roundToDouble() : x),
                  ),
                ];
              }(),
              Row(children: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
                const Spacer(),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Listo')),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final changed = values.entries.any((e) => (e.value - before[e.key]!).abs() > 1e-9);
    if (!changed) return;
    final prevJob = _results[p.key];
    final prevCustom = _custom[p.key];
    _custom[p.key] = {
      for (final s in specs) '${s['name']}': s['type'] == 'int' ? values['${s['name']}']!.round() : double.parse(values['${s['name']}']!.toStringAsFixed(2)),
    };
    _results.remove(p.key);
    await _run(p);
    // Si el reproceso falló, se conserva el resultado anterior.
    if (mounted && !_results.containsKey(p.key) && prevJob != null) {
      setState(() {
        _results[p.key] = prevJob;
        _selected = p.key;
        if (prevCustom == null) {
          _custom.remove(p.key);
        } else {
          _custom[p.key] = prevCustom;
        }
      });
    }
  }

  void _discard() => setState(() {
        _image = null;
        _custom.clear();
        _results.clear();
        _selected = 'normal';
      });

  Future<void> _next() async {
    final job = _results[_selected];
    if (job == null) return;
    final published = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => ShareScreen(job: job)),
    );
    if (published == true && mounted) {
      _discard();
      widget.onPublished();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_image == null) return _pickerScreen();
    final ready = _results.containsKey(_selected);
    return Column(children: [
      _topBar(ready),
      Expanded(child: _preview()),
      _hint(),
      _filterStrip(),
      const SizedBox(height: 8),
    ]);
  }

  Widget _topBar(bool ready) {
    return SizedBox(
      height: 52,
      child: Row(children: [
        IconButton(icon: const Icon(Icons.close), tooltip: 'Descartar', onPressed: _processing != null ? null : _discard),
        const Expanded(
          child: Text('Nueva publicación', textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        ),
        TextButton(
          onPressed: ready && _processing == null ? _next : null,
          child: Text('Siguiente',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: ready && _processing == null ? igBlue : igGrey)),
        ),
      ]),
    );
  }

  Widget _preview() {
    final job = _results[_selected];
    final url = job?['result_url'] as String?;
    final Widget img = (url != null && !_showOriginal)
        ? Image.network(url, fit: BoxFit.contain, gaplessPlayback: true,
            loadingBuilder: (_, child, p) => p == null ? child : Image.memory(_image!, fit: BoxFit.contain),
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image))
        : Image.memory(_image!, fit: BoxFit.contain, gaplessPlayback: true);
    return GestureDetector(
      // Mantener presionado muestra el original (como en Instagram).
      onLongPressStart: (_) => setState(() => _showOriginal = true),
      onLongPressEnd: (_) => setState(() => _showOriginal = false),
      child: Container(
        color: const Color(0xFFF4F4F4),
        child: Stack(fit: StackFit.expand, children: [
          img,
          if (_processing != null)
            Container(
              color: Colors.black38,
              alignment: Alignment.center,
              child: const Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(color: Colors.white),
                SizedBox(height: 12),
                Text('Aplicando filtro en la GPU…', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
              ]),
            ),
          if (_showOriginal)
            const Positioned(
              top: 12,
              left: 12,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.all(Radius.circular(6))),
                child: Padding(padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4), child: Text('Original', style: TextStyle(color: Colors.white))),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _hint() {
    final name = _presets.where((p) => p.key == _selected).map((p) => p.filter).firstOrNull;
    final text = _selected == 'normal'
        ? 'Toca un filtro para aplicarlo'
        : faceFilters.contains(name) && !_results.containsKey(_selected)
            ? 'Este filtro busca caras de frente en tu foto'
            : _presets.any((p) => p.key == _selected && p.adjustable.isNotEmpty)
                ? 'Toca de nuevo el filtro para ajustarlo · mantén la foto para ver el original'
                : 'Mantén presionada la foto para ver el original';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text, style: const TextStyle(color: igGrey, fontSize: 12), textScaler: TextScaler.noScaling),
    );
  }

  Widget _filterStrip() {
    final presets = _presets;
    Widget tile(String key, String label, VoidCallback? onTap) {
      final selected = _selected == key;
      final busy = _processing == key;
      final url = _results[key]?['result_url'] as String?;
      final thumb = url != null
          ? Image.network(url, fit: BoxFit.cover, cacheWidth: 200, errorBuilder: (_, _, _) => const SizedBox())
          : Image.memory(_image!, fit: BoxFit.cover, cacheWidth: 200, gaplessPlayback: true);
      return GestureDetector(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: SizedBox(
            width: 78,
            child: Column(children: [
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.w700 : FontWeight.w400, color: selected ? Colors.black : igGrey)),
              const SizedBox(height: 6),
              Container(
                width: 78,
                height: 78,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: selected ? Colors.black : Colors.transparent, width: 2),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Stack(fit: StackFit.expand, children: [
                    thumb,
                    if (url == null && key != 'normal')
                      Container(color: Colors.black26, child: Icon(filterIcon(key.startsWith('don_bosco') ? 'don_bosco' : key), color: Colors.white)),
                    if (selected && url != null && !busy && key != 'normal')
                      const Positioned(
                        right: 4,
                        bottom: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                          child: Padding(padding: EdgeInsets.all(3), child: Icon(Icons.tune, size: 14, color: Colors.white)),
                        ),
                      ),
                    if (busy)
                      Container(
                        color: Colors.black45,
                        alignment: Alignment.center,
                        child: const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                      ),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      );
    }

    return SizedBox(
      height: 112,
      child: presets.isEmpty && AppState.instance.filtersError != null
          ? Center(
              child: TextButton(
                onPressed: () => AppState.instance.loadFilters().then((_) => setState(() {})),
                child: const Text('No se pudieron cargar los filtros. Reintentar'),
              ),
            )
          : ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                tile('normal', 'Normal', () => setState(() => _selected = 'normal')),
                for (final p in presets)
                  tile(p.key, p.label, _processing != null && _processing != p.key && !_results.containsKey(p.key) ? null : () => _apply(p)),
              ],
            ),
    );
  }

  Widget _pickerScreen() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 110,
            height: 110,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.black, width: 2)),
            child: const Icon(Icons.add_photo_alternate_outlined, size: 52),
          ),
          const SizedBox(height: 20),
          const Text('Crea una publicación', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w300)),
          const SizedBox(height: 6),
          const Text('Elige una foto y dale un filtro. Se procesa en la GPU.', textAlign: TextAlign.center, style: TextStyle(color: igGrey)),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: () => _pick(ImageSource.gallery),
            icon: const Icon(Icons.photo_library_outlined),
            label: const Text('Elegir de la galería'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => _pick(ImageSource.camera),
            icon: const Icon(Icons.photo_camera_outlined),
            label: const Text('Tomar foto'),
          ),
        ]),
      ),
    );
  }
}

/// Último paso: pie de foto, guardar copia y compartir en el feed.
class ShareScreen extends StatefulWidget {
  final Map<String, dynamic> job;
  const ShareScreen({super.key, required this.job});

  @override
  State<ShareScreen> createState() => _ShareScreenState();
}

class _ShareScreenState extends State<ShareScreen> {
  final _caption = TextEditingController();
  bool _saveCopy = false;
  bool _sending = false;

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _share() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      await AppState.instance.publish('${widget.job['id']}', _caption.text.trim());
      if (_saveCopy && mounted) await saveToGallery(context, widget.job['result_url'] as String?);
      if (mounted) {
        toast(context, 'Publicado');
        Navigator.pop(context, true);
      }
    } on ApiError catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.job['result_url'] as String?;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nueva publicación', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
        actions: [
          TextButton(
            onPressed: _sending ? null : _share,
            child: _sending
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Compartir', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: igBlue)),
          ),
        ],
      ),
      body: ListView(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(width: 72, height: 72, child: url == null ? const SizedBox() : Image.network(url, fit: BoxFit.cover)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _caption,
                maxLength: 2200,
                minLines: 3,
                maxLines: 8,
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Escribe un pie de foto…', border: InputBorder.none),
              ),
            ),
          ]),
        ),
        const Divider(),
        SwitchListTile(
          value: _saveCopy,
          onChanged: (v) => setState(() => _saveCopy = v),
          title: const Text('Guardar una copia en el teléfono'),
          secondary: const Icon(Icons.download_outlined),
        ),
        ListTile(
          leading: const Icon(Icons.memory),
          title: const Text('Ver cómo se procesó en la GPU'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showModalBottomSheet(
            context: context,
            showDragHandle: true,
            builder: (_) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Métricas de la GPU', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                MetricsCard(job: widget.job),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}
