# 노트북 지킴이: 화면을 잠그지 않고, 누가 마우스나 키보드를 만지면 휴대폰 알림과 사이렌으로 경고한다.
# 끄는 방법: 작은 창에 시작할 때 정한 비밀번호를 입력한다.
# 휴대폰 알림의 버튼으로 사이렌 끄기 / 감시 멈춤 / 감시 다시 시작을 할 수 있다.
param(
    [int]$ArmSeconds   = 10,   # 시작 후 감시까지 대기 시간(자리를 뜰 시간)
    [int]$GraceSeconds = 10,   # 만진 뒤 사이렌까지 여유 시간(본인이 비밀번호를 입력할 시간)
    [int]$SirenSeconds = 60    # 사이렌 최대 길이
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
[Net.ServicePointManager]::DefaultConnectionLimit = 10
$script:server = 'https://ntfy.sh'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
. (Join-Path $PSScriptRoot 'battery.ps1')
. (Join-Path $PSScriptRoot 'power.ps1')
. (Join-Path $PSScriptRoot 'claude-setup.ps1')

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
public static class Guard {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);

    public static uint LastInput() {
        LASTINPUTINFO i = new LASTINPUTINFO();
        i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref i)) throw new Exception("GetLastInputInfo failed");
        return i.dwTime;
    }
    public static void KeepAwake(bool on) {
        // ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED: 절전과 화면 꺼짐(자동 잠금)을 막는다
        SetThreadExecutionState(on ? 0x80000003u : 0x80000000u);
    }
    public static void MaxVolume() {
        for (int i = 0; i < 50; i++) {
            keybd_event(0xAF, 0, 0, UIntPtr.Zero);
            keybd_event(0xAF, 0, 2, UIntPtr.Zero);
        }
    }
}

// 휴대폰 버튼이 보낸 명령을 받는다. 연결이 끊기면 다시 잇고, 그사이 온 명령도 한 번씩만 처리한다.
public static class Remote {
    static readonly Queue<string> queue = new Queue<string>();
    static readonly HashSet<string> seen = new HashSet<string>();

    public static void Start(string url) {
        Thread t = new Thread(delegate() { Listen(url); });
        t.IsBackground = true;
        t.Start();
    }
    public static string Next() {
        lock (queue) { return queue.Count > 0 ? queue.Dequeue() : null; }
    }
    static string Field(string line, string pattern) {
        Match m = Regex.Match(line, pattern);
        return m.Success ? m.Groups[1].Value : null;
    }
    static void Listen(string url) {
        string since = null;
        while (true) {
            try {
                HttpWebRequest q = (HttpWebRequest)WebRequest.Create(url + "/json" + (since == null ? "" : "?since=" + since));
                q.Timeout = 15000;
                q.ReadWriteTimeout = 120000;   // 서버가 약 45초마다 연결 확인 신호를 보낸다
                using (WebResponse a = q.GetResponse())
                using (StreamReader r = new StreamReader(a.GetResponseStream())) {
                    string line;
                    while ((line = r.ReadLine()) != null) {
                        string time = Field(line, "\"time\":(\\d+)");
                        if (time != null) since = time;
                        if (Field(line, "\"event\":\"(message)\"") == null) continue;
                        string id = Field(line, "\"id\":\"([^\"]+)\"");
                        string cmd = Field(line, "\"message\":\"(siren_off|pause|resume)\"");
                        if (id != null && cmd != null && seen.Add(id)) lock (queue) { queue.Enqueue(cmd); }
                    }
                }
            } catch (Exception) { }
            Thread.Sleep(5000);
        }
    }
}
'@

# 화면 배율 기준을 창을 만들기 전에 고정한다. 그러지 않으면 battery.ps1의 UI 자동화가
# 중간에 기준을 바꿔서 검은 덮개가 화면보다 작아질 수 있다.
$null = [Guard]::SetProcessDPIAware()
$graphics = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$script:scale = $graphics.DpiX / 96
$graphics.Dispose()

function New-SirenStream {
    # 600~1500Hz를 오르내리는 2초짜리 사이렌 WAV를 메모리에 만든다.
    $rate = 22050; $n = $rate * 2
    $ms = New-Object IO.MemoryStream
    $w = New-Object IO.BinaryWriter($ms)
    $w.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $w.Write([int](36 + $n * 2))
    $w.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $w.Write([int]16)
    $w.Write([int16]1); $w.Write([int16]1); $w.Write([int]$rate); $w.Write([int]($rate * 2))
    $w.Write([int16]2); $w.Write([int16]16)
    $w.Write([Text.Encoding]::ASCII.GetBytes('data')); $w.Write([int]($n * 2))
    $phase = 0.0
    for ($i = 0; $i -lt $n; $i++) {
        $freq = 1050 - 450 * [Math]::Cos(2 * [Math]::PI * $i / $rate)
        $phase += 2 * [Math]::PI * $freq / $rate
        if ([Math]::Sin($phase) -ge 0) { $w.Write([int16]30000) } else { $w.Write([int16]-30000) }
    }
    $w.Flush(); $ms.Position = 0
    return ,$ms
}

function Get-AlertBody([string]$Message, [int]$Priority, [bool]$Buttons = $false) {
    $data = @{ topic = $script:topic; title = '노트북 지킴이'; message = $Message; priority = $Priority }
    if ($Buttons) {
        $data.actions = @(foreach ($b in @('사이렌 끄기', 'siren_off'), @('감시 멈춤', 'pause'), @('감시 다시 시작', 'resume')) {
            @{ action = 'http'; label = $b[0]; url = "$script:server/$script:control"; method = 'POST'; body = $b[1] }
        })
    }
    $json = $data | ConvertTo-Json -Depth 5
    return ,[Text.Encoding]::UTF8.GetBytes($json)
}

# 결과를 기다리는 전송(시험, 종료 알림)
function Send-Alert([string]$Message, [int]$Priority) {
    try {
        Invoke-RestMethod -Uri "$script:server/" -Method Post -ContentType 'application/json; charset=utf-8' `
            -Body (Get-AlertBody $Message $Priority) -TimeoutSec 5 | Out-Null
        return $true
    } catch { return $false }
}

# 기다리지 않는 전송(감시 중에 창과 사이렌이 멈추지 않게). 조작 버튼이 붙는다.
function Send-AlertAsync([string]$Message, [int]$Priority) {
    $wc = New-Object Net.WebClient
    $wc.Headers.Add('Content-Type', 'application/json; charset=utf-8')
    $null = $wc.UploadDataTaskAsync("$script:server/", 'POST', (Get-AlertBody $Message $Priority $true))
}

# 감시 상태를 한 단계 진행하고, 할 일(detected / siren / stop)을 돌려준다.
function Step-Guard($s, [datetime]$Now, [uint32]$LastInput) {
    switch ($s.Mode) {
        'arming' { if ($Now -ge $s.Until) { $s.Mode = 'watching'; $s.Last = $LastInput } }
        'watching' {
            if ($LastInput -ne $s.Last) {
                $s.Mode = 'grace'; $s.Until = $Now.AddSeconds($GraceSeconds); $s.Count++
                return 'detected'
            }
        }
        'grace' {
            if ($Now -ge $s.Until) {
                $s.Mode = 'siren'; $s.Until = $Now.AddSeconds($SirenSeconds)
                return 'siren'
            }
        }
        'siren' {
            if ($Now -ge $s.Until) {
                # 볼륨 키 입력이 새 움직임으로 잡히지 않게 잠시 뒤 다시 감시한다
                $s.Mode = 'arming'; $s.Until = $Now.AddSeconds(2)
                return 'stop'
            }
        }
    }
}

# 휴대폰 명령을 상태에 반영하고, 휴대폰에 돌려줄 답을 반환한다.
function Invoke-GuardCommand($s, [datetime]$Now, [string]$Command) {
    if ($Command -eq 'pause') {
        $s.Mode = 'paused'
        return '감시를 멈췄어요. 노트북을 만져도 울리지 않아요.'
    }
    if ($Command -eq 'resume') {
        if ($s.Mode -ne 'paused') { return '이미 감시 중이에요.' }
        $s.Mode = 'arming'; $s.Until = $Now.AddSeconds($ArmSeconds)
        return "$ArmSeconds 초 뒤부터 다시 감시해요."
    }
    if ($s.Mode -ne 'siren' -and $s.Mode -ne 'grace') { return '지금은 사이렌이 울리고 있지 않아요.' }
    $s.Mode = 'arming'; $s.Until = $Now.AddSeconds($ArmSeconds)
    return "사이렌을 껐어요. $ArmSeconds 초 뒤부터 다시 감시해요."
}

# 사진은 별도 프로세스에서 찍는다
function Start-Camera {
    $info = New-Object Diagnostics.ProcessStartInfo 'powershell.exe'
    $info.Arguments = "-NoProfile -MTA -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'camera.ps1')`" -Topic $script:topic"
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $null = [Diagnostics.Process]::Start($info)
}

function Add-Control($Form, [string]$Type, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Text) {
    $c = New-Object "System.Windows.Forms.$Type"
    $c.SetBounds([int]($X * $script:scale), [int]($Y * $script:scale), [int]($W * $script:scale), [int]($H * $script:scale))
    $c.Text = $Text
    $Form.Controls.Add($c)
    return $c
}

function New-Window([string]$Title, [int]$W, [int]$H) {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title
    $f.ClientSize = New-Object System.Drawing.Size([int]($W * $script:scale), [int]($H * $script:scale))
    $f.Font = New-Object System.Drawing.Font('Malgun Gothic', 10)
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $f.StartPosition = 'CenterScreen'
    $f.TopMost = $true
    return $f
}

try {
    # 알림 주소(topic)와 명령 주소(control)는 처음 실행할 때 무작위로 만들어 저장한다.
    # 아는 사람은 누구나 알림을 보거나 감시를 끌 수 있으니 공유 금지.
    foreach ($name in 'topic', 'control') {
        $file = Join-Path $PSScriptRoot "$name.txt"
        if (Test-Path $file) {
            $value = (Get-Content $file -Raw).Trim()
        } else {
            $value = 'guard-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
            Set-Content -Path $file -Value $value -Encoding ASCII
        }
        Set-Variable -Name $name -Value $value -Scope Script
    }

    # ---- 시작 창 ----
    $setup = New-Window '노트북 지킴이' 400 366
    $null = Add-Control $setup 'Label' 15 12 370 22 '휴대폰 ntfy 앱에서 구독할 주제'
    $topicBox = Add-Control $setup 'TextBox' 15 36 370 26 $script:topic
    $topicBox.ReadOnly = $true
    $testButton = Add-Control $setup 'Button' 15 70 370 32 '휴대폰으로 시험 알림 보내기'
    $null = Add-Control $setup 'Label' 15 115 370 22 '끌 때 쓸 비밀번호 (두 번 입력)'
    $pw1 = Add-Control $setup 'TextBox' 15 139 180 26 ''
    $pw2 = Add-Control $setup 'TextBox' 205 139 180 26 ''
    $pw1.UseSystemPasswordChar = $true; $pw2.UseSystemPasswordChar = $true
    $info = Add-Control $setup 'Label' 15 175 370 40 "시작하면 $ArmSeconds 초 뒤부터 감시합니다."
    $darkBox = Add-Control $setup 'CheckBox' 15 220 370 26 '감시 중 화면을 검게 덮기 (밤에 추천)'
    $darkBox.Checked = $true
    $cameraBox = Add-Control $setup 'CheckBox' 15 248 370 26 '만진 사람을 웹캠으로 찍어 휴대폰으로 보내기'
    $cameraBox.Checked = $true
    $claudeBox = Add-Control $setup 'CheckBox' 15 276 370 26 'Claude Code가 멈추면 휴대폰으로 알리기'
    $claudeBox.Checked = $true
    $startButton = Add-Control $setup 'Button' 15 314 370 36 '감시 시작'
    $setup.AcceptButton = $startButton
    $testButton.Add_Click({
        if (Send-Alert '시험 알림입니다. 잘 연결됐어요.' 4) { $info.Text = '보냈습니다. 휴대폰에 왔는지 확인하세요.' }
        else { $info.Text = '전송하지 못했습니다. 인터넷 연결을 확인하세요.' }
    })
    $startButton.Add_Click({
        if ($pw1.Text -eq '') { $info.Text = '비밀번호를 입력하세요.' }
        elseif ($pw1.Text -cne $pw2.Text) { $info.Text = '두 비밀번호가 서로 다릅니다.' }
        else { $setup.DialogResult = 'OK' }
    })
    if ($setup.ShowDialog() -ne 'OK') { return }
    $script:password = $pw1.Text
    $script:dark = $darkBox.Checked
    $script:useCamera = $cameraBox.Checked
    $useClaude = $claudeBox.Checked
    $setup.Dispose()
    # 감시하는 동안만 배터리를 80%까지만 충전한다(실패해도 감시는 시작)
    $batteryNote = if (Set-BatteryLimit $true) { '배터리는 80%까지만 충전해요.' } else { '배터리 80% 설정은 실패했어요.' }
    # Claude Code 알림은 감시 중에만 켠다(실패해도 감시는 시작)
    $activeFile = Join-Path $env:LOCALAPPDATA 'laptop-guard-active.txt'
    $claudeNote = ''
    if ($useClaude) {
        try {
            Register-ClaudeAlert (Join-Path $env:USERPROFILE '.claude\settings.json') (Join-Path $PSScriptRoot 'claude-hook.ps1')
            Set-Content -Path $activeFile -Value $PID -Encoding ASCII
            $claudeNote = 'Claude Code가 멈추면 알려 줄게요.'
        } catch { $claudeNote = 'Claude Code 알림 설정은 실패했어요.' }
    }

    # ---- 감시 창 ----
    $player = New-Object System.Media.SoundPlayer (New-SirenStream)
    $player.Load()
    $script:unlocked = $false
    $script:nextVolume = [datetime]::MinValue
    $script:nextClaude = [datetime]::MinValue
    $script:claudeSeen = $false
    $script:state = @{ Mode = 'arming'; Until = (Get-Date).AddSeconds($ArmSeconds); Last = [uint32]0; Count = 0 }

    $guardForm = New-Window '노트북 지킴이' 300 110
    $guardForm.ShowInTaskbar = $false
    $status = Add-Control $guardForm 'Label' 15 12 270 40 '곧 감시를 시작합니다. 자리를 떠나세요.'
    $pwBox = Add-Control $guardForm 'TextBox' 15 62 180 26 ''
    $pwBox.UseSystemPasswordChar = $true
    $offButton = Add-Control $guardForm 'Button' 205 60 80 30 '끄기'
    $guardForm.AcceptButton = $offButton
    # 검은 덮개: 모니터마다 한 장. 잠금이 아니라 화면을 가리기만 한다.
    $covers = @()
    if ($script:dark) {
        $guardForm.FormBorderStyle = 'None'
        foreach ($c in @($guardForm, $status, $pwBox, $offButton)) {
            $c.BackColor = [System.Drawing.Color]::FromArgb(20, 20, 20)
            $c.ForeColor = [System.Drawing.Color]::Gray
        }
        $offButton.FlatStyle = 'Flat'
        $covers = @(foreach ($screen in ([System.Windows.Forms.Screen]::AllScreens | Sort-Object Primary -Descending)) {
            $cover = New-Object System.Windows.Forms.Form
            $cover.FormBorderStyle = 'None'
            $cover.StartPosition = 'Manual'
            $cover.Bounds = $screen.Bounds
            $cover.WindowState = 'Maximized'   # 크기 계산이 어긋나도 그 모니터를 꽉 채운다
            $cover.BackColor = [System.Drawing.Color]::Black
            $cover.ShowInTaskbar = $false
            $cover.TopMost = $true
            $cover
        })
    }
    $guardForm.Add_Shown({ $null = $pwBox.Focus() })

    $offButton.Add_Click({
        if ($pwBox.Text -ceq $script:password) { $script:unlocked = $true; $guardForm.Close() }
        else { $pwBox.Clear(); $status.Text = '비밀번호가 틀렸습니다.' }
    })
    $guardForm.Add_FormClosing({
        param($sender, $e)
        if ($script:unlocked) { return }
        if ($e.CloseReason -eq 'WindowsShutDown') { $null = Send-Alert '노트북이 종료되거나 로그아웃되고 있어요!' 5 }
        else { $e.Cancel = $true }
    })

    $powerFile = Join-Path $env:LOCALAPPDATA 'laptop-guard-power.txt'
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 200
    $timer.Add_Tick({
        $now = Get-Date
        while ($command = [Remote]::Next()) {
            $reply = Invoke-GuardCommand $script:state $now $command
            if ($script:state.Mode -ne 'siren') { $player.Stop() }
            if ($script:state.Mode -eq 'paused') { $status.Text = '감시를 잠시 멈췄습니다.' }
            elseif ($script:state.Mode -eq 'arming') { $status.Text = '곧 감시를 시작합니다. 자리를 떠나세요.' }
            Send-AlertAsync $reply 3
        }
        $before = $script:state.Mode
        $action = Step-Guard $script:state $now ([Guard]::LastInput())
        if ($action -eq 'detected') {
            $status.Text = '움직임 감지! 비밀번호를 입력하지 않으면 사이렌이 울립니다.'
            $guardForm.Activate(); $null = $pwBox.Focus()
            Send-AlertAsync "$($now.ToString('HH:mm:ss')) 누군가 노트북을 만졌어요! ($($script:state.Count)번째)" 5
            if ($script:useCamera) { try { Start-Camera } catch { Send-AlertAsync '카메라를 켜지 못했어요.' 3 } }
        } elseif ($action -eq 'siren') {
            $status.Text = '경고! 주인에게 알림을 보냈습니다.'
            $player.PlayLooping()
        } elseif ($action -eq 'stop') {
            $player.Stop()
        } elseif ($before -eq 'arming' -and $script:state.Mode -eq 'watching') {
            $status.Text = '감시 중입니다. 만지지 마세요.'
        }
        # Claude 프로그램이 통째로 꺼지면 훅이 돌지 않으므로 30초마다 따로 확인한다
        if ($useClaude -and $now -ge $script:nextClaude) {
            $script:nextClaude = $now.AddSeconds(30)
            $running = [bool](Get-Process claude -ErrorAction SilentlyContinue)
            if ($script:claudeSeen -and -not $running) { Send-AlertAsync 'Claude 프로그램이 꺼졌어요.' 4 }
            $script:claudeSeen = $running
        }
        # 검은 화면에서는 감시 중에 비밀번호 창도 숨기고, 누가 만지면 다시 보여 준다
        if ($script:dark) {
            $opacity = if ($script:state.Mode -eq 'watching') { 0 } else { 1 }
            if ($guardForm.Opacity -ne $opacity) { $guardForm.Opacity = $opacity }
        }
        # 사이렌 중에는 볼륨을 줄이거나 음소거해도 매초 다시 최대로 올린다
        if ($script:state.Mode -eq 'siren' -and $now -ge $script:nextVolume) {
            [Guard]::MaxVolume()
            $script:nextVolume = $now.AddSeconds(1)
        }
    })

    try {
        [Guard]::KeepAwake($true)
        # 감시하는 동안만 전원 모드를 '최고의 전력 효율성'으로 둔다(실패해도 감시는 시작)
        $powerNote = if (Enable-PowerSaver $powerFile) { '전원 모드는 최고의 전력 효율성으로 바꿨어요.' } else { '전원 모드는 바꾸지 못했어요.' }
        [Remote]::Start("$script:server/$script:control")
        $timer.Start()
        Send-AlertAsync "감시를 시작했어요. $batteryNote $powerNote $claudeNote 아래 버튼으로 조작할 수 있어요." 3
        foreach ($cover in $covers) { $cover.Show() }
        if ($covers.Count) { $null = $guardForm.ShowDialog($covers[0]) }
        else { $null = $guardForm.ShowDialog() }
    } finally {
        $timer.Stop()
        $player.Stop()
        foreach ($cover in $covers) { $cover.Dispose() }
        [Guard]::KeepAwake($false)
        $powerNote = if (-not (Test-Path $powerFile)) { "" } elseif (Restore-PowerMode $powerFile) { '전원 모드도 원래대로 돌렸어요.' } else { '전원 모드를 되돌리지 못했어요. 설정에서 바꿔 주세요.' }
        if ($useClaude) { Remove-Item $activeFile -ErrorAction SilentlyContinue }
    }
    if ($script:unlocked) {
        $batteryNote = if (Set-BatteryLimit $false) { '배터리는 다시 100%까지 충전해요.' } else { '배터리 80% 제한을 풀지 못했어요. My gram에서 꺼 주세요.' }
        $null = Send-Alert "비밀번호를 입력해 감시를 끝냈어요. 감지 횟수: $($script:state.Count). $batteryNote $powerNote" 3
    }
} catch {
    $null = [System.Windows.Forms.MessageBox]::Show("오류가 나서 감시가 중단됐습니다.`n$($_.Exception.Message)", '노트북 지킴이')
}
