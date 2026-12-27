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
const _urduWordMap = {
  'چن': 'chan', 'چنا': 'chana', 'کتھاں': 'kithan', 'کتھا': 'kitha',
  'گزاری': 'guzari', 'گزار': 'guzar', 'رات': 'raat', 'دل': 'dil',
  'عشق': 'ishq', 'محبت': 'mohabbat', 'پیار': 'pyar', 'جان': 'jaan',
  'زندگی': 'zindagi', 'میرا': 'mera', 'میری': 'meri', 'تیرا': 'tera',
  'تیری': 'teri', 'تم': 'tum', 'میں': 'mein', 'ہے': 'hai',
  'نہیں': 'nahi', 'کیا': 'kya', 'کبھی': 'kabhi', 'بھی': 'bhi',
  'اور': 'aur', 'سے': 'se', 'کو': 'ko', 'کا': 'ka', 'کی': 'ki',
  'کے': 'ke', 'درد': 'dard', 'جدائی': 'judai', 'وفا': 'wafa',
  'بے': 'be', 'صنما': 'sanam', 'صنم': 'sanam', 'یار': 'yaar',
  'سجن': 'sajan', 'ماہی': 'mahi', 'ڈھولا': 'dhola', 'ہیر': 'heer',
  'رانجھا': 'ranjha', 'بلھے': 'bulleh', 'شاہ': 'shah', 'اللہ': 'allah',
  'نبی': 'nabi', 'مدینہ': 'madina', 'کلام': 'kalam', 'قوالی': 'qawali',
};

String normalizeSongTitle(String title) {
  var t = title.toLowerCase();
  // Transliterate common Urdu-script words so an Urdu-title upload
  // ("چن کتھاں گزاری رات") matches roman uploads of the same song.
  _urduWordMap.forEach((urdu, roman) => t = t.replaceAll(urdu, ' $roman '));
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

/// Words too generic to identify a song by their first two words
/// ("Tum Hi Ho" vs "Tum Hi Aana" are different songs).
const _genericTitleWords = {
  'dil', 'tum', 'mera', 'meri', 'mere', 'tera', 'teri', 'tere',
  'ishq', 'pyar', 'mohabbat', 'main', 'mein', 'hai', 'ho', 'na',
  'ki', 'ka', 'ke', 'ko', 'se', 'bhi', 'aur', 'zindagi', 'sanam',
  'jaan', 'hi', 'the', 'a', 'an', 'my', 'your', 'love', 'song',
  // Genre/series/channel words are not song identity:
  // "Coke Studio ..." uploads are different songs.
  'coke', 'studio', 'season', 'punjabi', 'bollywood', 'pakistani',
  'urdu', 'hindi', 'qawali', 'qawwali', 'ghazal', 'sufi', 'romantic',
  'lofi', 'remix', 'ost', 'drama', 'latest', 'viral', 'trending',
};

/// Spelling-variant tolerant word equality ("takre" ~ "takraan" is
/// too far, but "takre" ~ "takray" / "afreen" ~ "afrin" collapse).
bool _wordEq(String a, String b) {
  if (a == b) return true;
  // Prefix variants: chan/chana, kita/kithan, guzari/guzariyan.
  final short = a.length <= b.length ? a : b;
  final long = a.length <= b.length ? b : a;
  if (short.length >= 4 && long.startsWith(short)) return true;
  if (short.length >= 4 &&
      long.length - short.length <= 2 &&
      long.substring(0, short.length - 1) ==
          short.substring(0, short.length - 1)) {
    return true; // kita ~ kithan (shared stem, tail differs)
  }
  if (a.length < 5 || b.length < 5) return false;
  if ((a.length - b.length).abs() > 1) return false;
  var diff = 0;
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i] && ++diff > 1) return false;
  }
  return true;
}

bool _wordsPrefixMatch(List<String> shorter, List<String> longer) {
  if (shorter.length > longer.length) return false;
  for (var i = 0; i < shorter.length; i++) {
    if (!_wordEq(shorter[i], longer[i])) return false;
  }
  return true;
}

/// The core song-name segment of an upload title. Uploads of one song
/// from different channels look like "KADI TAKRE - NUSRAT FATEH ALI
/// KHAN", "Kadi Takre Te Haal Suna" and "KADI TAKRE - NUSRAT ...":
/// the full titles share little, but the core segment (before the
/// dash/pipe, skipping a segment that is just the artist/channel
/// name) is the same song name.
List<String> _coreTitleWords(String title, String? artist) {
  final artistWords = artist == null
      ? const <String>[]
      : normalizeArtistName(artist)
          .split(' ')
          .where((w) => w.isNotEmpty)
          .toList();
  final segments = title
      .split(RegExp(r'\s+[-–—|:•·]\s+|\s*\|\s*'))
      .map(_titleWords)
      .where((w) => w.isNotEmpty)
      .toList();
  if (segments.isEmpty) return _titleWords(title);
  for (final segment in segments) {
    final isArtistSegment = artistWords.isNotEmpty &&
        segment.every(artistWords.contains);
    if (!isArtistSegment) return segment;
  }
  return segments.first;
}

/// True when two titles are the same song (exact key, one a prefix
/// of the other, >=80% word overlap, or the same core song-name
/// segment) — variants/re-uploads from different channels.
bool isSameSongTitle(String a, String b,
    {String? artistA, String? artistB}) {
  final wa = _titleWords(a), wb = _titleWords(b);
  if (wa.isEmpty || wb.isEmpty) return false;
  if (wa.join(' ') == wb.join(' ')) return true;
  final shorter = wa.length <= wb.length ? wa : wb;
  final longer = wa.length <= wb.length ? wb : wa;
  if (shorter.length >= 2 && _wordsPrefixMatch(shorter, longer)) {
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
  if (denom >= 2 && overlap / denom >= 0.8) return true;

  // Core song-name segment: "Kadi Takre" (before "- Nusrat ...")
  // vs "Kadi Takre Te Haal Suna" — same song, different channels.
  final coreA = _coreTitleWords(a, artistA);
  final coreB = _coreTitleWords(b, artistB);
  if (coreA.isEmpty || coreB.isEmpty) return false;
  final coreShort = coreA.length <= coreB.length ? coreA : coreB;
  final coreLong = coreA.length <= coreB.length ? coreB : coreA;
  if (coreShort.length >= 2 && _wordsPrefixMatch(coreShort, coreLong)) {
    return true;
  }
  if (coreShort.length == 1 &&
      coreShort.first.length >= 4 &&
      coreLong.isNotEmpty &&
      _wordEq(coreShort.first, coreLong.first) &&
      coreLong.length == 1) {
    return true;
  }
  // Two shared DISTINCTIVE words anywhere in the core titles =
  // same song variants ("Chana Kithan Guzari Aasyi Raat" vs
  // "Chan Kita guzari hey": chan~chana + guzari). Generic words
  // (dil/tum/ishq...) never count toward the two.
  bool distinctive(String w) =>
      w.length >= 4 && !_genericTitleWords.contains(w);
  var sharedDistinctive = 0;
  for (final w in coreA.where(distinctive).toSet()) {
    if (coreB.where(distinctive).any((o) => _wordEq(w, o))) {
      sharedDistinctive++;
    }
  }
  if (sharedDistinctive >= 2) return true;
  // Same distinctive opening two words, even when the rest of the
  // upload title is channel/artist noise in different places.
  if (coreA.length >= 2 &&
      coreB.length >= 2 &&
      _wordEq(coreA[0], coreB[0]) &&
      _wordEq(coreA[1], coreB[1]) &&
      !_genericTitleWords.contains(coreA[0]) &&
      !_genericTitleWords.contains(coreA[1])) {
    return true;
  }
  return false;
}

/// Drops same-song variants, keeping first occurrence. Also drops
/// anything matching [avoidTitles] (current/seed/queued songs).
List<T> dedupeSameSongs<T>(
  List<T> items, {
  required String Function(T item) titleOf,
  String Function(T item)? artistOf,
  List<String> avoidTitles = const [],
}) {
  final kept = <T>[];
  final keptTitles = <String>[];
  final keptArtists = <String?>[];
  for (final item in items) {
    final title = titleOf(item);
    final artist = artistOf?.call(item);
    if (avoidTitles
        .any((t) => isSameSongTitle(title, t, artistA: artist))) {
      continue;
    }
    var duplicate = false;
    for (var i = 0; i < keptTitles.length; i++) {
      if (isSameSongTitle(title, keptTitles[i],
          artistA: artist, artistB: keptArtists[i])) {
        duplicate = true;
        break;
      }
    }
    if (duplicate) continue;
    kept.add(item);
    keptTitles.add(title);
    keptArtists.add(artist);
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
        titleOf: titleOf, artistOf: artistOf, avoidTitles: avoidTitles);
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

/// True when [title] is a song already in the played history —
/// same core title from any channel counts (e.g. played
/// "KADI TAKRE - NUSRAT ..." blocks "Kadi Takre Te Haal Suna"
/// from another channel). Used to keep auto-queues fresh.
bool isPlayedSong(String title, String? artist,
    List<({String title, String? artist})> played) {
  return played.any((p) =>
      isSameSongTitle(title, p.title, artistA: artist, artistB: p.artist));
}

/// How many recent plays suppress same-song variants in the
/// auto-generated feed. This is NOT a permanent block and NOT a
/// per-song blacklist: no title is ever banned. A song the user
/// just played (any one creator's version — that play is always
/// allowed) simply does not flood the feed with every other
/// creator/singer/language version of itself. Once it falls out
/// of the recent window it can naturally resurface, one version
/// at a time. Manual search is never filtered by this — when the
/// user searches for the song themselves, every version shows.
const int recentPlayedFeedSuppressionCount = 30;

/// Same idea for auto-built queues (auto-next/mixes/shuffle):
/// recently played songs do not come back, but only within this
/// recent window — never a lifetime ban.
const int recentPlayedQueueExclusionCount = 50;

/// Drops items that are same-song variants (any channel/singer/
/// language) of the [recentPlayed] songs. [recentPlayed] is most
/// recent first; only the first [window] entries suppress.
/// Explicit surfaces (manual search, history, favorites, library)
/// must NOT call this — only auto-generated feed/queue pools.
List<T> suppressRecentlyPlayedVariants<T>(
  List<T> items, {
  required String Function(T item) titleOf,
  String Function(T item)? artistOf,
  required List<({String title, String? artist})> recentPlayed,
  int window = recentPlayedFeedSuppressionCount,
}) {
  if (items.isEmpty || recentPlayed.isEmpty) return items;
  final recent = recentPlayed.take(window).toList();
  return items
      .where((item) =>
          !isPlayedSong(titleOf(item), artistOf?.call(item), recent))
      .toList();
}

/// Query plan for non-stop auto-next replenishment.
///
/// Order: the user's selected genres first (rotated by [attempt] so
/// repeated replenishes walk through every genre instead of trapping
/// the queue in the first one), then learned-taste queries, then the
/// universal Bollywood + Pakistani trending mix as the always-there
/// fallback so the queue can never run dry. Deduped, order kept.
List<String> buildAutoNextQueryPlan({
  List<String> genreQueries = const [],
  List<String> personalizedQueries = const [],
  int attempt = 0,
  bool includeUniversalFallback = true,
}) {
  final genres = genreQueries.where((q) => q.trim().isNotEmpty).toList();
  final rotated = genres.isEmpty
      ? const <String>[]
      : [
          for (var i = 0; i < genres.length; i++)
            genres[(attempt + i) % genres.length],
        ];
  final plan = <String>[];
  for (final q in [
    ...rotated,
    ...personalizedQueries,
    if (includeUniversalFallback) ...[
      'latest Bollywood Pakistani trending songs mix',
      'trending Pakistani and Indian hit songs latest',
    ],
  ]) {
    final query = q.trim();
    if (query.isNotEmpty && !plan.contains(query)) plan.add(query);
  }
  return plan;
}

/// Search page for a replenish attempt: page 1 first, then deeper
/// pages, so when every page-1 song is already played/queued the
/// next replenish finds fresh songs instead of the same dead pool.
int autoNextPageForAttempt(int attempt) => 1 + (attempt % 4);
