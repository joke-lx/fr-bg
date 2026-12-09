// demo slug 端到端验证：DemoPage.slug 必须纯 ASCII，demoRegistry 双索引 + LabDemoHandler。
// 防止 fr://lab/demo/appgate 跳不到对应 demo 的回归。
//
// 本项目（大豆子）Lab 只注册 APPGate 一个 demo，所以断言全部围绕它。
import 'package:flutter_test/flutter_test.dart';
import 'package:dadouzi_fr/lab/lab_container.dart';
import 'package:dadouzi_fr/lab/lab_bootstrap.dart';

void main() {
  setUpAll(() {
    // bootstrapLab 会起 APPGate 会话桥（EventChannel），需要 ServicesBinding。
    TestWidgetsFlutterBinding.ensureInitialized();
    bootstrapLab();
  });

  group('demo slug 双索引', () {
    test('demoRegistry.get(slug) 命中（appgate）', () {
      final demo = demoRegistry.get('appgate');
      expect(demo, isNotNull);
      expect(demo!.title, 'APPGate');
    });

    test('getBySlug / getByTitle 分离', () {
      expect(demoRegistry.getBySlug('appgate')?.title, 'APPGate');
      expect(demoRegistry.getByTitle('APPGate')?.slug, 'appgate');
    });

    test('Lab 只注册 APPGate 一个 demo', () {
      final all = demoRegistry.getAll();
      expect(all.length, 1);
      expect(all.map((e) => e.key), contains('appgate'));
    });

    test('getAll() 的 key 是 slug（非 title）', () {
      final keys = demoRegistry.getAll().map((e) => e.key).toSet();
      expect(keys, contains('appgate'));
      // key 不应是中文 title
      expect(keys.any((k) => k == 'APPGate'), isFalse,
          reason: 'getAll key 必须是 slug 不能是 title');
    });

    test('全部 demo 的 slug 纯 ASCII（无中文残留）', () {
      final all = demoRegistry.getAll();
      expect(all, isNotEmpty);
      for (final entry in all) {
        final slug = entry.key;
        // slug 必须纯 ASCII（fr://lab/demo/{slug} 不能含中文，否则 FrUri safeDecode 兜底但不优雅）
        expect(slug.codeUnits.every((c) => c < 128), isTrue,
            reason: 'slug "$slug" 含非 ASCII 字符，请检查 demo.slug 字段: ${entry.value.title}');
      }
    });
  });
}
