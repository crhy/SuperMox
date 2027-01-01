# templates/windows11/install-apps.ps1 - installs the Rust replacements from
# templates/windows11/apps.txt. Prefers winget when present (LTSC may not ship
# it), otherwise downloads the pinned GitHub release asset and verifies its
# sha256 before installing. Idempotent; logs to C:\lean\apps.log.

$ErrorActionPreference = 'Continue'
$LogDir = 'C:\lean'
$LogFile = Join-Path $LogDir 'apps.log'
$AppsDir = Join-Path $LogDir 'apps'
if (-not (Test-Path $AppsDir)) { New-Item -ItemType Directory -Path $AppsDir -Force | Out-Null }

function Log([string]$msg) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg" | Out-File -FilePath $LogFile -Append -Encoding utf8
    Write-Output $msg
}

# name, winget id, release download url, installer file name, sha256, silent args
$Apps = @(
    @{ Name = 'WezTerm';     Winget = 'WezTerm.WezTerm';
       Url = 'https://github.com/wezterm/wezterm/releases/download/20240203-110809-5046fc22/WezTerm-20240203-110809-5046fc22-setup.exe';
       File = 'wezterm-setup.exe'; Sha256 = '35a6ec0eff7aa65e3987f14223bfb9df831eaab2964eb441ed6cad4356d252ff'; Silent = '/S' },
    @{ Name = 'Zed';         Winget = 'Zed.Zed';
       Url = 'https://github.com/zed-industries/zed/releases/download/v1.33.0/Zed-x86_64.exe';
       File = 'zed-x64.exe'; Sha256 = '24dc5959b4b39de3e547176bd09c0fb8a2705e0cc66625f56eff54d775f395d5'; Silent = '/S' },
    @{ Name = 'bottom';      Winget = 'ClementTsang.Bottom';
       Url = 'https://github.com/ClementTsang/bottom/releases/download/0.16.1/bottom_x86_64_installer.msi';
       File = 'bottom-x64.msi'; Sha256 = '76a549f7388eb1856ae19035523a2f531817ba7415397c3b6911fe0ae624cf01'; Silent = '/qn' },
    @{ Name = 'ImageViewer'; Winget = '';
       Url = 'https://github.com/dragonofmercy/image-viewer/releases/download/v2.8.0/ImageViewer-2.8.0-setup.exe';
       File = 'imageviewer-setup.exe'; Sha256 = 'd32905bfc820a11361e0e47c1a883a80df7c9afec8d81b55ca1009e106797984'; Silent = '/S' },
    @{ Name = 'OmniSearch';  Winget = '';
       Url = 'https://github.com/Eul45/omni-search/releases/download/v0.1.16/OmniSearch_0.1.16_x64-setup.exe';
       File = 'omnisearch-setup.exe'; Sha256 = '8b2fd4237ffd5c6b1b1cdc7ad15f9b3f714b3fd6ca3868046fd31a8bcf8e0500'; Silent = '/S' },
    @{ Name = 'HatchZip';    Winget = '';
       Url = 'https://github.com/xevrion/hatchzip/releases/download/v0.2.1/HatchZip-x64-setup.exe';
       File = 'hatchzip-setup.exe'; Sha256 = '6ce79d54ec28627f1e419e6c8376af2135dda219616a07475de5b6577f2811a6'; Silent = '/S' }
)

Log '=== install-apps run start ==='

$haveWinget = $false
try {
    if (Get-Command winget -ErrorAction Stop) { $haveWinget = $true }
} catch { }
Log "winget present: $haveWinget"

foreach ($app in $Apps) {
    try {
        if ($haveWinget -and $app.Winget) {
            winget install --id $app.Winget --exact --silent --accept-package-agreements --accept-source-agreements
            Log "winget installed: $($app.Name) (exit $LASTEXITCODE)"
            if ($LASTEXITCODE -eq 0) { continue }
            Log "winget failed for $($app.Name), falling back to release asset"
        }
        $dest = Join-Path $AppsDir $app.File
        if (-not (Test-Path $dest)) {
            Log "downloading $($app.Name): $($app.Url)"
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $app.Url -OutFile $dest -UseBasicParsing
        }
        $hash = (Get-FileHash -Path $dest -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne $app.Sha256) {
            Log "CHECKSUM FAIL $($app.Name): got $hash want $($app.Sha256)"
            continue
        }
        Log "checksum ok: $($app.Name)"
        if ($app.File -match '\.msi$') {
            Start-Process msiexec.exe -ArgumentList "/i `"$dest`" $($app.Silent) /norestart" -Wait
        } else {
            Start-Process $dest -ArgumentList $app.Silent -Wait
        }
        Log "installed: $($app.Name)"
    } catch {
        Log "FAIL $($app.Name): $($_.Exception.Message)"
    }
}

Log '=== install-apps run end ==='
'ok' | Out-File -FilePath (Join-Path $LogDir 'apps.done') -Encoding utf8 -Force