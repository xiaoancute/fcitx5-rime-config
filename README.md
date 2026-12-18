# 自用 Fcitx5 / Rime 配置

2026-12-18 的自用配置快照：**白霜小鹤双拼 + 万象 LTS 简体语言模型 + 万象 user_predict 上下文调频 + 手动问云 + CS/AI 词库**。面向 Linux Fcitx5，当前机器使用 Debian、KDE、Wayland。

这个仓库作为白霜上游的配置覆盖层，便于备份和迁移。白霜的完整方案、常规词库从固定上游提交恢复；个人配置、额外词库、本机问云与上下文调频补丁保存在这里。

## 当前设置

| 项目 | 设置 |
| --- | --- |
| 主方案 | `rime_frost_double_pinyin_flypy`，白霜小鹤双拼 |
| 上下文模型 | `wanxiang-lts-zh-hans.gram`，390,786,092 字节 |
| 模型 SHA-256 | `e9ddd501b7d536bc5ea1346f8f900ae49a719a05be349e0a17cb27e717143ca5` |
| 组词惩罚 | 小鹤 `non_collocation_penalty: -6`、`collocation_penalty: -16`；其他已保存方案 `-4` / `-14` |
| 整句候选 | `max_sentences: 1` |
| 上下文调频 | 万象 v18.4.1 `user_predict` Lua，默认「上下文调频」；方案选单可切「预测关 / 上下文调频 / 弹出预测」 |
| 问云 | 关闭自动请求，输入时按 `Ctrl+Alt+/` 手动请求 |
| 云源 | 本机代码默认搜狗，失败后依次回退谷歌、百度；接口可用性未保证 |
| 每源超时 | 0.4 秒；手动查询仍是同步请求 |
| 候选数量 | 每页 8 项，继承固定白霜版本的 `default.yaml` |
| 生僻字表 | 关闭 `cn_dicts/41448` 与 `GB18030-2022`，只保留 8105 字表，避免大量扩展区缺字方框 |
| 英文候选 | `melt_eng` / `cn_en` 关闭前缀补全，只保留完整匹配 |
| 中英切换 | `Ctrl+Space`；左右 Shift 均为 `noop`，不再误切；Fcitx5 全局 `ShareInputState=All` |
| 额外词库 | CS/AI 领域词库、4 条手工补充短语 |

模型和上游提交分别锁定在 `model.json`、`snapshot.json`。模型从官方下载地址取得后，必须通过大小、SHA-256 和格式头检查；LTS 地址将来改变时会停止安装，不会静默接受新文件。

## 文件结构

```text
rime/                    自用补丁、方案开关、词库导入文件、额外词库、问云与 user_predict Lua
rime/rime_frost_double_pinyin_flypy.schema.yaml  小鹤方案：新增 user_predict 三档开关
rime/lua/wanxiang/       万象 user_predict 的 Lua 文件（wanxiang/userdb/user_predict）
fcitx5/profile           输入法列表：美式键盘 + Rime
fcitx5/config            全局配置：Ctrl+Space 切换、ShareInputState=All
bin/                     当前机器正在使用的白霜更新脚本原样副本
systemd/user/            每日更新服务和定时器
optional/environment.d/ 当前机器的环境变量快照，按需恢复
scripts/config.py        校验、抓取本机配置、下载模型、带备份的恢复
model.json               语言模型下载地址和校验值
snapshot.json            上游版本、文件校验值、运行环境记录
THIRD_PARTY.md           第三方来源说明
```

仓库不包含输入历史、用户学习数据库、预测数据库、上下文学习库 `predict.userdb`、云词记忆库、设备安装标识、日志、旧备份和模型二进制。`user_extra.dict.yaml` 是审核过的手写补充词条，不是从学习数据库导出。当前选中的方案状态也不上传；新机器首次使用时在方案菜单中选择“白霜小鹤双拼”。

## 迁移与恢复

先用系统包管理器安装 Git、Python 3、curl、Fcitx5、fcitx5-rime、Rime Lua/Octagram 插件和包含 `rime_deployer` 的部署工具。脚本不会自动安装系统软件。插件包名会随发行版不同。

```bash
git clone https://github.com/xiaoancute/fcitx5-rime-config.git
cd fcitx5-rime-config

# 校验仓库配置，并预览恢复范围；这两步不改动当前输入法。
python3 scripts/config.py verify
python3 scripts/config.py restore

# 下载并核验模型，然后恢复配置；覆盖前会备份每个已有目标文件。
python3 scripts/config.py restore --apply
```

默认目标为 `~/.local/share/fcitx5/rime`。如果目标目录不存在或为空，脚本克隆白霜并检出快照锁定提交；已有 Git 仓库必须是白霜上游且提交一致，其他情况停止，以免替换另一套配置。已有目录不自动切换分支、不拉取、不清理。

备份放在 `~/.local/state/fcitx5-rime-config/backups/<时间>/`，其中 `restore.json` 记录每个目标路径和原文件是否存在。脚本只复制清单内文件，不清空目标目录、不删除用户学习数据。

恢复完成后，在 Fcitx5 的 Rime 菜单点“重新部署”，再通过 `Ctrl+反引号` 选择“白霜小鹤双拼”。仅执行 `fcitx5-remote -r` 不作为 Rime 重新部署的保证。

可选恢复项：

```bash
# 同时安装更新脚本和 systemd 单元；安装后仍需单独启用定时器。
python3 scripts/config.py restore --apply --with-timer
systemctl --user daemon-reload
systemctl --user enable --now rime-frost-update.timer

# 仅当确实需要当前机器的环境变量方案时追加此项。
python3 scripts/config.py restore --apply --with-environment
```

`optional/environment.d/fcitx5.conf` 保留当前机器的 `XMODIFIERS=@im=fcitx` 快照（不全局强制 GTK/Qt 模块）。这是兼容性快照，不是所有 KDE Wayland 机器的推荐默认值；恢复默认不写入它，也不修改 KDE 的虚拟键盘设置。`fcitx5/config` 会恢复到 `~/.config/fcitx5/config`，覆盖前同样有备份。

## 上下文调频

`user_predict` 从万象 v18.4.1 原样复制到 `rime/lua/wanxiang/`，学习数据保存在本机 `predict.userdb`，不随仓库上传。首次使用后需要正常打字选词积累；按 `F4` 可在方案选单中切换：

- **预测关**：不学习、不调序
- **上下文调频**：默认；根据刚上屏的词暗中提升后续候选顺序
- **弹出预测**：上屏后直接弹出下一个词的候选（PC 上更打扰，按需开启）

想清空学习记录时，删除本机 `~/.local/share/fcitx5/rime/predict.userdb` 后重新部署。

## 更新与再次备份

当前每日更新任务在 04:00 后随机延迟至多 30 分钟执行，错过时补跑。它拉取的是白霜整个仓库，包含常规词库、Lua 和方案文件；不会下载语言模型、更新本仓库或自动 Git 提交。本机额外 CS/AI 词库也没有独立更新任务。

`bin/rime-frost-update.sh` 是现有脚本的原样记录：Git 快进更新后调用 `rime_deployer --build`，再请求 Fcitx5 重新加载。此仓库没有为它额外增加升级或模型下载行为。需要确认运行中的 Rime 已使用更新时，应执行 Rime“重新部署”。

总词库 `rime_frost.dict.yaml` 除了 `cs_ai` 和 `user_extra` 两个引用，还关闭了 `41448`、`GB18030-2022` 两张扩展区生僻字表。为保持当前机器行为，恢复时会保留 `assume-unchanged` 标记。**此标记不是冲突合并机制**：上游将来修改同一文件时仍可能需要人工处理，不能认为词库导入会永久自动保留。

改过本机配置后，用以下命令再次抓取白名单内文件并更新上游锁定信息；不会自动提交或推送：

```bash
python3 scripts/config.py capture
python3 scripts/config.py verify
git diff
git add README.md THIRD_PARTY.md model.json snapshot.json rime/ fcitx5/ bin/ systemd/ optional/
git commit -m "chore: refresh personal Rime configuration"
git push
```

`capture` 会记录当前模型的实际哈希，因此只有已经确认新模型可用时才更新模型快照。手动编辑 `model.json` 前先核实官方校验值；脚本不会仅因文件同名而接受它。

## 回退

本次优化之前的小模型和开启自动问云的配置另有备份，仍留在原机器 `~/.local/state/fcitx5-rime-backups/20261128-140325/`，不上传。

恢复本仓库造成的文件覆盖时，根据对应备份目录中的 `restore.json`，把存在的备份复制回记录的原路径；原先不存在的文件可按清单移除。重新执行 Rime“重新部署”。如果还启用了更新定时器，可先执行 `systemctl --user disable --now rime-frost-update.timer`。
