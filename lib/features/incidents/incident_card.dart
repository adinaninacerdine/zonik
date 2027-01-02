import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/phone_dialer.dart';
import '../supervisor/supervisor_controller.dart';
import 'incident_models.dart';
import 'incident_style.dart';

final _stamp = DateFormat('dd/MM HH:mm');

/// Un signalement à traiter, chez le superviseur : voir, rappeler, régler.
class IncidentCard extends ConsumerStatefulWidget {
  const IncidentCard({super.key, required this.incident});

  final Incident incident;

  @override
  ConsumerState<IncidentCard> createState() => _IncidentCardState();
}

class _IncidentCardState extends ConsumerState<IncidentCard> {
  bool _busy = false;

  Incident get _i => widget.incident;

  Future<void> _handle(String status, {String? note}) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(supervisorRepositoryProvider)
          .handleIncident(_i.id, status: status, note: note);
      if (mounted) ref.invalidate(supervisorIncidentsProvider);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _close() async {
    final note = await showDialog<String>(
      context: context,
      builder: (_) => const _CloseDialog(),
    );
    if (note != null && mounted) await _handle('closed', note: note);
  }

  Future<void> _call() async {
    final number = _i.phone;
    if (number == null) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!await PhoneDialer.dial(number)) {
      messenger.showSnackBar(SnackBar(content: Text('Numéro : $number')));
    }
  }

  Future<void> _showPhoto() async {
    final messenger = ScaffoldMessenger.of(context);
    final ({String url, Map<String, String> headers}) photo;
    try {
      photo = await ref.read(supervisorRepositoryProvider).incidentPhoto(_i.id);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: InteractiveViewer(
          child: Image.network(
            photo.url,
            headers: photo.headers,
            fit: BoxFit.contain,
            loadingBuilder: (_, child, progress) => progress == null
                ? child
                : const SizedBox(
                    height: 240,
                    child: Center(child: CircularProgressIndicator()),
                  ),
            errorBuilder: (_, _, _) => const Padding(
              padding: EdgeInsets.all(32),
              child: Text('Photo indisponible, vérifiez le réseau.'),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i = _i;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: i.isNew
            ? BorderSide(color: i.kind.color, width: 2)
            : BorderSide.none,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: i.kind.color,
                  child: Icon(i.kind.icon, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${i.kind.label}, ${i.siteName ?? 'site inconnu'}',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        '${_stamp.format(i.reportedAt)} · ${i.who}',
                        style: const TextStyle(color: Brand.slate),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 4,
              children: [
                if (i.hasPhoto)
                  TextButton.icon(
                    onPressed: _showPhoto,
                    icon: const Icon(Icons.photo),
                    label: const Text('Photo'),
                  ),
                if (i.phone != null)
                  TextButton.icon(
                    onPressed: _call,
                    icon: const Icon(Icons.call),
                    label: const Text('Appeler'),
                  ),
                if (i.isNew)
                  TextButton.icon(
                    onPressed: _busy ? null : () => _handle('seen'),
                    icon: const Icon(Icons.visibility),
                    label: const Text('Vu'),
                  ),
                TextButton.icon(
                  onPressed: _busy ? null : _close,
                  icon: const Icon(Icons.check),
                  label: const Text('Réglé'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Ce qui a été fait, si on veut le dire : c'est gardé dans la main courante.
class _CloseDialog extends StatefulWidget {
  const _CloseDialog();

  @override
  State<_CloseDialog> createState() => _CloseDialogState();
}

class _CloseDialogState extends State<_CloseDialog> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Problème réglé ?'),
      content: TextField(
        controller: _note,
        maxLines: 3,
        maxLength: 500,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Ce qui a été fait (facultatif)',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_note.text.trim()),
          child: const Text('Réglé'),
        ),
      ],
    );
  }
}
