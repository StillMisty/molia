---
name: Molia 音源与引擎验证
description: 改动 Molia 的 LX 引擎、prelude、内置平台音源 / 歌词 / 解析或相关测试时使用：生成物流程、Node 沙箱校验、fixture 重抓与完整验证清单。触发词：音源、引擎、prelude、quickjs、LX 脚本、取链、歌词解析、fixture。
---

# 音源与引擎验证

权威口径（引擎要点、prelude 生成与校验命令、fixture 生成器、完整验证清单与已知限制）
只在 `docs/lx_sources.md` 维护，改动前先读并按其中的「开发与验证」顺序执行；
`docs/README.md` 指定该文档是这类事实的唯一维护处。

要点：`assets/lx/lx_prelude.js` 是 `tool/lx_prelude/` 的 terser 产物，只改源码后重生成
并校验同步；平台夹具依赖外网，网络不可控时不要重抓。
