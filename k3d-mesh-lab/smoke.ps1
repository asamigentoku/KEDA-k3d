$ErrorActionPreference = 'Stop'
$base = 'http://127.0.0.1:8080'
$checks = @('/get','/headers','/uuid','/delay/1','/status/200')
foreach ($path in $checks) {
    $r = Invoke-WebRequest -UseBasicParsing "$base$path" -TimeoutSec 15
    if ($r.StatusCode -ne 200) { throw "Unexpected status for $path" }
    Write-Host "PASS $path -> $($r.StatusCode)"
}
# curl.exe avoids PowerShell's curl alias and handles expected 503 cleanly.
$status = & curl.exe -sS -o NUL -w '%{http_code}' --max-time 10 "$base/status/503"
if ($LASTEXITCODE -ne 0 -or $status -ne '503') { throw "Expected 503; got $status" }
Write-Host 'PASS /status/503 -> 503'
