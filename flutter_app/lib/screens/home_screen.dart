import 'package:material_ui/material_ui.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../widgets.dart';
import 'create_tab.dart';
import 'feed_tab.dart';
import 'login_screen.dart';
import 'profile_tab.dart';
import 'search_tab.dart';
import 'settings_screen.dart';

/// Estructura principal estilo Instagram: Inicio · Crear · Perfil.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    AppState.instance.addListener(_onState);
    AppState.instance.loadAll();
  }

  @override
  void dispose() {
    AppState.instance.removeListener(_onState);
    super.dispose();
  }

  /// Sesión expirada: volver al login. También refresca el título del perfil.
  void _onState() {
    if (!mounted) return;
    if (AppState.instance.sessionExpired) {
      AppState.instance.reset();
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const LoginScreen()));
      return;
    }
    setState(() {});
  }

  void _go(int tab) => setState(() => _tab = tab);

  Future<void> _logout() async {
    await ApiClient.instance.logout();
    AppState.instance.reset();
    if (!mounted) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  PreferredSizeWidget? _appBar() {
    switch (_tab) {
      case 0:
        return AppBar(
          title: const Text('UPSGlam', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, fontStyle: FontStyle.italic, letterSpacing: -1)),
          actions: [
            // Indicador de la conexión en tiempo real (likes/comentarios al instante).
            Tooltip(
              message: AppState.instance.live ? 'Tiempo real conectado' : 'Reconectando tiempo real…',
              child: Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Icon(Icons.circle, size: 10, color: AppState.instance.live ? Colors.green : igGrey),
              ),
            ),
          ],
        );
      case 3:
        final username = AppState.instance.profile?['username'] as String?;
        return AppBar(
          title: Text(username != null && username.isNotEmpty ? username : AppState.instance.displayName,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
          actions: [
            PopupMenuButton<String>(
              icon: const Icon(Icons.menu),
              onSelected: (v) => v == 'settings'
                  ? Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()))
                  : _logout(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'settings', child: ListTile(leading: Icon(Icons.settings_outlined), title: Text('Ajustes'))),
                PopupMenuItem(value: 'logout', child: ListTile(leading: Icon(Icons.logout, color: Colors.red), title: Text('Cerrar sesión', style: TextStyle(color: Colors.red)))),
              ],
            ),
          ],
        );
      default:
        return null; // Buscar y Crear dibujan su propia barra superior
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _appBar(),
      body: SafeArea(
        top: _appBar() == null,
        bottom: false,
        child: IndexedStack(index: _tab, children: [
          FeedTab(onCreate: () => _go(2), onSearch: () => _go(1)),
          const SearchTab(),
          CreateTab(onPublished: () => _go(0)),
          const ProfileTab(),
        ]),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: igBorder, width: 0.5)), color: Colors.white),
        child: SafeArea(
          child: SizedBox(
            height: 52,
            child: Row(children: [
              _navItem(0, Icons.home_outlined, Icons.home),
              _navItem(1, Icons.search, Icons.search),
              _navItem(2, Icons.add_box_outlined, Icons.add_box),
              _profileItem(),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _profileItem() {
    final selected = _tab == 3;
    return Expanded(
      child: InkResponse(
        onTap: () => _go(3),
        child: Center(
          child: Container(
            padding: const EdgeInsets.all(1.5),
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: selected ? Colors.black : Colors.transparent, width: 1.5)),
            child: ClipOval(
              child: SizedBox(
                width: 26,
                height: 26,
                child: LetterAvatar.of(AppState.instance.profile, size: 26),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navItem(int i, IconData off, IconData on) {
    return Expanded(
      child: InkResponse(
        onTap: () => _go(i),
        child: Icon(_tab == i ? on : off, size: 30, color: Colors.black),
      ),
    );
  }
}
