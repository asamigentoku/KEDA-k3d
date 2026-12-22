param([switch]$Force)
$ErrorActionPreference = 'Stop'
if (-not $Force) {
    $answer = Read-Host 'Delete ONLY the k3d mesh-lab cluster and all its data? Type mesh-lab to confirm'
    if ($answer -cne 'mesh-lab') { Write-Host 'Cancelled.'; return }
}
& k3d cluster delete mesh-lab
if ($LASTEXITCODE -ne 0) { throw 'Cluster delete failed.' }
