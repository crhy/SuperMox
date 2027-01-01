# templates/windows11/debloat.ps1 - SuperMox lean Windows 11 debloat.
# Idempotent: safe to run on every first logon. Everything is logged to
# C:\lean\debloat.log. Approach based on Raphire/Win11Debloat (MIT) and
# ChrisTitusTech/winutil (MIT); see THIRD_PARTY.md.
# Windows Update is deliberately left alone (wuauserv stays automatic, security
# updates on). The Store servicing stack is kept when present: removing it
# breaks Windows servicing/updates (decision documented in THIRD_PARTY.md).

$ErrorActionPreference = 'Continue'
$LogDir = 'C:\lean'
$LogFile = Join-Path $LogDir 'debloat.log'
if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }

function Log([string]$msg) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg" | Out-File -FilePath $LogFile -Append -Encoding utf8
    Write-Output $msg
}

function Set-Reg($path, $name, $value, $type = 'Dword') {
    try {
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
        New-ItemProperty -Path $path -Name $name -Value $value -PropertyType $type -Force | Out-Null
        Log "reg ok: $path\$name = $value"
    } catch { Log "reg FAIL: $path\$name : $($_.Exception.Message)" }
}

function Stop-ServiceIfPresent($name) {
    try {
        $svc = Get-Service -Name $name -ErrorAction Stop
        if ($svc.Status -ne 'Stopped') { Stop-Service -Name $name -Force -ErrorAction SilentlyContinue }
        Set-Service -Name $name -StartupType Disabled
        Log "service disabled: $name"
    } catch { Log "service absent or failed: $name : $($_.Exception.Message)" }
}

function Disable-TasksUnder($folder) {
    try {
        $tasks = Get-ScheduledTask -TaskPath $folder -ErrorAction Stop
        foreach ($t in $tasks) {
            try {
                Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction Stop | Out-Null
                Log "task disabled: $($t.TaskPath)$($t.TaskName)"
            } catch { Log "task skip: $($t.TaskPath)$($t.TaskName) : $($_.Exception.Message)" }
        }
        if (-not $tasks) { Log "no tasks under $folder" }
    } catch { Log "task folder absent: $folder : $($_.Exception.Message)" }
}

Log '=== debloat run start ==='

# --- Telemetry and diagnostics: services ---
Stop-ServiceIfPresent 'DiagTrack'            # Connected User Experiences and Telemetry
Stop-ServiceIfPresent 'dmwappushservice'     # Push message routing / WAP push

# --- Telemetry and diagnostics: policies (idempotent re-application) ---
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowedUploads' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications' 1

# --- Scheduled tasks: Application Experience, CEIP, Feedback ---
Disable-TasksUnder '\Microsoft\Windows\Application Experience\'
Disable-TasksUnder '\Microsoft\Windows\Customer Experience Improvement Program\'
Disable-TasksUnder '\Microsoft\Windows\Feedback\'

# --- Advertising ID ---
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1

# --- Tips, suggestions, "fun facts", Start/lock-screen ads ---
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-310093Enabled' 0      # suggestions in Start
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338388Enabled' 0      # fun facts, tips
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-3536983756Enabled' 0  # lock screen tips
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338387Enabled' 0      # suggested apps
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SilentInstalledAppsEnabled' 0
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackProgs' 0
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_PowerButtonShutdown' 1

# --- Bing in Start search ---
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' 'BingEnabled' 0
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' 'SearchInLocalAppsOnly' 1

# --- Copilot, Recall, Widgets, consumer features ---
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataCollection' 1
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableRecall' 1
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsWgt' 'DisableWidgetService' 1
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
Set-Reg 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'PreInstalledAppsEnabled' 0

# --- Edge first-run / background ---
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'HideFirstRunExperience' 1
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'SyncDisabled' 1

# --- Remove remaining stock apps (provisioned and installed) ---
$AppPatterns = @(
    '*Xbox*',
    'Microsoft.BingWeather', 'Microsoft.BingNews', 'Microsoft.BingSports', 'Microsoft.BingFinance',
    'Microsoft.GetHelp', 'Microsoft.Getstarted', 'Microsoft.Tips',
    'Microsoft.549981C3F5F10',        # Cortana
    'Microsoft.WindowsCortana',
    'Microsoft.WindowsFeedbackHub',
    'Microsoft.ZuneMusic', 'Microsoft.ZuneVideo',
    'Microsoft.MicrosoftSolitaireCollection',
    'Microsoft.MinecraftUWP', 'Microsoft.MinecraftEducationEdition',
    'Microsoft.Pepper', 'Microsoft.Advertising',
    'Microsoft.Windows.DevHome', 'MicrosoftCorporationII.QuickAssist',
    'Microsoft.Windows.ParentalControls', 'Microsoft.Windows.CloudExperienceHost'
)
foreach ($pattern in $AppPatterns) {
    try {
        $prov = Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object { $_.DisplayName -like $pattern }
        foreach ($p in $prov) {
            Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction SilentlyContinue | Out-Null
            Log "provisioned app removed: $($p.DisplayName)"
        }
        $inst = Get-AppxPackage -AllUsers -ErrorAction Stop | Where-Object { $_.Name -like $pattern }
        foreach ($p in $inst) {
            Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction SilentlyContinue
            Log "installed app removed: $($p.Name)"
        }
    } catch { Log "app pass failed for $pattern : $($_.Exception.Message)" }
}

# Store servicing stack: KEPT on purpose. If a Windows Store servicing stack
# package is present it stays, because removing it breaks Windows servicing and
# updates. LTSC 2024 ships no Store apps, so this is usually a no-op.
try {
    $store = Get-AppxPackage -AllUsers -Name 'Microsoft.WindowsStore' -ErrorAction Stop
    if ($store) { Log 'Windows Store servicing stack present: keeping it (removing it breaks servicing/updates)' }
    else { Log 'no Windows Store servicing stack present' }
} catch { Log 'store check: none' }

# --- Windows Update: left working on purpose ---
try {
    Set-Service -Name 'wuauserv' -StartupType Automatic -ErrorAction SilentlyContinue
    Log 'wuauserv: automatic (security updates stay on)'
} catch { Log 'wuauserv check failed' }

Log '=== debloat run end ==='
'ok' | Out-File -FilePath (Join-Path $LogDir 'debloat.done') -Encoding utf8 -Force