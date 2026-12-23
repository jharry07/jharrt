# 감시하는 동안만 윈도우 전원 모드를 '최고의 전력 효율성'으로 바꾸고, 끝나면 원래 모드로 돌린다.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PowerMode {
    // 윈도우 11: 설정 앱의 전원 모드(전원 연결 시 / 배터리 사용 시)
    [DllImport("powrprof.dll")] static extern uint PowerGetUserConfiguredACPowerMode(out Guid mode);
    [DllImport("powrprof.dll")] static extern uint PowerGetUserConfiguredDCPowerMode(out Guid mode);
    [DllImport("powrprof.dll")] static extern uint PowerSetUserConfiguredACPowerMode(ref Guid mode);
    [DllImport("powrprof.dll")] static extern uint PowerSetUserConfiguredDCPowerMode(ref Guid mode);
    // 위 함수가 없는 윈도우: 지금 쓰는 전원의 모드만
    [DllImport("powrprof.dll")] static extern uint PowerGetEffectiveOverlayScheme(out Guid mode);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveOverlayScheme(Guid mode);

    static void Check(uint code) { if (code != 0) throw new Exception("power mode error " + code); }

    // "전원 연결 시;배터리 사용 시" 또는 "현재 모드"
    public static string Get() {
        Guid ac, dc;
        try {
            Check(PowerGetUserConfiguredACPowerMode(out ac));
            Check(PowerGetUserConfiguredDCPowerMode(out dc));
            return ac + ";" + dc;
        } catch (EntryPointNotFoundException) {
            Check(PowerGetEffectiveOverlayScheme(out ac));
            return ac.ToString();
        }
    }
    public static void Set(string modes) {
        string[] m = modes.Split(';');
        Guid first = new Guid(m[0]);
        if (m.Length == 1) { Check(PowerSetActiveOverlayScheme(first)); return; }
        Guid second = new Guid(m[1]);
        Check(PowerSetUserConfiguredACPowerMode(ref first));
        Check(PowerSetUserConfiguredDCPowerMode(ref second));
    }
}
'@

function Get-PowerModes { return [PowerMode]::Get() }
function Set-PowerModes([string]$Modes) { [PowerMode]::Set($Modes) }

# 원래 모드를 파일에 적어 둔다. 강제 종료로 못 돌렸으면 다음에 끌 때 그 값으로 돌린다.
function Enable-PowerSaver([string]$StateFile) {
    $best = '961cc777-2547-4f9d-8174-7d86181b8a7a'
    try {
        $now = Get-PowerModes
        if (-not (Test-Path $StateFile)) { Set-Content -Path $StateFile -Value $now -Encoding ASCII -ErrorAction Stop }
        $target = if ($now.Contains(';')) { "$best;$best" } else { $best }
        Set-PowerModes $target
        return (Get-PowerModes) -eq $target
    } catch { return $false }
}

function Restore-PowerMode([string]$StateFile) {
    try {
        if (-not (Test-Path $StateFile)) { return $true }
        $saved = (Get-Content $StateFile -Raw).Trim()
        Set-PowerModes $saved
        if ((Get-PowerModes) -ne $saved) { return $false }
        Remove-Item $StateFile
        return $true
    } catch { return $false }
}
