import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/app_version.dart';
import 'core/brand.dart';
import 'features/attendance/home_screen.dart';
import 'features/auth/auth_controller.dart';
import 'features/auth/change_pin_screen.dart';
import 'features/auth/login_screen.dart';
import 'features/kiosk/kiosk_controller.dart';
import 'features/kiosk/kiosk_home_screen.dart';
import 'features/supervisor/supervisor_controller.dart';
import 'features/supervisor/supervisor_home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppVersion.load();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  runApp(const ProviderScope(child: ZonikApp()));
}

class ZonikApp extends StatelessWidget {
  const ZonikApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Zonik',
      debugShowCheckedModeBanner: false,
      theme: zonikTheme(),
      home: const _Root(),
    );
  }
}

/// Aiguillage : pas de session -> login ; PIN d'amorçage -> changement
/// obligatoire ; sinon -> accueil (enrôlement du visage puis pointage).
/// Superviseur connecté (et aucun agent) -> espace superviseur.
/// Téléphone de site (partagé par les agents) -> accueil du site, avant tout :
/// personne ne s'y connecte.
class _Root extends ConsumerWidget {
  const _Root();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kiosk = ref.watch(kioskControllerProvider);
    if (kiosk.value != null) return const KioskHomeScreen();
    // Une lecture en erreur ne bloque pas : téléphone ordinaire.
    if (kiosk.isLoading && !kiosk.hasValue) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final auth = ref.watch(authControllerProvider);
    // Pendant un changement de PIN qui échoue, on garde l'écran de PIN.
    final session = auth.value;
    if (session != null && session.mustChangePin) {
      return const ChangePinScreen();
    }
    // L'espace superviseur ne s'ouvre que depuis l'écran de connexion des
    // agents : une session agent active garde toujours la main.
    final supervisor = ref.watch(supervisorAuthProvider).value;
    if (session == null && supervisor != null) {
      return const SupervisorHomeScreen();
    }
    return auth.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      // Erreur de lecture de session -> retour au login.
      error: (_, _) => const LoginScreen(),
      data: (session) =>
          session == null ? const LoginScreen() : const HomeScreen(),
    );
  }
}
