$ErrorActionPreference = "Stop"

$oneC = "C:\Program Files\1cv8\8.3.27.2214\bin\1cv8.exe"
$root = Join-Path $PSScriptRoot "src\АудитРеквизитовСправочников.xml"
$output = Join-Path $PSScriptRoot "dist\АудитРеквизитовСправочников.epf"
$log = Join-Path $PSScriptRoot "build-audit.log"
$devBase = Join-Path $PSScriptRoot "devbase-build"

New-Item -ItemType Directory -Path (Split-Path $output -Parent) -Force | Out-Null

if (-not (Test-Path (Join-Path $devBase "1Cv8.1CD"))) {
    New-Item -ItemType Directory -Path $devBase -Force | Out-Null
    $createArgs = 'CREATEINFOBASE File="' + $devBase + '" /DisableStartupDialogs'
    $create = Start-Process -FilePath $oneC -ArgumentList $createArgs -Wait -PassThru
    if ($create.ExitCode -ne 0 -and -not (Test-Path (Join-Path $devBase "1Cv8.1CD"))) {
        throw "Не удалось создать служебную файловую базу. Код: $($create.ExitCode)"
    }
}

$arguments = 'DESIGNER /F "' + $devBase + '" /DisableStartupMessages /DisableStartupDialogs ' +
    '/LoadExternalDataProcessorOrReportFromFiles "' + $root + '" "' + $output + '" /Out "' + $log + '"'

$process = Start-Process -FilePath $oneC -ArgumentList $arguments -Wait -PassThru
if ($process.ExitCode -ne 0) {
    if (Test-Path $log) { Get-Content $log -Encoding UTF8 }
    throw "Сборка завершилась с ошибкой. Код: $($process.ExitCode)"
}

Write-Output "Собрано: $output"
