import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/feed_page.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/interview_state.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';

/// Discover for me (`/discover/...`): the interview, the endless card feed, and the swipes.
/// All of it is per profile, like the rest of the library.
abstract interface class DiscoverForMeRepository {
  /// `GET /discover/interview`.
  Future<Result<InterviewState>> interview();

  /// `PUT /discover/interview`. [answers] maps a question id to its value, or to null to clear it;
  /// [skipped] is every question the reader skipped. Answers the server rejects come back as a 422
  /// `taste_invalid`. The answer is the interview as it now stands.
  Future<Result<InterviewState>> saveInterview({required Map<String, Object?> answers, required Set<String> skipped});

  /// `GET /discover/feed`. [cursor] is the previous page's `next_cursor`; [limit] is 1 to 20.
  Future<Result<FeedPage>> feed({String? cursor, int limit = 10});

  /// `POST /discover/swipe`.
  Future<Result<SwipeAck>> swipe(SwipeRecord record);

  /// `DELETE /discover/swipe/{anilistId}`: the Undo. Idempotent on the server, so a retry is safe.
  Future<Result<SwipeAck>> undoSwipe(int anilistId);
}
