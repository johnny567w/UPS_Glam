import 'package:material_ui/material_ui.dart';

import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/api.dart';
import 'widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ApiClient.instance.init();
  runApp(const UpsGlamApp());
}

class UpsGlamApp extends StatelessWidget {
  const UpsGlamApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'UPSGlam',
      debugShowCheckedModeBanner: false,
      theme: igTheme(),
      home: ApiClient.instance.loggedIn ? const HomeScreen() : const LoginScreen(),
    );
  }
}
