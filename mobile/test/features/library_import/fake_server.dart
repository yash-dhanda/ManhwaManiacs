import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/pagination.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/library/models/collection.dart';
import 'package:manhwamaniacs/features/library/models/collection_detail.dart';
import 'package:manhwamaniacs/features/library/models/followed_series.dart';
import 'package:manhwamaniacs/features/library/models/global_search_result.dart';
import 'package:manhwamaniacs/features/library/models/known_chapter.dart';
import 'package:manhwamaniacs/features/library/models/series_detail.dart';
import 'package:manhwamaniacs/features/library/repositories/library_repository.dart';
import 'package:manhwamaniacs/features/library/utils/smart_shelf.dart';
import 'package:manhwamaniacs/features/reader/models/reading_progress.dart';
import 'package:manhwamaniacs/features/reader/repositories/reader_repository.dart';
import 'package:manhwamaniacs/features/sources/models/source.dart';
import 'package:manhwamaniacs/features/sources/models/source_search_group.dart';
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/features/sources/repositories/sources_repository.dart';
import 'package:mocktail/mocktail.dart' show Fake;

/// A library, its progress and its collections, behaving as the server does: a follow is made once,
/// progress only moves forward, a collection holds a series once.
class FakeServer {
  FakeServer({this.catalogue = const {}, this.sources = const []});

  /// Source id to its series, key to title. Every series has chapters 1 to 5 unless [chapters] says so.
  final Map<String, Map<String, String>> catalogue;
  final List<SourceSummary> sources;
  final Map<String, List<double?>> chapters = {};

  final List<(String, String)> follows = [];
  final Map<String, ({int page, bool completed, DateTime? at})> progress = {};
  final Map<String, Set<String>> collections = {};

  /// Every request in order; [writes] are the ones that changed something.
  final List<String> log = [];
  int writes = 0, running = 0, most = 0;

  /// Answers a request with an error instead, by its log line.
  AppError? Function(String request)? fail;

  /// Called as each request starts.
  void Function(String request)? onRequest;

  late final LibraryRepository library = _Library(this);
  late final ReaderRepository reader = _Reader(this);
  late final SourcesRepository sourcesRepo = _Sources(this);

  Future<Result<T>> answer<T>(String request, T Function() body) async {
    log.add(request);
    running++;
    if (running > most) most = running;
    onRequest?.call(request);
    await Future<void>.delayed(Duration.zero);
    running--;
    final e = fail?.call(request);
    return e == null ? Ok(body()) : Err(e);
  }

  FollowedSeries row(int i) {
    final (source, key) = follows[i];
    return FollowedSeries(
      id: i,
      sourceId: source,
      seriesKey: key,
      title: catalogue[source]![key]!,
      coverUrl: '',
      isFavorite: false,
      readingStatus: 'unread',
      notify: false,
      sortOrder: 0,
      contentRating: 'safe',
      rating: 'safe',
      chapterCount: 0,
    );
  }
}

class _Library extends Fake implements LibraryRepository {
  _Library(this.s);
  final FakeServer s;

  @override
  Future<Result<PagedResult<FollowedSeries>>> listSeries({int page = 1, int perPage = 40, String? sort, String? search, String? readingStatus, bool? isFavorite, List<int>? tagIds, bool? newOnly}) =>
      s.answer('library', () => PagedResult(items: [for (var i = 0; i < s.follows.length; i++) s.row(i)], total: s.follows.length, page: 1, perPage: perPage, hasNext: false));

  @override
  Future<Result<FollowedSeries>> follow({required String sourceId, required String seriesKey}) => s.answer('follow $sourceId/$seriesKey', () {
        var i = s.follows.indexOf((sourceId, seriesKey));
        if (i < 0) {
          s.follows.add((sourceId, seriesKey));
          s.writes++;
          i = s.follows.length - 1;
        }
        return s.row(i);
      });

  @override
  Future<Result<SeriesDetail>> getSeries(int followedId) => s.answer('series $followedId', () {
        final r = s.row(followedId);
        final numbers = s.chapters[r.seriesKey] ?? const [1, 2, 3, 4, 5];
        return SeriesDetail(
          id: r.id,
          sourceId: r.sourceId,
          seriesKey: r.seriesKey,
          title: r.title,
          coverUrl: '',
          isFavorite: false,
          readingStatus: 'unread',
          notify: false,
          sortOrder: 0,
          contentRating: 'safe',
          rating: 'safe',
          chapterCount: numbers.length,
          chapters: [for (final (i, n) in numbers.indexed) KnownChapter(key: '${r.seriesKey}-${n ?? 'extra$i'}', number: n)],
          progress: {for (final e in s.progress.entries) e.key: ChapterProgressEntry(lastPage: e.value.page, isCompleted: e.value.completed)},
        );
      });

  @override
  Future<Result<List<Collection>>> listCollections() => s.answer('collections', () => [
        for (final (i, name) in s.collections.keys.indexed) Collection(id: i, name: name, seriesCount: 0, sortOrder: i),
      ],);

  @override
  Future<Result<Collection>> createCollection({required String name, String? description, ShelfRules? rules}) => s.answer('create $name', () {
        s.collections[name] = {};
        s.writes++;
        return Collection(id: s.collections.length - 1, name: name, seriesCount: 0, sortOrder: 0);
      });

  @override
  Future<Result<CollectionDetail>> addSeriesToCollection(int collectionId, {required String sourceId, required String seriesKey}) => s.answer('collect $collectionId $seriesKey', () {
        if (s.collections.values.elementAt(collectionId).add('$sourceId/$seriesKey')) s.writes++;
        return CollectionDetail.fromJson({'id': collectionId, 'name': '', 'series': <dynamic>[]});
      });
}

class _Reader extends Fake implements ReaderRepository {
  _Reader(this.s);
  final FakeServer s;

  @override
  Future<Result<({int saved, int advanced})>> saveProgressBatch(List<ProgressPush> pushes) => s.answer('progress ${pushes.length}', () {
        for (final p in pushes) {
          final had = s.progress[p.chapterKey];
          s.progress[p.chapterKey] = (page: had == null || p.lastPage > had.page ? p.lastPage : had.page, completed: p.isCompleted || (had?.completed ?? false), at: p.lastReadAt);
          s.writes++;
        }
        return (saved: pushes.length, advanced: pushes.length);
      });
}

class _Sources extends Fake implements SourcesRepository {
  _Sources(this.s);
  final FakeServer s;

  @override
  Future<Result<List<SourceSummary>>> listSources() => s.answer('sources', () => s.sources);

  bool _hit(String title, String query) => title.toLowerCase().split(' ').any(query.toLowerCase().split(' ').contains);

  @override
  Future<Result<PagedResult<SourceSeriesSummary>>> listSeries(String sourceId, {int page = 1, String? query, String? sort, String? genre, bool refresh = false}) => s.answer('browse $sourceId $query', () {
        final items = [
          for (final e in s.catalogue[sourceId]!.entries)
            if (_hit(e.value, query!)) SourceSeriesSummary(id: e.key, sourceId: sourceId, title: e.value, chapterCount: 0, genres: const [], coverUrl: ''),
        ];
        return PagedResult(items: items, total: items.length, page: 1, perPage: 40, hasNext: false);
      });

  /// The first source is the reader's own (tier 1), the others answer in tier 2.
  @override
  Future<Result<GroupedSearchResult>> searchGrouped(String query, {int page = 1, int perPage = 40, int? tier}) => s.answer('search$tier $query', () => GroupedSearchResult(
        groups: [
          for (final (i, src) in s.sources.indexed)
            if ((i == 0) == (tier == 1))
              SourceSearchGroup(source: src.id, sourceName: src.name, status: SourceGroupStatus.ok, items: [
                for (final e in s.catalogue[src.id]!.entries)
                  if (_hit(e.value, query)) GlobalSearchItem(kind: 'source', source: src.id, seriesId: e.key, title: e.value),
              ],),
        ],
        nextTier: tier == 1 ? 2 : null,
      ),);
}
