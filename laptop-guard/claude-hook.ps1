# Claude Code 훅: 답변이 끝났거나, 오류로 멈췄거나, 허락을 기다리면 휴대폰으로 알린다.
# 지킴이가 켜져 있고 'Claude Code 멈춤 알림'을 골랐을 때만 보낸다. 대화 내용은 보내지 않는다.
param([string]$Server = 'https://ntfy.sh')
try {
    $flag = Join-Path $env:LOCALAPPDATA 'laptop-guard-active.txt'
    if (-not (Test-Path $flag)) { exit 0 }
    if (-not (Get-Process -Id ([int](Get-Content $flag -Raw)) -ErrorAction SilentlyContinue)) { exit 0 }

    $data = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $message = switch ($data.hook_event_name) {
        'Stop' { 'Claude Code가 작업을 마치고 다음 말을 기다려요.' }
        'StopFailure' {
            if ($data.error -eq 'rate_limit') { 'Claude Code가 사용 한도 때문에 멈췄어요.' }
            else { "Claude Code가 오류로 멈췄어요. ($($data.error))" }
        }
        'Notification' { 'Claude Code가 멈춰서 허락이나 답을 기다리고 있어요.' }
    }
    if (-not $message) { exit 0 }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $topic = (Get-Content (Join-Path $PSScriptRoot 'topic.txt') -Raw).Trim()
    $json = @{ topic = $topic; title = 'Claude Code'; message = $message; priority = 4 } | ConvertTo-Json
    $null = Invoke-RestMethod -Uri "$Server/" -Method Post -ContentType 'application/json; charset=utf-8' `
        -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 10
} catch { }
exit 0   # 알림이 실패해도 Claude Code를 방해하지 않는다
