import 'package:flutter/material.dart';

import '../../core/brand.dart';
import 'kiosk_models.dart';

/// « Touchez votre nom » : quand le téléphone n'a pas reconnu l'agent, ou pas
/// le bon. Rend l'agent choisi, ou null s'il revient en arrière.
class KioskAgentPicker extends StatefulWidget {
  const KioskAgentPicker({
    super.key,
    required this.roster,
    this.near = const [],
    this.recognised = false,
  });

  final KioskRoster roster;

  /// Agents qui ressemblent au visage scanné, proposés en premier.
  final List<KioskAgent> near;

  /// Le téléphone avait reconnu quelqu'un d'autre.
  final bool recognised;

  @override
  State<KioskAgentPicker> createState() => _KioskAgentPickerState();
}

class _KioskAgentPickerState extends State<KioskAgentPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final searching = _query.trim().isNotEmpty;
    final nearIds = {for (final a in widget.near) a.id};
    final List<KioskAgent> people = searching
        ? findAgents(widget.roster.agents, _query)
        : [
            ...widget.near,
            for (final a in widget.roster.here)
              if (!nearIds.contains(a.id)) a,
          ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Touchez votre nom'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!searching && !widget.recognised && widget.roster.faceEnabled)
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    'Le téléphone ne vous a pas reconnu. C\'est normal la '
                    'première fois.',
                    style: TextStyle(color: Brand.slate, fontSize: 15),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  autocorrect: false,
                  decoration: const InputDecoration(
                    hintText: 'Chercher un nom ou un matricule',
                    prefixIcon: Icon(Icons.search),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(14)),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: people.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                          searching
                              ? 'Aucun agent avec ce nom. Vérifiez '
                                  'l\'orthographe, ou demandez à votre '
                                  'superviseur de vous ajouter.'
                              : 'Cherchez votre nom ci-dessus.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Brand.slate, fontSize: 15, height: 1.4),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                        itemCount: people.length,
                        itemBuilder: (context, i) => _AgentRow(
                          agent: people[i],
                          onTap: () => Navigator.of(context).pop(people[i]),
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

class _AgentRow extends StatelessWidget {
  const _AgentRow({required this.agent, required this.onTap});

  final KioskAgent agent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          onTap: onTap,
          minTileHeight: 68,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          leading: CircleAvatar(
            radius: 22,
            backgroundColor: Brand.limeSoft,
            foregroundColor: Brand.ink,
            child: Text(agent.initials,
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          title: Text(
            agent.name,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          subtitle: agent.matricule.isEmpty ? null : Text(agent.matricule),
        ),
      ),
    );
  }
}
