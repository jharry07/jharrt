# 노트북 지킴이: 화면을 잠그지 않고, 누가 마우스나 키보드를 만지면 휴대폰 알림과 사이렌으로 경고한다.
# 끄는 방법: 작은 창에 시작할 때 정한 비밀번호를 입력한다.
param(
    [int]$ArmSeconds   = 10,   # 시작 후 감시까지 대기 시간(자리를 뜰 시간)
    [int]$GraceSeconds = 10,   # 만진 뒤 사이렌까지 여유 시간(본인이 비밀번호를 입력할 시간)
    [int]$SirenSeconds = 60    # 사이렌 최대 길이
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Guard {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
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
'@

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

function Get-AlertBody([string]$Message, [int]$Priority) {
    $json = @{ topic = $script:topic; title = '노트북 지킴이'; message = $Message; priority = $Priority } | ConvertTo-Json
    return ,[Text.Encoding]::UTF8.GetBytes($json)
}

# 결과를 기다리는 전송(시험, 종료 알림)
function Send-Alert([string]$Message, [int]$Priority) {
    try {
        Invoke-RestMethod -Uri 'https://ntfy.sh/' -Method Post -ContentType 'application/json; charset=utf-8' `
            -Body (Get-AlertBody $Message $Priority) -TimeoutSec 5 | Out-Null
        return $true
    } catch { return $false }
}

# 기다리지 않는 전송(감시 중에 창과 사이렌이 멈추지 않게)
function Send-AlertAsync([string]$Message, [int]$Priority) {
    $wc = New-Object Net.WebClient
    $wc.Headers.Add('Content-Type', 'application/json; charset=utf-8')
    $null = $wc.UploadDataTaskAsync('https://ntfy.sh/', 'POST', (Get-AlertBody $Message $Priority))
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

function Add-Control($Form, [string]$Type, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Text) {
    $c = New-Object "System.Windows.Forms.$Type"
    $c.SetBounds($X, $Y, $W, $H)
    $c.Text = $Text
    $Form.Controls.Add($c)
    return $c
}

function New-Window([string]$Title, [int]$W, [int]$H) {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title
    $f.ClientSize = New-Object System.Drawing.Size($W, $H)
    $f.Font = New-Object System.Drawing.Font('Malgun Gothic', 10)
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $f.StartPosition = 'CenterScreen'
    $f.TopMost = $true
    return $f
}

try {
    # 알림 주소(주제)는 처음 실행할 때 무작위로 만들어 저장한다. 아는 사람은 누구나 볼 수 있으니 공유 금지.
    $topicFile = Join-Path $PSScriptRoot 'topic.txt'
    if (Test-Path $topicFile) {
        $script:topic = (Get-Content $topicFile -Raw).Trim()
    } else {
        $script:topic = 'guard-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
        Set-Content -Path $topicFile -Value $script:topic -Encoding ASCII
    }

    # ---- 시작 창 ----
    $setup = New-Window '노트북 지킴이' 400 275
    $null = Add-Control $setup 'Label' 15 12 370 22 '휴대폰 ntfy 앱에서 구독할 주제'
    $topicBox = Add-Control $setup 'TextBox' 15 36 370 26 $script:topic
    $topicBox.ReadOnly = $true
    $testButton = Add-Control $setup 'Button' 15 70 370 32 '휴대폰으로 시험 알림 보내기'
    $null = Add-Control $setup 'Label' 15 115 370 22 '끌 때 쓸 비밀번호 (두 번 입력)'
    $pw1 = Add-Control $setup 'TextBox' 15 139 180 26 ''
    $pw2 = Add-Control $setup 'TextBox' 205 139 180 26 ''
    $pw1.UseSystemPasswordChar = $true; $pw2.UseSystemPasswordChar = $true
    $info = Add-Control $setup 'Label' 15 175 370 40 "시작하면 $ArmSeconds 초 뒤부터 감시합니다."
    $startButton = Add-Control $setup 'Button' 15 225 370 36 '감시 시작'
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
    $setup.Dispose()

    # ---- 감시 창 ----
    $player = New-Object System.Media.SoundPlayer (New-SirenStream)
    $player.Load()
    $script:unlocked = $false
    $script:nextVolume = [datetime]::MinValue
    $script:state = @{ Mode = 'arming'; Until = (Get-Date).AddSeconds($ArmSeconds); Last = [uint32]0; Count = 0 }

    $guardForm = New-Window '노트북 지킴이' 300 110
    $guardForm.ShowInTaskbar = $false
    $status = Add-Control $guardForm 'Label' 15 12 270 40 '곧 감시를 시작합니다. 자리를 떠나세요.'
    $pwBox = Add-Control $guardForm 'TextBox' 15 62 180 26 ''
    $pwBox.UseSystemPasswordChar = $true
    $offButton = Add-Control $guardForm 'Button' 205 60 80 30 '끄기'
    $guardForm.AcceptButton = $offButton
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

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 200
    $timer.Add_Tick({
        $now = Get-Date
        $before = $script:state.Mode
        $action = Step-Guard $script:state $now ([Guard]::LastInput())
        if ($action -eq 'detected') {
            $status.Text = '움직임 감지! 비밀번호를 입력하지 않으면 사이렌이 울립니다.'
            $guardForm.Activate(); $null = $pwBox.Focus()
            Send-AlertAsync "$($now.ToString('HH:mm:ss')) 누군가 노트북을 만졌어요! ($($script:state.Count)번째)" 5
        } elseif ($action -eq 'siren') {
            $status.Text = '경고! 주인에게 알림을 보냈습니다.'
            $player.PlayLooping()
        } elseif ($action -eq 'stop') {
            $player.Stop()
        } elseif ($before -eq 'arming' -and $script:state.Mode -eq 'watching') {
            $status.Text = '감시 중입니다. 만지지 마세요.'
        }
        # 사이렌 중에는 볼륨을 줄이거나 음소거해도 매초 다시 최대로 올린다
        if ($script:state.Mode -eq 'siren' -and $now -ge $script:nextVolume) {
            [Guard]::MaxVolume()
            $script:nextVolume = $now.AddSeconds(1)
        }
    })

    try {
        [Guard]::KeepAwake($true)
        $timer.Start()
        $null = $guardForm.ShowDialog()
    } finally {
        $timer.Stop()
        $player.Stop()
        [Guard]::KeepAwake($false)
    }
    if ($script:unlocked) { $null = Send-Alert "비밀번호를 입력해 감시를 끝냈어요. 감지 횟수: $($script:state.Count)" 3 }
} catch {
    $null = [System.Windows.Forms.MessageBox]::Show("오류가 나서 감시가 중단됐습니다.`n$($_.Exception.Message)", '노트북 지킴이')
}
