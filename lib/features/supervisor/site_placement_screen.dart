import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import 'supervisor_controller.dart';
import 'supervisor_models.dart';

const _tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
const _userAgentPackage = 'com.zonik.pointage';
const _defaultCenter = LatLng(-11.7022, 43.2551);
const _islands = ['Ngazidja', 'Ndzuani', 'Mwali'];

/// Au-delà, la position est jugée trop imprécise pour fixer un site : on
/// prévient (sans bloquer : l'admin peut aussi placer le point à la main).
const _goodAccuracyM = 25.0;

/// Fenêtre où l'on garde le meilleur fix GPS reçu.
const _bestFixWindow = Duration(seconds: 20);

/// Création ou repositionnement d'un site depuis le terrain : l'admin se
/// tient devant le site, l'app prend la position du téléphone (ou un appui
/// sur la carte), il règle le rayon et enregistre.
class SitePlacementScreen extends ConsumerStatefulWidget {
  const SitePlacementScreen({super.key, this.site});

  /// null = nouveau site.
  final SupSite? site;

  @override
  ConsumerState<SitePlacementScreen> createState() =>
      _SitePlacementScreenState();
}

class _SitePlacementScreenState extends ConsumerState<SitePlacementScreen> {
  final _mapController = MapController();
  late final TextEditingController _nameController;
  late String? _island;
  late double _radius;

  /// Point retenu pour le site.
  LatLng? _point;

  /// Dernier fix et meilleur fix récent du téléphone.
  Position? _fix;
  final List<Position> _recent = [];
  StreamSubscription<Position>? _gpsSub;
  String? _gpsError;
  bool _saving = false;
  String? _saveError;
  bool _followGps = true;

  bool get _isNew => widget.site == null;

  @override
  void initState() {
    super.initState();
    final site = widget.site;
    _nameController = TextEditingController(text: site?.name ?? '');
    _island = site?.island ?? _islands.first;
    _radius = (site?.radiusM ?? 150).clamp(20, 1000).toDouble();
    if (site != null && site.located) {
      _point = LatLng(site.lat!, site.lng!);
      _followGps = false;
    }
    _startGps();
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    _nameController.dispose();
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _startGps() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        setState(() => _gpsError = 'Activez la localisation (GPS) du téléphone.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (!mounted) return;
        setState(() => _gpsError =
            'Autorisez l\'accès à la position dans les réglages de l\'app.');
        return;
      }
      _gpsSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
        ),
      ).listen(_onFix, onError: (Object e) {
        if (mounted) setState(() => _gpsError = 'GPS indisponible : $e');
      });
    } catch (e) {
      if (mounted) setState(() => _gpsError = 'GPS indisponible : $e');
    }
  }

  void _onFix(Position p) {
    if (!mounted) return;
    final now = DateTime.now();
    _recent
      ..add(p)
      ..removeWhere((f) => now.difference(f.timestamp) > _bestFixWindow);
    setState(() {
      _fix = p;
      _gpsError = null;
    });
    // Tant qu'aucun point n'est choisi, la carte suit le téléphone.
    if (_followGps && _point == null) {
      _mapController.move(LatLng(p.latitude, p.longitude), 17);
    }
  }

  /// Fix le plus précis des dernières secondes (le GPS s'affine en restant
  /// immobile quelques instants).
  Position? get _bestFix {
    if (_recent.isEmpty) return _fix;
    return _recent.reduce((a, b) => a.accuracy <= b.accuracy ? a : b);
  }

  void _useMyPosition() {
    final best = _bestFix;
    if (best == null) return;
    if (best.isMocked) {
      setState(() => _saveError =
          'Position simulée détectée sur ce téléphone : désactivez l\'app de faux GPS.');
      return;
    }
    final point = LatLng(best.latitude, best.longitude);
    setState(() {
      _point = point;
      _followGps = false;
      _saveError = null;
    });
    _mapController.move(point, 17);
  }

  Future<void> _save() async {
    final point = _point;
    final name = _nameController.text.trim();
    if (point == null) {
      setState(() => _saveError = 'Choisissez d\'abord la position du site.');
      return;
    }
    if (name.isEmpty) {
      setState(() => _saveError = 'Le nom du site est requis.');
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final repo = ref.read(supervisorRepositoryProvider);
    try {
      if (_isNew) {
        await repo.createSite(
          name: name,
          island: _island,
          lat: point.latitude,
          lng: point.longitude,
          radiusM: _radius,
        );
      } else {
        await repo.updateSite(
          widget.site!.id,
          name: name,
          island: _island,
          lat: point.latitude,
          lng: point.longitude,
          radiusM: _radius,
        );
      }
      if (!mounted) return;
      // La carte et la liste reprennent le site à jour.
      unawaited(ref.read(liveControllerProvider.notifier).refresh());
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_isNew ? 'Site « $name » créé ✓' : 'Site « $name » positionné ✓'),
      ));
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = e.statusCode == 403
            ? 'Votre compte n\'a pas le droit de modifier les sites.'
            : e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = 'Erreur inattendue : $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final fix = _fix;
    final best = _bestFix;
    final accuracy = best?.accuracy;
    final goodFix = accuracy != null && accuracy <= _goodAccuracyM;
    final point = _point;
    final initialCenter = point ??
        (fix != null ? LatLng(fix.latitude, fix.longitude) : _defaultCenter);

    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'Nouveau site' : 'Positionner le site'),
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: initialCenter,
                    initialZoom: point != null || fix != null ? 17.0 : 12.0,
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                    ),
                    // Un appui sur la carte place le site à cet endroit.
                    onTap: (_, latLng) => setState(() {
                      _point = latLng;
                      _followGps = false;
                      _saveError = null;
                    }),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: _tileUrl,
                      userAgentPackageName: _userAgentPackage,
                      maxZoom: 19,
                    ),
                    CircleLayer(
                      circles: [
                        if (point != null)
                          CircleMarker(
                            point: point,
                            radius: _radius,
                            useRadiusInMeter: true,
                            color: Brand.lime.withValues(alpha: 0.3),
                            borderColor: Brand.ink,
                            borderStrokeWidth: 2,
                          ),
                        if (fix != null)
                          CircleMarker(
                            point: LatLng(fix.latitude, fix.longitude),
                            radius: fix.accuracy,
                            useRadiusInMeter: true,
                            color: Colors.blue.withValues(alpha: 0.12),
                            borderColor: Colors.blue.withValues(alpha: 0.4),
                            borderStrokeWidth: 1,
                          ),
                      ],
                    ),
                    MarkerLayer(
                      markers: [
                        if (fix != null)
                          Marker(
                            point: LatLng(fix.latitude, fix.longitude),
                            width: 18,
                            height: 18,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.blue,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 3),
                              ),
                            ),
                          ),
                        if (point != null)
                          Marker(
                            point: point,
                            width: 40,
                            height: 40,
                            alignment: Alignment.topCenter,
                            child: Icon(Icons.location_on,
                                size: 40, color: Brand.ink),
                          ),
                      ],
                    ),
                    const SimpleAttributionWidget(source: Text('OpenStreetMap')),
                  ],
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  top: 12,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          Icon(
                            Icons.gps_fixed,
                            size: 18,
                            color: _gpsError != null
                                ? Colors.red
                                : goodFix
                                    ? Colors.green.shade700
                                    : Colors.orange.shade800,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _gpsError ??
                                  (accuracy == null
                                      ? 'Recherche du GPS…'
                                      : goodFix
                                          ? 'Précision ±${accuracy.round()} m : bonne'
                                          : 'Précision ±${accuracy.round()} m : restez immobile à l\'air libre'),
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  OutlinedButton.icon(
                    onPressed: best == null || _saving ? null : _useMyPosition,
                    icon: const Icon(Icons.my_location),
                    label: Text(best == null
                        ? 'En attente du GPS…'
                        : 'Utiliser ma position (±${best.accuracy.round()} m)'),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    point == null
                        ? 'Ou touchez la carte à l\'endroit exact du site.'
                        : 'Position : ${point.latitude.toStringAsFixed(6)}, '
                            '${point.longitude.toStringAsFixed(6)} — touchez la carte pour ajuster.',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _nameController,
                    decoration: const InputDecoration(
                      labelText: 'Nom du site',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    textCapitalization: TextCapitalization.sentences,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final island in {
                        ..._islands,
                        if (_island != null && _island!.isNotEmpty) _island!,
                      })
                        ChoiceChip(
                          label: Text(island),
                          selected: _island == island,
                          onSelected: (_) => setState(() => _island = island),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Text('Rayon'),
                      Expanded(
                        child: Slider(
                          value: _radius,
                          min: 20,
                          max: 1000,
                          divisions: 98,
                          label: '${_radius.round()} m',
                          onChanged: (v) => setState(() => _radius = v),
                        ),
                      ),
                      SizedBox(
                        width: 64,
                        child: Text('${_radius.round()} m',
                            textAlign: TextAlign.right),
                      ),
                    ],
                  ),
                  if (_saveError != null) ...[
                    Text(
                      _saveError!,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check),
                    label: Text(_isNew ? 'Créer le site' : 'Enregistrer la position'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
