---
name: Molia 注释规范
description: 在本仓写、改、清理 Dart/JS/Dartdoc 注释时使用：噪音注释的判定与清理流程。触发词：注释、comment、注释清理、噪音、comment_style、文档注释。
---

# Molia 注释规范

写注释或清理噪音注释前，先读 `docs/comment_style.md`。噪音判定清单、必须保留项、
先例提交与执行方式都以那里为准，本技能只做入口提示。

只改注释文本，不改代码 / 字符串 / 断言；按模块分批、与功能改动分开提交，并跑
`flutter analyze --no-pub` + `flutter test --no-pub`。
