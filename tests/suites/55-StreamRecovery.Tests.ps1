# 接续 30、40、50 的本机 HTTP 服务、local 模型和审批测试桩。
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification='跨作用域核对实际执行次数和审批次数。')]
param()

$prefix = 'data: {"choices":[{"delta":{"content":"part"}}]}' + "`n`n"
$done = "data: [DONE]`n`n"
$cut = [Text.Encoding]::UTF8.GetByteCount($prefix)
$slow = "__SPLIT_1800_$($cut)__$prefix$done"
$valid = ConvertTo-AIMockSse -ToolArguments @{command='Get-Date';purpose='clock'}
$ambiguous = $valid.Replace('"finish_reason":"tool_calls"', '"finish_reason":null')
$claude = ConvertTo-AIMockAnthropicSse 'part'
$claudeTail = $claude.IndexOf('event: message_stop')
$claudeError = "event: error`n" + 'data: {"type":"error","error":{"type":"overloaded_error","message":"busy"}}' + "`n`n"

# 中断后再问，直接从磁盘重载并检查下一次请求的上下文。
New-PSAISession -Title 'stream-recovery' | Out-Null
$server = Start-AgentScenario @("__BROKEN__$prefix", (ConvertTo-AIMockSse 'continued'))
try {
    Invoke-PSAI 'first' 3>$null 6>$null
    $history = & $module {
        $script:CurrentSession = Import-AISession $script:CurrentSession.id
        @(Get-AISessionMessages (Get-AIActiveModel) 'continue')
    }
    Assert-Equal 3 $history.Count '部分回答只能进入上下文一次。'
    Assert-Match $history[1].content '(?s)part.*(不完整|incomplete)' '下轮请求必须知道上轮中断。'
    Invoke-PSAI 'continue' 6>$null
    $saved = & $module { (Import-AISession $script:CurrentSession.id).turns }
    Assert-Equal 4 $saved.Count '两轮问答只能落盘四条。'
    Assert-Equal 'part' $saved[1].content '保留原文。'
    Assert-Equal $false $saved[1].metadata.complete '中断必须有持久化标志。'
    Assert-Equal 'NetworkError' $saved[1].metadata.status '提前关闭分块传输应为网络错误。'
    Assert-Equal 'continued' $saved[3].content '后续回答必须正常保存。'
} finally { $null = Stop-AgentScenario $server }

# 同一个停滞流，分别触发超时和调用者取消。
foreach ($cancel in @($false,$true)) {
    $server = Start-AIMockServer @($slow)
    try {
        $timed = & $module {
            param($port,$cancel)
            $model = @{name='mock';protocol='OpenAIChat';endpoint="http://127.0.0.1:$port";modelId='mock';parameters=@{}}
            $old = $script:Config.execution.requestTimeoutSeconds
            $source = [Threading.CancellationTokenSource]::new()
            try {
                if ($cancel) { $source.CancelAfter(500) } else { $script:Config.execution.requestTimeoutSeconds = 1 }
                try { Invoke-AIModelText -Model $model -Prompt hi -NoRender -SecretOverride key -CancellationToken $source.Token }
                catch { if (-not $cancel) { throw }; $_.Exception.GetBaseException() }
            } finally { $source.Dispose(); $script:Config.execution.requestTimeoutSeconds = $old }
        } $server.Port $cancel
        if ($cancel) {
            Assert-True ($timed -is [OperationCanceledException]) '调用者取消必须继续抛出。'
        } else {
            Assert-Equal 'part' $timed.Text '超时不能丢失文本。'
            Assert-Equal 'Timeout' $timed.Status '超时不能误判为主动取消。'
            Assert-True ($null -ne $timed.Exception) '超时应保留底层异常。'
        }
    } finally { Stop-AIMockServer $server }
}

# 完成与失败分类，任何失败都应清空工具。
foreach ($case in @(
    @('OpenAIChat', "$prefix$done", 'Complete'),
    @('OpenAIChat', "$prefix`ndata: not-json`n`n", 'ProtocolError'),
    @('OpenAIChat', "$prefix$ambiguous", 'ProtocolError'),
    @('OpenAIChat', ($prefix + 'data: {"error":{"message":"offline"}}' + "`n`n$done"), 'ServerError'),
    @('OpenAIChat', ($prefix + 'data: {"choices":[{"delta":{},"finish_reason":"unexpected"}]}' + "`n`n$done"), 'ProtocolError'),
    @('OpenAIChat', "__BROKEN__$prefix$valid", 'NetworkError'),
    @('OpenAIChat', (ConvertTo-AIMockSse 'part').Replace('"stop"','"length"'), 'Truncated'),
    @('Anthropic', $claude, 'Complete'),
    @('Anthropic', $claude.Substring(0,$claudeTail), 'MissingEnd'),
    @('Anthropic', $claude.Replace('end_turn','max_tokens'), 'Truncated'),
    @('Anthropic', $claude.Insert($claudeTail,$claudeError), 'ServerError'),
    @('Anthropic', ($claude.Substring(0,$claudeTail) + $claudeError), 'ServerError'),
    @('Anthropic', $claude.Insert($claudeTail,"event: error`ndata: {}`n`n"), 'ServerError'),
    @('Anthropic', ((ConvertTo-AIMockAnthropicSse 'part' @{command='Get-Date';purpose='test'}) + $claudeError), 'ServerError')
)) {
    $reply = Invoke-TestStreamResponse $case[0] $case[1]
    Assert-Equal 'part' $reply.Text '有效文本不能丢失。'
    Assert-Equal $case[2] $reply.Status "$($case[0]) 响应分类错误。"
    Assert-Equal ($case[2] -eq 'Complete') $reply.Complete '完成状态错误。'
    Assert-Equal 0 $reply.ToolCalls.Count '不能保留可执行提议。'
    if ($case[1].Contains('overloaded_error')) { Assert-Match $reply.Error 'busy' '保留服务端错误原因。' }
}

# 工具的结束依据、形状、重复与参数歧义。
foreach ($bad in @(
    $ambiguous,
    $valid.Replace('"finish_reason":"tool_calls"','"finish_reason":"stop"'),
    $valid.Replace('powershell','unknown'),
    $valid.Replace('"id":"call-1"','"id":"  "'),
    $valid.Replace('"finish_reason":"tool_calls"','"finish_reason":"length","finish_reason":"tool_calls"'),
    ($valid + $valid),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date"'),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date","command":"Get-Item"}'),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date","comm\u0061nd":"Get-Item","purpose":"clock"}'),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date"}'),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date","purpose":"clock","commands":["Get-Item"]}'),
    (ConvertTo-AIMockSse -ToolArguments '[{"command":"Get-Date","purpose":"clock"}]'),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date","purpose":1}'),
    (ConvertTo-AIMockSse -ToolArguments '{"command":"Get-Date","purpose":"clock",}')
)) {
    Assert-Throws { Invoke-TestStreamResponse OpenAIChat $bad } '工具|协议|JSON' '不得返回未验证的调用。'
}
$toolStream = ConvertTo-AIMockAnthropicSse -ToolArguments @{command='Get-Date';purpose='test'}
Assert-Throws { Invoke-TestStreamResponse Anthropic ($toolStream.Replace('"stop_reason":"tool_use"','"stop_reason":"end_turn"')) } '工具|协议' '异常工具块必须拒绝。'
Assert-Throws { Invoke-TestStreamResponse Anthropic ($toolStream -replace 'event: content_block_stop\s+data: [^\r\n]+','') } '工具|协议' '工具块必须结束。'
Assert-Throws { Invoke-TestStreamResponse Anthropic ($toolStream.Replace('"stop_reason":"tool_use"','"stop_reason":null')) } '工具|协议' '不能仅凭 message_stop 接受工具。'
Assert-Throws { Invoke-TestStreamResponse Anthropic ($toolStream.Replace('"index":1','"index":"1"')) } '工具|协议' '工具索引必须为整数。'

# 一个有效调用可分成多帧；部分兼容端省略 id、[DONE]，或在 finish_reason 之后单独报告用量。
$splitCall = @(
    '{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"power","arguments":"{\"command\":\"Get-"}}]}}]}'
    '{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"shell","arguments":"Date\",\"purpose\":\"clock\"}"}}]}}]}'
    '{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}'
    '{"choices":[],"usage":{"prompt_tokens":4,"completion_tokens":5}}'
) -join "`n"
$joined = Invoke-TestStreamResponse OpenAIChat $splitCall
Assert-Equal 'Get-Date' $joined.ToolCalls[0].arguments.command '分片必须按序重组。'
Assert-Equal 5 $joined.OutputTokens '单独用量事件不得丢失。'
Assert-Throws { Invoke-TestStreamResponse OpenAIChat ($splitCall.Replace('"index":0','"index":0,"id":"a"').Replace('"id":"a","function":{"name":"shell"','"id":"b","function":{"name":"shell"')) } '多条工具' '不能合并冲突的调用 ID。'

# 模型列表成功也不能掩盖生成失败。每次失败前后按字节核对磁盘配置。
foreach ($probeCase in @(
    @($prefix,$false,$false), @($prefix,$true,$false), @($ambiguous,$true,$false),
    @("__BROKEN__$prefix",$true,$false), @((ConvertTo-AIMockSse -ToolArguments @{command='Get-Item';purpose='other'}),$true,$false),
    @((ConvertTo-AIMockSse 'plain'),$true,$false), @((ConvertTo-AIMockSse '   '),$false,$false),
    @($valid,$true,$true)
)) {
    $server = Start-AgentScenario @('{"data":[{"id":"qwen3"}]}', $probeCase[0])
    try {
        $configFile = & $module { $script:ConfigPath }
        $before = (Get-FileHash $configFile).Hash
        $check = Test-PSAIModel local -ProbeCapabilities:$probeCase[1]
        Assert-Equal $probeCase[2] $check.Success '能力探测不能误报。'
        Assert-True $check.Connected '必须区分连接和生成。'
        if ($probeCase[0] -eq $prefix) { Assert-True ($check.HasText -and -not $check.Complete) '部分文本不代表生成完成。' }
        if ($probeCase[0] -eq $ambiguous) { Assert-True (-not $check.Complete) '工具缺少结束原因时不能判为完整。' }
        if (-not $probeCase[2]) {
            Assert-True ([bool]$check.Error) '探测失败应返回原因。'
            Assert-Equal $null $check.ToolCallingSupported '失败不得推断工具能力。'
            Assert-Equal $before (Get-FileHash $configFile).Hash '失败不得修改配置。'
        } else {
            Assert-True ($check.Complete -and $check.ToolCallingSupported) '正常工具调用应通过探测。'
        }
    } finally { $null = Stop-AgentScenario $server }
}

# 同一任务中重放同一个调用，最多审批和执行一次。
$global:ReplayCount = 0
$replay = New-AgentTool '$global:ReplayCount++'
$server = Start-AgentScenario @($replay,$replay) @('','')
try { . ([scriptblock]::Create((& $module { New-AIAgentHarnessScript 'replay' }))) 3>$null 6>$null }
finally { $null = Stop-AgentScenario $server }
Assert-Equal 1 $global:ReplayCount '重放不得重复执行。'
Assert-Equal 1 $global:AgentPrompts.Count '重放不得重复审批。'
$server = Start-AgentScenario @("$prefix$ambiguous")
try { . ([scriptblock]::Create((& $module { New-AIAgentHarnessScript 'partial' }))) 3>$null 6>$null }
finally { $null = Stop-AgentScenario $server }
Assert-Equal 0 $global:AgentPrompts.Count '不完整调用不得请求审批。'
Assert-Equal 'part' @(Get-AgentTurns 1)[0].content 'Agent 也必须保留文本。'
Remove-Variable AgentAnswers,AgentPrompts,ReplayCount -Scope Global -ErrorAction SilentlyContinue
