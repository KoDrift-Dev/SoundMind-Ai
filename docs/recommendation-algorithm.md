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
   - Artist repeat penalty (hard after 2), same-song variant dedupe
     everywhere (channels/languages/spellings, Urdu-script titles),
     played songs excluded from auto-queue.

## First-time user
No genre + no history = universal Bollywood + Pakistani trending,
mixes seeded from trending. Genres picked = those categories lead.
One play teaches its category only; the singer cannot flood the feed.
