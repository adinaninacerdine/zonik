import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../core/brand.dart';
import '../attendance/connection_status.dart';
import '../attendance/duty_status.dart' show formatDuty;
import '../incidents/report_screen.dart';
import '../liveness/liveness_screen.dart';
import '../rounds/round_screen.dart';
import 'kiosk_agent_picker.dart';
import 'kiosk_controller.dart';
import 'kiosk_models.dart';
import 'kiosk_punch_screen.dart';
import 'kiosk_settings_screen.dart';

final _hm = DateFormat('HH:mm');

/// Accueil du téléphone de site. Un seul geste pour tout le monde : montrer
/// son visage. Aucun compte, aucun code, et ça marche sans réseau.
class KioskHomeScreen extends ConsumerStatefulWidget {
  const KioskHomeScreen({super.key});

  @override
  ConsumerState<KioskHomeScreen> createState() => _KioskHomeScreenState();
}

class _KioskHomeScreenState extends ConsumerState<KioskHomeScreen>
    with WidgetsBindingObserver {
  Timer? _clock;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clock = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(kioskControllerProvider.notifier).kick());
    }
  }

  KioskRoster get _roster =>
      ref.read(kioskControllerProvider).value?.roster ?? KioskRoster.empty;

  /// Scanne un visage et dit à qui il est. Null si l'agent a renoncé.
  Future<({KioskIdentity? identity, LivenessResult scan})?> _scanFace() async {
    final roster = _roster;
    final scan = await Navigator.of(context).push<LivenessResult>(
      MaterialPageRoute(
        builder: (_) => LivenessScreen(
          mode: LivenessMode.identify,
          // Sans la vérification du visage, une image suffit : la photo témoin.
          enough: (samples) =>
              !roster.faceEnabled || isObvious(samples, roster.agents),
        ),
      ),
    );
    if (scan == null) return null;
    final found = searchFace(scan.samples, roster.agents);
    final agent = found.agent;
    return (
      identity: agent == null
          ? null
          : KioskIdentity(
              agent: agent,
              proven: true,
              score: found.score,
              match: true,
              photo: scan.photoJpeg,
              samples: scan.samples,
            ),
      scan: scan,
    );
  }

  /// L'agent touche son nom : pas reconnu, ou reconnu à tort.
  Future<KioskIdentity?> _askName(LivenessResult scan, {KioskAgent? not}) async {
    final near = searchFace(scan.samples, _roster.agents).near;
    final agent = await Navigator.of(context).push<KioskAgent>(
      MaterialPageRoute(
        builder: (_) => KioskAgentPicker(
          roster: _roster,
          near: [
            for (final a in near)
              if (a.id != not?.id) a,
          ],
          recognised: not != null,
        ),
      ),
    );
    return agent == null
        ? null
        : claimIdentity(agent, scan.samples, photo: scan.photoJpeg);
  }

  Future<void> _guard(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _punch() => _guard(() async {
        // Le GPS cherche pendant que l'agent montre son visage.
        final Future<Position?> position =
            ref.read(kioskControllerProvider.notifier).position();
        final seen = await _scanFace();
        if (seen == null || !mounted) return;
        var identity = seen.identity;
        KioskAgent? not;
        while (true) {
          identity ??= await _askName(seen.scan, not: not);
          if (identity == null || !mounted) return;
          final result = await Navigator.of(context).push<KioskPunchResult>(
            MaterialPageRoute(
              builder: (_) => KioskPunchScreen(
                identity: identity!,
                position: position,
              ),
            ),
          );
          if (result != KioskPunchResult.notMe || !mounted) return;
          not = identity.agent;
          identity = null;
        }
      });

  Future<void> _round() => _guard(() async {
        final seen = await _scanFace();
        if (seen == null || !mounted) return;
        final identity = seen.identity ?? await _askName(seen.scan);
        final state = ref.read(kioskControllerProvider).value;
        if (identity == null || state == null || !mounted) return;
        final repo = ref.read(kioskRepositoryProvider);
        final controller = ref.read(kioskControllerProvider.notifier);
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => RoundScreen(
              author: RoundAuthor(
                name: identity.agent.name,
                actor: repo.roundActor(state.config, identity.agent),
                scope: repo.roundScope(state.config),
                send: () async {
                  final problem = await controller.kick();
                  return problem == null
                      ? null
                      : 'Gardé sur le téléphone, envoi plus tard ($problem).';
                },
              ),
            ),
          ),
        );
      });

  /// « Signaler » : pas de visage à montrer, une alerte ne doit pas attendre.
  /// Les agents en poste sont proposés, et l'on peut ne rien choisir.
  Future<void> _report() => _guard(() async {
        final controller = ref.read(kioskControllerProvider.notifier);
        final phone = _roster.alertPhone;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ReportScreen(
              report: ReportContext(
                position: controller.position,
                alertPhone: () async => phone,
                save: controller.report,
                send: controller.sendReports,
                people: [
                  for (final p in _roster.onDuty(DateTime.now()))
                    (id: p.agent.id, name: p.agent.name),
                ],
              ),
            ),
          ),
        );
      });

  void _openSettings() {
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const KioskSettingsScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(kioskControllerProvider).value;
    if (state == null) return const Scaffold(backgroundColor: Brand.ink);
    final now = DateTime.now();
    final onDuty = state.roster.onDuty(now);

    return Scaffold(
      backgroundColor: Brand.ink,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            // Tablette : on ne s'étale pas sur toute la largeur.
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          state.config.siteName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontFamily: Brand.fontFamily,
                            fontWeight: FontWeight.w600,
                            fontSize: 18,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ConnectionPill(level: ref.watch(kioskConnectionProvider)),
                      IconButton(
                        tooltip: 'Réglages du téléphone',
                        onPressed: _openSettings,
                        icon: const Icon(Icons.settings_outlined,
                            color: Color(0xFF8792AE)),
                      ),
                    ],
                  ),
                ),
                if (state.revoked) const _RevokedBanner(),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: box.maxHeight),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const SizedBox(height: 12),
                            Text(
                              _hm.format(now),
                              style: const TextStyle(
                                color: Colors.white,
                                fontFamily: Brand.fontFamily,
                                fontWeight: FontWeight.w800,
                                fontSize: 56,
                                height: 1.1,
                                letterSpacing: -1.5,
                              ),
                            ),
                            const SizedBox(height: 24),
                            _PunchCircle(
                              onPressed:
                                  state.revoked || _busy ? null : _punch,
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'Arrivée ou départ : montrez votre visage',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Color(0xFFB0BBD4), fontSize: 16),
                            ),
                            const SizedBox(height: 24),
                            if (state.roster.hasRounds) ...[
                              _WideButton(
                                icon: Icons.directions_walk,
                                label: 'Faire une ronde',
                                onPressed:
                                    state.revoked || _busy ? null : _round,
                              ),
                              const SizedBox(height: 12),
                            ],
                            _WideButton(
                              icon: Icons.campaign,
                              label: 'Signaler un problème',
                              onPressed:
                                  state.revoked || _busy ? null : _report,
                            ),
                            const SizedBox(height: 20),
                            _OnDuty(people: onDuty, now: now),
                            const SizedBox(height: 16),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                  child: _Waiting(state: state),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PunchCircle extends StatelessWidget {
  const _PunchCircle({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Pointer : montrer mon visage',
      child: Material(
        color: onPressed == null ? const Color(0xFF34405F) : Brand.lime,
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: const SizedBox(
            width: 200,
            height: 200,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.face_retouching_natural, size: 84, color: Brand.ink),
                SizedBox(height: 6),
                Text(
                  'Pointer',
                  style: TextStyle(
                    color: Brand.ink,
                    fontFamily: Brand.fontFamily,
                    fontWeight: FontWeight.w800,
                    fontSize: 26,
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

/// Ronde, Signaler : sous le grand bouton de pointage.
class _WideButton extends StatelessWidget {
  const _WideButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 58,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: Brand.lime,
          side: const BorderSide(color: Color(0xFF34405F)),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }
}

/// Qui est en poste ici, et depuis quand.
class _OnDuty extends StatelessWidget {
  const _OnDuty({required this.people, required this.now});

  final List<({KioskAgent agent, DateTime since})> people;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    if (people.isEmpty) {
      return const Text(
        'Personne en poste pour le moment',
        style: TextStyle(color: Color(0xFF8792AE), fontSize: 15),
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              'En poste : ${people.length}',
              style: const TextStyle(
                  color: Color(0xFF8792AE),
                  fontSize: 14,
                  fontWeight: FontWeight.w600),
            ),
          ),
          for (final p in people)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      p.agent.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${_hm.format(p.since)}, ${formatDuty(now.difference(p.since))}',
                    style:
                        const TextStyle(color: Color(0xFFB0BBD4), fontSize: 14),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Ce qui attend d'être envoyé. Écrit pour rassurer : rien n'est perdu.
class _Waiting extends StatelessWidget {
  const _Waiting({required this.state});

  final KioskState state;

  @override
  Widget build(BuildContext context) {
    final n = state.pending;
    final String text;
    if (state.roster.agents.isEmpty) {
      text = 'Liste des agents pas encore reçue : il faut du réseau une fois.';
    } else if (n == 0) {
      text = 'Tout est envoyé';
    } else {
      text = '$n à envoyer. C\'est gardé dans le téléphone.';
    }
    return Text(
      text,
      textAlign: TextAlign.center,
      style: const TextStyle(color: Color(0xFF8792AE), fontSize: 13),
    );
  }
}

class _RevokedBanner extends ConsumerWidget {
  const _RevokedBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF4A1519),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ce téléphone a été désactivé par le bureau. Appelez votre '
            'superviseur : il peut le réactiver sur place.',
            style: TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
          ),
          TextButton(
            onPressed: () => ref.read(kioskControllerProvider.notifier).leave(),
            style: TextButton.styleFrom(
                foregroundColor: Brand.lime, padding: EdgeInsets.zero),
            child: const Text('Aller à l\'écran de connexion'),
          ),
        ],
      ),
    );
  }
}
