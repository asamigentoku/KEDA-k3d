[CmdletBinding()]
param([switch]$Resume, [switch]$CoreOnly)
$ErrorActionPreference = 'Stop'
$Cluster = 'mesh-lab'
$Context = "k3d-$Cluster"
$IstioVersion = '1.32.2'
$KedaVersion = '2.21.1'
$K3sImage = 'rancher/k3s:v1.34.13-k3s1'
function Invoke-LabKubectl { & kubectl --context $Context @args; if ($LASTEXITCODE -ne 0) { throw "kubectl failed: $args" } }
function Invoke-LabHelm { & helm --kube-context $Context @args; if ($LASTEXITCODE -ne 0) { throw "helm failed: $args" } }
function Invoke-LabNative { $program = $args[0]; $arguments = @($args | Select-Object -Skip 1); & $program @arguments; if ($LASTEXITCODE -ne 0) { throw "$program failed: $arguments" } }
foreach ($tool in @('docker','k3d','kubectl','helm')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Missing command: $tool" }
}
$os = & docker info --format '{{.OSType}}'
if ($LASTEXITCODE -ne 0 -or $os -ne 'linux') { throw 'Start Docker Desktop in Linux containers mode.' }
if (-not $Resume) {
    # Refuses an existing cluster; does not delete or switch other clusters.
    Invoke-LabNative k3d cluster create $Cluster --servers 1 --agents 0 --image $K3sImage --api-port '127.0.0.1:6550' --k3s-arg '--disable=traefik@server:0' --k3s-arg '--disable=servicelb@server:0' --kubeconfig-switch-context=false --wait
}
Invoke-LabKubectl get nodes
Invoke-LabKubectl wait --for=condition=Ready node --all --timeout=180s
# Verify that the target is the intended k3s minor version.
$serverVersion = (& kubectl --context $Context version -o json | ConvertFrom-Json).serverVersion.gitVersion
if ($LASTEXITCODE -ne 0 -or $serverVersion -notmatch '^v1\.34\.') { throw "Unexpected Kubernetes version: $serverVersion" }
Invoke-LabNative helm repo add istio https://blob.istio.io/istio-release/charts --force-update
Invoke-LabNative helm repo add kedacore https://kedacore.github.io/charts --force-update
Invoke-LabNative helm repo update
Invoke-LabHelm upgrade --install istio-base istio/base --version $IstioVersion -n istio-system --create-namespace --set defaultRevision=default --wait --timeout 8m
Invoke-LabHelm upgrade --install istiod istio/istiod --version $IstioVersion -n istio-system --wait --timeout 8m
Invoke-LabHelm upgrade --install istio-ingress istio/gateway --version $IstioVersion -n istio-system -f "$PSScriptRoot/manifests/gateway-values.yaml" --wait --timeout 8m
Invoke-LabHelm upgrade --install keda kedacore/keda --version $KedaVersion -n keda --create-namespace --wait --timeout 8m
Invoke-LabKubectl wait --for=condition=Established crd/scaledobjects.keda.sh --timeout=120s
$addonBase = "https://raw.githubusercontent.com/istio/istio/$IstioVersion/samples/addons"
Invoke-LabKubectl apply -f "$addonBase/prometheus.yaml"
Invoke-LabKubectl rollout status deployment/prometheus -n istio-system --timeout=300s
if (-not $CoreOnly) {
    Invoke-LabKubectl apply -f "$addonBase/grafana.yaml"
    Invoke-LabKubectl apply -f "$addonBase/kiali.yaml"
    Invoke-LabKubectl rollout status deployment/grafana -n istio-system --timeout=300s
    Invoke-LabKubectl rollout status deployment/kiali -n istio-system --timeout=300s
}
Invoke-LabKubectl apply -f "$PSScriptRoot/manifests/api.yaml"
Invoke-LabKubectl rollout status deployment/httpbin -n demo --timeout=300s
Invoke-LabKubectl apply -f "$PSScriptRoot/manifests/routing.yaml"
Invoke-LabKubectl apply -f "$PSScriptRoot/manifests/scaledobject.yaml"
Invoke-LabKubectl get pods -n demo
Invoke-LabKubectl get scaledobject,hpa -n demo
Write-Host 'Setup complete. Run .\access.ps1 api and .\load-test.ps1 in separate terminals.'
