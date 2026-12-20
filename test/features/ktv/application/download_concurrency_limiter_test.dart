import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/ktv/application/download_concurrency_limiter.dart';

void main() {
  test('enforces maxConcurrent limit and grants slots in FIFO order', () async {
    final DownloadConcurrencyLimiter limiter = DownloadConcurrencyLimiter(
      maxConcurrent: 2,
    );

    expect(await limiter.acquire('a'), isTrue);
    expect(await limiter.acquire('b'), isTrue);
    expect(limiter.activeCount, 2);
    expect(limiter.isWaiting, isTrue);

    final List<String> acquiredOrder = <String>[];
    final Future<bool> futureC = limiter.acquire('c').then((bool acquired) {
      if (acquired) {
        acquiredOrder.add('c');
      }
      return acquired;
    });
    final Future<bool> futureD = limiter.acquire('d').then((bool acquired) {
      if (acquired) {
        acquiredOrder.add('d');
      }
      return acquired;
    });
    expect(limiter.waitingCount, 2);

    limiter.release();
    expect(await futureC, isTrue);
    expect(acquiredOrder, <String>['c']);
    expect(limiter.activeCount, 2);
    expect(limiter.waitingCount, 1);

    limiter.release();
    expect(await futureD, isTrue);
    expect(acquiredOrder, <String>['c', 'd']);
    expect(limiter.activeCount, 2);
    expect(limiter.waitingCount, 0);

    limiter.release();
    limiter.release();
    expect(limiter.activeCount, 0);
  });

  test('cancelWaiting removes only the matching queued key', () async {
    final DownloadConcurrencyLimiter limiter = DownloadConcurrencyLimiter(
      maxConcurrent: 1,
    );

    expect(await limiter.acquire('a'), isTrue);
    final Future<bool> futureB = limiter.acquire('b');
    final Future<bool> futureC = limiter.acquire('c');

    expect(limiter.cancelWaiting('missing'), isFalse);
    expect(limiter.cancelWaiting('b'), isTrue);
    expect(await futureB, isFalse);
    expect(limiter.waitingCount, 1);

    limiter.release();
    expect(await futureC, isTrue);
    limiter.release();
    expect(limiter.activeCount, 0);
  });

  test('cancelAllWaiting resolves all pending waiters as false', () async {
    final DownloadConcurrencyLimiter limiter = DownloadConcurrencyLimiter(
      maxConcurrent: 1,
    );

    expect(await limiter.acquire('a'), isTrue);
    final Future<bool> futureB = limiter.acquire('b');
    final Future<bool> futureC = limiter.acquire('c');

    limiter.cancelAllWaiting();

    expect(await futureB, isFalse);
    expect(await futureC, isFalse);
    expect(limiter.waitingCount, 0);
    expect(limiter.activeCount, 1);
  });

  test('rejects maxConcurrent less than 1', () {
    expect(
      () => DownloadConcurrencyLimiter(maxConcurrent: 0),
      throwsArgumentError,
    );
  });
}
