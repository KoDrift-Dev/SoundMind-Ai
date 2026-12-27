// feed_mix.dart
//
// Simple candidate-generation + interleaving layer for every
// auto-generated surface (Home, Online Trending/Singles, Search
// browse "All", queue top-up seeds).
//
// The rule the user asked for is deliberately plain:
//   * Genres selected  -> the WHOLE feed is a mix of exactly those
//     genres (3 picks = those 3, interleaved in every section).
//   * No genre selected (universal) -> a mix across ALL genres,
//     rotating windows so every genre gets its turn over refreshes.
//   * Refresh must feel new: query variants rotate and recently
//     shown song IDs are excluded before any repeat is allowed back.
//
// Research basis (27 Dec 2026): YMusic/InnerTune/Metrolist rely on
// YouTube Music InnerTube shelves + RDAMVM radio; general music
// recommenders use candidate generation per source, then diversity
// re-ranking (MMR-style). Here each selected genre is one candidate
// source and round-robin interleaving is the diversity step — no
// single genre/artist/song can own a section.
import 'queue_mix.dart';
import 'youtube_service.dart';

/// Genres that only enter the feed when explicitly selected. The
/// universal mix must not push devotional content at a user who
/// never asked for it (standing PK-audience rule).
const Set<String> explicitOnlyGenres = {'devotional'};

/// The genre universe for this user: their picks if any, otherwise
/// every eligible genre (universal). Unknown/duplicate picks are
/// canonicalised against [eligibleGenres].
List<String> effectiveFeedGenres({
  required List<String> preferredGenres,
  required List<String> eligibleGenres,
}) {
  final canonical = {
    for (final g in eligibleGenres) g.trim().toLowerCase(): g,
  };
  final seen = <String>{};
  final picks = <String>[];
  for (final raw in preferredGenres) {
    final genre = canonical[raw.trim().toLowerCase()];
    if (genre != null && seen.add(genre)) picks.add(genre);
  }
  if (picks.isNotEmpty) return picks;
  return eligibleGenres
      .where((g) => !explicitOnlyGenres.contains(g.trim().toLowerCase()))
      .toList();
}

/// The genres fetched for ONE load. If the user picked <= [maxGenres]
/// every pick is fetched every time (3 picks = all 3 in the mix).
/// With more picks (or universal's full list) a rotating window is
/// fetched so searches stay calm/serial while every genre still gets
/// its turn across refreshes. Order also rotates so the first slot
/// is not always the same genre.
List<String> genreWindow(
  List<String> genres, {
  required int rotation,
  int maxGenres = 4,
}) {
  if (genres.isEmpty) return const [];
  final count = maxGenres < 1 ? 1 : maxGenres;
  if (genres.length <= count) {
    final start = rotation.abs() % genres.length;
    return [
      for (var i = 0; i < genres.length; i++)
        genres[(start + i) % genres.length],
    ];
  }
  final start = (rotation.abs() * count) % genres.length;
  return [
    for (var i = 0; i < count; i++) genres[(start + i) % genres.length],
  ];
}

/// Search-query variants for one genre. Refresh rotates the variant
/// instead of re-asking YouTube the identical page-1 query (which
/// returns the identical top songs — the "refresh shows the same
/// songs" complaint). Variants stay inside the genre.
List<String> genreQueryVariants(String genre) {
  final g = genre.trim();
  final lower = g.toLowerCase();
  if (lower == 'coke studio') {
    return const [
      'Coke Studio Pakistan songs',
      'Coke Studio Pakistan best songs',
      'Coke Studio Pakistan season songs',
      'Coke Studio Pakistan latest songs',
      'Coke Studio Pakistan hit songs',
    ];
  }
  if (lower == 'qawali') {
    return const [
      'Qawali Nusrat Fateh Ali Khan Rahat Fateh Ali Khan',
      'best qawali songs Pakistani',
      'qawwali hits Nusrat Fateh Ali Khan',
      'Sufi qawali kalam best',
    ];
  }
  final base = YoutubeService.queryForGenre(g);
  return [
    base,
    '$g new songs latest hits',
    '$g best hit songs',
    '$g trending songs 2026',
    '$g popular songs latest',
  ];
}

String genreQueryForRotation(String genre, int rotation) {
  final variants = genreQueryVariants(genre);
  return variants[rotation.abs() % variants.length];
}

/// Round-robin interleave of per-genre candidate pools.
///
/// Guarantees, in order:
///  1. Every genre in [genreOrder] contributes before any genre
///     contributes twice (3 picks => A B C A B C ...).
///  2. Recently shown IDs ([seenIds]) are skipped — refresh shows
///     new songs first; repeats only return via [allowSeenFallback]
///     when the unseen pool is too small to fill [minKeep].
///  3. Same-song variants collapse to one version.
///  4. The same artist does not play back-to-back when the pool
///     offers an alternative.
List<T> interleaveGenrePools<T>({
  required Map<String, List<T>> poolsByGenre,
  required List<String> genreOrder,
  required String Function(T item) idOf,
  required String Function(T item) titleOf,
  required String Function(T item) artistOf,
  Set<String> seenIds = const {},
  int limit = 120,
  int minKeep = 0,
}) {
  final genres =
      genreOrder.where((g) => (poolsByGenre[g] ?? const []).isNotEmpty).toList();
  if (genres.isEmpty || limit <= 0) return const [];

  List<T> run({required bool skipSeen}) {
    final pointers = {for (final g in genres) g: 0};
    final picked = <T>[];
    final pickedIds = <String>{};
    final pickedTitles = <String>[];
    final pickedArtists = <String?>[];
    String? lastArtist;

    bool usable(T item) {
      final id = idOf(item);
      if (id.isEmpty || pickedIds.contains(id)) return false;
      if (skipSeen && seenIds.contains(id)) return false;
      final title = titleOf(item);
      for (var i = 0; i < pickedTitles.length; i++) {
        if (isSameSongTitle(pickedTitles[i], title,
            artistA: pickedArtists[i], artistB: artistOf(item))) {
          return false;
        }
      }
      return true;
    }

    var progressed = true;
    while (picked.length < limit && progressed) {
      progressed = false;
      for (final genre in genres) {
        if (picked.length >= limit) break;
        final pool = poolsByGenre[genre]!;
        var index = pointers[genre]!;
        // Prefer the next usable song whose artist differs from the
        // previous pick; fall back to the first usable song.
        int? firstUsable;
        int? chosen;
        while (index < pool.length) {
          final item = pool[index];
          if (usable(item)) {
            firstUsable ??= index;
            if (normalizeArtistName(artistOf(item)) != lastArtist) {
              chosen = index;
              break;
            }
          }
          index++;
        }
        chosen ??= firstUsable;
        if (chosen == null) {
          pointers[genre] = pool.length;
          continue;
        }
        final item = pool[chosen];
        pointers[genre] = chosen + 1;
        picked.add(item);
        pickedIds.add(idOf(item));
        pickedTitles.add(titleOf(item));
        pickedArtists.add(artistOf(item));
        lastArtist = normalizeArtistName(artistOf(item));
        progressed = true;
      }
    }
    return picked;
  }

  final fresh = run(skipSeen: true);
  if (fresh.length >= minKeep || seenIds.isEmpty) return fresh;
  // Not enough unseen songs to fill the section: top up with the
  // least-recent repeats instead of showing an empty/thin section.
  final withSeen = run(skipSeen: false);
  final freshIds = fresh.map(idOf).toSet();
  return [
    ...fresh,
    ...withSeen.where((t) => !freshIds.contains(idOf(t))),
  ].take(limit).toList();
}

/// Disjoint section slices from one interleaved master list. Every
/// slice keeps the genre mix (the master is A B C A B C ...) and no
/// song appears in two sections.
List<List<T>> allocateSections<T>(List<T> master, List<int> sizes) {
  final sections = <List<T>>[];
  var offset = 0;
  for (final size in sizes) {
    if (offset >= master.length) {
      sections.add(const []);
      continue;
    }
    final end =
        (offset + size) > master.length ? master.length : offset + size;
    sections.add(master.sublist(offset, end));
    offset = end;
  }
  return sections;
}

/// Recently-shown history: newest first, capped. Refresh excludes
/// these IDs so the same top songs do not return every time; the
/// cap means a song can naturally resurface after enough refreshes
/// (never a permanent block).
List<String> mergeSeenHistory(
  List<String> previous,
  Iterable<String> newlyShown, {
  int cap = 300,
}) {
  final seen = <String>{};
  final out = <String>[];
  for (final id in [...newlyShown, ...previous]) {
    if (id.isEmpty || !seen.add(id)) continue;
    out.add(id);
    if (out.length >= cap) break;
  }
  return out;
}
