import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/persistence/atomic_json_store.dart';

void main() {
  late Directory directory;
  late File file;
  late AtomicJsonStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ktv-store-');
    file = File('${directory.path}/state.json');
    store = AtomicJsonStore(() async => file);
  });
  tearDown(() => directory.delete(recursive: true));

  test(
    'queued saves preserve invocation order and snapshot caller data',
    () async {
      final gate = Completer<File>();
      store = AtomicJsonStore(() => gate.future);
      final values = [1];
      final first = store.write({'items': values});
      values.add(2);
      final readFirst = store.read();
      final second = store.write({'items': values});
      gate.complete(file);
      await first;
      expect(await readFirst, {
        'items': [1],
      });
      await second;
      expect(await store.read(), {
        'items': [1, 2],
      });
    },
  );

  test('corrupt primary recovers previous valid document', () async {
    await store.write({'value': 1});
    await store.write({'value': 2});
    await file.writeAsString('{truncated');
    expect(await AtomicJsonStore(() async => file).read(), {'value': 1});
    await store.write({'value': 3});
    expect(jsonDecode(await File('${file.path}.bak').readAsString()), {
      'value': 1,
    });
    expect(await store.read(), {'value': 3});
  });

  test('clear ordered after save cannot resurrect backup', () async {
    await store.write({'value': 1});
    final save = store.write({'value': 2});
    final clear = store.clear();
    await Future.wait([save, clear]);
    expect(await AtomicJsonStore(() async => file).read(), isNull);
    expect(await File('${file.path}.bak').exists(), isFalse);
  });

  test('corruption without a backup is recoverable on the next save', () async {
    await file.writeAsString('broken');
    expect(await store.read(), isNull);
    await store.write({'value': 1});
    expect(await store.read(), {'value': 1});
  });

  test('a failed operation does not poison subsequent operations', () async {
    final parent = File('${directory.path}/blocked');
    await parent.writeAsString('not a directory');
    File target = File('${parent.path}/state.json');
    store = AtomicJsonStore(() async => target);
    await expectLater(
      store.write({'value': 1}),
      throwsA(isA<FileSystemException>()),
    );
    target = file;
    await store.write({'value': 2});
    expect(await store.read(), {'value': 2});
  });

  test(
    'two instances targeting one file leave complete JSON documents',
    () async {
      final other = AtomicJsonStore(() async => file);
      await Future.wait(
        List.generate(
          30,
          (i) => (i.isEven ? store : other).write({'value': i}),
        ),
      );
      expect((await store.read())!['value'], isA<int>());
      expect(
        jsonDecode(await File('${file.path}.bak').readAsString()),
        isA<Map>(),
      );
    },
  );
}
