// Lab 模块引导文件
// 集中注册所有 Demo 页面
//
// 本项目（大豆子 / fr-bg）只承载实验性的重型 Lab：APPGate、视频通话。
// 外壳与 fr 一致。

import 'demos/appgate_demo.dart' show registerAppGateDemo;
import 'demos/appgate/appgate_service.dart';
import 'demos/appgate/appgate_session.dart' show AppGateSessionBridge;
import 'demos/rtc_call_demo.dart' show registerRtcCallDemo;

// 注册所有 Demo 页面
void registerAllDemos() {
  registerAppGateDemo();
  registerRtcCallDemo();
}

// 初始化 Lab 模块
void bootstrapLab() {
  registerAllDemos();
  // APPGate 会话镜像桥：把原生 VPN 运行态同步进 DemoSessionHost，
  // 让「会话托管监视」面板能看到运行中的网关（非 Android no-op）。
  AppGateSessionBridge.start(AppGateService.instance);
}