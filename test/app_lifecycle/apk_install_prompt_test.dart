// APK 安装提示判据回归（纯逻辑，不依赖插件）。
// test/ 被 gitignore 拦新增，收录走 git add -f。

import 'package:dadouzi_fr/services/apk_update/apk_install_prompt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('apkInstallPromptKey', () {
    test('同路径同大小 → 同 key（同一个安装包只提示一次）', () {
      expect(
        apkInstallPromptKey(path: '/data/app.apk', size: 100),
        apkInstallPromptKey(path: '/data/app.apk', size: 100),
      );
    });

    test('同路径不同大小 → 不同 key（新版本覆盖下载后要能再次提示）', () {
      expect(
        apkInstallPromptKey(path: '/data/app.apk', size: 100),
        isNot(apkInstallPromptKey(path: '/data/app.apk', size: 200)),
      );
    });
  });

  group('shouldPromptApkInstall', () {
    const path = '/data/app.apk';

    test('非 Android 一律不弹（没有 APK 安装器）', () {
      expect(
        shouldPromptApkInstall(
          isAndroid: false,
          downloadedPath: path,
          downloadedSize: 123,
          lastPromptedKey: null,
        ),
        isFalse,
      );
    });

    test('无已下载文件不弹', () {
      expect(
        shouldPromptApkInstall(
          isAndroid: true,
          downloadedPath: null,
          downloadedSize: null,
          lastPromptedKey: null,
        ),
        isFalse,
      );
    });

    test('文件大小未知不弹（无法生成稳定 key）', () {
      expect(
        shouldPromptApkInstall(
          isAndroid: true,
          downloadedPath: path,
          downloadedSize: null,
          lastPromptedKey: null,
        ),
        isFalse,
      );
    });

    test('未提示过 → 弹', () {
      expect(
        shouldPromptApkInstall(
          isAndroid: true,
          downloadedPath: path,
          downloadedSize: 123,
          lastPromptedKey: null,
        ),
        isTrue,
      );
    });

    test('同一个安装包（key 相同）已提示过 → 不重复弹', () {
      expect(
        shouldPromptApkInstall(
          isAndroid: true,
          downloadedPath: path,
          downloadedSize: 123,
          lastPromptedKey: apkInstallPromptKey(path: path, size: 123),
        ),
        isFalse,
      );
    });

    test('同一路径的新版本（大小变化）→ 再次弹', () {
      expect(
        shouldPromptApkInstall(
          isAndroid: true,
          downloadedPath: path,
          downloadedSize: 456,
          lastPromptedKey: apkInstallPromptKey(path: path, size: 123),
        ),
        isTrue,
      );
    });
  });
}
