# 노트북을 만진 순간 웹캠으로 사진을 찍어 휴대폰으로 보내고, 보낸 사진은 노트북에서 지운다.
# guard.ps1이 따로 띄워서 감시와 사이렌은 멈추지 않는다.
param([string]$Topic, [int]$Count = 3, [string]$Server = 'https://ntfy.sh')

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# 윈도우 비동기 작업이 끝날 때까지 기다린다.
function Wait-WinRT($Operation, [Type]$ResultType) {
    $kind = if ($ResultType) { 'IAsyncOperation`1' } else { 'IAsyncAction' }
    $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq $kind
    } | Select-Object -First 1
    if ($ResultType) { $method = $method.MakeGenericMethod($ResultType) }
    $task = $method.Invoke($null, @($Operation))
    if (-not $task.Wait(15000)) { throw '카메라가 응답하지 않습니다.' }
    if ($ResultType) { return $task.Result }
}

function Send-Result([string]$Message, [string]$File) {
    $url = "$Server/${Topic}?message=" + [Uri]::EscapeDataString($Message) +
        '&title=' + [Uri]::EscapeDataString('노트북 지킴이')
    $body = New-Object byte[] 0
    if ($File) {
        $url += '&filename=photo.jpg'
        $body = [IO.File]::ReadAllBytes($File)
    }
    $wc = New-Object Net.WebClient
    $null = $wc.UploadData($url, 'PUT', $body)
}

# 전송에 성공한 사진만 지운다. 인터넷이 끊겨 못 보낸 사진은 가장 최근 $Count장만 남긴다.
function Send-Photos([string[]]$Files, [string]$Folder) {
    $n = 0
    foreach ($f in $Files) {
        $n++
        try {
            Send-Result "만진 사람 사진 $n/$($Files.Count)" $f
            Remove-Item -LiteralPath $f
        } catch { }
    }
    Get-ChildItem -LiteralPath $Folder -Filter '*.jpg' |
        Where-Object { $_.Name -match '^\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d_' } |
        Sort-Object Name -Descending | Select-Object -Skip $Count | Remove-Item
}

$camera = $null; $photos = @(); $problem = ''
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Capture.MediaCapture, Windows.Media.Capture, ContentType = WindowsRuntime]
    $null = [Windows.Media.MediaProperties.ImageEncodingProperties, Windows.Media.MediaProperties, ContentType = WindowsRuntime]
    $null = [Windows.Storage.StorageFolder, Windows.Storage, ContentType = WindowsRuntime]
    $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]

    # OneDrive에 올라가지 않게 바탕화면이나 사진 폴더 대신 사용자 폴더에 둔다
    $folder = Join-Path $env:USERPROFILE 'laptop-guard-photos'
    $null = New-Item -ItemType Directory -Path $folder -Force

    $camera = New-Object Windows.Media.Capture.MediaCapture
    $settings = New-Object Windows.Media.Capture.MediaCaptureInitializationSettings
    $settings.StreamingCaptureMode = [Windows.Media.Capture.StreamingCaptureMode]::Video   # 소리는 녹음하지 않는다
    Wait-WinRT $camera.InitializeAsync($settings)

    $store = Wait-WinRT ([Windows.Storage.StorageFolder]::GetFolderFromPathAsync($folder)) ([Windows.Storage.StorageFolder])
    $jpeg = [Windows.Media.MediaProperties.ImageEncodingProperties]::CreateJpeg()
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    for ($i = 1; $i -le $Count; $i++) {
        $file = Wait-WinRT ($store.CreateFileAsync("${stamp}_$i.jpg", [Windows.Storage.CreationCollisionOption]::GenerateUniqueName)) ([Windows.Storage.StorageFile])
        Wait-WinRT $camera.CapturePhotoToStorageFileAsync($jpeg, $file)
        $photos += $file.Path
        Start-Sleep -Milliseconds 1000
    }
} catch {
    $problem = $_.Exception.GetBaseException().Message
} finally {
    if ($camera) { $camera.Dispose() }
}

try {
    if ($photos) { Send-Photos $photos $folder }
    else { Send-Result "사진을 찍지 못했어요. $problem" }
} catch { }
