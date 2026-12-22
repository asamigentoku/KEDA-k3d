param([Parameter(Mandatory=$true)][ValidateSet('api','prometheus','grafana','kiali')][string]$Service)
$ErrorActionPreference = 'Stop'
$routes = @{
    api = @('istio-ingress','8080:80')
    prometheus = @('prometheus','9090:9090')
    grafana = @('grafana','3000:3000')
    kiali = @('kiali','20001:20001')
}
$route = $routes[$Service]
Write-Host "Opening localhost port-forward for $Service (Ctrl+C to close)"
& kubectl --context k3d-mesh-lab -n istio-system port-forward --address 127.0.0.1 "svc/$($route[0])" $route[1]
if ($LASTEXITCODE -ne 0) { throw 'Port-forward failed.' }
