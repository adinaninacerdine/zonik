import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../../core/brand.dart';
import '../../core/phone_dialer.dart';
import 'incident_models.dart';
import 'incident_style.dart';
import 'photo_capture_screen.dart';

/// Qui signale, et comment l'écrire et l'envoyer : l'écran est le même sur un
/// téléphone personnel et sur le téléphone d'un site.
class ReportContext {
  const ReportContext({
    required this.position,
    required this.save,
    required this.send,
    required this.alertPhone,
    this.people = const [],
  });

  /// Position du téléphone, au mieux. Le signalement part aussi sans elle.
  final Future<Position?> Function() position;

  /// Écrit sur le téléphone (jamais bloqué par le réseau).
  final Future<void> Function({
    required IncidentKind kind,
    String? employeeId,
    Uint8List? photo,
    Position? position,
  }) save;

  /// Tente l'envoi. Null si c'est parti, sinon la raison.
  final Future<String?> Function() send;

  /// Numéro à appeler en cas d'urgence, réglé par le bureau.
  final Future<String?> Function() alertPhone;

  /// Téléphone de site : les agents en poste, pour dire qui signale.
  final List<({String id, String name})> people;
}

enum _Sending { running, sent, kept }

/// « Signaler un problème » : une image, une photo si on veut, c'est parti.
/// Rien à écrire. Le nom, le lieu et l'heure s'ajoutent tout seuls.
class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key, required this.report});

  final ReportContext report;

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  late final Future<Position?> _position;
  IncidentKind? _kind;
  Uint8List? _photo;
  String? _employeeId;
  String? _phone;
  bool _saving = false;
  _Sending? _sending;

  @override
  void initState() {
    super.initState();
    // Le GPS cherche pendant que l'agent choisit.
    _position = widget.report.position();
    final people = widget.report.people;
    if (people.length == 1) _employeeId = people.single.id;
    unawaited(widget.report.alertPhone().then((p) {
      if (mounted) setState(() => _phone = p);
    }, onError: (_) {}));
  }

  Future<void> _takePhoto() async {
    final photo = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(builder: (_) => const PhotoCaptureScreen()),
    );
    if (photo != null && mounted) setState(() => _photo = photo);
  }

  Future<void> _submit() async {
    final kind = _kind;
    if (kind == null || _saving) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      // Quelques secondes de GPS au plus : l'alerte passe avant la position.
      final position = await _position
          .timeout(const Duration(seconds: 4), onTimeout: () => null)
          .catchError((_) => null);
      await widget.report.save(
        kind: kind,
        employeeId: _employeeId,
        photo: _photo,
        position: position,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Signalement non enregistré : $e')),
      );
      return;
    }
    unawaited(HapticFeedback.mediumImpact());
    if (!mounted) return;
    setState(() => _sending = _Sending.running);
    String? problem;
    try {
      problem = await widget.report.send();
    } catch (e) {
      problem = '$e';
    }
    if (mounted) {
      setState(() =>
          _sending = problem == null ? _Sending.sent : _Sending.kept);
    }
  }

  Future<void> _call() async {
    final number = _phone;
    if (number == null) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!await PhoneDialer.dial(number)) {
      messenger.showSnackBar(SnackBar(
        content: Text('Cet appareil ne peut pas appeler. Numéro : $number'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kind;
    final sending = _sending;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Signaler un problème'),
        // Après l'envoi, le seul chemin est « Terminé ».
        automaticallyImplyLeading: sending == null,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: sending != null && kind != null
                  ? _done(kind, sending)
                  : kind == null
                      ? _choose()
                      : _details(kind),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _callButton({bool strong = false}) {
    final number = _phone;
    if (number == null) return null;
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(56)),
      textStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
      foregroundColor: strong
          ? const WidgetStatePropertyAll(Colors.white)
          : const WidgetStatePropertyAll(Brand.ink),
      backgroundColor: strong
          ? const WidgetStatePropertyAll(Color(0xFF047857))
          : null,
    );
    final label = Text('Appeler le $number');
    const icon = Icon(Icons.call);
    return strong
        ? FilledButton.icon(
            onPressed: _call, icon: icon, label: label, style: style)
        : OutlinedButton.icon(
            onPressed: _call, icon: icon, label: label, style: style);
  }

  // 1. Une image
  Widget _choose() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in const [
          [IncidentKind.intrusion, IncidentKind.breakdown],
          [IncidentKind.sick, IncidentKind.other],
        ])
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final k in row) ...[
                    if (k != row.first) const SizedBox(width: 12),
                    Expanded(
                      child: _KindTile(
                        kind: k,
                        onTap: () => setState(() => _kind = k),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ?_callButton(),
      ],
    );
  }

  // 2. Une photo s'il veut, puis envoyer
  Widget _details(IncidentKind kind) {
    final people = widget.report.people;
    final photo = _photo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              _KindHeader(
                kind: kind,
                onChange: _saving ? null : () => setState(() => _kind = null),
              ),
              const SizedBox(height: 16),
              if (photo != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Image.memory(photo, height: 200, fit: BoxFit.cover),
                ),
              if (photo != null) const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _saving ? null : _takePhoto,
                icon: const Icon(Icons.photo_camera),
                label: Text(photo == null
                    ? 'Ajouter une photo, si vous pouvez'
                    : 'Reprendre la photo'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                  textStyle: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              if (people.length > 1) ...[
                const SizedBox(height: 20),
                const Text(
                  'Qui signale ?',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final p in people)
                      ChoiceChip(
                        label: Text(p.name),
                        labelStyle: const TextStyle(fontSize: 16),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 10),
                        selected: _employeeId == p.id,
                        onSelected: _saving
                            ? null
                            : (on) => setState(
                                () => _employeeId = on ? p.id : null),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _saving ? null : _submit,
          style: FilledButton.styleFrom(
            backgroundColor: kind.color,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(64),
            textStyle:
                const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          child: _saving
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                      strokeWidth: 3, color: Colors.white),
                )
              : const Text('Envoyer'),
        ),
      ],
    );
  }

  // 3. La vérité sur l'envoi : parti, ou gardé faute de réseau
  Widget _done(IncidentKind kind, _Sending sending) {
    final (icon, color, title, text) = switch (sending) {
      _Sending.running => (
          Icons.cloud_upload,
          Brand.slate,
          'Envoi en cours',
          'C\'est déjà gardé sur le téléphone.',
        ),
      _Sending.sent => (
          Icons.check_circle,
          const Color(0xFF047857),
          'Signalement envoyé',
          'Votre bureau le voit maintenant.',
        ),
      _Sending.kept => (
          Icons.cloud_off,
          const Color(0xFFB45309),
          'Pas de réseau',
          'Le signalement est gardé et partira tout seul. Si c\'est urgent, '
              'appelez.',
        ),
    };
    final urgent = sending == _Sending.kept || kind == IncidentKind.intrusion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (sending == _Sending.running)
                const SizedBox(
                  width: 72,
                  height: 72,
                  child: CircularProgressIndicator(strokeWidth: 6),
                )
              else
                Icon(icon, size: 88, color: color),
              const SizedBox(height: 20),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: Brand.fontFamily,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 16, height: 1.4, color: Brand.slate),
              ),
            ],
          ),
        ),
        ?_callButton(strong: urgent),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(56),
            textStyle:
                const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          child: const Text('Terminé'),
        ),
      ],
    );
  }
}

class _KindTile extends StatelessWidget {
  const _KindTile({required this.kind, required this.onTap});

  final IncidentKind kind;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kind.color,
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.all(12),
          // Petit écran ou gros caractères : tout rétrécit, rien n'est coupé.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(kind.icon, size: 72, color: Colors.white),
                const SizedBox(height: 10),
                Text(
                  kind.label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: Brand.fontFamily,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _KindHeader extends StatelessWidget {
  const _KindHeader({required this.kind, required this.onChange});

  final IncidentKind kind;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        CircleAvatar(
          radius: 30,
          backgroundColor: kind.color,
          child: Icon(kind.icon, size: 32, color: Colors.white),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            kind.label,
            style: const TextStyle(
              fontFamily: Brand.fontFamily,
              fontSize: 24,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        TextButton(onPressed: onChange, child: const Text('Changer')),
      ],
    );
  }
}
