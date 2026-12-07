import 'package:material_ui/material_ui.dart';

import 'services/api.dart';

const igBlue = Color(0xFF0095F6);
const igGrey = Color(0xFF8E8E8E);
const igBorder = Color(0xFFDBDBDB);

ThemeData igTheme() => ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: Colors.white,
      colorScheme: ColorScheme.fromSeed(seedColor: igBlue, brightness: Brightness.light).copyWith(surface: Colors.white),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: igBlue,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          minimumSize: const Size.fromHeight(44),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.black,
          side: const BorderSide(color: igBorder),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          minimumSize: const Size.fromHeight(40),
        ),
      ),
      sliderTheme: const SliderThemeData(activeTrackColor: igBlue, thumbColor: igBlue),
      dividerTheme: const DividerThemeData(color: igBorder, space: 1, thickness: 0.5),
    );

const _storyGradient = LinearGradient(
  begin: Alignment.bottomLeft,
  end: Alignment.topRight,
  colors: [Color(0xFFFEDA75), Color(0xFFFA7E1E), Color(0xFFD62976), Color(0xFF962FBF), Color(0xFF4F5BD5)],
);

/// Círculo con anillo degradado estilo historia de Instagram.
class StoryRing extends StatelessWidget {
  final double size;
  final bool ring;
  final Widget child;
  const StoryRing({super.key, required this.size, required this.child, this.ring = true});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: ring ? _storyGradient : null,
        border: ring ? null : Border.all(color: igBorder),
      ),
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
        child: ClipOval(child: child),
      ),
    );
  }
}

/// Avatar circular: foto de perfil si existe; si no, la inicial del nombre.
class LetterAvatar extends StatelessWidget {
  final String name;
  final String? url;
  final double size;
  final bool ring;
  const LetterAvatar({super.key, required this.name, this.url, this.size = 32, this.ring = false});

  /// Construye el avatar a partir de un mapa de perfil ({display_name, username, avatar_url}).
  factory LetterAvatar.of(Map? user, {double size = 32, bool ring = false}) => LetterAvatar(
        name: displayNameOf(user),
        url: user?['avatar_url'] as String?,
        size: size,
        ring: ring,
      );

  @override
  Widget build(BuildContext context) {
    final letter = name.isEmpty ? '?' : name[0].toUpperCase();
    final fallback = Container(
      color: const Color(0xFFEFEFEF),
      alignment: Alignment.center,
      child: Text(letter, style: TextStyle(fontWeight: FontWeight.bold, fontSize: size * 0.4)),
    );
    final inner = url == null || url!.isEmpty
        ? fallback
        : Image.network(url!, fit: BoxFit.cover, width: size, height: size, errorBuilder: (_, _, _) => fallback);
    return StoryRing(size: size, ring: ring, child: inner);
  }
}

/// Nombre visible de un perfil: nombre, o @usuario, o "usuario".
String displayNameOf(Map? u) {
  final n = (u?['display_name'] as String?)?.trim();
  if (n != null && n.isNotEmpty) return n;
  final un = (u?['username'] as String?)?.trim();
  return (un != null && un.isNotEmpty) ? un : 'usuario';
}

String timeAgo(dynamic iso) {
  final t = DateTime.tryParse('$iso')?.toLocal();
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'AHORA';
  if (d.inMinutes < 60) return 'HACE ${d.inMinutes} MIN';
  if (d.inHours < 24) return 'HACE ${d.inHours} H';
  return 'HACE ${d.inDays} D';
}

class MetricsCard extends StatelessWidget {
  final Map<String, dynamic> job;
  const MetricsCard({super.key, required this.job});

  @override
  Widget build(BuildContext context) {
    String dim(dynamic v) => v is List ? v.join('×') : '—';
    final rows = <(String, String)>[
      ('Estado', '${job['status'] ?? '—'}'),
      ('Imagen', '${job['width'] ?? '—'}×${job['height'] ?? '—'}'),
      ('Block', dim(job['block_dim'])),
      ('Grid', dim(job['grid_dim'])),
      ('Hilos totales', '${job['total_threads'] ?? '—'}'),
      ('Tiempo GPU', job['gpu_time_ms'] == null ? '—' : '${job['gpu_time_ms']} ms'),
    ];
    return Column(children: [
      for (final r in rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [Text(r.$1, style: const TextStyle(color: igGrey)), Text(r.$2, style: const TextStyle(fontWeight: FontWeight.w600))],
          ),
        ),
    ]);
  }
}

/// Ícono de cada filtro del catálogo.
IconData filterIcon(dynamic name) => switch (name) {
      'media' => Icons.blur_on,
      'nitidez' => Icons.deblur,
      'laplaciano' => Icons.border_style,
      'perrito' => Icons.pets,
      'batalla' => Icons.gps_fixed,
      'don_bosco' => Icons.child_care,
      _ => Icons.auto_fix_high,
    };

/// Filtros que necesitan una cara de frente en la foto.
const faceFilters = {'perrito', 'don_bosco'};

/// Mensaje amable para cada error del backend (sin códigos técnicos).
String friendlyError(ApiError e) {
  return switch (e.code) {
    'NETWORK' || 'TIMEOUT' => 'Sin conexión con el servidor. Revisa tu Internet e inténtalo de nuevo.',
    'GPU_UNREACHABLE' || 'CUDA_UNAVAILABLE' => 'El procesador de filtros no está disponible ahora. Inténtalo en un rato.',
    'SERVER_BUSY' => 'Hay muchas fotos procesándose. Espera unos segundos e inténtalo otra vez.',
    'GPU_TIMEOUT' => 'El filtro tardó demasiado. Inténtalo de nuevo.',
    'INVALID_IMAGE' => 'Esa imagen no se puede leer. Prueba con otra foto.',
    'FILE_TOO_LARGE' || 'IMAGE_TOO_LARGE' => 'La foto es demasiado grande.',
    _ => e.detail,
  };
}
