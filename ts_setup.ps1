# Tailscale + TailRemote unattended setup; finished steps are skipped, safe to re-run. The Run line elevates itself.
$ErrorActionPreference = 'Stop'
$adm = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $adm.IsInRole('Administrators')) { throw 'NOT ELEVATED - use the Run line (Start-Process -Verb RunAs)' }

$Dir = "$env:PUBLIC\Downloads"
New-Item -ItemType Directory -Path $Dir -Force | Out-Null
$ProgressPreference = 'SilentlyContinue'
$tsKey = 'tskey-auth-ktgdbXj6fH11CNTRL-kRHadmcf8UCuQtLEw2WYUCUGK31feRwc'
$ts = "$env:ProgramFiles\Tailscale\tailscale.exe"

Write-Host '[1/2] Tailscale ...'
if (-not (Test-Path $ts)) {
    Write-Host '      downloading + installing'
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
$nodeIp = (& $ts ip) -join ' '
Write-Host "      ok, node ip: $nodeIp"

Write-Host '[2/2] TailRemote ...'
$trDir = "$env:ProgramFiles\TailRemote"
$registered = $false
foreach ($k in 'HKLM:\SOFTWARE\TailRemote','HKCU:\SOFTWARE\TailRemote') { if ((Get-ItemProperty $k -ErrorAction SilentlyContinue).InstallLocation) { $registered = $true } }
if (-not $registered -and (Test-Path "$trDir\TailRemote.exe")) {
    # leftover of an uninstalled copy (its uninstaller deletes TailRemote.exe later); the installer refuses such a folder
    Remove-Item "$trDir\TailRemote.exe" -Force
    if (-not (Get-ChildItem $trDir -Force)) { Remove-Item $trDir -Force }
}
Invoke-WebRequest 'https://github.com/LewisOrton/tailremote/releases/latest/download/TailRemote-windows-x64-setup.exe' -OutFile "$Dir\TailRemote-setup.exe" -UseBasicParsing
$tsig = (Get-AuthenticodeSignature "$Dir\TailRemote-setup.exe").Status
Write-Host "      downloaded, signature: $tsig, installing"
$q = Start-Process "$Dir\TailRemote-setup.exe" -PassThru -ArgumentList '/VERYSILENT'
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
Write-Host "      ok, installed to: $trLoc"

Write-Host ''
Write-Host 'DONE' -ForegroundColor Green
& $ts ip
