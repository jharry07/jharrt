# My gram 앱의 '배터리 수명 연장'을 바꾼다. $true = 80%까지만 충전, $false = 사용 안 함(100%까지).
# 마우스나 키보드 입력을 쓰지 않아서 감시에 걸리지 않는다. 성공하면 $true 를 돌려준다.
function Set-BatteryLimit([bool]$On, [int]$TimeoutSeconds = 25) {
    $window = $null; $openedHere = $false
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $element = [System.Windows.Automation.AutomationElement]
        $scope = [System.Windows.Automation.TreeScope]
        $select = [System.Windows.Automation.SelectionItemPattern]::Pattern
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)

        $findWindow = {
            foreach ($p in @(Get-Process LGgramAssistant -ErrorAction SilentlyContinue)) {
                $byPid = New-Object System.Windows.Automation.PropertyCondition($element::ProcessIdProperty, $p.Id)
                $w = $element::RootElement.FindFirst($scope::Children, $byPid)
                if ($w) { return $w }
            }
        }
        $findItem = {
            param($id)
            $byId = New-Object System.Windows.Automation.PropertyCondition($element::AutomationIdProperty, $id)
            while ((Get-Date) -lt $deadline) {
                $e = $window.FindFirst($scope::Descendants, $byId)
                if ($e) { return $e }
                Start-Sleep -Milliseconds 300
            }
            throw "not found: $id"
        }

        $window = & $findWindow
        if (-not $window) {
            $openedHere = $true
            Start-Process (Join-Path ${env:ProgramFiles(x86)} 'LG Software\My gram\LGgramAssistant.exe')
            while (-not $window -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 300
                $window = & $findWindow
            }
            if (-not $window) { throw 'My gram window not found' }
        }
        foreach ($id in 'MainMenu1_PCControl', 'TabItem_Power') {
            (& $findItem $id).GetCurrentPattern($select).Select()
        }
        $target = if ($On) { 'RadioButton_BatteryLifeSpan_ON' } else { 'RadioButton_BatteryLifeSpan_OFF' }
        $radio = & $findItem $target
        if (-not $radio.GetCurrentPattern($select).Current.IsSelected) {
            $radio.GetCurrentPattern($select).Select()
            Start-Sleep -Milliseconds 1500   # 앱이 설정을 저장할 시간
        }
        return [bool](& $findItem $target).GetCurrentPattern($select).Current.IsSelected
    } catch {
        return $false
    } finally {
        # 원래 열려 있던 창은 그대로 둔다
        if ($openedHere -and $window) {
            try { $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close() } catch { }
        }
    }
}
