# 更新日志

## 2.0.3 - 2026-12-15

### 修复

- 普通问答和 Agent 在网络中断、请求超时、流数据损坏或服务端报错时保留已接收文本，标记不完整，并在后续对话中提示模型。调用方主动取消仍抛出取消异常。
- OpenAI 兼容接口的 `[DONE]` 可结束纯文本回答，工具提议还需明确的 `finish_reason: tool_calls`。Anthropic 工具块须正常关闭，并收到 `tool_use` 停止原因和 `message_stop`。流内错误会使工具提议失效。
- 审批前拒绝重复、歧义和不符合工具定义的参数。同一任务内不重复审批或执行已处理的调用 ID。
- `Test-PSAIModel` 分开报告连接、生成完成状态和有效文本。工具探测仅在收到有效的 `Get-Date` 提议后保存结果，失败保留原配置。

## 2.0.2 - 2026-12-14

### 修复

- 流式响应意外中断时，保留已收到的普通文本并标明内容不完整。
- 缺少完成标记、被截断或一次返回多条工具提议时停止处理，避免只执行其中一部分。

## 2.0.1 - 2026-10-14

### 修复

- 新终端里第一次请求 AI（以及第一次按 F7）必定失败：会话只有一条消息时，PowerShell 把消息列表展开成单条消息，参数类型不匹配。
- Anthropic 接口执行命令后的下一轮请求失败：任务和命令结果合并成一条 user 消息后同样被展开，`messages` 被序列化成 JSON 对象而不是数组。
- 任务文本含中文引号 ‘ ’ 时被截断，F7 诊断的错误原文中如含此类引号可被解析成代码；改用 PowerShell 自带的单引号转义。
- 高风险判定可被绕过：`reg.exe`、`sc.exe`、`git.exe`、完整路径和 `git -C <目录>` 写法、`-Force` 的缩写 `-f`/`-fo`、用 `Start-Process` 启动 `powershell`/`cmd`。现均按高风险处理；`git log/diff --output` 不再视为只读。
- 免确认列表只看命令名：含重定向、赋值、.NET 方法调用或函数定义的命令不再免确认；`git`、`npm`、`dotnet`、`docker`、`winget` 等工具按“工具 子命令”记录和匹配，允许 `git status` 不再放行 `git checkout`。从 2.0.0 配置的 `'git'` 需改成具体子命令，如 `'git status'`。
- `$Error` 满 256 条后 F7 取不到报错原文：改为比较最新一条错误记录。

### 清理

- 删除无人调用的函数与类型：`Get-AIUserHomeDirectory`、`Assert-AIEndpointUri`（地址校验由 C# `NormalizeBaseEndpoint` 执行）、`Get-AIDefaultEndpoint`、`AITerminalMode` 枚举、仅测试使用的 `AITerminalStreamingTextSanitizer.Reset`。
- 删除从未读取的配置项 `activeSession`、模型响应中的 `ToolProposalText`（1.x 正文解析命令的遗留），以及流解析函数未使用的协议参数。

### 测试

- 模拟服务像真实接口一样校验请求，`messages` 不是非空数组时返回 400。
- 新增全新会话首次请求、Anthropic 工具调用往返、中文引号任务、免确认边界与风险绕过写法的回归用例。

## 2.0.0 - 2026-10-13

### 不兼容变更

- Agent 改为内存中的单循环：模型提议命令只需 `command` 和 `purpose`，确认后在当前会话执行，结果交回模型继续，直到模型给出文字结论。移除 Run 持久化、计划/步骤角色/恢复阶段和审批摘要，以及 `Start-PSAIRun`、`Get-PSAIRun`、`Resume-PSAIRun`、`Resolve-PSAIRun`、`Stop-PSAIRun`、`Start-PSAIToolExecution`、`Complete-PSAIToolExecution`、`Start-PSAIAutoFallback`、`Invoke-PSAIAutoCompletion`、`Show-PSAIResultExplanation`、`Enable-PSAIPredictor`、`Disable-PSAIPredictor`。导出命令从 37 个减为 25 个。
- 模型协议只保留 OpenAI 兼容与 Anthropic。OpenAIResponses、GeminiNative、Ollama 配置在首次加载时自动迁移到 OpenAI 兼容接口，协议专属参数被丢弃并提示一次。
- 配置升级到 schemaVersion 3。旧版本模块读到新配置会备份原文件并进入 Off 模式；请同时升级 5.1 和 7 中的安装（`Install-PSAITerminal.ps1 -TargetHost Both`）。
- 删除 PowerShell 7 专用的预测器与反馈程序集，发布包只含一个 DLL；配置项 `integrations.predictor`、`integrations.feedbackProvider`、`execution.contextBudgetPercent`、`execution.recentTurns` 被移除。
- 会话上下文改为按模型窗口截取最近轮次，不再调用模型生成摘要。

### 改进与修复

- Auto 只区分“可执行的 PowerShell”和“其他输入”，其余交给模型决定回答还是提议命令。修复“磁盘空间还剩多少”等不含触发词的问题和拼写错误的命令只得到“请重新输入”。
- 风险分级按命令名重写：查询类与 `ipconfig`、`ping`、`git status` 等只读命令为低风险，系统模块中的 CIM 函数不再误判为高风险；高风险只用于删除、停止、执行任意代码、注册表与磁盘等操作。
- 审批菜单改为 `[Y]执行 [A]本会话允许 [E]放入命令行 [N]拒绝`，拒绝时可附反馈让模型重新提议；新增 `Set-PSAITerminalOption -AutoApprove` 免确认列表，高风险命令始终需要确认。
- Auto 不再改写用户命令：修复 `using` 语句报错、robocopy 等以非零退出码表示成功的命令被当作失败并自动请求 AI。命令失败后提示 F7，由用户按 F7 诊断修复。
- Prompt 包装在第一条语句捕获 `$?`，修复 oh-my-posh、starship 等提示符的失败状态永远显示成功。
- 每一轮都流式显示模型文字；模型请求失败时不再换格式重复请求。
- 端点已含版本段（如 `/api/v3`、`/v1beta/openai`）时不再追加 `/v1`；本机地址可以不配置 API Key；新增模型菜单改为服务商预设。
- 统一两个卸载入口的只读预检、绝对路径和归属限制；拒绝受保护目录与重解析点，Force 遵守 WhatIf/Confirm，删除失败明确报错。Purge 只清理已确认的数据及配置模型对应的凭据；凭据子进程按原始字节读取目标列表，兼容 5.1 在 UTF-8 控制台下写入的 BOM。
- 模块卸载和移除 Profile 集成时不再残留空行，也不再改写不含自动加载区块的 Profile。
- 新终端、新建及切换会话不再隐式修改共享配置；显式配置修改仍校验修订号。
- Win32 DACL 失败保留错误码并释放锁；流式单行在读取过程中限长，正文失败、取消与超限均释放资源。
- 内部结构：模块源码按职责拆分到 `module/Private`，构建时合并为单个 psm1；安装、卸载脚本与模块共用 `PSAIStorageSafety.ps1`；回归测试按主题拆分到 `tests/suites`。
## 1.0.4 - 2026-09-12

- 修复中文意图边界：咨询无工具，操作进入审批，未知输入本地澄清。
- 用结构化计划替代关键词完成判定；末步成功零追加模型请求，多步普通成功继续观察。
- 统一三个风险等级的六项说明；编辑撤销旧批准，说明失败禁止批准，摘要绑定说明及计划推进。
- Run v2 持久保存计划、完成条件、角色、真实结果和恢复阶段；清理成功重试原步骤，清理失败暂停。
- 兼容读取旧 Run，旧未完成任务恢复时重新规划和批准，未知执行结果仍须人工确认。
- 新增模型请求计数、恢复、审批篡改和三宿主隔离回归；保留 Windows-only、无新增运行依赖。
- 已通过双平台（PowerShell 7 与 Windows PowerShell 5.1）端到端自动化回归与用户实机交互验收。

## 1.0.3 - 2026-09-05

- **交互体验与路由机制深度重构**：
  - 自然语言严格二分类：自由沟通（问候、概念咨询、纯文本解答）走纯文本交互流，禁用工具调用；操作指令生成具备完整六要素的命令提议。
  - 语法错误与命令失败闭环自愈：AI 先行输出失败根因诊断，随后生成带六要素的修正命令提议。
  - 批准菜单统一精简为三项：`1. 批准执行 2. 编辑命令 3. 拒绝执行`。
  - 单步命令完结保护：单步操作执行成功后立即结束流程并标记 `Completed`，彻底杜绝无意义搜索任务文件的异常行为；输出 `◆ ✓ 命令已完成 · F7 解释`，用户按 F7 才进行解读。
  - 目标导向多步自主规划与障碍说明：支持复杂长任务分步规划执行与回滚优先机制；在目标不可行或存在依赖障碍时主动向用户明确说明。
  - 历史会话上下文数据净化：过滤掉内部 Run ID 与历史文件探测残留，消除模型模仿漂移源。

## 1.0.0 - 2026-09-05

- **首个正式稳定版发布 (General Availability)**：全功能就绪，支持 Windows PowerShell 5.1 x64/x86 与 PowerShell 7.4+（已在 7.6.5 验收）。
- **原生多轮 Messages 架构重构**：从单文本伪多轮升级为 OpenAIChat、Anthropic、GeminiNative、Ollama 的结构化消息原生投影，显著提升 Agent 工具调用精度与上下文专注度。
- **本地安全权限增强 (DACL)**：基于 Win32 原生 API 实现了受保护的 Windows DACL 私有访问控制列表，阻断权限继承并仅允许所有者与管理员访问，防止多用户本地信息泄露。
- **运行时环境动态感知与语法约束**：在 System Prompt 中动态注入宿主版本、当前工作目录（`$PWD`）与提权状态，在 Windows PowerShell 5.1 下强制约束禁止生成 `&&`、`||` 和三元运算符，从源头杜绝语法错位。
- **超长输出上下文感知紧凑化**：引入 Head/Tail 首尾折叠策略，在向模型提取上下文时自动折叠大日志中间部分，大幅降低 Token 开销并防止冲垮历史记忆，本地会话完整保留原始日志。
- **会话自动压缩失败退避冷却**：在网络抖动或模型 API 限流（429）触发压缩失败时增加 300 秒冷却计时，避免每轮命令交互重复卡顿重试。
- **敏感凭据脱敏缓存优化**：引入内存哈希集合缓存模型密钥，消除了文本脱敏时反复调用 Win32 `CredRead` 的跨进程性能损耗。
- **Auto 模式原生命令失败错误捕获隔离**：修复 PowerShell 5.1 下外部命令非零退出误拾取历史 `$Error[0]` 的异常处理缺陷。
- **流式响应非标断开容错**：在反向代理未显式发送完成标记但连接正常关闭且有有效内容时宽容标记完成，防止回答被异常丢弃。
- **单文件工程化架构治理**：`PSAITerminal.psm1` 增加全景架构导览索引与 14 个清晰的 `#region` 模块划分。

## 0.6.0 - 2026-08-14

- 正式支持 Windows PowerShell 5.1 x64/x86 与 PowerShell 7.4+，发布验收固定使用 7.6.4。
- 拆分 AnyCPU `netstandard2.0` 共享核心和仅由 PowerShell 7 加载的预测/反馈程序集。
- 两个宿主共享配置、凭据引用、会话与运行记录；5.1 明确显示官方预测/反馈“宿主不支持”。
- 安装器和卸载器新增 `Current / WindowsPowerShell / PowerShell / Both` 目标选择。
- 修复 5.1 读取 PowerShell 7 写入的无 BOM UTF-8 中文配置、会话、Run 和 Profile 时乱码或解析失败。
- 修复 Agent 执行包含 `Format-Table` 等格式化命令时破坏格式记录序列并误报失败。
- 修复流式响应在渲染前被 PowerShell 括号完整缓冲的问题，首段文本会在完成事件到达前显示。
- 将模型 Token 用量与对应会话 Turn 合并为一次加锁、一次原子写入，减少重复读取和修订冲突。
- 取消 HTTP 读取后继续观察底层任务，释放迟到的响应流并消费迟到异常。
- 修复 5.1 中重试等待泄漏内部对象、审批摘要调用新 .NET API，以及原生命令非零退出漏判的问题。
- 兼容无本机持久凭据集的受限登录会话：Credential Manager 返回 1312 时安全降级为当前登录会话凭据，不把 API Key 写入配置或明文。
- 将 PowerShell 7 构建链中的 `System.Formats.Asn1` 固定到已修复版本，并增加 NuGet 漏洞 CI 门禁。
- 修复预览构建回归测试读取稳定版目录的问题，并拒绝非法发布标签路径。
- 将执行门禁绑定到即将实际执行的命令文本，避免批准后内存命令与磁盘 Run 状态不一致。
- 推送 `main` 后由 Actions 自动完成打包和门禁验证；同版本首次通过时自动创建 GitHub Release。
- 将自动发布工作流迁移到新路径，解除旧工作流的手动禁用状态对 `main` 推送构建的阻断。
- 修正 Gallery 预览版安装命令，补充未签名包和 AI 回滚建议的安全边界说明。
- 更新 GitHub 官方 Actions 到当前 Node 运行时主版本，移除旧运行时弃用警告。
- 移除 Linux/macOS 实现、工具和测试，发布范围保持 Windows-only。

## 0.5.2 - 2026-08-14

- 修复移除 PSReadLine 快捷键时使用错误参数导致的清理失败。
- 明确 Windows 已知文件夹重定向后的安装、配置路径解析方式。
- 明确 AI 给出的回滚内容只是建议，模块不会自动备份或恢复系统状态。
- 增加 Windows 发布构建、完整回归、真实 ConPTY 交互和包内容校验。
- 当前发布范围收口为 Windows。
- 增加 PSScriptAnalyzer 门禁，并修复静态检查发现的可靠性问题。
