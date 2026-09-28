library;

import 'models.dart';

abstract interface class PlaceProvider {
  String get providerId;
  List<PlaceCandidate> search(String query, {GeoBounds? bounds});
  PlaceCandidate resolve(Coordinate coordinate);
}
