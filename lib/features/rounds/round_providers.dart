import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../providers.dart';
import 'round_models.dart';
import 'round_repository.dart';

final roundRepositoryProvider = Provider<RoundRepository>((ref) {
  return RoundRepository(
    db: ref.watch(databaseProvider),
    api: ref.watch(apiClientProvider),
  );
});

/// Auteur des scans d'un agent sur ce téléphone.
String agentActor(Owner owner) => '${owner.tenantSlug}/${owner.matricule}';

/// Points de contrôle connus de l'agent connecté (cache local : disponible
/// hors ligne). null tant que rien n'a été téléchargé.
final agentRoundsContextProvider = FutureProvider<RoundsContext?>((ref) async {
  final owner = ref.watch(ownerProvider);
  if (owner == null) return null;
  return ref.watch(roundRepositoryProvider).cachedContext(owner.tenantSlug);
});
