param([Parameter(Mandatory=$true)][string]$ResultPath)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$helper = Join-Path $PSScriptRoot 'rayliminal-desktop.exe'
$result = 'The virtual display driver could not be installed.'
try {
    & $helper --has-vdd
    if ($LASTEXITCODE -eq 0) {
        $result = 'The virtual display driver is already installed.'
        return
    }

    # Pin the upstream x64 package and check the signed catalog before changing the system.
    $payload = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$stage = Join-Path $env:windir ('Temp\RayLiminalVdd-' + [Guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory $stage | Out-Null
    $zip = Join-Path $stage 'driver.zip'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -OutFile $zip -Uri 'https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/download/26.12.3/VirtualDisplayDriver-x64.Driver.Only.zip' -TimeoutSec 120
    if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne '9238068c6288e05445381e7bfb111d71e1a554d44f5f9293d5156d181c83c066') {
        throw 'The driver package failed its SHA-256 check.'
    }
    Expand-Archive -LiteralPath $zip -DestinationPath $stage
    $signature = Get-AuthenticodeSignature (Join-Path $stage 'MttVDD.cat')
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'CN=SignPath Foundation,') {
        throw 'Windows did not verify the expected driver catalog signature.'
    }

    $helper = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('__HELPER__'))
    & $helper --has-vdd
    if ($LASTEXITCODE -eq 0) { exit 3 }

    $configuration = Join-Path ([IO.Path]::GetPathRoot($env:windir)) 'VirtualDisplayDriver'
    $settings = Join-Path $configuration 'vdd_settings.xml'
    if (!(Test-Path -LiteralPath $settings)) {
        New-Item -ItemType Directory -Path $configuration -Force | Out-Null
        [xml]$xml = Get-Content -LiteralPath (Join-Path $stage 'vdd_settings.xml')
        $xml.SelectSingleNode('/vdd_settings/monitors/count').InnerText = '4'
        $resolutions = $xml.SelectSingleNode('/vdd_settings/resolutions')
        foreach ($width in 960,1280) {
            $height = [int]($width * 9 / 16)
            $mode = $resolutions.SelectSingleNode('resolution').CloneNode($true)
            $mode.SelectSingleNode('width').InnerText = [string]$width
            $mode.SelectSingleNode('height').InnerText = [string]$height
            [void]$resolutions.AppendChild($mode)
        }
        $xml.Save($settings)
    }
    # There is no device to install it on yet. PnPUtil has an exit code for that, 259.
    & "$env:windir\System32\pnputil.exe" /add-driver (Join-Path $stage 'MttVDD.inf')
    if ($LASTEXITCODE -notin 0,259,3010) { throw "PnPUtil returned $LASTEXITCODE." }
    & $helper --register-vdd
    if ($LASTEXITCODE -ne 0) { throw 'Windows could not register the virtual display device.' }
    & "$env:windir\System32\pnputil.exe" /add-driver (Join-Path $stage 'MttVDD.inf') /install
    if ($LASTEXITCODE -eq 3010) { exit 2 }
    # 259 says that Windows has already installed the driver for the new device.
    if ($LASTEXITCODE -notin 0,259) { throw "PnPUtil returned $LASTEXITCODE." }
    exit 0
} catch {
    Write-Host $_.Exception.Message
    exit 1
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
'@
    $encodedHelper = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($helper))
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($payload.Replace('__HELPER__', $encodedHelper)))
    $child = Start-Process -FilePath "$PSHOME\powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList '-NoProfile','-NonInteractive','-EncodedCommand',$encoded
    switch ($child.ExitCode) {
        0 {
            & $helper --park-vdd
            $result = if ($LASTEXITCODE -eq 0) { 'Virtual display driver installed. Open Add screen on the workspace.' } else { 'Driver installed. Restart Windows if virtual screens are unavailable.' }
        }
        2 { $result = 'Driver installed. Restart Windows to finish setup.' }
        3 { $result = 'The virtual display driver is already installed.' }
    }
} catch {
    $result = 'Driver installation was cancelled or could not start.'
} finally {
    [IO.File]::WriteAllText($ResultPath, $result)
}
