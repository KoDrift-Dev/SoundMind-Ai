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

const _titleFillerWords = {
  'official','video','audio','song','songs','music','lyrics','lyrical',
  'full','hd','4k','new','latest','remix','version','ver','dance',
  'visualizer','mv','ost','theme','cover','live','performance',
  'unplugged','acoustic','reprise','extended','sped','slowed','reverb',
};

/// Normalises a song title so uploads of the same song collapse:
/// "Afreen Afreen", "Afreen Afreen NEW Dance..." and
/// "Afreen Afreen | Official Video" all share one key. Bracketed
/// parts, everything after |, feat. tails and filler words go.
String normalizeSongTitle(String title) {
  var t = title.toLowerCase();
  t = t.replaceAll(RegExp(r'[\(\[\{][^\)\]\}]*[\)\]\}]'), ' ');
  t = t.split('|').first;
  t = t.split(RegExp(r'\s+(?:feat\.?|ft\.?|featuring)\s+')).first;
  t = t.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF ]'), ' ');
  final words = t.split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty && !_titleFillerWords.contains(w))
      .toList();
  // "Afreen Afreen - Rahat Fateh Ali Khan": drop a trailing artist
  // segment after a dash when the head already has 2+ words.
  return words.join(' ').trim();
}

List<String> _titleWords(String title) =>
    normalizeSongTitle(title).split(' ').where((w) => w.isNotEmpty).toList();

/// True when two titles are the same song (exact key, one a prefix
/// of the other, or >=80% word overlap) — variants/re-uploads.
bool isSameSongTitle(String a, String b) {
  final wa = _titleWords(a), wb = _titleWords(b);
  if (wa.isEmpty || wb.isEmpty) return false;
  if (wa.join(' ') == wb.join(' ')) return true;
  final shorter = wa.length <= wb.length ? wa : wb;
  final longer = wa.length <= wb.length ? wb : wa;
  if (shorter.length >= 2 &&
      longer.take(shorter.length).join(' ') == shorter.join(' ')) {
    return true;
  }
  // Repeated-word titles ("Afreen Afreen") inside a longer garbled
  // upload title still count as the same song.
  if (shorter.length >= 2 && shorter.toSet().every(longer.toSet().contains)) {
    return true;
  }
  final setA = wa.toSet(), setB = wb.toSet();
  final overlap = setA.intersection(setB).length;
  final denom = setA.length < setB.length ? setA.length : setB.length;
  return denom >= 2 && overlap / denom >= 0.8;
}

/// Drops same-song variants, keeping first occurrence. Also drops
/// anything matching [avoidTitles] (current/seed/queued songs).
List<T> dedupeSameSongs<T>(
  List<T> items, {
  required String Function(T item) titleOf,
  List<String> avoidTitles = const [],
}) {
  final kept = <T>[];
  final keptTitles = <String>[];
  for (final item in items) {
    final title = titleOf(item);
    if (avoidTitles.any((t) => isSameSongTitle(title, t))) continue;
    if (keptTitles.any((t) => isSameSongTitle(title, t))) continue;
    kept.add(item);
    keptTitles.add(title);
  }
  return kept;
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
  String Function(T item)? titleOf,
  List<String> avoidTitles = const [],
}) {
  if (count <= 0 || candidates.isEmpty) return const [];
  // Same song never enters the queue twice, and the current song's
  // variants are excluded outright — even if the pool is thin.
  if (titleOf != null) {
    candidates = dedupeSameSongs(candidates,
        titleOf: titleOf, avoidTitles: avoidTitles);
    if (candidates.isEmpty) return const [];
  }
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
