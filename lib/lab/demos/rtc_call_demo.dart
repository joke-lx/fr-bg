import 'package:flutter/material.dart';

import '../lab_container.dart';
import 'rtc_call/rtc_call_page.dart';

/// RTC 视频通话 —— 一对一 WebRTC 通话，信令走小豆子后端 rtc/v1。
///
/// 为什么在 Lab：媒体链路与信令后端都还是实验性能力，且需要真机与摄像头/
/// 麦克风权限才能验证；成熟后再考虑毕业进 core。
class RtcCallDemo extends DemoPage {
  @override
  String get title => '视频通话';

  @override
  String get slug => 'rtc-call';

  @override
  String get description => 'WebRTC 一对一视频通话（房间号配对）';

  @override
  IconData? get navIcon => Icons.videocam_outlined;

  /// 页面级生命周期：离开页面即挂断（MVP 取舍）。
  /// 若后续要「离开页面通话不断」，应改接 demoSessionHost（scope=session）。
  @override
  DemoScope get scope => DemoScope.page;

  @override
  Widget buildPage(BuildContext context) => const RtcCallPage();
}

void registerRtcCallDemo() {
  demoRegistry.register(RtcCallDemo());
}