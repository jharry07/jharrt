# 노트북 지킴이: 잠긴 노트북을 누가 만지면 휴대폰 알림을 보내고 사이렌을 울린다.
# 끄는 방법: 평소처럼 비밀번호/PIN/지문으로 잠금을 풀면 자동 종료.
param(
    [int]$GraceSeconds = 8,    # 만진 뒤 사이렌까지 여유 시간(본인이 잠금을 풀 시간)
    [int]$SirenSeconds = 60,   # 사이렌 최대 길이
    [int]$ArmSeconds   = 5     # 잠근 뒤 감시 시작까지 대기 시간
)

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Guard {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("user32.dll")] static extern bool LockWorkStation();
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);
    [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode)]
    static extern bool WTSQuerySessionInformationW(IntPtr server, int session, int cls, out IntPtr buf, out int len);
    [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);

    public static uint LastInput() {
        LASTINPUTINFO i = new LASTINPUTINFO();
        i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref i)) throw new Exception("GetLastInputInfo failed");
        return i.dwTime;
    }
    // WTSSessionInfoEx(25), 현재 세션(-1). SessionFlags: 0 = 잠김, 1 = 풀림
    public static bool IsLocked() {
        IntPtr buf; int len;
        if (!WTSQuerySessionInformationW(IntPtr.Zero, -1, 25, out buf, out len))
            throw new Exception("WTSQuerySessionInformation failed");
        try { return Marshal.ReadInt32(buf, 16) == 0; }
        finally { WTSFreeMemory(buf); }
    }
    public static bool Lock() { return LockWorkStation(); }
    public static void KeepAwake(bool on) {
        // ES_CONTINUOUS | ES_SYSTEM_REQUIRED
        SetThreadExecutionState(on ? 0x80000001u : 0x80000000u);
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

function Send-Alert([string]$Message, [int]$Priority) {
    $json = @{ topic = $topic; title = '노트북 지킴이'; message = $Message; priority = $Priority } | ConvertTo-Json
    try {
        Invoke-RestMethod -Uri 'https://ntfy.sh/' -Method Post -ContentType 'application/json; charset=utf-8' `
            -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 5 | Out-Null
        return $true
    } catch {
        Write-Host "휴대폰 알림 전송 실패: $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

# 알림 주소(토픽)는 처음 실행할 때 무작위로 만들어 저장한다. 아는 사람은 누구나 볼 수 있으니 공유 금지.
$topicFile = Join-Path $PSScriptRoot 'topic.txt'
if (Test-Path $topicFile) {
    $topic = (Get-Content $topicFile -Raw).Trim()
} else {
    $topic = 'guard-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
    Set-Content -Path $topicFile -Value $topic -Encoding ASCII
}

Write-Host "휴대폰 ntfy 앱에서 구독할 주제(topic): $topic" -ForegroundColor Cyan
if (Send-Alert '감시를 시작합니다. 이 알림이 보이면 연결된 거예요.' 3) {
    Write-Host '시험 알림을 보냈습니다. 휴대폰에 왔는지 확인하세요.'
}
$null = Read-Host '확인했으면 Enter를 누르세요. 소리가 최대로 커지고 화면이 잠깁니다 (취소: Ctrl+C)'

$player = New-Object Media.SoundPlayer (New-SirenStream)
$player.Load()
$count = 0
try {
    [Guard]::KeepAwake($true)
    [Guard]::MaxVolume()
    if (-not [Guard]::Lock()) { throw '화면을 잠그지 못했습니다.' }
    $deadline = (Get-Date).AddSeconds(15)
    while (-not [Guard]::IsLocked()) {
        if ((Get-Date) -gt $deadline) { throw '화면 잠금이 확인되지 않아 감시를 중단합니다.' }
        Start-Sleep -Milliseconds 200
    }
    Start-Sleep -Seconds $ArmSeconds
    $last = [Guard]::LastInput()

    while ([Guard]::IsLocked()) {
        Start-Sleep -Milliseconds 200
        if ([Guard]::LastInput() -eq $last) { continue }

        $graceEnd = (Get-Date).AddSeconds($GraceSeconds)
        $count++
        $time = Get-Date -Format 'HH:mm:ss'
        Write-Host "[$time] 움직임 감지" -ForegroundColor Red
        $null = Send-Alert "$time 누군가 노트북을 만졌어요! (${count}번째)" 5
        while ([Guard]::IsLocked() -and (Get-Date) -lt $graceEnd) { Start-Sleep -Milliseconds 200 }

        if ([Guard]::IsLocked()) {
            $player.PlayLooping()
            $sirenEnd = (Get-Date).AddSeconds($SirenSeconds)
            while ([Guard]::IsLocked() -and (Get-Date) -lt $sirenEnd) { Start-Sleep -Milliseconds 200 }
            $player.Stop()
        }
        $last = [Guard]::LastInput()
    }
    $null = Send-Alert '잠금이 풀려서 감시를 끝냈어요. 본인이 아니라면 확인하세요!' 4
    Write-Host "감시 종료. 감지 횟수: $count (방금 본인이 잠금을 푼 것도 포함될 수 있음)" -ForegroundColor Green
} finally {
    $player.Stop()
    [Guard]::KeepAwake($false)
}
