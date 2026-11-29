import 'package:dio/dio.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/feed_page.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/interview_state.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/repositories/discover_for_me_repository.dart';

class DiscoverForMeRepositoryImpl implements DiscoverForMeRepository {
  const DiscoverForMeRepositoryImpl(this._dio);

  final Dio _dio;

  @override
  Future<Result<InterviewState>> interview() => _request(
        () => _dio.get<dynamic>('/discover/interview'),
        InterviewState.fromJson,
      );

  @override
  Future<Result<InterviewState>> saveInterview({required Map<String, Object?> answers, required Set<String> skipped}) => _request(
        () => _dio.put<dynamic>('/discover/interview', data: {'answers': answers, 'skipped': skipped.toList()}),
        InterviewState.fromJson,
      );

  @override
  Future<Result<FeedPage>> feed({String? cursor, int limit = 10}) => _request(
        () => _dio.get<dynamic>(
          '/discover/feed',
          queryParameters: {'limit': limit.clamp(1, 20), if (cursor != null) 'cursor': cursor},
          // The first page can mean catalogue lookups before the server answers, like the world
          // recommendations; the default 30 s is tight for that and fine for every later page.
          options: Options(receiveTimeout: const Duration(seconds: 60)),
        ),
        FeedPage.fromJson,
      );

  @override
  Future<Result<SwipeAck>> swipe(SwipeRecord record) => _request(
        () => _dio.post<dynamic>('/discover/swipe', data: record.toJson()),
        SwipeAck.fromJson,
      );

  @override
  Future<Result<SwipeAck>> undoSwipe(int anilistId) => _request(
        () => _dio.delete<dynamic>('/discover/swipe/$anilistId'),
        SwipeAck.fromJson,
      );

  Future<Result<T>> _request<T>(
    Future<Response<dynamic>> Function() call,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    try {
      final response = await call();
      // An empty or non-object body on a 2xx is still success: the models read an empty map as "nothing said".
      // Typed `dynamic` so Dio does not reject such a body before this gets to look at it.
      final data = response.data;
      return Ok(fromJson(data is Map<String, dynamic> ? data : const {}));
    } on DioException catch (e) {
      return Err(e.error is AppError ? e.error! as AppError : UnknownError(message: e.message ?? 'Dio error', cause: e));
    } catch (e) {
      return Err(UnknownError(message: e.toString(), cause: e));
    }
  }
}
