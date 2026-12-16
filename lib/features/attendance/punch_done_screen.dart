import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/brand.dart';
import '../../providers.dart';
import 'connection_status.dart';
import 'geofence.dart';
import 'punch_flow.dart';

/// Ce qui vient d'être enregistré, pour l'écran de résultat.
class PunchOutcome {
  const PunchOutcome({
    required this.clientUuid,
    required this.type,
    required this.at,
    required this.zone,
    required this.faceMatch,
  });

  final String clientUuid;

  /// 'in' | 'out'
  final String type;
  final DateTime at;
  final ZoneCheck zone;

  /// true reconnu, false à vérifier, null sans empreinte de référence.
  final bool? faceMatch;

  bool get outOfZone => zone.inZone == false;
  bool get faceDoubtful => faceMatch == false;
  bool get clean => !outOfZone && !faceDoubtful;
}

/// Résultat du pointage, en plein écran : enregistré, ou signalé (hors zone,
/// visage non reconnu). Suit l'envoi au serveur en direct.
class PunchDoneScreen extends ConsumerStatefulWidget {
  const PunchDoneScreen({super.key, required this.outcome});

  final PunchOutcome outcome;

  @override
  ConsumerState<PunchDoneScreen> createState() => _PunchDoneScreenState();
}

class _PunchDoneScreenState extends ConsumerState<PunchDoneScreen> {
  Timer? _autoClose;

  /// Un pointage sans souci se referme seul ; un pointage signalé attend que
  /// l'agent ait lu l'explication.
  static const _autoCloseAfter = Duration(seconds: 5);

  @override
  void initState() {
    super.initState();
    if (widget.outcome.clean) {
      _autoClose = Timer(_autoCloseAfter, _close);
    }
  }

  @override
  void dispose() {
    _autoClose?.cancel();
    super.dispose();
  }

  void _close() {
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.outcome;
    final label = o.type == 'in' ? 'Arrivée' : 'Départ';
    final site = o.zone.site?.name;

    final Color accent;
    final Color onAccent;
    final IconData icon;
    final String title;
    if (o.outOfZone) {
      accent = const Color(0xFFE5484D);
      onAccent = Colors.white;
      icon = Icons.gpp_maybe_rounded;
      title = 'Pointage signalé';
    } else if (o.faceDoubtful) {
      accent = const Color(0xFFF2A93B);
      onAccent = Brand.ink;
      icon = Icons.priority_high_rounded;
      title = '$label enregistrée';
    } else {
      accent = Brand.lime;
      onAccent = Brand.ink;
      icon = Icons.check_rounded;
      title = '$label enregistrée';
    }

    final explanations = <String>[
      if (o.outOfZone)
        'Vous êtes à ${formatDistance(o.zone.distanceM)} de $site '
            '(zone de ${o.zone.site!.radiusM.round()} m). Votre superviseur est prévenu.',
      if (o.faceDoubtful)
        'Votre visage n\'a pas été reconnu : ce pointage sera vérifié par votre superviseur.',
    ];

    return Scaffold(
      backgroundColor: Brand.ink,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(
            children: [
              const Spacer(flex: 2),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.3, end: 1),
                duration: const Duration(milliseconds: 520),
                curve: Curves.elasticOut,
                builder: (context, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: accent.withValues(alpha: 0.35),
                        blurRadius: 40,
                        spreadRadius: 6,
                      ),
                    ],
                  ),
                  child: Icon(icon, size: 72, color: onAccent),
                ),
              ),
              const SizedBox(height: 32),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: Brand.fontFamily,
                  fontWeight: FontWeight.w800,
                  fontSize: 28,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [DateFormat('HH:mm').format(o.at), ?site].join(' · '),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFB0BBD4), fontSize: 16),
              ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  _Tag(
                    text: switch (o.faceMatch) {
                      true => 'Visage reconnu',
                      false => 'Visage à vérifier',
                      null => 'Présence vérifiée',
                    },
                    warning: o.faceDoubtful,
                  ),
                  _Tag(
                    text: switch (o.zone.inZone) {
                      true => 'Dans la zone',
                      false => 'Hors zone, ${formatDistance(o.zone.distanceM)}',
                      null => 'Zone non vérifiée',
                    },
                    warning: o.outOfZone,
                  ),
                ],
              ),
              for (final line in explanations) ...[
                const SizedBox(height: 16),
                Text(
                  line,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.45),
                ),
              ],
              const Spacer(flex: 3),
              _SendStatus(clientUuid: o.clientUuid),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton(
                  onPressed: _close,
                  style: FilledButton.styleFrom(
                    backgroundColor: Brand.lime,
                    foregroundColor: Brand.ink,
                    textStyle: const TextStyle(
                      fontFamily: Brand.fontFamily,
                      fontWeight: FontWeight.w600,
                      fontSize: 17,
                    ),
                  ),
                  child: const Text('Terminé'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, required this.warning});

  final String text;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final color = warning ? const Color(0xFFFF8A8E) : Brand.lime;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Où en est l'envoi de CE pointage : envoyé, en cours, ou gardé sur le
/// téléphone faute de réseau.
class _SendStatus extends ConsumerWidget {
  const _SendStatus({required this.clientUuid});

  final String clientUuid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentPunchesProvider).value ?? const [];
    final level = ref.watch(connectionProvider);
    final mine = recent.where((p) => p.clientUuid == clientUuid);
    final punch = mine.isEmpty ? null : mine.first;

    final IconData icon;
    final String text;
    final Color color;
    if (punch != null && punch.synced) {
      icon = Icons.cloud_done_rounded;
      text = 'Envoyé au serveur';
      color = Brand.lime;
    } else if (punch != null && punch.rejected) {
      icon = Icons.error_rounded;
      text = 'Refusé par le serveur : ${punch.lastError ?? 'motif inconnu'}';
      color = const Color(0xFFFF8A8E);
    } else if (level == ConnectionLevel.offline || level == ConnectionLevel.serverDown) {
      icon = Icons.cloud_off_rounded;
      text = 'Gardé sur le téléphone : il partira dès que le réseau revient.';
      color = const Color(0xFFF2C36B);
    } else if (level == ConnectionLevel.sessionExpired) {
      icon = Icons.lock_clock;
      text = 'Gardé sur le téléphone : reconnectez-vous pour l\'envoyer.';
      color = const Color(0xFFF2C36B);
    } else {
      icon = Icons.cloud_upload_rounded;
      text = 'Envoi en cours…';
      color = const Color(0xFFB0BBD4);
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: Row(
        key: ValueKey(text),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
