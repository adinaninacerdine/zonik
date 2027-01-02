import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/phone_dialer.dart';
import 'login_qr_screen.dart';
import 'supervisor_controller.dart';
import 'supervisor_models.dart';

/// Administration des agents depuis le téléphone : voir qui est rattaché à
/// quel site, rattacher un agent, en créer un. Ouvert à l'administrateur du
/// compte et au superviseur.

String _initials(String name) {
  final parts =
      name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  final first = parts.first.substring(0, 1);
  final second = parts.length > 1 ? parts[1].substring(0, 1) : '';
  return (first + second).toUpperCase();
}

/// Recherche tolérante : minuscules, sans les accents courants.
String _fold(String text) {
  const from = 'àâäéèêëîïôöùûüç';
  const to = 'aaaeeeeiioouuuc';
  final lower = text.toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    final i = from.indexOf(char);
    out.write(i >= 0 ? to[i] : char);
  }
  return out.toString();
}

String _apiMessage(ApiException e) {
  if (e.isForbidden) {
    return 'Votre compte n\'a pas le droit de modifier les agents.';
  }
  return e.message;
}

/// Île et état GPS d'un site, ou rien s'il n'y a rien à dire.
Widget? _siteSubtitle(SupSite site) {
  final parts = [
    if (site.island != null && site.island!.isNotEmpty) site.island!,
    if (!site.located) 'sans position GPS',
  ];
  return parts.isEmpty ? null : Text(parts.join(' · '));
}

/// Choix fait dans la liste des sites ([site] null = « Aucun site »).
class _SiteChoice {
  const _SiteChoice(this.site);
  final SupSite? site;
}

/// Liste des sites dans un panneau : renvoie le choix, ou null si fermé.
Future<_SiteChoice?> _pickSite(
  BuildContext context, {
  required String title,
  required List<SupSite> sites,
  required String? currentSiteId,
}) {
  return showModalBottomSheet<_SiteChoice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.92,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Le site de rattachement fixe la zone dans laquelle l\'agent '
              'doit pointer.',
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ),
          for (final site in sites)
            ListTile(
              leading: Icon(
                site.located ? Icons.place : Icons.location_off,
                color: site.located ? Brand.ink : Colors.grey.shade500,
              ),
              title: Text(site.name, overflow: TextOverflow.ellipsis),
              subtitle: _siteSubtitle(site),
              trailing: site.id == currentSiteId
                  ? const Icon(Icons.check_circle, color: Color(0xFF047857))
                  : null,
              onTap: () => Navigator.of(sheetContext).pop(_SiteChoice(site)),
            ),
          const Divider(height: 1),
          ListTile(
            leading: Icon(Icons.block, color: Colors.grey.shade600),
            title: const Text('Aucun site'),
            subtitle: const Text('L\'agent n\'est rattaché à aucune zone.'),
            trailing: currentSiteId == null
                ? const Icon(Icons.check_circle, color: Color(0xFF047857))
                : null,
            onTap: () =>
                Navigator.of(sheetContext).pop(const _SiteChoice(null)),
          ),
        ],
      ),
    ),
  );
}

/// Enregistre le rattachement et prévient l'utilisateur. Renvoie true si
/// le serveur a accepté.
Future<bool> _assignAgent(
  BuildContext context,
  WidgetRef ref, {
  required SupEmployee agent,
  required SupSite? site,
}) async {
  final repo = ref.read(supervisorRepositoryProvider);
  final messenger = ScaffoldMessenger.of(context);
  try {
    await repo.assignAgent(agent.id, site?.id);
  } on ApiException catch (e) {
    if (e.isUnauthorized && context.mounted) {
      await ref.read(supervisorAuthProvider.notifier).logout();
      return false;
    }
    messenger.showSnackBar(SnackBar(content: Text(_apiMessage(e))));
    return false;
  }
  if (context.mounted) {
    // L'annuaire, la carte et la liste des sites reprennent le changement.
    ref.invalidate(agentDirectoryProvider);
    unawaited(ref.read(liveControllerProvider.notifier).refresh());
  }
  messenger.showSnackBar(SnackBar(
    content: Text(site == null
        ? '${agent.fullName} n\'est plus rattaché à un site.'
        : '${agent.fullName} rattaché à « ${site.name} » ✓'),
  ));
  return true;
}

class _DirectoryError extends StatelessWidget {
  const _DirectoryError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 48, color: Colors.grey),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
          ],
        ),
      ),
    );
  }
}

class _AgentAvatar extends StatelessWidget {
  const _AgentAvatar({required this.agent});

  final SupEmployee agent;

  @override
  Widget build(BuildContext context) {
    return CircleAvatar(
      backgroundColor: agent.active ? Brand.limeSoft : Colors.grey.shade200,
      child: Text(
        _initials(agent.fullName),
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: agent.active ? Brand.ink : Colors.grey.shade600,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Onglet Agents
// ---------------------------------------------------------------------------

/// Tous les agents du compte avec leur site de rattachement.
class AgentsTab extends ConsumerStatefulWidget {
  const AgentsTab({super.key});

  @override
  ConsumerState<AgentsTab> createState() => _AgentsTabState();
}

class _AgentsTabState extends ConsumerState<AgentsTab> {
  final _searchController = TextEditingController();
  String _query = '';
  bool _onlyUnassigned = false;
  String? _busyId;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Ce qu'on peut faire pour un agent : connecter son téléphone, changer son
  /// site, l'appeler.
  Future<void> _openAgent(SupEmployee agent, AgentDirectory dir) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(agent.fullName,
                    style: Theme.of(sheetContext).textTheme.titleLarge),
              ),
              if (agent.active)
                ListTile(
                  leading: const Icon(Icons.qr_code_2, size: 32),
                  title: const Text('Connecter son téléphone'),
                  subtitle: const Text('Il scanne un QR code, sans PIN'),
                  onTap: () => Navigator.of(sheetContext).pop('qr'),
                ),
              ListTile(
                leading: const Icon(Icons.edit_location_alt_outlined),
                title: const Text('Changer de site'),
                subtitle: Text(dir.siteName(agent.siteId) ?? 'Aucun site'),
                onTap: () => Navigator.of(sheetContext).pop('site'),
              ),
              if (agent.phone != null)
                ListTile(
                  leading: const Icon(Icons.call),
                  title: const Text('Appeler'),
                  subtitle: Text(agent.phone!),
                  onTap: () => Navigator.of(sheetContext).pop('call'),
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'qr':
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) =>
                LoginQrScreen(employeeId: agent.id, name: agent.fullName),
          ),
        );
      case 'site':
        await _changeSite(agent, dir);
      case 'call':
        await PhoneDialer.dial(agent.phone!);
    }
  }

  Future<void> _changeSite(SupEmployee agent, AgentDirectory dir) async {
    final choice = await _pickSite(
      context,
      title: agent.fullName,
      sites: dir.sites,
      currentSiteId: agent.siteId,
    );
    if (choice == null || !mounted) return;
    if (choice.site?.id == agent.siteId) return;
    setState(() => _busyId = agent.id);
    await _assignAgent(context, ref, agent: agent, site: choice.site);
    if (mounted) setState(() => _busyId = null);
  }

  @override
  Widget build(BuildContext context) {
    final directory = ref.watch(agentDirectoryProvider);
    final canConfigure = ref.watch(supervisorAuthProvider).value?.canConfigure ?? false;

    Future<void> reload() => ref.refresh(agentDirectoryProvider.future);

    return directory.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => _DirectoryError(
        message: e.toString(),
        onRetry: () => ref.invalidate(agentDirectoryProvider),
      ),
      data: (dir) {
        final unassigned =
            dir.agents.where((a) => a.active && a.siteId == null).length;
        final needle = _fold(_query.trim());
        final agents = dir.agents.where((a) {
          if (_onlyUnassigned && !(a.active && a.siteId == null)) return false;
          if (needle.isEmpty) return true;
          final haystack = _fold(
              '${a.fullName} ${a.matricule} ${dir.siteName(a.siteId) ?? ''}');
          return haystack.contains(needle);
        }).toList();

        return RefreshIndicator(
          onRefresh: reload,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: TextField(
                  controller: _searchController,
                  onChanged: (v) => setState(() => _query = v),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Agent, matricule ou site',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Effacer',
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                          ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text('Tous ${dir.agents.length}'),
                      selected: !_onlyUnassigned,
                      onSelected: (_) =>
                          setState(() => _onlyUnassigned = false),
                    ),
                    ChoiceChip(
                      avatar: const Icon(Icons.location_off, size: 16),
                      label: Text('Sans site $unassigned'),
                      selected: _onlyUnassigned,
                      onSelected: (_) =>
                          setState(() => _onlyUnassigned = true),
                    ),
                  ],
                ),
              ),
              if (agents.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    dir.agents.isEmpty
                        ? 'Aucun agent pour ce compte.'
                        : _onlyUnassigned && needle.isEmpty
                            ? 'Tous les agents actifs ont un site ✓'
                            : 'Aucun agent ne correspond.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                ),
              for (final agent in agents) ...[
                ListTile(
                  enabled: _busyId == null,
                  onTap: canConfigure ? () => _openAgent(agent, dir) : null,
                  leading: _AgentAvatar(agent: agent),
                  title: Text(agent.fullName, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    [
                      agent.matricule,
                      dir.siteName(agent.siteId) ?? 'Aucun site',
                      if (!agent.active) 'désactivé',
                    ].where((s) => s.isNotEmpty).join(' · '),
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: _busyId == agent.id
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : canConfigure
                          ? const Icon(Icons.chevron_right)
                          : null,
                ),
                const Divider(height: 1),
              ],
              // Place pour le bouton « Nouvel agent ».
              const SizedBox(height: 88),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Rattacher des agents à un site (depuis le détail du site)
// ---------------------------------------------------------------------------

class AssignAgentScreen extends ConsumerStatefulWidget {
  const AssignAgentScreen({super.key, required this.site});

  final SupSite site;

  @override
  ConsumerState<AssignAgentScreen> createState() => _AssignAgentScreenState();
}

class _AssignAgentScreenState extends ConsumerState<AssignAgentScreen> {
  String _query = '';
  String? _busyId;

  Future<void> _attach(SupEmployee agent, AgentDirectory dir) async {
    final current = dir.siteName(agent.siteId);
    if (current != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Changer de site ?'),
          content: Text(
            '${agent.fullName} est rattaché à « $current ». '
            'Le rattacher à « ${widget.site.name} » ?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Rattacher'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _busyId = agent.id);
    await _assignAgent(context, ref, agent: agent, site: widget.site);
    if (mounted) setState(() => _busyId = null);
  }

  Future<void> _detach(SupEmployee agent) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Retirer du site ?'),
        content: Text(
          '${agent.fullName} ne sera plus rattaché à « ${widget.site.name} ».',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Retirer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = agent.id);
    await _assignAgent(context, ref, agent: agent, site: null);
    if (mounted) setState(() => _busyId = null);
  }

  @override
  Widget build(BuildContext context) {
    final directory = ref.watch(agentDirectoryProvider);
    final caption = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.4,
      color: Colors.grey.shade600,
    );

    return Scaffold(
      appBar: AppBar(title: Text('Agents · ${widget.site.name}')),
      body: directory.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => _DirectoryError(
          message: e.toString(),
          onRetry: () => ref.invalidate(agentDirectoryProvider),
        ),
        data: (dir) {
          final needle = _fold(_query.trim());
          bool matches(SupEmployee a) =>
              needle.isEmpty ||
              _fold('${a.fullName} ${a.matricule}').contains(needle);
          final active = dir.agents.where((a) => a.active).toList();
          final attached = active
              .where((a) => a.siteId == widget.site.id && matches(a))
              .toList();
          final others = active
              .where((a) => a.siteId != widget.site.id && matches(a))
              .toList();

          Widget tile(SupEmployee agent, {required bool isAttached}) {
            final busy = _busyId == agent.id;
            return ListTile(
              leading: _AgentAvatar(agent: agent),
              title: Text(agent.fullName, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                isAttached
                    ? agent.matricule
                    : '${agent.matricule} · '
                        '${dir.siteName(agent.siteId) ?? 'Aucun site'}',
                overflow: TextOverflow.ellipsis,
              ),
              trailing: busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : isAttached
                      ? TextButton(
                          onPressed:
                              _busyId == null ? () => _detach(agent) : null,
                          child: const Text('Retirer'),
                        )
                      : FilledButton.tonal(
                          onPressed: _busyId == null
                              ? () => _attach(agent, dir)
                              : null,
                          child: const Text('Rattacher'),
                        ),
            );
          }

          return ListView(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  decoration: const InputDecoration(
                    hintText: 'Chercher un agent ou un matricule',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('RATTACHÉS À CE SITE (${attached.length})',
                    style: caption),
              ),
              if (attached.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    needle.isEmpty
                        ? 'Aucun agent rattaché pour l\'instant.'
                        : 'Aucun agent rattaché ne correspond.',
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                ),
              for (final agent in attached) tile(agent, isAttached: true),
              const Divider(height: 24),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text('AUTRES AGENTS (${others.length})', style: caption),
              ),
              for (final agent in others) tile(agent, isAttached: false),
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Nouvel agent
// ---------------------------------------------------------------------------

class NewAgentScreen extends ConsumerStatefulWidget {
  const NewAgentScreen({super.key});

  @override
  ConsumerState<NewAgentScreen> createState() => _NewAgentScreenState();
}

class _NewAgentScreenState extends ConsumerState<NewAgentScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _matriculeController = TextEditingController();
  final _pinController = TextEditingController();
  SupSite? _site;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _matriculeController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _chooseSite(List<SupSite> sites) async {
    final choice = await _pickSite(
      context,
      title: 'Site de rattachement',
      sites: sites,
      currentSiteId: _site?.id,
    );
    if (choice == null || !mounted) return;
    setState(() => _site = choice.site);
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final name = _nameController.text.trim();
    final matricule = _matriculeController.text.trim().toUpperCase();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final agent = await ref.read(supervisorRepositoryProvider).createAgent(
            matricule: matricule,
            fullName: name,
            pin: _pinController.text,
            siteId: _site?.id,
          );
      if (!mounted) return;
      ref.invalidate(agentDirectoryProvider);
      unawaited(ref.read(liveControllerProvider.notifier).refresh());
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Agent $matricule créé ✓'),
      ));
      // Dans la foulée, pendant que l'agent est là : connecter son téléphone.
      unawaited(Navigator.of(context).pushReplacement<void, bool>(
        MaterialPageRoute(
          builder: (_) => LoginQrScreen(
            employeeId: agent.id,
            name: agent.fullName,
            justCreated: true,
          ),
        ),
        result: true,
      ));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.isConflict
            ? 'Ce matricule existe déjà dans votre entreprise.'
            : _apiMessage(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Erreur inattendue : $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final sites = ref.watch(agentDirectoryProvider).value?.sites ?? const [];

    return Scaffold(
      appBar: AppBar(title: const Text('Nouvel agent')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Nom complet',
                prefixIcon: Icon(Icons.person),
                border: OutlineInputBorder(),
              ),
              validator: (v) => (v == null || v.trim().length < 2)
                  ? 'Le nom de l\'agent est requis.'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _matriculeController,
              textCapitalization: TextCapitalization.characters,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Matricule',
                helperText: 'Son numéro dans l\'entreprise, unique.',
                prefixIcon: Icon(Icons.badge),
                border: OutlineInputBorder(),
              ),
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? 'Le matricule est requis.'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _pinController,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              decoration: const InputDecoration(
                labelText: 'PIN provisoire (facultatif)',
                helperText: 'Inutile s\'il scanne un QR code ou pointe sur le '
                    'téléphone du site. Sinon 4 à 6 chiffres, à lui remettre.',
                helperMaxLines: 3,
                prefixIcon: Icon(Icons.pin),
                border: OutlineInputBorder(),
              ),
              validator: (v) => (v != null && v.isNotEmpty && v.length < 4)
                  ? 'Le PIN compte 4 à 6 chiffres, ou rien.'
                  : null,
            ),
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: const Icon(Icons.place),
                title: const Text('Site de rattachement'),
                subtitle: Text(_site?.name ?? 'Aucun site (à choisir plus tard)'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _saving ? null : () => _chooseSite(sites),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Colors.red.shade700)),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check),
              label: const Text('Créer l\'agent'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
