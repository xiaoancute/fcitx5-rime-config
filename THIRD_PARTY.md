# 第三方来源与快照边界

- 白霜拼音：<https://github.com/gaboolic/rime-frost>。固定提交在 `snapshot.json`；总词库导入文件复制自该版本，并增加两个本地词库引用、关闭两张扩展区生僻字表。原项目 GPL-3.0 文本保存在 `licenses/rime-frost-GPL-3.0.txt`。
- 万象语言模型：<https://github.com/amzxyz/rime-wanxiang-data> 的 LTS 简体 `.gram`。仓库只记录下载元数据，不存储模型。
- 万象 `user_predict`：`rime/lua/wanxiang/` 下的 `wanxiang.lua`、`userdb.lua`、`user_predict.lua` 原样复制自 <https://github.com/amzxyz/rime-wanxiang> 的 `wanxiang` 分支 v18.4.1，原项目采用 CC BY 4.0；目录内 `README.txt` 记录了来源。只使用其上下文调频/预测组件，不含万象词库。
- 问云：本机 `lua/wenyun.lua` 头部注明 <https://github.com/GengXinyuan/rime-wenyun>。此处保存本机正在使用的实现，包含自动请求扩展，但当前配置关闭自动请求；未宣称与上游某个版本逐字一致。
- JSON 库：`rime/lua/wenyun/json.lua` 自带 rxi 的 MIT 许可证，原版权和许可头完整保留。
- CS/AI 词库：本机文件头标注 `rime-qwen-freq v0.4.0`、Qwen/Qwen3-14B-Base，作为当前机器的静态快照保存；未确认其具体上游提交。
- `user_extra.dict.yaml`：当前手动补充的 4 个普通短语，非学习词库导出。

本仓库为公开的自用配置备份。本文件记录已知来源，不替代各第三方的原有许可，也不为来源未明的文件另行授予许可证。
