import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../core/brand.dart';
import 'kiosk_controller.dart';
import 'kiosk_models.dart';

enum KioskPunchResult {
  done,

  /// « Ce n'est pas moi » : l'accueil demande le nom.
  notMe,
}

final _hm = DateFormat('HH:mm');

/// « Bonjour Ali » : un seul grand bouton, celui qui convient (arrivée ou
/// départ). Puis le résultat, et retour à l'accueil pour le suivant.
class KioskPunchScreen extends ConsumerStatefulWidget {
  const KioskPunchScreen({
    super.key,
    required this.identity,
    required this.position,
  });

  final KioskIdentity identity;

  /// Recherche GPS lancée au début du scan.
  final Future<Position?> position;

  @override
  ConsumerState<KioskPunchScreen> createState() => _KioskPunchScreenState();
}

class _KioskPunchScreenState extends ConsumerState<KioskPunchScreen> {
  /// Personne n'appuie : on revient à l'accueil sans rien enregistrer.
  static const _abandon = Duration(seconds: 40);

  /// Le suivant attend : le résultat ne reste pas affiché.
  static const _close = Duration(seconds: 4);

  Timer? _timer;
  bool _saving = false;
  String? _error;
  ({String type, DateTime at, bool located})? _done;

  /// Première fois : on propose d'enregistrer son visage.
  bool _askFace = false;
  bool _faceSaved = false;

  KioskAgent get _agent => widget.identity.agent;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_abandon, () => _leave(KioskPunchResult.done));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _leave(KioskPunchResult result) {
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop(result);
    }
  }

  void _closeSoon() {
    _timer?.cancel();
    _timer = Timer(_close, () => _leave(KioskPunchResult.done));
  }

  Future<void> _record(String type) async {
    if (_saving) return;
    _timer?.cancel();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final position = await widget.position;
      final at = await ref.read(kioskControllerProvider.notifier).punch(
            identity: widget.identity,
            type: type,
            position: position,
          );
      if (!mounted) return;
      final roster = ref.read(kioskControllerProvider).value?.roster;
      setState(() {
        _done = (type: type, at: at, located: position != null);
        _askFace = (roster?.faceEnabled ?? false) &&
            _agent.needsFace &&
            widget.identity.samples.length >= 3 &&
            widget.identity.photo != null;
      });
      if (!_askFace) _closeSoon();
    } catch (e) {
      if (mounted) setState(() => _error = 'Pointage non enregistré : $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveFace(bool yes) async {
    if (yes) {
      try {
        await ref
            .read(kioskControllerProvider.notifier)
            .saveFace(widget.identity);
        if (mounted) setState(() => _faceSaved = true);
      } catch (_) {
        // Le pointage est fait : le visage sera proposé la prochaine fois.
      }
    }
    if (!mounted) return;
    setState(() => _askFace = false);
    _closeSoon();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Brand.ink,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            // Petit écran ou gros caractères : l'écran défile au lieu de
            // couper les boutons du bas.
            child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight),
                  child: IntrinsicHeight(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
                      child: _done == null ? _confirm() : _result(_done!),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // « C'est vous ? »
  // ---------------------------------------------------------------------------

  Widget _confirm() {
    final now = DateTime.now();
    final last = ref.watch(kioskControllerProvider).value?.roster.last[_agent.id];
    final proposal = proposePunch(last, now);
    final already = proposal.already;
    final main = proposal.type;
    final other = main == 'in' ? 'out' : 'in';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(flex: 2),
        Center(
          child: CircleAvatar(
            radius: 48,
            backgroundColor: Brand.night,
            foregroundColor: Brand.lime,
            child: Text(
              _agent.initials,
              style: const TextStyle(
                fontFamily: Brand.fontFamily,
                fontWeight: FontWeight.w800,
                fontSize: 34,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          _agent.name,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontFamily: Brand.fontFamily,
            fontWeight: FontWeight.w800,
            fontSize: 30,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          already != null
              ? '${already.type == 'in' ? 'Votre arrivée est déjà enregistrée' : 'Votre départ est déjà enregistré'} '
                  'à ${_hm.format(already.at)}.'
              : !widget.identity.proven && widget.identity.match == false
                  ? 'Votre visage n\'a pas été reconnu. Vous pouvez pointer, '
                      'le superviseur vérifiera.'
                  : _hm.format(now),
          textAlign: TextAlign.center,
          style: const TextStyle(
              color: Color(0xFFB0BBD4), fontSize: 17, height: 1.4),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFFFF8A8E), fontSize: 15)),
        ],
        const Spacer(flex: 2),
        if (_saving)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: CircularProgressIndicator(color: Brand.lime)),
          )
        else ...[
          if (already != null)
            _BigButton(
              label: 'C\'est bon, merci',
              icon: Icons.check_rounded,
              onPressed: () => _leave(KioskPunchResult.done),
            )
          else
            _BigButton(
              label: main == 'in' ? 'Arrivée' : 'Départ',
              icon: main == 'in' ? Icons.login_rounded : Icons.logout_rounded,
              onPressed: () => _record(main),
            ),
          const SizedBox(height: 10),
          SizedBox(
            height: 52,
            child: TextButton(
              onPressed: () => _record(already != null ? main : other),
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                textStyle: const TextStyle(fontSize: 16),
              ),
              child: Text(
                (already != null ? main : other) == 'in'
                    ? 'Pointer une arrivée'
                    : 'Pointer un départ',
              ),
            ),
          ),
          SizedBox(
            height: 52,
            child: TextButton(
              onPressed: () => _leave(KioskPunchResult.notMe),
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFF8792AE),
                textStyle: const TextStyle(fontSize: 16),
              ),
              child: const Text('Ce n\'est pas moi'),
            ),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // « C'est noté »
  // ---------------------------------------------------------------------------

  Widget _result(({String type, DateTime at, bool located}) done) {
    final doubtful = !widget.identity.proven &&
        (ref.read(kioskControllerProvider).value?.roster.faceEnabled ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(flex: 2),
        Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.3, end: 1),
            duration: const Duration(milliseconds: 450),
            curve: Curves.elasticOut,
            builder: (context, scale, child) =>
                Transform.scale(scale: scale, child: child),
            child: Container(
              width: 116,
              height: 116,
              decoration: const BoxDecoration(
                  color: Brand.lime, shape: BoxShape.circle),
              child: const Icon(Icons.check_rounded, size: 72, color: Brand.ink),
            ),
          ),
        ),
        const SizedBox(height: 26),
        Text(
          done.type == 'in' ? 'Arrivée enregistrée' : 'Départ enregistré',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontFamily: Brand.fontFamily,
            fontWeight: FontWeight.w800,
            fontSize: 28,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '${_agent.name}, ${_hm.format(done.at)}',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xFFB0BBD4), fontSize: 17),
        ),
        if (_faceSaved || doubtful || !done.located) ...[
          const SizedBox(height: 16),
          Text(
            [
              if (_faceSaved)
                'Visage enregistré. La prochaine fois, le téléphone vous '
                    'reconnaîtra.'
              else if (doubtful && !_askFace)
                'Votre superviseur vérifiera ce pointage.',
              if (!done.located) 'Position GPS introuvable.',
            ].join('\n'),
            textAlign: TextAlign.center,
            style: const TextStyle(
                color: Color(0xFFF2C36B), fontSize: 15, height: 1.45),
          ),
        ],
        const Spacer(flex: 2),
        if (_askFace) ...[
          const Text(
            'Enregistrer votre visage ?',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: Colors.white, fontSize: 19, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          const Text(
            'La prochaine fois, vous n\'aurez plus à chercher votre nom. Votre '
            'photo est envoyée au bureau, qui la valide. Elle sert seulement au '
            'pointage.',
            textAlign: TextAlign.center,
            style:
                TextStyle(color: Color(0xFFB0BBD4), fontSize: 15, height: 1.4),
          ),
          const SizedBox(height: 16),
          _BigButton(
            label: 'Oui, enregistrer',
            icon: Icons.face_retouching_natural,
            onPressed: () => _saveFace(true),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 52,
            child: TextButton(
              onPressed: () => _saveFace(false),
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFFB0BBD4),
                textStyle: const TextStyle(fontSize: 16),
              ),
              child: const Text('Plus tard'),
            ),
          ),
        ] else
          _BigButton(
            label: 'Au suivant',
            icon: Icons.arrow_forward_rounded,
            onPressed: () => _leave(KioskPunchResult.done),
          ),
      ],
    );
  }
}

class _BigButton extends StatelessWidget {
  const _BigButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 72,
      child: FilledButton.icon(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: Brand.lime,
          foregroundColor: Brand.ink,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          textStyle: const TextStyle(
            fontFamily: Brand.fontFamily,
            fontWeight: FontWeight.w800,
            fontSize: 22,
          ),
        ),
        icon: Icon(icon, size: 28),
        label: Text(label),
      ),
    );
  }
}
