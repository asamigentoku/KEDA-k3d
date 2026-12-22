param([ValidateRange(1,100)][int]$Rate = 30, [ValidatePattern('^[1-9][0-9]*[sm]$')][string]$Duration = '3m')
$ErrorActionPreference = 'Stop'
function Invoke-LabKubectl { & kubectl --context k3d-mesh-lab @args; if ($LASTEXITCODE -ne 0) { throw "kubectl failed: $args" } }
Invoke-LabKubectl apply -f "$PSScriptRoot/load/namespace.yaml"
Invoke-LabKubectl -n load delete job api-load --ignore-not-found --wait=true
$cm = & kubectl --context k3d-mesh-lab -n load create configmap k6-script "--from-file=test.js=$PSScriptRoot/load/test.js" --dry-run=client -o yaml
if ($LASTEXITCODE -ne 0) { throw 'ConfigMap generation failed.' }
$cm | & kubectl --context k3d-mesh-lab apply -f -
if ($LASTEXITCODE -ne 0) { throw 'ConfigMap apply failed.' }
$job = (Get-Content -Raw "$PSScriptRoot/load/job.yaml").Replace('__RATE__', [string]$Rate).Replace('__DURATION__', $Duration)
$job | & kubectl --context k3d-mesh-lab apply -f -
if ($LASTEXITCODE -ne 0) { throw 'Job apply failed.' }
Write-Host "Watch replicas in another terminal: .\watch.ps1"
Invoke-LabKubectl -n load logs -f job/api-load --pod-running-timeout=180s
