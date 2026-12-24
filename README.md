<div align="center">

<img src="docs/logo.png" width="120" height="120" alt="青科课表通 Logo">

# 青科课表通

<a href="https://github.com/fangzi2006/QustSchedule/releases"><img src="https://img.shields.io/github/v/release/fangzi2006/QustSchedule" alt="Release"></a>
<img src="https://img.shields.io/badge/license-GPLv3-blue" alt="License">
<img src="https://img.shields.io/badge/platform-Android%20%7C%20Windows-lightgrey" alt="Platform">

**[下载 APK / Windows 客户端](https://github.com/fangzi2006/QustSchedule/releases/latest) · [界面预览](#界面预览) · [功能特性](#功能特性) · [快速开始](#快速开始) · [更新日志](CHANGELOG.md)**

✨ **专为青科大学生打造的轻量课表工具 · Android & Windows 双端支持** ✨

</div>

## 界面预览

<table>
  <tr>
    <th>周视图课表</th>
    <th>学业概览</th>
    <th>多套作息表</th>
  </tr>
  <tr>
    <td><img src="docs/screenshots/timetable.webp" width="260" alt="周视图课表"></td>
    <td><img src="docs/screenshots/academic.webp" width="260" alt="学业概览"></td>
    <td><img src="docs/screenshots/timetable-presets.webp" width="260" alt="多套作息表"></td>
  </tr>
</table>

## 功能特性

- **免登与离线缓存**：账号密码加密保存在本机，过期自动后台重登（带防锁号熔断），断网也能正常看课表。
- **课表编辑与调休**：支持原地改课、添加自定义课程/个人日程（带多周冲突提示）、设置放假与整天调课；刷新教务时自动合并保留本地改动。
- **其他学期课表**：支持查看历史、当前与未来 2 个常规学期的教务原始课表，可在「课表 / 课程清单」间切换，按课程号归类并支持按考核方式筛选。
- **个性化外观**：支持格子高度「自动铺满」一屏或手动调节并实时透视预览，支持同屏显示考试、重叠课程叠卡置顶。
- **考试与成绩**：按学期查看考试安排与课程成绩，自动统计学期 GPA，发现新考试或新成绩时弹窗提醒。
- **多套作息表**：支持夏/冬季作息按生效日期自动切换，支持一键生成与逐节微调。
- **课前提醒（Android）**：支持横幅通知与 ColorOS 流体云实时倒计时，1~60 分钟自由提前量，依托系统精确闹钟无需后台常驻。
- **桌面小组件（Android）**：提供「今日课表」「本周课表」「下一节课」三种样式，支持深浅色/壁纸取色、透明度、圆角与字号定制，离线可用。
- **更新与多线路**：内置应用内更新与国内加速代理测速；默认内置青科大外网教务线路，支持自定义线路与一键导出脱敏调试日志。

## 快速开始

1. **登录教务**：输入学号与密码登录，课表自动缓存到本地。
2. **校准周次**：教务系统不返回开学日期，首次使用如周次有偏差，可在 设置 →「学期周次校准」或课表页右上角菜单「校准当前周次」校正。
3. **核对作息**：前往 设置 →「作息时间表」核对节数与时间（默认青科大高密校区作息）。
4. **开启提醒（Android）**：前往 设置 →「提醒与小组件」→「课程提醒」开启开关，并按提示授予通知、精确闹钟与后台无限制权限。

## 架构与开发

- **技术栈**：Flutter 3.47.7 / Dart 3.13.5（Android + Windows），极简核心依赖（`flutter_secure_storage` / `path_provider` / `crypto` / `url_launcher`）。
- **协议解耦**：正方教务登录、Cookie 与解析封装在纯 Dart 子包 `packages/zf_academic/`（零 Flutter 依赖）。
- **目录概览**：

```text
qustschedule/
├── lib/                   主应用（src/ 状态与服务、pages/ 页面、widgets/ 组件、theme/ 主题）
├── packages/zf_academic/  纯 Dart 正方教务协议库
├── android/               Android 原生（课前提醒、流体云、桌面小组件、更新安装）
├── windows/               Windows 原生壳与 Inno Setup 安装脚本
├── test/                  单元、组件、性能契约与架构守卫测试
└── docs/dev/              开发者文档总索引（INDEX.md）与全量文件地图（FILE_MAP.md）
```

> 开发者可参阅 [`docs/dev/INDEX.md`](docs/dev/INDEX.md) 与 [`docs/dev/FILE_MAP.md`](docs/dev/FILE_MAP.md)。

## 注意事项

- **适用范围**：当前版本主要适配青岛科技大学新正方教务系统。
- **Android 闹钟恢复**：若手机系统「强行停止」或深度清理了应用，重新打开一次即可自动恢复未来 14 天课前提醒。
- **Windows 运行库**：若 Windows 客户端无法启动或闪退，请安装或升级微软 VC++ 2015–2022 运行库（x64，`14.40+`）。

## 开源协议

本项目基于 [GNU General Public License v3.0](LICENSE) 开源。
