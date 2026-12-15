// API 客户端包装
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../api/github/github.dart';
import 'apk_update/apk_update_source.dart';

// API 响应包装类
class ApiResponse<T> {
  final int code;
  final String message;
  final T? data;

  ApiResponse({required this.code, required this.message, this.data});

  static ApiResponse<T?> fromJson<T>(
    Map<String, dynamic> json,
    T? Function(dynamic) fromJsonT,
  ) {
    return ApiResponse(
      code: json['code'] as int? ?? -1,
      message: json['message'] as String? ?? '',
      data: json['data'] != null ? fromJsonT(json['data']) : null,
    );
  }
}

/// APK 更新目标（服务器直链优先，GitHub Releases 兜底）。
class ApkUpdateTarget {
  final String tagName;
  final String downloadUrl;
  final int size;

  /// 版本信号（UTC ISO 串），与 lastSeen 机制比较：
  /// 服务器源 = 直链文件的 Last-Modified，GitHub 源 = Release published_at。
  final String publishedAtUtc;

  const ApkUpdateTarget({
    required this.tagName,
    required this.downloadUrl,
    required this.size,
    required this.publishedAtUtc,
  });
}

// 下载控制器，用于支持取消/暂停/中断下载
// - cancel: 终止并丢弃已下载的临时文件
// - pause:  终止但保留临时文件，下次可基于 HTTP Range 续传
class DownloadController {
  bool _isCancelled = false;
  bool _isPaused = false;

  bool get isCancelled => _isCancelled;
  bool get isPaused => _isPaused;
  bool get shouldStop => _isCancelled || _isPaused;

  void cancel() {
    _isCancelled = true;
  }

  void pause() {
    _isPaused = true;
  }

  void reset() {
    _isCancelled = false;
    _isPaused = false;
  }
}

// 创建配置好basePath的API客户端
class ApiService {
  // 43.143.58.89 是活的服务器：Caddy 静态 APK 分发通道（业务后端
  // base 也在这里，AI 聊天等仍以它为 baseUrl）。APK 更新链路
  // （2026-12-15 起）也回到这条通道：直链 /files/by-key/<key> 由 CI 在
  // 推 v* tag 时原子刷新，见 getApkUpdateTarget()。
  static const String baseUrl = 'https://43.143.58.89';

  /// 服务器直链探包超时。只取 1 字节（Range: bytes=0-0），链路正常时
  /// 亚秒级返回；给 20s 容忍移动网络抖动，避免检查更新长时间挂起。
  static const Duration _kServerProbeTimeout = Duration(seconds: 20);

  /// APK 更新目标（检查更新与下载共用）。
  ///
  /// **读法（2026-12-15，第 2 轮反馈）**：主源切到 43.xxx 服务器直链
  /// （`kApkServerDownloadUrl`，Caddy 静态分发，与 fr 的
  /// `files/by-key/fr_latest_apk` 同模式）；GitHub Releases 保留为兜底
  /// （CI 同时发布 Release，服务器通道不可达 / 探不到有效包时退回）。
  /// 兜底而不是直接移除的原因：CI 的 SCP 刷新步骤末尾执行且失败不阻塞
  /// 流水线（跨境链路抖动不该连累 Release），直链可能短暂落后于 Release；
  /// 保留 Release 读取可让这段时间内的用户仍能拿到新版本。
  ///
  /// 任何失败（直链与 Release 都不可用、网络异常）都返回 null，调用方按
  /// 「检查不到新版本」降级 —— 上层 ApkDownloadManager 无需感知来源差异。
  ///
  /// [serverClient] / [githubClient] 仅用于单测注入 MockClient，生产调用方
  /// 不传（各自新建并关闭自己的 client）。
  static Future<ApkUpdateTarget?> getApkUpdateTarget({
    http.Client? serverClient,
    http.Client? githubClient,
  }) async {
    final target = await _serverUpdateTarget(serverClient);
    if (target != null) return target;
    return _githubUpdateTarget(githubClient);
  }

  /// 主源：43.xxx 服务器直链探包。
  ///
  /// 文件服务器对不带 Range 的 HEAD 返回 404（不是服务挂了），所以用
  /// `Range: bytes=0-0` 的 GET 拿 206 响应头：
  ///   - `Content-Range: bytes 0-0/{total}` → 文件总大小
  ///   - `Last-Modified`（RFC1123 GMT）     → 上传时间 = 版本信号
  /// 只回传 1 字节，不下载本体。非 206（Range 被忽略 / 404 / 5xx）一律
  /// 判为探包失败直接返回 null：不读响应流，避免对端忽略 Range 时把
  /// 整个 APK（~50MB）当探包 body 拉一遍。
  static Future<ApkUpdateTarget?> _serverUpdateTarget(
    http.Client? injected,
  ) async {
    final client = injected ?? http.Client();
    try {
      final request = http.Request('GET', Uri.parse(kApkServerDownloadUrl));
      request.headers['Range'] = 'bytes=0-0';
      final response = await client
          .send(request)
          .timeout(_kServerProbeTimeout);
      if (response.statusCode != 206) return null;
      // 206 的 body 只有 1 字节：读完释放连接（不读会让 keep-alive 悬着）。
      await response.stream.drain();
      final size = apkTotalSizeFromContentRange(
        response.headers['content-range'],
      );
      if (size == null) return null;
      return ApkUpdateTarget(
        tagName: kApkServerFileKey,
        downloadUrl: kApkServerDownloadUrl,
        size: size,
        publishedAtUtc:
            apkUploadTimeUtcFromLastModified(
              response.headers['last-modified'],
            ) ??
            '',
      );
    } catch (_) {
      return null;
    } finally {
      // 注入的 client 由调用方（测试）负责关闭。
      if (injected == null) client.close();
    }
  }

  /// 兜底：最新 GitHub Release 的 APK 资产。
  ///
  /// 仓库还没有 Release（404）、无 APK 资产、网络/限流异常都返回 null。
  static Future<ApkUpdateTarget?> _githubUpdateTarget(
    http.Client? injected,
  ) async {
    final endpoint = GithubReleasesEndpoint(client: injected);
    try {
      final release = await endpoint.latest(
        owner: GithubConfig.releaseOwner,
        repo: GithubConfig.releaseRepo,
      );
      if (release == null) return null;
      final asset = pickApkAsset(release);
      if (asset == null) return null;
      return ApkUpdateTarget(
        tagName: release.tagName,
        downloadUrl: asset.browserDownloadUrl,
        size: asset.size,
        publishedAtUtc: release.publishedAt?.toUtc().toIso8601String() ?? '',
      );
    } catch (_) {
      return null;
    } finally {
      endpoint.dispose();
    }
  }

  // 获取APK元数据（用于检查更新）— 服务器直链 Last-Modified（兜底源为
  // Release 发布时间）即版本信号
  static Future<({int? size, String? uploadTime})?> getApkMetadata() async {
    final target = await getApkUpdateTarget();
    if (target == null) return null;
    // uploadTime 保持 UTC ISO 串（"...Z"）：服务器源由 Last-Modified
    // （RFC1123 GMT）归一化而来，GitHub 源用 published_at，两者同格式——
    // substring(0,10) 拿统一 UTC 日期，时区转换交给上层。
    return (size: target.size, uploadTime: target.publishedAtUtc);
  }

  // 下载APK到本地（真正的流式下载，边收边写）
  // [downloadUrl] 由调用方经 getApkUpdateTarget() 解析（服务器直链固定，
  // GitHub 资产地址随 tag 变化——统一由解析层决定，下载层不写死）。
  // 返回下载后的文件路径，失败返回null
  // 注意：仅在 Android/iOS 平台可用，Web 平台返回 null
  static Future<String?> downloadApkToLocal({
    required String downloadUrl,
    void Function(int received, int total)? onProgress,
    DownloadController? controller,
  }) async {
    // Web 平台不支持文件操作，返回 null 让调用方回退到浏览器下载
    if (!Platform.isAndroid && !Platform.isIOS) {
      return null;
    }

    try {
      final dir = await getApplicationDocumentsDirectory();
      final tempFile = File('${dir.path}/$kApkTempFileName');
      final outputFile = File('${dir.path}/$kApkOutputFileName');

      // 断点续传：检查已下载部分
      int existingLength = 0;
      if (await tempFile.exists()) {
        existingLength = await tempFile.length();
      }

      final client = http.Client();

      try {
        // 使用 StreamedResponse 实现真正的流式下载
        final request = http.Request('GET', Uri.parse(downloadUrl));
        if (existingLength > 0) {
          request.headers['Range'] = 'bytes=$existingLength-';
        }

        var streamedResponse = await client.send(request);

        // 对端忽略 Range 回 200（GitHub 资产会 302 到 CDN，若哪天重定向
        // 链路丢掉 Range 头就是这种表现）：续传前提不成立，丢弃旧 temp
        // 从头下。带着 temp 追加 200 的完整响应会拼出损坏 APK。
        if (streamedResponse.statusCode == 200 && existingLength > 0) {
          await streamedResponse.stream.drain();
          if (await tempFile.exists()) await tempFile.delete();
          existingLength = 0;
          streamedResponse = await client.send(
            http.Request('GET', Uri.parse(downloadUrl)),
          );
        }

        if (streamedResponse.statusCode != 200 &&
            streamedResponse.statusCode != 206) {
          return null;
        }

        // 从 Content-Length 或 Content-Range 获取总大小
        int totalSize = existingLength;
        final contentLength = streamedResponse.headers['content-length'];
        if (contentLength != null && contentLength.isNotEmpty) {
          totalSize = existingLength + int.parse(contentLength);
        } else {
          final contentRange = streamedResponse.headers['content-range'];
          if (contentRange != null) {
            final match = RegExp(r'/(\d+)$').firstMatch(contentRange);
            if (match != null) {
              totalSize = int.parse(match.group(1)!);
            }
          }
        }

        // 边收边写磁盘，实时回调进度
        final raf = await tempFile.open(
          mode: existingLength > 0 ? FileMode.append : FileMode.write,
        );
        int received = existingLength;

        await for (final chunk in streamedResponse.stream) {
          // 取消：丢弃临时文件
          if (controller != null && controller.isCancelled) {
            await raf.close();
            if (await tempFile.exists()) {
              await tempFile.delete();
            }
            return null;
          }
          // 暂停：保留临时文件，下次基于 Range 续传
          if (controller != null && controller.isPaused) {
            await raf.close();
            return null;
          }
          await raf.writeFrom(chunk);
          received += chunk.length;
          if (onProgress != null &&
              totalSize > 0 &&
              (controller == null || !controller.shouldStop)) {
            onProgress(received, totalSize);
          }
        }
        await raf.close();

        // 重命名为正式文件（使用 copy 而不是 rename，更可靠）
        if (await tempFile.exists()) {
          try {
            // 先删除已存在的输出文件
            if (await outputFile.exists()) {
              await outputFile.delete();
            }
            // 复制临时文件内容到目标文件
            final bytes = await tempFile.readAsBytes();
            await outputFile.writeAsBytes(bytes);
            // 删除临时文件
            await tempFile.delete();
          } catch (e) {
            // 如果复制失败，尝试直接返回临时文件路径
            return tempFile.path;
          }
        }

        // 验证输出文件存在
        if (!await outputFile.exists()) {
          return null;
        }

        return outputFile.path;
      } finally {
        client.close();
      }
    } catch (e) {
      return null;
    }
  }

  // 获取下载临时文件（用于检测是否存在可续传的暂停下载）
  // 返回 null 表示没有未完成的下载；返回路径和已下载字节数
  static Future<({String path, int size})?> getApkTempFileInfo() async {
    if (!Platform.isAndroid && !Platform.isIOS) return null;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final tempFile = File('${dir.path}/$kApkTempFileName');
      if (await tempFile.exists()) {
        return (path: tempFile.path, size: await tempFile.length());
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // 删除下载临时文件（取消已暂停的下载）
  static Future<void> clearApkTempFile() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final tempFile = File('${dir.path}/$kApkTempFileName');
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    } catch (_) {}
  }
}
