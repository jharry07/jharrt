# Claude Code 설정(~/.claude/settings.json)에 알림 훅을 한 번만 등록한다. 다른 설정과 훅은 그대로 둔다.
function Register-ClaudeAlert([string]$SettingsPath, [string]$HookScript) {
    $script = $HookScript.Replace('\', '/')
    $settings = New-Object PSObject
    $exists = Test-Path $SettingsPath
    if ($exists) {
        $text = [IO.File]::ReadAllText($SettingsPath)
        if ($text.Trim()) { $settings = $text | ConvertFrom-Json }   # 읽을 수 없으면 여기서 멈추고 파일을 건드리지 않는다
    }
    if (-not $settings.PSObject.Properties['hooks']) {
        $settings | Add-Member NoteProperty hooks (New-Object PSObject)
    }
    $changed = $false
    foreach ($name in 'Stop', 'StopFailure', 'Notification') {
        $groups = @()
        if ($settings.hooks.PSObject.Properties[$name]) { $groups = @($settings.hooks.$name) }
        $mine = @($groups | Where-Object { ($_ | ConvertTo-Json -Depth 20) -match 'claude-hook\.ps1' })
        if ($mine.Count -eq 1 -and $mine[0].hooks[0].args -contains $script) { continue }

        # 폴더를 옮겼으면 예전 등록을 빼고 새로 넣는다
        $groups = @($groups | Where-Object { ($_ | ConvertTo-Json -Depth 20) -notmatch 'claude-hook\.ps1' })
        $group = New-Object PSObject
        if ($name -eq 'Notification') { $group | Add-Member NoteProperty matcher 'permission_prompt|elicitation_dialog' }
        $command = [PSCustomObject]@{
            type = 'command'; command = 'powershell.exe'
            args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script)
            async = $true; timeout = 30
        }
        $group | Add-Member NoteProperty hooks @($command)
        $settings.hooks | Add-Member NoteProperty $name @($groups + $group) -Force
        $changed = $true
    }
    if (-not $changed) { return }
    $null = New-Item -ItemType Directory -Path (Split-Path $SettingsPath) -Force
    if ($exists) { Copy-Item $SettingsPath "$SettingsPath.laptop-guard.bak" -Force }
    [IO.File]::WriteAllText($SettingsPath, ($settings | ConvertTo-Json -Depth 100), (New-Object Text.UTF8Encoding($false)))
}
