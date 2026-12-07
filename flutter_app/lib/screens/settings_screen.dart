import 'package:material_ui/material_ui.dart';

import '../services/api.dart';

/// Permite cambiar la URL del backend sin recompilar la APK.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _url = TextEditingController(text: ApiClient.instance.baseUrl);

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final u = _url.text.trim();
    if (!(u.startsWith('http://') || u.startsWith('https://'))) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('La URL debe empezar con http:// o https://')));
      return;
    }
    await ApiClient.instance.setBaseUrl(u);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('URL del backend', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: defaultApiUrl),
            ),
            const SizedBox(height: 8),
            const Text('Por defecto apunta al servidor por Tailscale. Cámbiala aquí para el entorno de defensa.',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 16),
            Row(children: [
              FilledButton(onPressed: _save, child: const Text('Guardar')),
              const SizedBox(width: 12),
              OutlinedButton(onPressed: () => _url.text = defaultApiUrl, child: const Text('Restablecer')),
            ]),
          ],
        ),
      ),
    );
  }
}
