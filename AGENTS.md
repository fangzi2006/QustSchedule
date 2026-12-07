# 青科课表通 (`qustschedule`) · AI 入口 (`AGENTS.md`)

> `com.fangzi.qustschedule` · GPL-3.0 · Flutter (Android + Windows) · 独立自包含

## 核心开发纪律
1. **Doc-First**：先读 [`docs/dev/INDEX.md`](docs/dev/INDEX.md) 查任务路由、工程红线与高频防坑，再按需读 `docs/dev/core/`（高频）或 `docs/dev/subsystems/`（低频）与源码；禁盲目全库扫描。
2. **Doc-Sync**：增删改代码/契约/路径时，同次任务同步唯一真源文档；增删改任意文件路径须同步 [`docs/dev/FILE_MAP.md`](docs/dev/FILE_MAP.md)。
3. **冲突裁决**：文档与源码冲突时以源码为准，并同步修文档。
4. **文档写法**：表格/短句/精确路径与符号（一行一事实）；同一信息仅写于唯一真源；禁背景叙事、客套括号与重复提醒，不删真实契约与边界。
5. **变更门禁**：`git commit`、`git push`、打 Tag、发版仅在用户明确要求时执行，禁自行操作。

## 文档入口
- **总目录 / 红线 / 防坑**：[`docs/dev/INDEX.md`](docs/dev/INDEX.md)
- **全量文件与符号地图**：[`docs/dev/FILE_MAP.md`](docs/dev/FILE_MAP.md)（受 `architecture_guard_test.dart` 双向守卫）

## 常用验证命令（在 `qustschedule/` 下执行）
```powershell
dart run tool/verify.dart --quick          # L0 格式/分析 + 架构与 Windows 编码守卫 (<15s)
dart run tool/verify.dart --full           # L0 + zf_academic + 主工程全量测试
dart run tool/verify.dart --full --android # 改 android/ 或升 SDK 时追加原生校验与 Kotlin 单测
git status -s                              # 结束前核查工作区洁净
```
