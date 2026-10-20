import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/services/post_throttler.dart';

void main() {
  test('first call runs immediately', () {
    final t = PostThrottler(minInterval: const Duration(seconds: 5));
    var runs = 0;
    t.run('a', () => runs++);
    expect(runs, 1);
    t.dispose();
  });

  test('same signature is skipped outright', () {
    final t = PostThrottler(minInterval: const Duration(seconds: 5));
    var runs = 0;
    t.run('a', () => runs++);
    t.run('a', () => runs++);
    expect(runs, 1);
    t.dispose();
  });

  test('call inside the interval defers to the trailing edge', () async {
    final t = PostThrottler(minInterval: const Duration(milliseconds: 60));
    var runs = 0;
    String? payload;
    t.run('a', () {
      runs++;
      payload = 'a';
    });
    // Inside the window: 'b' replaces 'a' as the pending payload, and the
    // original 'a' task never runs a second time for the older signature.
    await Future<void>.delayed(const Duration(milliseconds: 10));
    t.run('b', () {
      runs++;
      payload = 'b';
    });
    expect(runs, 1);
    expect(payload, 'a');

    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(runs, 2);
    expect(payload, 'b', reason: 'trailing edge posts the freshest payload');
    // Another identical payload right after is skipped.
    t.run('b', () => runs++);
    expect(runs, 2);
    t.dispose();
  });

  test('dispose cancels the pending trailing run', () async {
    final t = PostThrottler(minInterval: const Duration(milliseconds: 60));
    var runs = 0;
    t.run('a', () => runs++);
    t.run('b', () => runs++);
    expect(runs, 1);
    t.dispose();

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(runs, 1, reason: 'trailing run was cancelled');
  });
}
