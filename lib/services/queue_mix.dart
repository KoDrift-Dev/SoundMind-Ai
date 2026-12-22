// Artist-diversity helpers for queue building.
//
// Pure logic, no network: callers pass the candidates they already
// fetched. The queue should feel like a mix — never a run of songs
// by the same singer back to back when alternatives exist.

/// Normalises an artist/channel name for same-singer comparison:
/// lowercases, drops "- Topic"/"VEVO" channel suffixes, and keeps
/// only the primary artist before feat./ft./x/&/, collaborations.
String normalizeArtistName(String artist) {
  var name = artist.toLowerCase().trim();
  name = name.replaceAll(RegExp(r'\s*-\s*topic\s*$'), '');
  name = name.replaceAll(RegExp(r'\s*vevo\s*$'), '');
  name = name.replaceAll(RegExp(r'\s*official\s*$'), '');
  // Primary artist only: "A x B", "A & B", "A feat. B", "A, B".
  name = name.split(RegExp(r'\s+(?:feat\.?|ft\.?|x|&)\s+|,\s*')).first;
  name = name.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF ]'), ' ');
  name = name.replaceAll(RegExp(r'\s+'), ' ').trim();
  return name;
}

/// Picks up to [count] candidates with mixed artists.
///
/// Preference order:
/// 1. Artist differs from [avoidArtists] (seed/current/last-queued)
///    and from every artist already picked in this batch.
/// 2. Artist differs from artists already picked in this batch.
/// 3. Anything left (only when the pool has no alternatives).
///
/// Original candidate order is preserved within each pass, so the
/// most relevant tracks still come first.
List<T> pickDiverseArtists<T>(
  List<T> candidates, {
  required String Function(T item) artistOf,
  required int count,
  Set<String> avoidArtists = const {},
}) {
  if (count <= 0 || candidates.isEmpty) return const [];
  final avoid = avoidArtists.map(normalizeArtistName).toSet()
    ..remove('');
  final picked = <T>[];
  final pickedArtists = <String>{};

  void pass(bool Function(String artist) accept) {
    for (final candidate in candidates) {
      if (picked.length >= count) return;
      if (picked.contains(candidate)) continue;
      final artist = normalizeArtistName(artistOf(candidate));
      if (!accept(artist)) continue;
      picked.add(candidate);
      if (artist.isNotEmpty) pickedArtists.add(artist);
    }
  }

  // Pass 1: new artist, not the seed/current singer either.
  pass((a) => a.isEmpty || (!avoid.contains(a) && !pickedArtists.contains(a)));
  // Pass 2: new artist within this batch (seed singer allowed once).
  pass((a) => a.isEmpty || !pickedArtists.contains(a));
  // Pass 3: pool exhausted of alternatives — fill with what's left.
  pass((_) => true);
  return picked;
}

/// Reorders [items] so the same artist is spread out instead of
/// clustered: repeatedly takes the next item whose artist differs
/// from the previously placed one (and from [avoidFirstArtist] for
/// the first slot when possible).
List<T> spreadByArtist<T>(
  List<T> items, {
  required String Function(T item) artistOf,
  String? avoidFirstArtist,
}) {
  final remaining = List<T>.of(items);
  final result = <T>[];
  var lastArtist = avoidFirstArtist == null
      ? ''
      : normalizeArtistName(avoidFirstArtist);

  while (remaining.isNotEmpty) {
    var index = remaining.indexWhere(
      (item) => normalizeArtistName(artistOf(item)) != lastArtist,
    );
    if (index < 0) index = 0; // only same-artist tracks left
    final next = remaining.removeAt(index);
    result.add(next);
    lastArtist = normalizeArtistName(artistOf(next));
  }
  return result;
}
