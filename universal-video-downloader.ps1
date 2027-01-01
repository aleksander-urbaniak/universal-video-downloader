#requires -Version 5.1
# Universal Video Downloader
# - Modern WPF UI
# - Dark/Light theme toggle
# - Integrated Color Log with Copy/Clear support
# - Status Bar with Progress, Speed, and Size
# - Engine: yt-dlp (Auto-install/Auto-remove) + TikWM/Cobalt APIs

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Net.Http

$version = "v1.2.1"
$moduleRoot = Join-Path $PSScriptRoot "src"

. (Join-Path $moduleRoot "Utilities.ps1")
. (Join-Path $moduleRoot "Logging.ps1")
. (Join-Path $moduleRoot "Downloaders.ps1")

$xamlPath = Join-Path $moduleRoot "MainWindow.xaml"
if (-not (Test-Path $xamlPath)) {
    Write-Error "XAML file missing at $xamlPath"
    exit 1
}

[xml]$xaml = Get-Content -Path $xamlPath -Raw
$reader = New-Object System.Xml.XmlNodeReader $xaml
try {
    $window = [Windows.Markup.XamlReader]::Load($reader)
}
catch {
    Write-Error "Error parsing XAML: $($_.Exception.Message)"
    exit 1
}

$btnTheme    = $window.FindName("ThemeToggleBtn")
$inputUrl    = $window.FindName("InputUrl")
$inputPath   = $window.FindName("InputPath")
$btnBrowse   = $window.FindName("BtnBrowse")
$btnBatch    = $window.FindName("BtnBatch")
$txtBatch    = $window.FindName("TxtBatch")
if ($null -eq $btnBatch -or $null -eq $txtBatch) { throw "Batch controls missing from MainWindow.xaml. Extract the entire ZIP into a new folder." }
$btnDownload = $window.FindName("BtnDownload")
$btnStop     = $window.FindName("BtnStop")
$txtStatus   = $window.FindName("TxtStatus")
$txtProgress = $window.FindName("TxtProgressDetails")
$prgBar      = $window.FindName("PrgBar")
$txtVersion  = $window.FindName("TxtVersion")

$logPanel    = $window.FindName("LogPanel")
$logScroll   = $window.FindName("LogScroll")
$btnCopyLog  = $window.FindName("BtnCopyLog")
$btnClearLog = $window.FindName("BtnClearLog")

# New UI Controls
$chkAudioOnly     = $window.FindName("ChkAudioOnly")
$comboRes         = $window.FindName("ComboResolution")
$comboAudioFormat = $window.FindName("ComboAudioFormat")

$script:settingsDir = Join-Path $env:APPDATA 'UniversalVideoDownloader'
$script:settingsFile = Join-Path $script:settingsDir 'settings.json'
$script:settings = @{ SaveDirectory = ''; Theme = '' }
try {
    if (Test-Path -LiteralPath $script:settingsFile) {
        $saved = Get-Content -LiteralPath $script:settingsFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($saved.SaveDirectory -is [string]) { $script:settings.SaveDirectory = $saved.SaveDirectory }
        if ($saved.Theme -in @('Dark','Light')) { $script:settings.Theme = $saved.Theme }
    }
} catch { Write-Warning "Unable to read preferences: $($_.Exception.Message)" }
function Save-Preferences {
    try {
        if (-not (Test-Path -LiteralPath $script:settingsDir)) { New-Item -Path $script:settingsDir -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $tmp = Join-Path $script:settingsDir 'settings.tmp'
        [System.IO.File]::WriteAllText($tmp, ($script:settings | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $script:settingsFile -Force -ErrorAction Stop
    } catch { Write-Warning "Unable to save preferences: $($_.Exception.Message)" }
}
$desktop = [Environment]::GetFolderPath('Desktop')
$inputPath.Text = $(if ($script:settings.SaveDirectory -and (Test-Path -LiteralPath $script:settings.SaveDirectory -PathType Container)) { $script:settings.SaveDirectory } else { $desktop })
if ($txtVersion) { $txtVersion.Text = $version }

Initialize-Logging -LogPanel $logPanel -LogScroll $logScroll

# --- UI LOGIC EVENTS ---

$updateUiState = {
    $url = $inputUrl.Text
    $isAudio = $chkAudioOnly.IsChecked
    
    # Simple regex for YouTube domain
    $isYoutube = $url -match 'https?://(www\.)?(youtube\.com|youtu\.be)'

    # Resolution Visibility: Show only if YouTube AND Not Audio Only
    if ($isYoutube -and -not $isAudio) {
        $comboRes.Visibility = "Visible"
    } else {
        $comboRes.Visibility = "Collapsed"
    }

    # Audio Format Enable/Disable
    $comboAudioFormat.IsEnabled = $isAudio
}

$inputUrl.Add_TextChanged($updateUiState)
$chkAudioOnly.Add_Click($updateUiState)

# -----------------------

function Set-AppTheme {
    param([bool]$Dark)
    $global:isDarkMode = $Dark
    if ($Dark) {
        $window.Resources['BgBrush'] = Get-Brush '#111827'
        $window.Resources['CardBrush'] = Get-Brush '#1F2937'
        $window.Resources['TextBrush'] = Get-Brush '#F9FAFB'
        $window.Resources['SubTextBrush'] = Get-Brush '#9CA3AF'
        $window.Resources['BorderBrush'] = Get-Brush '#374151'
        $window.Resources['InputBgBrush'] = Get-Brush '#374151'
        $btnTheme.Content = 'Switch to Light Mode'
    } else {
        $window.Resources['BgBrush'] = Get-Brush '#F3F4F6'
        $window.Resources['CardBrush'] = Get-Brush '#FFFFFF'
        $window.Resources['TextBrush'] = Get-Brush '#1F2937'
        $window.Resources['SubTextBrush'] = Get-Brush '#6B7280'
        $window.Resources['BorderBrush'] = Get-Brush '#E5E7EB'
        $window.Resources['InputBgBrush'] = Get-Brush '#FFFFFF'
        $btnTheme.Content = 'Switch to Dark Mode'
    }
}
$startDark = $true
if ($script:settings.Theme -eq 'Light') { $startDark = $false }
elseif ($script:settings.Theme -ne 'Dark') {
    try {
        $windowsLight = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop
        $startDark = ([int]$windowsLight -eq 0)
    } catch { $startDark = $true }
}
Set-AppTheme -Dark $startDark
$btnTheme.Add_Click({
    Set-AppTheme -Dark (-not $global:isDarkMode)
    $script:settings.Theme = $(if ($global:isDarkMode) { 'Dark' } else { 'Light' })
    Save-Preferences
    Add-Log "Theme: $($script:settings.Theme)"
})

$btnCopyLog.Add_Click({
    try {
        Copy-LogBuffer
        $txtStatus.Text = "Log copied"
        Add-Log "Log copied to clipboard."
    }
    catch {
        $txtStatus.Text = "Copy failed"
    }
})

$btnClearLog.Add_Click({
    Clear-LogBuffer
    $txtStatus.Text = "Log cleared"
})

$btnBrowse.Add_Click({
    $folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $folderDialog.Description = "Select a folder to save the video"
    $folderDialog.ShowNewFolderButton = $true

    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $inputPath.Text = $folderDialog.SelectedPath
        $script:settings.SaveDirectory = $inputPath.Text
        Save-Preferences
        Add-Log "Save path updated: $($inputPath.Text)"
    }
})

$script:batchFile = $null
$btnBatch.Add_Click({
    $picker = New-Object System.Windows.Forms.OpenFileDialog
    $picker.Filter = 'URL lists (*.txt)|*.txt|All files (*.*)|*.*'
    if ($picker.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:batchFile = $picker.FileName
        $txtBatch.Text = $picker.FileName
        Add-Log "Batch file: $($picker.FileName)"
    }
})
$btnStop.Add_Click({
    Request-Cancellation
    $txtStatus.Text = "Stopping..."
    $btnStop.IsEnabled = $false
    Add-Log "Stopping download..."
})

function Invoke-OneDownload {
    param([string]$RawUrl,[string]$SaveDir,[bool]$AudioOnly,[string]$Resolution,[string]$AudioFormat)
    Check-Cancellation
    $uri = Normalize-Url $RawUrl
    if ($uri.Scheme -notin @('http','https')) { throw 'Only HTTP/HTTPS supported.' }
    $hostName = $uri.Host.ToLowerInvariant()
    if ($hostName -match '(^|\.)(youtube\.com|youtu\.be|instagram\.com|facebook\.com|fb\.watch)$') {
        $res = 'Best'
        if ($hostName -match '(^|\.)(youtube\.com|youtu\.be)$' -and -not $AudioOnly) { $res = $Resolution }
        Download-Native-YtDlp -Url $uri.AbsoluteUri -SaveDir $SaveDir -ProgressBar $prgBar -StatusBlock $txtStatus -ProgressDetails $txtProgress -AudioOnly $AudioOnly -Resolution $res -AudioFormat $AudioFormat
    } else {
        if ($hostName -match '(^|\.)tiktok\.com$') { $data = Download-TikTok -Url $uri.AbsoluteUri -AudioOnly $AudioOnly }
        else { $data = Download-DirectMedia -Uri $uri }
        if (-not $data -or -not $data.url -or -not $data.fileName) { throw 'No media URL returned.' }
        $target = Join-Path $SaveDir (Clean-FileName $data.fileName)
        Download-File-WithProgress -Url $data.url -Path $target -Headers $data.headers -LogName 'File' -ProgressBar $prgBar -StatusBlock $txtStatus -ProgressDetails $txtProgress
    }
}
$btnDownload.Add_Click({
    $saveDir = $inputPath.Text
    if (-not (Test-Path -LiteralPath $saveDir -PathType Container)) { Show-Err 'Save directory does not exist.'; return }
    $urls = @()
    if ($script:batchFile) {
        try { $urls = @(Get-Content -LiteralPath $script:batchFile -ErrorAction Stop | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }) }
        catch { Show-Err "Cannot read URL list: $($_.Exception.Message)"; return }
    } elseif (-not [string]::IsNullOrWhiteSpace($inputUrl.Text)) { $urls = @($inputUrl.Text.Trim()) }
    if ($urls.Count -eq 0) { Show-Err 'Enter a URL or load a nonempty text file.'; return }
    $audio = ($chkAudioOnly.IsChecked -eq $true)
    $resolution = $comboRes.Text
    $format = $comboAudioFormat.Text
    $btnDownload.IsEnabled = $false; $btnBatch.IsEnabled = $false; $btnStop.IsEnabled = $true
    $btnDownload.Content = 'Processing...'
    Reset-Cancellation
    $results = New-Object System.Collections.Generic.List[object]
    $success = 0; $failed = 0; $stopped = $false
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
    $report = Join-Path $saveDir "download_results_$stamp.csv"
    $retry = Join-Path $saveDir "failed_urls_$stamp.txt"
    try {
        for ($i=0; $i -lt $urls.Count; $i++) {
            if ($script:cancelRequest) { $stopped = $true; break }
            $url = $urls[$i]
            $txtStatus.Text = "Item $($i+1) of $($urls.Count)"
            Add-Log "Starting: $url"
            [System.Windows.Forms.Application]::DoEvents()
            try {
                Invoke-OneDownload -RawUrl $url -SaveDir $saveDir -AudioOnly $audio -Resolution $resolution -AudioFormat $format
                $success++
                $results.Add([pscustomobject]@{Timestamp=(Get-Date).ToString('o');URL=$url;Status='Success';Error=''})
                Add-Log "Success: $url"
            } catch {
                if ($script:cancelRequest -or $_.Exception.Message -eq 'Download cancelled.') {
                    $stopped = $true
                    $results.Add([pscustomobject]@{Timestamp=(Get-Date).ToString('o');URL=$url;Status='Cancelled';Error=$_.Exception.Message})
                    Add-Log "Cancelled: $url"
                    break
                }
                $failed++
                $results.Add([pscustomobject]@{Timestamp=(Get-Date).ToString('o');URL=$url;Status='Failed';Error=$_.Exception.Message})
                Add-Log "Failed: $url - $($_.Exception.Message)"
            } finally { $prgBar.IsIndeterminate = $false; $prgBar.Value = 0; $txtProgress.Text = '' }
        }
    } finally {
        try {
            if ($results.Count -gt 0) { $results | Export-Csv -LiteralPath $report -NoTypeInformation -Encoding UTF8 }
            else { '"Timestamp","URL","Status","Error"' | Set-Content -LiteralPath $report -Encoding UTF8 }
            $failedUrls = @($results | Where-Object { $_.Status -eq 'Failed' } | ForEach-Object { $_.URL })
            [System.IO.File]::WriteAllLines($retry,[string[]]$failedUrls,(New-Object System.Text.UTF8Encoding($false)))
            Add-Log "Report: $report"
            Add-Log "Retry list: $retry"
        } catch { Add-Log "Error saving reports: $($_.Exception.Message)" }
        $txtStatus.Text = $(if ($stopped) { 'Stopped' } else { 'Ready' })
        $btnDownload.IsEnabled = $true; $btnBatch.IsEnabled = $true; $btnStop.IsEnabled = $false
        $btnDownload.Content = 'Download'; $prgBar.IsIndeterminate = $false; $prgBar.Value = 0
        Show-Info "Success: $success`nFailed: $failed`nCancelled/not processed: $($urls.Count-$success-$failed)`n`nReport: $report`nRetry list: $retry" $(if ($stopped) {'Session stopped'} else {'Session complete'})
    }
})

Add-Log "Ready. Paste a link. (TikTok/Youtube/Instagram/Facebook auto-install engine)."

try {
    $null = $window.ShowDialog()
}
finally {
    if (Test-Path -LiteralPath $inputPath.Text -PathType Container) {
        $script:settings.SaveDirectory = $inputPath.Text
        Save-Preferences
    }
    Cleanup-Environment
}