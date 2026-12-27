# Tailscale + TailRemote unattended setup. Safe to re-run: finished steps are skipped.
# Started without administrator rights, the script hands over to a hidden elevated copy of itself and exits at once;
# the elevated copy writes %TEMP%\ts_setup.log and shows one message box with the result.
param([string]$Log)

$ErrorActionPreference = 'Stop'
$adm = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $adm.IsInRole('Administrators')) {
    $Log = Join-Path $env:TEMP 'ts_setup.log'
    Remove-Item $Log -ErrorAction SilentlyContinue
    $cmd = "& '$PSCommandPath' -Log '$Log'"
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    try {
        Start-Process $conhost -Verb RunAs -WindowStyle Hidden -ArgumentList ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "' + $cmd + '"') | Out-Null
    } catch {
        (New-Object -ComObject WScript.Shell).Popup("Setup was not started (no administrator approval):`n$($_.Exception.Message)", 0, 'Tailscale + TailRemote setup', 48) | Out-Null
    }
    exit
}

function Say($m) { Add-Content -Path $Log -Value $m -Encoding UTF8 }
$code = 0
try {
    $Dir = "$env:PUBLIC\Downloads"
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $ProgressPreference = 'SilentlyContinue'
    $tsKey = 'tskey-auth-ktgdbXj6fH11CNTRL-kRHadmcf8UCuQtLEw2WYUCUGK31feRwc'
    $ts = "$env:ProgramFiles\Tailscale\tailscale.exe"

    Say '[1/2] Tailscale'
    if (-not (Test-Path $ts)) {
        Say '      downloading + installing'
        Invoke-WebRequest 'https://dl.tailscale.com/stable/tailscale-setup-1.106.6-amd64.msi' -OutFile "$Dir\tailscale.msi" -UseBasicParsing
        $sig = Get-AuthenticodeSignature "$Dir\tailscale.msi"
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Tailscale Inc') { throw "bad tailscale.msi signature: $($sig.Status) $($sig.SignerCertificate.Subject)" }
        $MsiLog = "$Dir\tailscale-install-$(Get-Date -f HHmmss).log"
        $p = Start-Process msiexec.exe -Wait -PassThru -ArgumentList "/i `"$Dir\tailscale.msi`" /qn /norestart /l*v `"$MsiLog`""
        if ($p.ExitCode -notin 0,3010) { throw "msiexec exit code $($p.ExitCode), see $MsiLog" }
    }
    if ((Get-Service Tailscale).Status -ne 'Running') { Start-Service Tailscale }
    $state = $null
    for ($i = 0; $i -lt 20 -and -not $state; $i++) {
        try { $state = (& $ts status --json 2>$null | Out-String | ConvertFrom-Json).BackendState } catch { Start-Sleep 1 }
    }
    if ($state -ne 'Running') {
        & $ts up --auth-key=$tsKey --unattended=true
        if ($LASTEXITCODE -ne 0) { throw "tailscale up exit code $LASTEXITCODE" }
    }
    Say "      ok, node ip: $((& $ts ip) -join ' ')"

    Say '[2/2] TailRemote'
    $trDir = "$env:ProgramFiles\TailRemote"
    $trReg = Get-ItemProperty 'HKLM:\SOFTWARE\TailRemote' -ErrorAction SilentlyContinue
    $registered = [bool]($trReg.InstallLocation) -or [bool]((Get-ItemProperty 'HKCU:\SOFTWARE\TailRemote' -ErrorAction SilentlyContinue).InstallLocation)
    if (-not $registered -and (Test-Path "$trDir\TailRemote.exe")) {
        # leftover of an uninstalled copy (its uninstaller deletes TailRemote.exe later); the installer refuses such a folder
        Remove-Item "$trDir\TailRemote.exe" -Force
        if (-not (Get-ChildItem $trDir -Force)) { Remove-Item $trDir -Force }
    }
    $setup = "$Dir\TailRemote-setup.exe"
    Invoke-WebRequest 'https://github.com/LewisOrton/tailremote/releases/latest/download/TailRemote-windows-x64-setup.exe' -OutFile $setup -UseBasicParsing
    $setupVer = (Get-Item $setup).VersionInfo.FileVersion
    if ($trReg.Version -and $trReg.Version -eq $setupVer -and (Test-Path (Join-Path $trReg.InstallLocation 'TailRemote.exe'))) {
        Say "      already installed, version $($trReg.Version) - skipping"
    } else {
        Say "      downloaded, signature: $((Get-AuthenticodeSignature $setup).Status), installing"
        $q = Start-Process $setup -PassThru -ArgumentList '/VERYSILENT'
        $q.WaitForExit()
        if ($q.ExitCode -ne 0) {
            $c = $q.ExitCode
            if (($c -band 0xFC000000) -eq 0x2C000000) {
                $st = @{1='InvalidInstallDir';2='ExtractPayload';3='PrepareInstallDir';4='HardenPermissions';5='CopyFiles';6='ServiceOpenScm';7='ServiceConfig';8='ServiceStart';9='ServiceLaunch';10='ServiceRemove';11='Uninstall'}[[int](($c -shr 20) -band 0x3F)]
                throw "TailRemote setup failed: stage $st, win32 error $($c -band 0xFFFFF)"
            }
            throw "TailRemote setup exit code $c"
        }
        $trLoc = (Get-ItemProperty 'HKLM:\SOFTWARE\TailRemote' -ErrorAction SilentlyContinue).InstallLocation
        Say "      ok, installed to: $trLoc"
    }
    Say 'DONE'
} catch {
    Say "FAILED: $($_.Exception.Message)"
    $code = 1
}

$lines = @(Get-Content $Log -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })
if ($code -eq 0) { $text = ($lines | Select-Object -Last 3) -join "`n"; $icon = 64; $wait = 10 }
else { $text = "Setup FAILED`n`nLog: $Log`n`n" + (($lines | Select-Object -Last 12) -join "`n"); $icon = 16; $wait = 0 }
(New-Object -ComObject WScript.Shell).Popup($text, $wait, 'Tailscale + TailRemote setup', $icon) | Out-Null
Remove-Item $PSCommandPath -ErrorAction SilentlyContinue
exit $code
