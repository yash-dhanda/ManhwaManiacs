import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/downloads/queue/download_queue_controller.dart';

const _id = (sourceId: 'asura', seriesKey: 'solo', chapterKey: '12');

void main() {
  test('fraction is null until the page total is known', () {
    const p = ChapterLiveProgress(identity: _id, rowId: 1);
    expect(p.fraction, isNull);
    expect(p.estimatedTotalBytes, isNull);
    expect(p.copyWith(pagesDone: 5, pageTotal: 20).fraction, 0.25);
  });

  test('size estimate extrapolates from pages fetched this session', () {
    const fresh = ChapterLiveProgress(identity: _id, rowId: 1, pagesDone: 5, pageTotal: 20, bytesDone: 500);
    expect(fresh.estimatedTotalBytes, 2000);
    // Resumed: 10 pages were already on disk, 5 more fetched for 500 bytes.
    const resumed = ChapterLiveProgress(identity: _id, rowId: 1, pagesDone: 15, pageTotal: 20, bytesDone: 500, basePages: 10);
    expect(resumed.estimatedTotalBytes, 1000);
  });

  test('totalBytesPerSec sums the live chapters', () {
    final state = DownloadQueueState(live: [
      const ChapterLiveProgress(identity: _id, rowId: 1, bytesPerSec: 100),
      const ChapterLiveProgress(identity: _id, rowId: 2, bytesPerSec: 50.5),
    ]);
    expect(state.totalBytesPerSec, 150.5);
  });
}
