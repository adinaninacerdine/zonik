import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/api_client.dart';
import '../../core/app_version.dart';
import '../../core/brand.dart';
import 'kiosk_controller.dart';

/// Réglages du téléphone de site. Visible de tous, mais seul un superviseur ou
/// l'administrateur peut le rendre à un usage normal.
class KioskSettingsScreen extends ConsumerStatefulWidget {
  const KioskSettingsScreen({super.key});

  @override
  ConsumerState<KioskSettingsScreen> createState() =>
      _KioskSettingsScreenState();
}

class _KioskSettingsScreenState extends ConsumerState<KioskSettingsScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _leaving = false;
  String? _message;
  bool _failed = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final problem =
        await ref.read(kioskControllerProvider.notifier).kick(force: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = problem != null;
      _message = problem ?? 'Tout est envoyé, la liste des agents est à jour.';
    });
  }

  Future<void> _deactivate() async {
    if (_email.text.trim().isEmpty || _password.text.isEmpty) {
      setState(() {
        _failed = true;
        _message = 'Entrez l\'e-mail et le mot de passe du superviseur.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    final controller = ref.read(kioskControllerProvider.notifier);
    final navigator = Navigator.of(context);
    String? error;
    // Rien ne doit rester coincé dans un téléphone qui change d'usage.
    await controller.kick(force: true);
    final pending = ref.read(kioskControllerProvider).value?.pending ?? 0;
    if (pending > 0) {
      error = '$pending pointage(s) pas encore envoyé(s) : trouvez du réseau, '
          'puis recommencez.';
    } else {
      try {
        await controller.deactivate(
            email: _email.text, password: _password.text);
        navigator.popUntil((route) => route.isFirst);
        return;
      } on ApiException catch (e) {
        error = e.message;
      } catch (e) {
        error = 'Erreur inattendue : $e';
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = true;
      _message = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(kioskControllerProvider).value;
    if (state == null) return const Scaffold();
    final contact = state.lastContact;
    final withFace =
        state.roster.here.where((a) => a.embedding != null).length;

    return Scaffold(
      appBar: AppBar(title: const Text('Téléphone du site')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      _Line('Site', state.config.siteName),
                      _Line('Téléphone', state.config.deviceName),
                      _Line('Agents du site', '${state.roster.here.length}'),
                      if (state.roster.faceEnabled)
                        _Line('Visages connus', '$withFace'),
                      _Line('À envoyer', '${state.pending}'),
                      _Line(
                        'Dernier contact',
                        contact == null
                            ? 'pas depuis l\'ouverture'
                            : DateFormat('dd/MM à HH:mm').format(contact),
                      ),
                      if (AppVersion.name != null)
                        _Line('Version', AppVersion.name!),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _send,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 54)),
                icon: const Icon(Icons.sync),
                label: const Text('Envoyer et mettre à jour maintenant'),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                ),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _message!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color:
                          _failed ? Colors.red.shade700 : const Color(0xFF047857),
                    ),
                  ),
                ),
              const SizedBox(height: 28),
              if (!_leaving)
                TextButton(
                  onPressed: () => setState(() => _leaving = true),
                  child: const Text('Ne plus utiliser comme téléphone du site'),
                )
              else
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Réservé au superviseur',
                            style: Theme.of(context).textTheme.titleLarge),
                        const SizedBox(height: 6),
                        const Text(
                          'Les agents ne pourront plus pointer ici. Il faut du '
                          'réseau.',
                          style: TextStyle(color: Brand.slate),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _email,
                          keyboardType: TextInputType.emailAddress,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'E-mail',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _password,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'Mot de passe',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 14),
                        OutlinedButton(
                          onPressed: _busy ? null : _deactivate,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red.shade700,
                            minimumSize: const Size(0, 50),
                          ),
                          child: const Text('Désactiver ce téléphone'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Text(label, style: const TextStyle(color: Brand.slate)),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
