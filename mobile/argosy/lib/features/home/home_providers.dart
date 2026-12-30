import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/api_providers.dart';
import '../../util/format.dart';
import '../browse/browse_repository.dart';
import '../browse/media_card.dart';
import '../library/browse_filter.dart';

/// The hero spotlight at the top of the Bridge.
class HomeHero {
  const HomeHero({
    required this.eyebrow,
    required this.title,
    this.subtitle,
    required this.kind,
    required this.detailId,
    this.playableId,
    this.posterUrl,
    this.backdropUrl,
    this.percent,
    this.remainingLabel,
    this.deviceLabel,
  });

  final String eyebrow;
  final String title;
  final String? subtitle;
  final MediaKind kind;

  /// "13m left" style label beside the resume progress bar, when known.
  final String? remainingLabel;

  /// Name of the deck this playhead was last on, when it differs from this
  /// device — drives the cross-device `⇄ <device>` pill (ARGY-98). Null hides it.
  final String? deviceLabel;

  /// The id the hero's "Details" tap opens (series id for a resumed episode).
  final String detailId;

  /// The directly-playable item id for the primary Play/Resume button — the
  /// resumed *episode* for a series, the film itself otherwise. Null only if
  /// nothing is playable.
  final String? playableId;
  final String? posterUrl;
  final String? backdropUrl;

  /// 0..1 resume progress, when the hero is a continue-watching item.
  final double? percent;
}

/// A Continue Watching entry — a landscape resume tile on the Bridge. Carries
/// the remaining-time label the wide cards (and the hero) show, which the plain
/// [MediaCard] poster model has no slot for.
class ContinueEntry {
  const ContinueEntry({
    required this.id,
    required this.kind,
    required this.title,
    this.subtitle,
    this.posterUrl,
    this.backdropUrl,
    required this.progress,
    this.remainingLabel,
    this.deviceLabel,
  });

  final String id;
  final MediaKind kind;
  final String title;
  final String? subtitle;
  final String? posterUrl;
  final String? backdropUrl;

  /// 0..1 watch progress.
  final double progress;

  /// "13m left" when the duration is known, else null.
  final String? remainingLabel;

  /// Name of the deck this playhead was last on, when it differs from this
  /// device — drives the cross-device `⇄ <device>` pill (ARGY-98). Null hides it.
  final String? deviceLabel;
}

/// A titled row of cards (vault or genre row).
class HomeRow {
  const HomeRow({required this.title, required this.cards, this.seeAllTag});

  final String title;
  final List<MediaCard> cards;

  /// When set, "See all" deep-links the library filtered to this genre.
  final String? seeAllTag;
}

/// Everything the Bridge renders, assembled per the profile's home layout.
class HomeData {
  const HomeData({
    this.hero,
    this.continueRow = const [],
    this.onDeck = const [],
    this.recent = const [],
    this.vaultRows = const [],
    this.genreRows = const [],
  });

  final HomeHero? hero;
  final List<ContinueEntry> continueRow;
  final List<MediaCard> onDeck;
  final List<MediaCard> recent;
  final List<HomeRow> vaultRows;
  final List<HomeRow> genreRows;

  bool get isEmpty =>
      hero == null && continueRow.isEmpty && onDeck.isEmpty && recent.isEmpty;
}

/// "13m left"-style label from a position/duration, or null when unknown.
String? _remainingLabel(num? durationSeconds, num positionSeconds) {
  if (durationSeconds == null || durationSeconds <= 0) return null;
  final remaining = durationSeconds - positionSeconds;
  if (remaining <= 0) return null;
  return '${formatRuntime(remaining)} left';
}

/// Second line of a Continue Watching entry. Episodes get their own identity —
/// `S1 · E1 · The World of Swords` — rather than the media item's title, which
/// is filename-derived and repeats the series name already on the line above
/// (ARGY-176). Films keep their year. Older rows may predate the episode
/// fields, so fall back to the previous behaviour rather than a bare `S · E`.
String? _continueSubtitle(ContinueItem c) {
  if (c.seriesTitle != null && c.seasonNumber != null && c.episodeNumber != null) {
    return episodeLabel(c.seasonNumber!, c.episodeNumber!, c.episodeTitle);
  }
  if (c.seriesTitle != null) return formatTitle(c.title);
  return yearLabel(c.year);
}

ContinueEntry _continueEntry(ContinueItem c) => ContinueEntry(
  id: c.id,
  kind: c.kind == 'series' ? MediaKind.series : MediaKind.movie,
  title: c.seriesTitle ?? formatTitle(c.title),
  subtitle: _continueSubtitle(c),
  posterUrl: c.posterUrl,
  backdropUrl: c.backdropUrl,
  progress: (c.percent / 100).clamp(0.0, 1.0).toDouble(),
  remainingLabel: _remainingLabel(c.durationSeconds, c.positionSeconds),
  deviceLabel: c.lastPlayedDevice?.name,
);

MediaCard _onDeckCard(OnDeckItem o) => MediaCard(
  id: o.seriesId,
  kind: MediaKind.series,
  title: o.seriesTitle,
  subtitleOverride: episodeLabel(o.seasonNumber, o.episodeNumber),
  posterUrl: o.posterUrl,
  backdropUrl: o.backdropUrl,
);

MediaCard _vaultEntryCard(VaultEntry e) => MediaCard(
  id: e.id,
  kind: e.kind == VaultEntryKindEnum.series
      ? MediaKind.series
      : MediaKind.movie,
  title: e.title,
  year: e.year,
  rating: e.rating,
  posterUrl: e.posterUrl,
  backdropUrl: e.backdropUrl,
);

HomeHero? _heroFrom(List<ContinueItem> cont, List<MediaItemSummary> recent) {
  if (cont.isNotEmpty) {
    final r = cont.first;
    return HomeHero(
      eyebrow: 'Continue watching',
      title: r.seriesTitle ?? r.title,
      subtitle: _continueSubtitle(r),
      kind: r.seriesId != null ? MediaKind.series : MediaKind.movie,
      detailId: r.seriesId ?? r.id,
      // r.id is the resumed item itself (the episode for a series) — playable.
      playableId: r.id,
      posterUrl: r.posterUrl,
      backdropUrl: r.backdropUrl,
      percent: (r.percent / 100).clamp(0.0, 1.0).toDouble(),
      remainingLabel: _remainingLabel(r.durationSeconds, r.positionSeconds),
      deviceLabel: r.lastPlayedDevice?.name,
    );
  }
  // No resume: spotlight the newest film (a series id isn't directly playable).
  final film = recent.where((i) => i.kind != 'series').firstOrNull;
  if (film != null) {
    return HomeHero(
      eyebrow: 'Featured in the hold',
      title: film.title,
      subtitle: yearLabel(film.year),
      kind: MediaKind.movie,
      detailId: film.id,
      playableId: film.id,
      posterUrl: film.posterUrl,
      backdropUrl: film.backdropUrl,
    );
  }
  return null;
}

/// Builds the Bridge. The hero + Continue / On Deck / Newly Arrived rows are
/// always loaded; the Vault and genre discovery rows are only fetched when the
/// profile's [UserPreferencesHomeLayoutEnum.homeLayout] is `discovery` (the
/// default) — `focused` keeps the surface lean.
///
/// Riverpod's own retry is off (ARGY-351): the panel and its Retry are up at the
/// first failure, and the link probe reloads the screen when the connection
/// returns. Hidden re-sends behind the panel only added passes over a bad link.
final homeDataProvider =
    FutureProvider.autoDispose<HomeData>(retry: (_, _) => null, (ref) async {
  final library = ref.watch(libraryApiProvider);
  final auth = ref.watch(authApiProvider);
  final repo = ref.watch(browseRepositoryProvider);

  final results = await Future.wait([
    library.listContinue().then((v) => v ?? const <ContinueItem>[]),
    library.listOnDeck(limit: 12).then((v) => v ?? const <OnDeckItem>[]),
    library.listRecent(limit: 12).then((v) => v ?? const <MediaItemSummary>[]),
    auth
        .getUserPreferences()
        .then<UserPreferences?>((v) => v)
        .catchError((_) => null),
  ]);

  final cont = results[0] as List<ContinueItem>;
  final onDeck = results[1] as List<OnDeckItem>;
  final recent = results[2] as List<MediaItemSummary>;
  final prefs = results[3] as UserPreferences?;

  final discovery = prefs?.homeLayout != UserPreferencesHomeLayoutEnum.focused;

  var vaultRows = const <HomeRow>[];
  var genreRows = const <HomeRow>[];
  if (discovery) {
    final built = await Future.wait([
      _buildVaultRows(library),
      _buildGenreRows(library, repo),
    ]);
    vaultRows = built[0];
    genreRows = built[1];
  }

  return HomeData(
    hero: _heroFrom(cont, recent),
    // The hero already surfaces the most recent continue-watching item
    // (cont.first), so drop it from the rail to avoid showing the same resume
    // twice (ARGY-97). When cont is empty the hero is the fallback film and this
    // is an empty list anyway.
    continueRow: cont.skip(1).map(_continueEntry).toList(),
    onDeck: onDeck.map(_onDeckCard).toList(),
    recent: recent.map(MediaCard.fromSummary).toList(),
    vaultRows: vaultRows,
    genreRows: genreRows,
  );
});

/// Up to three non-empty vaults as home rows.
Future<List<HomeRow>> _buildVaultRows(LibraryApi api) async {
  final vaults = (await api.listVaults().catchError((_) => <Vault>[]) ?? [])
      .where((v) => v.itemCount > 0)
      .take(3)
      .toList();
  final details = await Future.wait(
    vaults.map(
      (v) => api
          .getVault(v.id)
          .then<VaultDetail?>((d) => d)
          .catchError((_) => null),
    ),
  );
  return [
    for (final d in details)
      if (d != null)
        HomeRow(
          title: d.name,
          cards: d.items.take(12).map(_vaultEntryCard).toList(),
        ),
  ];
}

/// "Because it's in the hold" rows from the two most common genres,
/// highest-rated first.
Future<List<HomeRow>> _buildGenreRows(
  LibraryApi api,
  BrowseRepository repo,
) async {
  final facets =
      await api.listFacets(limit: 8).catchError((_) => <Facet>[]) ?? [];
  final top = facets
      .where((f) => f.type == FacetTypeEnum.genre)
      .take(2)
      .toList();
  final rows = await Future.wait(
    top.map((f) async {
      // A decorative row must never take Home down with it: browse() now
      // throws on a failed request (ARGY-251), so this caller absorbs it and
      // the empty row is filtered out below.
      final cards = await repo
          .browse(BrowseFilter(genres: [f.value], sort: BrowseSort.rating))
          .catchError((_) => const <MediaCard>[]);
      return HomeRow(
        title: f.value,
        cards: cards.take(12).toList(),
        seeAllTag: f.value,
      );
    }),
  );
  return rows.where((r) => r.cards.isNotEmpty).toList();
}
