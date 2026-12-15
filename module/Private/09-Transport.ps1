# REST HTTP 客户端、请求体构造与 SSE 流式解析。

function Resolve-AIRequestEndpoint([Collections.IDictionary]$Model) {
    [PSAITerminal.AITerminalEndpointResolver]::ResolveRequestEndpoint([string]$Model.protocol, [uri][string]$Model.endpoint).AbsoluteUri
}

# 本机环回地址上的服务（Ollama、LM Studio 等）可以不配置 API Key。
function Test-AIApiKeyOptional([AllowNull()][string]$Endpoint) {
    if ([string]::IsNullOrWhiteSpace($Endpoint)) { return $false }
    try { ([uri]$Endpoint).IsLoopback } catch { $false }
}

function Get-AIProperty($Value, [string]$Name) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [Collections.IDictionary]) {
        if (Test-AIMapContains $Value $Name) { return $Value[$Name] }
        return $null
    }
    $property = $Value.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    $null
}

function Add-AIAuthenticationHeaders([Net.Http.HttpRequestMessage]$Request, [string]$Protocol, [AllowNull()][string]$Secret) {
    if ($Protocol -eq 'Anthropic') {
        $Request.Headers.Add('anthropic-version', '2023-06-01')
        if ($Secret) { $Request.Headers.Add('x-api-key', $Secret) }
    } elseif ($Secret) {
        $Request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Secret)
    }
}

function New-AIHttpClient([uri]$Endpoint) {
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseCookies = $false
    if ($Endpoint.IsLoopback) { $handler.UseProxy = $false }
    $client = [Net.Http.HttpClient]::new($handler, $true)
    $client.Timeout = [Threading.Timeout]::InfiniteTimeSpan
    $client
}

function New-AIPowerShellToolSchema {
    [ordered]@{
        type = 'object'
        properties = [ordered]@{
            command = @{type='string';description='One complete PowerShell command to run in the user''s current session.'}
            purpose = @{type='string';description='One short sentence explaining why, in the user''s language.'}
        }
        required = @('command','purpose')
        additionalProperties = $false
    }
}
function Add-AIToolsToRequestBody([Collections.IDictionary]$Body, [string]$Protocol) {
    $schema = New-AIPowerShellToolSchema
    $description = 'Run one PowerShell command in the user''s local session after the user approves it. Use only when you need to inspect or change the machine.'
    if ($Protocol -eq 'Anthropic') {
        $Body.tools = @(@{name='powershell';description=$description;input_schema=$schema})
    } else {
        $Body.tools = @(@{type='function';function=@{name='powershell';description=$description;parameters=$schema}})
    }
}

function Get-AIRuntimeContextText {
    $lang = Get-AILanguage
    $location = try { [string]$ExecutionContext.SessionState.Path.CurrentLocation } catch { '' }
    if ([string]::IsNullOrWhiteSpace($location)) {
        $location = try { [Environment]::CurrentDirectory } catch { '' }
    }
    $isAdmin = try {
        ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { $false }

    $hostDesc = if ($script:HostEdition -eq 'Desktop') { "Windows PowerShell $($script:HostVersion)" } else { "PowerShell $($script:HostVersion)" }
    $syntaxRule = if ($script:HostEdition -eq 'Desktop') {
        if ($lang -eq 'en-US') {
            'Running on Windows PowerShell 5.1. Do NOT use &&, ||, ternary operator (?:), or ?? operator. Separate multiple commands using newlines or semicolons (;).'
        } else {
            '当前宿主为 Windows PowerShell 5.1。严禁使用 &&、|| 管道连接符，严禁使用三元运算符 ?: 或 ?? 空值合并操作符；多条命令必须用换行或分号 ; 分隔。'
        }
    } else {
        if ($lang -eq 'en-US') {
            'Running on PowerShell 7+. Modern PowerShell syntax is supported.'
        } else {
            '当前宿主为 PowerShell 7+。支持现代 PowerShell 语法。'
        }
    }

    if ($lang -eq 'en-US') {
        @"
[Runtime Environment]
- Host: $hostDesc
- Working Directory: $location
- Elevated (Admin): $isAdmin
- Syntax Constraints: $syntaxRule
"@
    } else {
        @"
[运行时环境]
- 宿主：$hostDesc
- 当前目录：$location
- 管理员权限：$(if($isAdmin){'是'}else{'否'})
- 语法约束：$syntaxRule
"@
    }
}

function ConvertTo-AIProtocolMessages([Collections.IList]$StandardMessages, [string]$Protocol, [string]$SystemPrompt) {
    switch ($Protocol) {
        'Anthropic' {
            $list = [Collections.Generic.List[object]]::new()
            foreach ($item in $StandardMessages) {
                $role = if ([string]$item.role -eq 'assistant') { 'assistant' } else { 'user' }
                $content = [string]$item.content
                if ($list.Count -gt 0 -and $list[$list.Count - 1].role -eq $role) {
                    $list[$list.Count - 1].content += "`n`n$content"
                } else {
                    $list.Add([ordered]@{ role = $role; content = $content })
                }
            }
            if ($list.Count -gt 0 -and $list[0].role -ne 'user') {
                $list.Insert(0, [ordered]@{ role = 'user'; content = 'Hello' })
            }
            return $list
        }
        default {
            $list = [Collections.Generic.List[object]]::new()
            if ($SystemPrompt) {
                $list.Add([ordered]@{ role = 'system'; content = $SystemPrompt })
            }
            foreach ($item in $StandardMessages) {
                $role = if ([string]$item.role -eq 'assistant') { 'assistant' } else { 'user' }
                $content = [string]$item.content
                $list.Add([ordered]@{ role = $role; content = $content })
            }
            return $list
        }
    }
}

function New-AIRequestBody([Collections.IDictionary]$Model, [AllowNull()][string]$Prompt = $null,
    [switch]$EnableTools, [AllowNull()][Collections.IList]$Messages = $null) {
    $english = (Get-AILanguage) -eq 'en-US'
    $baseSystem = if ($EnableTools -and $english) {
        @"
You are a terminal assistant inside the user's local PowerShell session. Reply in English. Never request or reveal API keys.
1. The input may be a question, a request to do something, or a mistyped PowerShell command. Answer questions directly in text without tools.
2. To inspect or change the machine, call the powershell tool with exactly one command and a one-sentence purpose. Never write JSON in the message text instead of calling the tool.
3. Prefer the shortest direct native command; no needless loops, formatting, or separator lines.
4. Tool results tell you whether the command succeeded and what it printed. Continue from the real result. On failure, state the cause in one sentence before proposing a fix. When done, confirm the outcome in one or two sentences.
5. If the user rejects a command, follow their feedback and do not repeat the same command.
"@
    } elseif ($EnableTools) {
        @"
你是运行在用户本地 PowerShell 会话中的终端助手。用简体中文回答；不要请求或输出 API Key。
1. 用户的输入可能是问题、操作请求，或写错的 PowerShell 命令。只需要回答的问题直接用文字回答，不调用工具。
2. 需要查看或改变本机状态时，调用 powershell 工具，每次只提议一条命令，并用一句话填写 purpose。不要在正文里写 JSON 代替工具调用。
3. 优先使用最短、最直接的原生命令，不加多余的循环、格式化或分隔线。
4. 工具结果会说明命令是否成功以及输出。根据真实结果继续；失败时先用一句话说明原因再提出修正命令；完成后用一两句话确认结果，不要长篇总结。
5. 用户拒绝某条命令时，按用户的反馈调整，不要重复同一条命令。
"@
    } elseif ($english) {
        @"
You are an assistant inside the user's local PowerShell session. Reply in English. Never request or reveal API keys.
Answer directly and concisely. When a command helps, show the shortest direct PowerShell command in a ```powershell block; you cannot run it yourself.
"@
    } else {
        @"
你是运行在用户本地 PowerShell 会话中的助手。用简体中文回答；不要请求或输出 API Key。
直接、简洁地回答。需要命令时，在 ```powershell 代码块中给出最短、最直接的 PowerShell 命令；你不能自己执行命令。
"@
    }
    $runtimeContext = Get-AIRuntimeContextText
    $system = "$baseSystem`n`n$runtimeContext"
    $protocol = [string]$Model.protocol
    $hasMessages = ($null -ne $Messages -and $Messages.Count -gt 0)

    if (-not $hasMessages) { $Messages = @([ordered]@{role='user';content=$Prompt}) }
    # @() 防止合并后只剩一条消息时 PowerShell 把列表展开成单个字典，序列化成 JSON 对象而不是数组。
    $protocolMessages = @(ConvertTo-AIProtocolMessages $Messages $protocol $system)
    $body = if ($protocol -eq 'Anthropic') {
        [ordered]@{model=$Model.modelId;max_tokens=4096;system=$system;messages=$protocolMessages;stream=$true}
    } else {
        [ordered]@{model=$Model.modelId;messages=$protocolMessages;stream=$true}
    }
    if ($Model.parameters -is [Collections.IDictionary]) {
        foreach ($entry in $Model.parameters.GetEnumerator()) {
            if ([string]$entry.Key -notin @('model','messages','system','tools','stream')) {
                $body[[string]$entry.Key] = $entry.Value
            }
        }
    }
    if ($EnableTools) { Add-AIToolsToRequestBody $body ([string]$Model.protocol) }
    $body
}

function Test-AIColorEnabled {
    [bool]$script:Config.appearance.colorEnabled -and
        $null -eq [Environment]::GetEnvironmentVariable('NO_COLOR')
}

function Write-AIColoredHost([AllowNull()]$Text, [ConsoleColor]$Color, [switch]$NoNewline) {
    if (Test-AIColorEnabled) { Write-Host $Text -ForegroundColor $Color -NoNewline:$NoNewline }
    else { Write-Host $Text -NoNewline:$NoNewline }
}

function Write-AIStreamText([string]$Text, [switch]$First) {
    if ($First) {
        Write-AIColoredHost 'AI  ' DarkCyan -NoNewline
    }
    Write-AIColoredHost $Text DarkCyan -NoNewline
}

function Read-AIStreamPayloads([IO.StreamReader]$Reader, [Threading.CancellationToken]$CancellationToken) {
    $data = [Collections.Generic.List[string]]::new()
    $dataCharacters = 0
    $eventName = ''
    while ($null -ne ($line = [PSAITerminal.AITerminalHttpContent]::ReadLine($Reader, $CancellationToken))) {
        if ($line.Length -gt 1MB) { throw '模型流式响应的单行数据超过 1 MiB 上限。' }
        if ($line.StartsWith(':') -or $line.StartsWith('retry:')) { continue }
        $isData = $line.StartsWith('data:')
        $part = if ($isData) { $line.Substring(5).TrimStart() } else { $line.Trim() }
        $raw = -not $isData -and ($part.StartsWith('{') -or $part -ceq '[DONE]')
        # 兼容缺少空行的独立 JSON 分片和裸 JSON 行，保留 SSE 事件名。
        $boundary = -not $line -or $line.StartsWith('id:') -or $line.StartsWith('event:') -or $raw
        if ($data.Count -and $isData) {
            $boundary = $part -ceq '[DONE]' -or ($part.StartsWith('{') -and $data[0].StartsWith('{') -and
                $data[$data.Count-1].TrimEnd().EndsWith('}'))
        }
        if ($data.Count -and $boundary) {
            [pscustomobject]@{Event=$eventName;Data=($data -join "`n")}
            $data.Clear(); $dataCharacters = 0; $eventName = ''
        }
        if ($eventName -eq 'error' -and (-not $line -or $line.StartsWith('event:'))) {
            [pscustomobject]@{Event=$eventName;Data=''}
        }
        if (-not $line) { $eventName = ''; continue }
        if ($line.StartsWith('event:')) { $eventName = $line.Substring(6).Trim(); continue }
        if ($raw) {
            [pscustomobject]@{Event=$eventName;Data=$part}
            $eventName = ''
        } elseif ($isData) {
            $dataCharacters += $part.Length + 1
            if ($dataCharacters -gt 1MB) { throw '模型流式响应的单个事件超过 1 MiB 上限。' }
            $data.Add($part)
        }
    }
    if ($data.Count -or $eventName -eq 'error') { [pscustomobject]@{Event=$eventName;Data=($data -join "`n")} }
}

# Get-AIProperty 会展开单元素数组。工具字段要保留原始类型，不能把数组误认成字符串。
function Get-AIStreamField($Object, [string]$Name) {
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) {
        return ,$Object.PSObject.Properties[$Name].Value
    }
}

function Read-AIOpenAIChunk($Chunk, $State, $Calls) {
    $usage = Get-AIProperty $Chunk 'usage'
    if ($usage) {
        $State.InputTokens = [long](Get-AIProperty $usage 'prompt_tokens')
        $State.OutputTokens = [long](Get-AIProperty $usage 'completion_tokens')
    }
    $choices = Get-AIStreamField $Chunk 'choices'
    if ($usage -and ($null -eq $choices -or ($choices -is [array] -and $choices.Count -eq 0))) { return }
    if ($choices -isnot [array] -or $choices.Count -ne 1) { throw '协议错误，必须返回唯一的回答分支。' }
    $choice = $choices[0]
    $choiceIndex = Get-AIStreamField $choice 'index'
    if ($State.Reason -or ($null -ne $choiceIndex -and (($choiceIndex -isnot [int] -and $choiceIndex -isnot [long]) -or $choiceIndex -ne 0))) {
        throw '协议错误，回答分支重复或已结束。'
    }
    $delta = Get-AIStreamField $choice 'delta'
    if ($null -ne $delta -and $delta -isnot [Management.Automation.PSCustomObject]) { throw '协议错误，delta 类型无效。' }
    if ($null -ne (Get-AIStreamField $delta 'function_call')) { throw '不支持旧式 function_call 工具提议。' }
    $parts = Get-AIStreamField $delta 'tool_calls'
    if ($null -ne $parts) {
        if ($parts -isnot [array]) { throw '工具分片必须是数组。' }
        if ($parts.Count -gt 1) { throw '模型一次给出了多条工具提议。' }
        foreach ($call in $parts) {
            $index = Get-AIStreamField $call 'index'
            if ($null -eq $index) { $index = 0 }
            if ($index -isnot [int] -and $index -isnot [long]) { throw '工具调用索引无效。' }
            if ($index -ne 0) { throw '模型一次给出了多条工具提议或索引无效。' }
            $id = Get-AIStreamField $call 'id'
            $type = Get-AIStreamField $call 'type'
            $fn = Get-AIStreamField $call 'function'
            $name = Get-AIStreamField $fn 'name'
            $arguments = Get-AIStreamField $fn 'arguments'
            if (($null -ne $type -and ($type -isnot [string] -or $type -cne 'function')) -or
                ($null -ne $id -and $id -isnot [string]) -or ($null -ne $name -and $name -isnot [string]) -or
                ($null -ne $arguments -and $arguments -isnot [string]) -or ($null -eq $id -and $null -eq $name -and $null -eq $arguments)) {
                throw '工具调用分片格式无效。'
            }
            if (-not $Calls.Count) { $Calls['0'] = [ordered]@{id='';name='';arguments=''} }
            $item = $Calls['0']
            if ($null -ne $id) {
                if ($item.id -and -not $id.Equals($item.id)) { throw '同一索引出现多条工具提议。' }
                $item.id = $id
            }
            $item.name += $name
            $item.arguments += $arguments
        }
    }
    $reason = Get-AIStreamField $choice 'finish_reason'
    if ($null -ne $reason -and $reason -isnot [string]) { throw '协议错误，finish_reason 无效。' }
    $State.Reason = [string]$reason
    Get-AIStreamField $delta 'content'
}

function Read-AIAnthropicChunk($Chunk, $State, $Calls) {
    $type = Get-AIStreamField $Chunk 'type'
    $index = Get-AIStreamField $Chunk 'index'
    $key = [string]$index
    $delta = Get-AIStreamField $Chunk 'delta'
    if ($type -like 'content_block_*' -and $State.Reason) { throw '协议错误，停止后仍有内容块。' }
    if ($type -like 'content_block_*' -and $null -ne $index -and
        (($index -isnot [long] -and $index -isnot [int]) -or $index -lt 0)) { throw '协议错误，内容块索引无效。' }
    switch -CaseSensitive ($type) {
        'message_start' {
            if ($State.Started -or $Calls.Count -or $State.Reason) { throw '协议错误，重复的 message_start。' }
            $State.Started = $true
            $usage = Get-AIProperty (Get-AIProperty $Chunk 'message') 'usage'
            if ($usage) {
                $State.InputTokens = [long](Get-AIProperty $usage 'input_tokens')
                $State.OutputTokens = [long](Get-AIProperty $usage 'output_tokens')
            }
        }
        'content_block_start' {
            $block = Get-AIStreamField $Chunk 'content_block'
            $kind = Get-AIStreamField $block 'type'
            if ($kind -isnot [string]) { throw '协议错误，内容块类型无效。' }
            if ($Calls.Contains($key)) { throw '工具块索引重复。' }
            if ($kind -ceq 'tool_use') {
                if ($Calls.Count) { throw '模型一次给出了多条工具提议。' }
                if ($null -eq $index) { throw '工具块缺少索引。' }
                $initial = Get-AIStreamField $block 'input'
                $arguments = ''
                if ($null -ne $initial) {
                    if ($initial -isnot [Management.Automation.PSCustomObject]) { throw '工具参数必须是 JSON 对象。' }
                    if (@($initial.PSObject.Properties).Count) { $arguments = ConvertTo-Json -InputObject $initial -Depth 30 -Compress }
                }
                $Calls[$key] = [ordered]@{id=(Get-AIStreamField $block 'id');name=(Get-AIStreamField $block 'name');arguments=$arguments}
            } elseif ($kind -ceq 'text') { Get-AIStreamField $block 'text' }
        }
        'content_block_delta' {
            $kind = Get-AIStreamField $delta 'type'
            if ($kind -is [string] -and $kind -ceq 'input_json_delta') {
                $part = Get-AIStreamField $delta 'partial_json'
                if ($State.BlockClosed -or -not $Calls.Contains($key) -or $part -isnot [string]) { throw '工具参数分片没有匹配的开放工具块。' }
                $Calls[$key].arguments += $part
            } elseif ($Calls.Contains($key)) { throw '工具块中出现了非参数分片。' }
            else { Get-AIStreamField $delta 'text' }
        }
        'content_block_stop' {
            if ($Calls.Contains($key)) {
                if ($State.BlockClosed) { throw '工具块重复结束。' }
                $State.BlockClosed = $true
            }
        }
        'message_delta' {
            $reason = Get-AIStreamField $delta 'stop_reason'
            if ($null -ne $reason) {
                if ($State.Reason -or $reason -isnot [string]) { throw '协议错误，stop_reason 重复或无效。' }
                $State.Reason = $reason
            }
            $usage = Get-AIProperty $Chunk 'usage'
            if ($usage) { $State.OutputTokens = [long](Get-AIProperty $usage 'output_tokens') }
        }
        'message_stop' { $State.Terminal = $true }
    }
}

function Invoke-AIModelText {
    [CmdletBinding()] param(
        [Parameter(Mandatory)][Collections.IDictionary]$Model,
        [Parameter()][string]$Prompt,
        [switch]$NoRender,
        [switch]$EnableTools,
        [AllowNull()][string]$SecretOverride,
        [AllowNull()][Collections.IList]$Messages = $null,
        [Threading.CancellationToken]$CancellationToken = [Threading.CancellationToken]::None,
        [hashtable]$RequestState = @{}
    )
    $endpoint = Resolve-AIRequestEndpoint $Model
    $secret = if ($PSBoundParameters.ContainsKey('SecretOverride')) { $SecretOverride } else { Get-AISecret ([string]$Model.name) }
    if (-not $secret -and -not (Test-AIApiKeyOptional ([string]$Model.endpoint))) { throw "模型 '$($Model.name)' 没有可用 API Key。" }
    # New-AIRequestBody 在没有 Messages 时使用 Prompt。
    $json = New-AIRequestBody $Model -Prompt $Prompt -Messages $Messages -EnableTools:$EnableTools | ConvertTo-Json -Depth 50 -Compress
    $client = New-AIHttpClient ([uri]$endpoint)
    $timeoutSource = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds([int]$script:Config.execution.requestTimeoutSeconds))
    $linkedSource = [Threading.CancellationTokenSource]::CreateLinkedTokenSource($CancellationToken, $timeoutSource.Token)
    $requestToken = $linkedSource.Token
    $RequestState.Status = 'NetworkError'
    $attempt = 0
    $response = $null
    $request = $null
    while ($true) {
        $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post, $endpoint)
        $request.Content = [Net.Http.StringContent]::new($json, [Text.Encoding]::UTF8, 'application/json')
        Add-AIAuthenticationHeaders $request ([string]$Model.protocol) $secret
        try {
            $response = [PSAITerminal.AITerminalHttpTransport]::Send(
                $client, $request, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $requestToken)
            $RequestState.Connected = $true
            $status = [int]$response.StatusCode
            if (($status -in @(408,429) -or $status -in 500..599) -and $attempt -lt 2) {
                [void][PSAITerminal.AITerminalHttpContent]::ReadString($response.Content, 1MB, $requestToken)
                $response.Dispose(); $request.Dispose(); $response=$null; $request=$null
                $attempt++
                [void]([Threading.Tasks.Task]::Delay(
                    [Math]::Min(2000, 250 * [Math]::Pow(2, $attempt)), $requestToken).GetAwaiter().GetResult())
                continue
            }
            if (-not $response.IsSuccessStatusCode) {
                $RequestState.Status = 'HttpError'
                $errorBody = [PSAITerminal.AITerminalHttpContent]::ReadString($response.Content, 65536, $requestToken)
                throw "模型接口返回 HTTP $status：$([PSAITerminal.AITerminalSecurity]::ProtectText($errorBody,[string[]]@($secret),2048))"
            }
            break
        } catch {
            if ($timeoutSource.IsCancellationRequested) { $RequestState.Status = 'Timeout' }
            if ($request) { $request.Dispose() }
            if ($response) { $response.Dispose() }
            $client.Dispose(); $linkedSource.Dispose(); $timeoutSource.Dispose()
            throw
        }
    }

    $text = [Text.StringBuilder]::new()
    $state = @{Started=$false;Terminal=$false;Reason='';BlockClosed=$false;InputTokens=0L;OutputTokens=0L}
    $first = $true
    $toolCalls = [ordered]@{}
    $sanitizer = [PSAITerminal.AITerminalStreamingTextSanitizer]::new()
    $reader = $null
    $failure = $null
    $openAI = $Model.protocol -eq 'OpenAIChat'
    $RequestState.Status = 'ProtocolError'
    try {
        $reader = [IO.StreamReader]::new(
            [PSAITerminal.AITerminalHttpContent]::ReadStream($response.Content, $requestToken),
            [Text.UTF8Encoding]::new($false,$true))
        Read-AIStreamPayloads $reader $requestToken | ForEach-Object {
            $payload = $_.Data
            $eventName = $_.Event
            if ($eventName -eq 'error') { $RequestState.Status = 'ServerError' }
            if ($payload -ceq '[DONE]' -and $openAI -and $eventName -ne 'error') {
                if ($state.Terminal) { throw '协议错误，重复的 [DONE]。' }
                $state.Terminal = $true
                return
            }
            try {
                [PSAITerminal.StreamJson]::ValidateObject($payload)
                $chunk = $payload | ConvertFrom-Json -ErrorAction Stop
            } catch {
                throw [FormatException]::new("模型接口返回了无法解析的流数据：$($_.Exception.Message)", $_.Exception)
            }
            $streamError = Get-AIStreamField $chunk 'error'
            $type = Get-AIStreamField $chunk 'type'
            if ($eventName -eq 'error' -or $type -eq 'error' -or $null -ne $streamError) {
                $RequestState.Status = 'ServerError'
                $detail = Get-AIProperty $streamError 'message'
                if (-not $detail) { $detail = Get-AIProperty $chunk 'message' }
                if (-not $detail -and $streamError -is [string]) { $detail = $streamError }
                $message = "$(Get-AIProperty $streamError 'type') $detail"
                throw "模型服务端流式错误：$([PSAITerminal.AITerminalSecurity]::ProtectText($message,[string[]]@($secret),2048))"
            }
            if ($state.Terminal) { throw '协议错误，结束事件后仍有数据。' }
            if ($openAI) {
                $delta = Read-AIOpenAIChunk $chunk $state $toolCalls
            } else {
                if ($type -isnot [string] -or ($eventName -and $eventName -cne $type)) { throw '协议错误，事件名与类型不一致。' }
                $delta = Read-AIAnthropicChunk $chunk $state $toolCalls
            }
            if ($null -ne $delta -and $delta -isnot [string]) { throw '协议错误，文本分片必须是字符串。' }
            if ($delta) {
                $safeDelta = $sanitizer.Sanitize($delta)
                if ($text.Length + $safeDelta.Length -gt 1MB) { throw '模型文本响应超过 1 MiB 上限。' }
                [void]$text.Append($safeDelta)
                if (-not $NoRender -and $safeDelta) { Write-AIStreamText $safeDelta -First:$first; $first = $false }
            }
            foreach ($call in $toolCalls.Values) {
                if ($call.name -isnot [string] -or $call.name.Length -gt 128) { throw '模型工具名称无效。' }
                if ($call.arguments.Length -gt 65536) { throw '模型工具参数超过 64 KiB 上限。' }
            }
        }
        $requestToken.ThrowIfCancellationRequested()
        if (($openAI -and $state.Reason -cin @('length','content_filter')) -or
            (-not $openAI -and $state.Reason -cin @('max_tokens','model_context_window_exceeded','refusal'))) {
            $RequestState.Status = 'Truncated'
            throw "模型回复被截断，工具提议不完整（$($state.Reason)）。"
        }
        if ($state.InputTokens -lt 0 -or $state.OutputTokens -lt 0) {
            $state.InputTokens = 0L; $state.OutputTokens = 0L
            throw '协议错误，Token 用量不能为负数。'
        }
        if ($toolCalls.Count) {
            if (-not $EnableTools -or ($openAI -and $state.Reason -cne 'tool_calls') -or
                (-not $openAI -and (-not $state.Terminal -or -not $state.BlockClosed -or $state.Reason -cne 'tool_use'))) {
                throw '模型工具提议不完整或未启用工具，已丢弃。'
            }
            foreach ($call in $toolCalls.Values) {
                if ($null -ne $call.id -and ($call.id -isnot [string] -or $call.id -match '[\s\p{C}]' -or $call.id.Length -gt 512)) {
                    throw '工具调用 ID 无效。'
                }
                $call.arguments = ConvertFrom-AIToolArguments $call
                if ($call.arguments.Count -ne 2 -or $call.arguments.Keys -cnotcontains 'command' -or $call.arguments.Keys -cnotcontains 'purpose') {
                    throw '工具参数必须且只能包含 command 和 purpose。'
                }
            }
        } else {
            if (($openAI -and $state.Reason -and $state.Reason -cne 'stop') -or
                (-not $openAI -and $state.Reason -and $state.Reason -cnotin @('end_turn','stop_sequence'))) {
                throw '协议错误，结束原因与文本响应不符。'
            }
            if (-not $state.Terminal -and -not ($openAI -and $state.Reason -ceq 'stop')) {
                $RequestState.Status = 'MissingEnd'
                throw '模型流式响应缺少正常结束标志。'
            }
            if (-not $text.Length) { throw '模型没有返回文本或工具调用。' }
        }
        $RequestState.Status = 'Complete'
    } catch {
        $failure = $_.Exception
        $cause = $failure.GetBaseException()
        if ($CancellationToken.IsCancellationRequested -or $failure -is [Management.Automation.PipelineStoppedException]) {
            $RequestState.Status = 'Cancelled'
            $RequestState.PartialText = $text.ToString()
            throw
        }
        if ($timeoutSource.IsCancellationRequested) { $RequestState.Status = 'Timeout' }
        elseif ($cause -is [IO.IOException] -or $cause -is [Net.Sockets.SocketException] -or
            $cause -is [Net.WebException] -or $cause -is [Net.Http.HttpRequestException]) { $RequestState.Status = 'NetworkError' }
        $toolCalls.Clear()
        $state.InputTokens = [Math]::Max(0L, $state.InputTokens)
        $state.OutputTokens = [Math]::Max(0L, $state.OutputTokens)
        if (-not $text.Length) { throw }
    } finally {
        if ($reader) { $reader.Dispose() }
        $response.Dispose(); $request.Dispose(); $client.Dispose(); $linkedSource.Dispose(); $timeoutSource.Dispose()
        if (-not $NoRender -and -not $first) { Write-Host '' }
    }
    $detail = if ($failure) { Protect-AIText ([PSAITerminal.AITerminalSecurity]::ProtectText($failure.Message,[string[]]@($secret),2048)) 2048 }
    [pscustomobject]@{
        Text=$text.ToString(); ToolCalls=@($toolCalls.Values); Complete=($RequestState.Status -eq 'Complete')
        Status=$RequestState.Status; Error=$detail; Exception=$failure
        InputTokens=[long]$state.InputTokens; OutputTokens=[long]$state.OutputTokens
    }
}
