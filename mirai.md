## 自构建

oss:自构建
- What:
  - 自维护 fork：[laaaaaaaaaxxxx/claude-code-warp](https://github.com/laaaaaaaaaxxxx/claude-code-warp)，本机克隆 `~/agentic/projects/claude-code-warp`。
- Why:
  - human: 这群人更新速度太慢了
- How:
  - agent: Claude Code 会话启动时
    -- 插件市场 `claude-code-warp` 为目录来源 → `warp` 从克隆的 `plugins/warp` 原地读取
  - agent: `main` 上的补丁改动后
    -- 新会话或 `/reload-plugins` → 生效，不经 `plugin update`
    -- `claude-bridge-kiro` 走 `--plugin-dir` 手工副本，不读克隆 → 同一补丁手工同步过去
- must never:
  - agent: 点 Warp 的插件更新按钮——它先 `marketplace remove` 再重加 `warpdotdev/claude-code-warp`，目录来源被冲掉

oss:分支
- What:
  - `main` 是唯一的长期分支，承载全部自有补丁（默认）。
- Why:
  - human: 因为主线的更新我们是要追的，不是分支之后就直接维护成完全自己的
- How:
  - agent: 同步时
    -- `main` → rebase 到 `upstream/main`，补丁逐条重放
- Rules:
  - human: 我们的维护规则跟着主线走：主线要的，我们也要；主线没有的，我们自己加
  - agent: 同步基线为 `upstream/main`——上游无 tag、无 release

---

## 补丁

commit:后台 shell 不算在跑
- title:
  - ✨ feat(EPY-999): Stop 时后台 shell 不再算作待处理工作
- What:
  - agent: Stop 事件的 `background_task_count` 不计 `shell` 类后台任务（Bash 后台；当时 Monitor 也报 `shell`，Claude Code 2.1.339 起改报 `monitor`，见 `commit:后台 shell 列表上报`）。
- Why:
  - human: 就不能区分一下吗？毕竟 Sub Agent 和后台的这个 shell 是两码事
- tests:
  - agent: `test-hooks.sh` 66 个全过。
  - agent: 补丁版 `on-stop.sh` 吃 `stop_background_task_types.sh` 录下的 4 次真实 Stop 输入，发给 Warp 的计数依次为 1 → 0 → 0 → 0，后台只剩 shell 时归零。
  - agent: 切到目录来源后起一次会话，`--debug hooks` 读回 Stop hook 从 `~/project/claude-code-warp/plugins/warp/scripts/on-stop.sh` 执行，退出码 0。
  - human: Claude 后台跑 sleep 120 然后结束本轮 成功
  - human: sub Agent 成功
- How:
  - agent: Stop 事件到达时
    -- 后台只剩 `shell` → 计数为 0 → Warp 切成功并发「Task completed.」
    -- 还有 `subagent` 等其他类型 → 计数大于 0 → Warp 保持工作中

commit:排队消息算作待处理
- title:
  - 🐛 fix(EPY-1067): Stop 时还在排队的消息算作待处理工作
- What:
  - agent: Stop 时把 transcript 里还没出队的消息数（`queue-operation` 的 enqueue − dequeue − remove）加进 `background_task_count`；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - human: claude 在 Warp 通知的时候，经常会出现还在任务中，但它自己切换成了is done
- tests:
  - agent: 用补丁版 `on-stop.sh` 回放历史 Stop：排队场景 159/173 判为待处理，普通 Stop 抽样误判 0/300。
- How:
  - agent: Stop 事件到达时
    -- 还有消息在排队 → 计数大于 0 → Warp 保持工作中
- 取舍:
  - agent: Stop hook 运行期间才进队的消息仍会漏判；要堵住得改 Warp，不修。

commit:后台 shell 列表上报
- title:
  - ✨ feat(EPY-1200): Stop 时上报后台 shell 列表
- What:
  - agent: Stop 事件带 `background_shells`，列出 `shell` 与 `monitor` 两类后台任务的 `description` 与 `command`；`background_task_count` 不计这两类；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - human: 专门解释 agent 还在线但是对话已经停了，他开了shell
- tests:
  - agent: `test-hooks.sh` 70 个全过。
  - agent: 补丁版的 jq 吃 `stop_background_task_types.sh` 在 Claude Code 2.1.340 录下的 4 次真实 Stop，`background_shells` 依次为 2 → 2 → 1 → 0 条，每条带说明与命令原文。
- How:
  - agent: Stop 事件到达时
    -- 后台还有 `shell` / `monitor` → `background_shells` 列出它们 → Warp 在竖排 tab 与悬停详情里显示，见 warp 仓库的 `mirai.md` `commit:后台 shell 列表`
    -- 旧版 Warp 不认 `background_shells` → 字段被忽略

commit:分号转义
- title:
  - 🐛 fix(EPY-1200): 消息正文里的分号改写成 \u003b
- What:
  - agent: `warp-notify.sh` 发送前把正文里的 `;` 全部换成 `\u003b`；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - human: 现在你的通知都没有结束
  - agent: Warp 的 OSC 解析器按 `;` 切字段，最多收 16 段（`warpdotdev/vte` `MAX_OSC_PARAMS`），正文从第 4 段开始；后台命令带 13 个以上分号，`stop` 就被截成坏 JSON，会话停在运行中、不弹通知。
- 否定方案:
  - agent: 放宽 Warp 的 16 段上限——要改解析器，还要重新构建
- Rules:
  - agent: 凡是往 `warp://cli-agent` 发命令原文的一方都要做这个替换，Codex 适配时同样
- tests:
  - agent: `test-hooks.sh` 按 16 段上限取正文，带 20 多个分号的命令解出来与原文一致；去掉替换后该测试失败。

commit:服务标记与通知正文
- title:
  - ✨ feat(EPY-1200): 标出开了端口的后台 shell，并自带通知正文
- What:
  - agent: `background_shells` 每条带 `is_service`；`stop` 带通知正文 `completion_message`，后者已由 `commit:删去通知正文` 撤回；`claude-bridge-kiro` 的手工副本已同步，多一个 `listening-tasks.sh`。
- Why:
  - human: shell 带了 端口就展示 闪电 「大几率是常驻服务，人靠这个判断」
  - human: warp 开放 能力 编排走warp 通知桥架 构建只做一次
- How:
  - agent: Stop 时列表不为空 → 持有 `tasks/<任务 id>.output` 的进程及其后代里有监听 TCP 端口的 → 这个 shell 是服务
- 取舍:
  - agent: 标记是答完那一刻的快照，之后才开的端口要到下一次 Stop 才标上。
  - agent: 脱离 Claude Code 独立运行的服务（如 `( … ) &`）不在 `background_tasks` 里，不显示。
- tests:
  - agent: `test-hooks.sh` 76 个全过，其中 10 个跑整条 `on-stop.sh`，用真实监听端口的进程验服务标记。
  - agent: 2026-12-10 本机实测，对直接监听、套一层 `bash -c` 且重定向输出的两个服务都认出，没开端口的 shell 不误判；单次约 0.2 秒。

commit:没有命令不算 shell
- title:
  - 🐛 fix(EPY-1200): 没有命令的后台任务不算 shell
- What:
  - agent: `background_shells` 只列有 `command` 的后台任务；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - human: 如果你开的是shell 那就是 shell
  - agent: Claude Code 发布 artifact 后自动挂的监听也在 `background_tasks` 里，`command` 为 null；列进来会让个数多 1，通知写成 `Waiting on: live updates for artifact …`。
- tests:
  - agent: `test-hooks.sh` 79 个全过，含新增 3 个：没有命令的任务不进列表、不进通知正文、不让会话停在运行中；改之前前两个失败。

commit:删去通知正文
- title:
  - 🔥 fix(EPY-1200): stop 不再带通知正文 completion_message
- What:
  - agent: `on-stop.sh` 不再拼 `Waiting on: …`；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - agent: 它没有看得到的出口，见 warp 仓库的 `mirai.md` `commit:删去通知正文`。
- tests:
  - agent: `test-hooks.sh` 74 个全过。

commit:合并掉的通知不算排队
- title:
  - 🐛 fix(EPY-1230): 被合并掉的任务通知不再算作排队
- What:
  - agent: Stop 时回放 `queue-operation` 代替加减计数，带多个 `<task-id>` 的 enqueue 吃掉队里同 id 的原条目；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - agent: Claude Code 把排队中的任务通知合并成一条再出队，原条目不记 dequeue / remove；加减计数从此每次 Stop 多报，Warp 一直停在 In progress。
- How:
  - agent: Stop 事件到达时
    -- 队里只剩被合并掉的原条目 → 计数为 0 → Warp 切成功
    -- `remove` 的文本与 enqueue 对不上（`cross-session-message`）→ 去掉队首，与加减计数一致
- tests:
  - agent: `test-hooks.sh` 75 个全过，含新增 1 个：合并；改之前它失败。
  - agent: 回放近 30 天 5581 次 Stop：多报的 26 次全部清零（STI-1068、STI-1010），新增误报 0，真排队的 5 次照报。
  - agent: 新版 `on-stop.sh` 吃 STI-1068 截到 2026-12-12 08:09:25 的 transcript，`background_task_count` 从 Warp 当时收到的 2 变为 0。

commit:命令只送首行
- title:
  - 🐛 fix(EPY-1230): 后台 shell 的命令只送首行、最多 120 字
- What:
  - agent: `background_shells` 每条的 `command` 只留首行，超过 120 字截成前 117 字加 `...`；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - agent: Claude Code 静默丢掉超过 4096 字节的 `terminalSequence`，hook 照报成功；5 个长命令把 `stop` 撑到 4374–5045 字节，Warp 收不到，一直停在 In progress。
  - agent: Warp 悬停详情只画命令首行，见 warp 仓库的 `mirai.md` `commit:后台 shell 列表`。
- Rules:
  - agent: 经 `terminalSequence` 发给 Warp 的事件，整条序列不超过 4096 字节，按 UTF-8 计。
- tests:
  - agent: `test-hooks.sh` 77 个全过，含新增 2 个：多行命令只送首行、5 个长驻 shell 的整条序列不超过 4096 字节；分号用例改比截短后的原文。改之前这 3 个失败；拿掉分号转义，分号用例仍失败。
  - agent: Claude Code 2.1.351 与 2.1.352 隔离会话实测：hook 返回的序列 4096 字节照写进终端，4097 字节起丢弃，3500 字、4500 字节同样丢弃。
  - agent: 回放 2026-12-13 起 1382 次 Stop：原样有 9 次超过 4096 字节、全部没到 Warp；截短后最大 2559 字节。
- How:
  - agent: Stop 事件到达时
    -- 命令多行 → 只送第一行
    -- 首行超过 120 字 → 前 117 字加 `...`

commit:会话 cron 不算在跑
- title:
  - 🐛 fix(EPY-1230): Stop 时会话 cron 不再算作待处理工作
- What:
  - agent: `stop` 不再带 `session_cron_count`，Warp 只按 `background_task_count` 判断会话是否还在跑；`claude-bridge-kiro` 的手工副本已同步。
- Why:
  - agent: STI-1078 建了次日 09:43 的一次性 cron，之后每次答完 Warp 都收到 `session_cron_count: 1`、停在 In progress；近 5 天 11 次这样的 stop，cron 一次都没在下一条事件前触发。
  - agent: cron 到点时 Claude Code 照跑 UserPromptSubmit，`prompt_submit` 会把会话切回运行中。
- tests:
  - agent: `test-hooks.sh` 78 个全过，含新增 1 个：带一个 cron 的 stop 不带 `session_cron_count`；改之前它失败。
  - agent: Claude Code 2.1.352 隔离会话实测：一次性 cron 到点触发 UserPromptSubmit，提示词即 cron 的 prompt；下一次 Stop 的 `session_crons` 为空。
- How:
  - agent: Stop 事件到达时
    -- 只剩会话 cron → 计数为 0 → Warp 切成功
    -- cron 到点 → UserPromptSubmit → Warp 切回运行中
    -- `/loop` 或重复 cron → 每次触发各收一条完成通知
