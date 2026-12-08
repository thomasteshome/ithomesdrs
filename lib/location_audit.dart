import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';

import 'widgets/app_ui.dart';

/// Distance (in metres) within which an expert is considered on-site.
const double kOnSiteRadiusMeters = 200;

const String kLocationOnSite = 'On-Site';
const String kLocationOffSite = 'Off-Site';
const String kLocationUnavailable = 'GPS Unavailable';
const String kLocationUnverified = 'Unverified';

/// Location captured when an expert submits a visit / support report.
class SubmissionLocation {
  const SubmissionLocation({
    this.latitude,
    this.longitude,
    this.accuracy,
    this.distanceMeters,
    required this.status,
  });

  final double? latitude;
  final double? longitude;
  final double? accuracy;
  final double? distanceMeters;
  final String status;

  bool get hasCoordinates => latitude != null && longitude != null;

  bool get isOnSite => status == kLocationOnSite;

  bool get isOffSite => status == kLocationOffSite;

  /// Fields written to the Firestore submission document.
  Map<String, dynamic> toFirestore() => <String, dynamic>{
        'submittedLat': latitude,
        'submittedLng': longitude,
        'submittedAccuracy': accuracy,
        'distanceFromEnterpriseMeters': distanceMeters,
        'locationStatus': status,
      };
}

/// Reads a latitude / longitude pair out of stored enterprise data. Handles
/// GeoPoint, num and string flavours so legacy records still resolve.
({double lat, double lng})? enterpriseCoordinates(Map<String, dynamic>? data) {
  if (data == null) return null;
  final lat = _coordinateValue(data['lat'] ?? data['latitude'], latitude: true);
  final lng =
      _coordinateValue(data['lng'] ?? data['longitude'], latitude: false);
  if (lat == null || lng == null) return null;
  return (lat: lat, lng: lng);
}

double? _coordinateValue(Object? raw, {required bool latitude}) {
  if (raw == null) return null;
  if (raw is GeoPoint) return latitude ? raw.latitude : raw.longitude;
  if (raw is num) return raw.toDouble();
  if (raw is Map) {
    return _coordinateValue(
      raw[latitude ? 'lat' : 'lng'] ??
          raw[latitude ? 'latitude' : 'longitude'],
      latitude: latitude,
    );
  }
  return double.tryParse(raw.toString().trim());
}

/// Looks up the stored coordinates of an enterprise by its name. Returns null
/// when the enterprise cannot be found or has no coordinates recorded.
Future<({double lat, double lng})?> lookupEnterpriseCoordinates(
    String enterpriseName) async {
  final name = enterpriseName.trim();
  if (name.isEmpty) return null;
  try {
    final snap = await FirebaseFirestore.instance
        .collection('enterprises')
        .where('entName', isEqualTo: name)
        .limit(1)
        .get();
    if (snap.docs.isEmpty) return null;
    return enterpriseCoordinates(snap.docs.first.data());
  } catch (_) {
    return null;
  }
}

/// Captures the expert's current device position for a submission.
///
/// Never throws: a denied permission, disabled service or timeout is reported
/// as [kLocationUnavailable] so the report can still be submitted. The
/// enterprise coordinates are optional — when they are missing the raw GPS
/// point is still saved and the status is [kLocationUnverified].
Future<SubmissionLocation> captureSubmissionLocation({
  double? enterpriseLat,
  double? enterpriseLng,
}) async {
  try {
    if (!kIsWeb && !await Geolocator.isLocationServiceEnabled()) {
      return const SubmissionLocation(status: kLocationUnavailable);
    }
    if (!kIsWeb) {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return const SubmissionLocation(status: kLocationUnavailable);
      }
    }
    // On mobile web the browser prompts during getCurrentPosition itself.
    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 15),
      ),
    );
    double? distance;
    if (enterpriseLat != null && enterpriseLng != null) {
      distance = Geolocator.distanceBetween(
        enterpriseLat,
        enterpriseLng,
        position.latitude,
        position.longitude,
      );
    }
    final status = distance == null
        ? kLocationUnverified
        : (distance <= kOnSiteRadiusMeters ? kLocationOnSite : kLocationOffSite);
    return SubmissionLocation(
      latitude: position.latitude,
      longitude: position.longitude,
      accuracy: position.accuracy,
      distanceMeters: distance,
      status: status,
    );
  } catch (_) {
    return const SubmissionLocation(status: kLocationUnavailable);
  }
}

/// Read-only location badge for the Department Head and Dean portals. It only
/// renders fields saved by the expert submission — no GPS access is requested.
class SubmissionLocationAudit extends StatelessWidget {
  const SubmissionLocationAudit({
    super.key,
    required this.data,
    this.compact = false,
  });

  final Map<String, dynamic> data;

  /// Tighter layout for list cards (badge + map button on one row).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final lat = _asDouble(data['submittedLat']);
    final lng = _asDouble(data['submittedLng']);
    final accuracy = _asDouble(data['submittedAccuracy']);
    final distance = _asDouble(data['distanceFromEnterpriseMeters']);
    final status = (data['locationStatus'] ?? '').toString().trim();
    final hasPoint = lat != null && lng != null;

    final Color color;
    final IconData icon;
    final String label;
    if (hasPoint && status == kLocationOnSite) {
      color = const Color(0xFF15803D);
      icon = Icons.verified_rounded;
      label = 'On-Site Verified';
    } else if (hasPoint && status == kLocationOffSite) {
      color = const Color(0xFFB91C1C);
      icon = Icons.wrong_location_rounded;
      label = distance == null
          ? 'Off-Site'
          : 'Off-Site: ${_distanceLabel(distance)} away';
    } else {
      color = const Color(0xFFB45309);
      icon = Icons.location_off_rounded;
      label = 'Location Unavailable';
    }

    final detail = accuracy == null
        ? null
        : '±${accuracy.toStringAsFixed(0)} m accuracy';

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 10,
        vertical: compact ? 6 : 8,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w700, color: color),
            ),
          ),
          if (detail != null && !compact) ...[
            const SizedBox(width: 6),
            Text(detail,
                style: const TextStyle(
                    fontSize: 11, color: AppPalette.textMuted)),
          ],
          if (hasPoint) ...[
            const SizedBox(width: 6),
            TextButton.icon(
              onPressed: () => _openOnMap(lat, lng),
              icon: const Icon(Icons.map_outlined, size: 14),
              label: const Text('Map', style: TextStyle(fontSize: 11)),
              style: TextButton.styleFrom(
                foregroundColor: AppPalette.primary,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Future<void> _openOnMap(double lat, double lng) async {
  try {
    await launchUrl(
      Uri.parse('https://www.google.com/maps?q=$lat,$lng'),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    // Nothing actionable on the read-only portals if no browser is available.
  }
}

double? _asDouble(Object? raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw.toString().trim());
}

String _distanceLabel(double meters) {
  if (meters < 1000) return '${meters.round()} m';
  return '${(meters / 1000).toStringAsFixed(1)} km';
}
