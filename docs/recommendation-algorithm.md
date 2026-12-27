# SoundMind Recommendation Algorithm (27 Dec 2026)

Research basis: YMusic/InnerTune/Metrolist do not own a recommendation
algorithm — they use YouTube Music InnerTube shelves + radio. A Mix
"50+" is the RDAMVM<videoId> radio queue from
music.youtube.com/youtubei/v1/next (WEB_REMIX), ~50 tracks ranked by
YouTube's genre/mood/artist similarity, guest mode. InnerTune classic
Quick Picks = related songs seeded by last plays + most played + likes.
Cold start (first-time user): coarse onboarding attributes (genres),
popularity/universal prior, exploration slice, then fast learning from
completion/skip/search/like.

## Design (3 layers)
1. Candidate generation
   - Selected genres (onboarding/settings) first.
   - Learned CATEGORIES (genre/mood/language: Punjabi, Romantic,
     Coke Studio, Qawali, OST, Lo-fi...) — never artist-named queries.
   - One universal trending slot always (Bollywood + Pakistani mix)
     so the feed never collapses to one category.
   - Curated Mixes = RDAMVM radio seeded by recent plays / feed /
     genre search, one seed per category and per artist.
2. Scoring
   - Category match is the main signal; artist is a whisper
     (0.15x weight, cap 2, saturating score max 1.2).
   - Title words are NOT learned (only style signal words).
   - Decay ~8-day half-life; skips are negative signals.
3. Diversity re-rank
   - Artist repeat penalty (hard after 2).
   - Same-song variants (channels/languages/spellings, Urdu-script
     titles) collapse to ONE version in any auto-generated list —
     the song is never blocked, one creator's version stays
     discoverable and playable.
   - Recent-play suppression, not a permanent block: after the
     user plays a song, its other versions do not flood the feed
     (last 30 plays) or auto-queue (last 50 plays). No title is
     blacklisted — tastes differ per user, so nothing is hardcoded.
     Once a song leaves the recent window it can naturally
     resurface, one version at a time.
   - Explicit intent always wins: manual search shows EVERY
     version of a song, and tap-to-play / Add to queue / history /
     favorites / Jump Back In are never filtered.

## First-time user
No genre + no history = universal Bollywood + Pakistani trending,
mixes seeded from trending. Genres picked = those categories lead.
One play teaches its category only; the singer cannot flood the feed.

## Feed rule correction (27 Dec evening, user-specified)
The plain rule now implemented in `lib/services/feed_mix.dart`:
- Genres selected = the WHOLE auto feed (Home sections, Online
  Trending/Singles "All", Search browse "All", Curated Mix seeds,
  queue top-up) is an interleaved mix of exactly those genres.
  3 picks => A B C A B C in every section; sections are disjoint
  slices of one interleaved master, so no song repeats across
  sections and no section is a single genre.
- Online heading is just "Trending" — never "Trending in <genre>".
- Universal (no picks) = mix across ALL genres in rotating
  4-genre windows (Devotional only when explicitly picked), so
  every genre gets its turn over refreshes without bursting search.
- Refresh freshness: query variants rotate per genre, rotation and
  a capped seen-ID history persist across restarts, seen songs are
  excluded first and extra variants are fetched before repeats are
  allowed back. No hardcoded seed songs.
- Specific genre pill (e.g. Coke Studio) retries query variants /
  pages until filled; "Coke Studio Season 14" titles are songs,
  not TV episodes, and long-form genres are not capped at 20 min.
