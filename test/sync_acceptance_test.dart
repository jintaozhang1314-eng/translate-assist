import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:enough_mail/enough_mail.dart' show MimeMessage;
import 'package:weekly_task_assist/domain/reply.dart';
import 'package:weekly_task_assist/core/mail.dart';
import 'package:weekly_task_assist/domain/session.dart';
import 'package:weekly_task_assist/data/cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    '100000 INBOX、2810 已发送、3180 封窗口、断线续取和次日增量',
    () async {
      final dir = Directory(Platform.environment['WEEKLY_FIXTURE']!);
      final ports = File(
        '${dir.path}/ports',
      ).readAsStringSync().split(' ').map(int.parse).toList();
      SecurityContext.defaultContext.setTrustedCertificates(
        '${dir.path}/fixture.crt',
      );
      FlutterSecureStorage.setMockInitialValues({});
      final session = WeeklySession();
      await session.initialize(storageDirectory: Directory('${dir.path}/app'));
      addTearDown(session.closeCache);
      final account = MailAccount(
        'self@example.test',
        '127.0.0.1',
        '127.0.0.1',
        imapPort: ports[0],
        smtpPort: ports[1],
      );
      final watch = Stopwatch()..start();
      expect(
        await session.bind(account, 'fixture'),
        isTrue,
        reason: session.notice,
      );
      final bindMs = watch.elapsedMilliseconds;
      expect(bindMs, lessThan(2000));
      await session.saveSettings({'张锦涛'}, 200, false);
      File('${dir.path}/interrupt').createSync();
      watch.reset();
      expect(await session.sync(), isFalse);
      expect(session.notice, contains('可继续'));
      final stopped = session.indexed;
      expect(stopped, 1200);
      expect(await session.sync(), isTrue, reason: session.notice);
      final firstMs = watch.elapsedMilliseconds;
      expect(firstMs, lessThan(90000));
      expect(session.headers.length, 3180);
      expect(session.workbook?.week, 48);
      final cache = WeeklyCache(File('${dir.path}/app/weekly.sqlite'));
      await cache.indexMaterial(account.cacheKey, session.headers.first, [
        ('已核对现场日报', {'现场', '日报'}),
      ]);
      await cache.close();
      watch.reset();
      expect((await session.searchBooks('report.xlsx')).length, 1);
      final bookMs = watch.elapsedMilliseconds;
      expect((await session.searchIndexed('现场日报')).first.$1, '已核对现场日报');
      final ftsMs = watch.elapsedMilliseconds;
      expect(bookMs, lessThan(1000));
      expect(ftsMs, lessThan(3000));
      File('${dir.path}/next').createSync();
      watch.reset();
      expect(await session.sync(), isTrue, reason: session.notice);
      final nextMs = watch.elapsedMilliseconds;
      expect(nextMs, lessThan(10000));
      expect(session.headers.length, 3330);
      File('${dir.path}/next2').createSync();
      void cancelAfterBatch() {
        if (session.total == 150 && session.indexed == 100) {
          session.cancelSync();
        }
      }

      session.addListener(cancelAfterBatch);
      expect(await session.sync(), isFalse);
      session.removeListener(cancelAfterBatch);
      expect(await session.sync(), isTrue);
      expect(session.headers.length, 3480);
      final photo = File('${dir.path}/现场.png');
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a7iQAAAAASUVORK5CYII=',
      );
      await photo.writeAsBytes(bytes);
      expect(await session.addExtras([(photo.path, '现场.png')]), isTrue);
      session.updateDraft(newBlocks: [const AnswerBlock('复检完成')]);
      expect(await session.prepareReview(), isTrue, reason: session.notice);
      expect(await session.send(), isTrue, reason: session.notice);
      expect(await session.send(), isTrue);
      final eml = MimeMessage.parseFromText(
        File('${dir.path}/delivered.eml').readAsStringSync(),
      );
      expect(eml.parts!.length, 3);
      expect(eml.parts!.last.decodeContentBinary(), bytes);
      expect(
        eml.parts![1].decodeContentBinary(),
        session.review!.output!.readAsBytesSync(),
      );
      final rows = File(
        '${dir.path}/commands.jsonl',
      ).readAsLinesSync().map((s) => jsonDecode(s) as List);
      expect(rows.where((r) => r.first == 'DELIVERED').length, 1);
      final fetched = [
        for (final r in rows.where((r) => r.first == 'HEAD'))
          for (final id in r[2]) '${r[1]}:$id',
      ];
      expect(fetched.toSet().length, fetched.length);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            WeeklySession.scheduleChannel,
            (call) async => true,
          );
      expect(await session.expandHistory(), isTrue, reason: session.notice);
      expect(session.headers.where((h) => h.historical).length, 500);
      expect(await session.expandHistory(), isTrue, reason: session.notice);
      expect(session.headers.where((h) => h.historical).length, 1000);
      stdout.writeln(
        'fixture bind_ms=$bindMs first_ms=$firstMs checkpoint=$stopped books_ms=$bookMs fts_ms=$ftsMs incremental_ms=$nextMs',
      );
    },
    skip: Platform.environment['WEEKLY_FIXTURE'] == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
