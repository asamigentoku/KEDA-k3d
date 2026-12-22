$ErrorActionPreference = 'Stop'
function Invoke-LabKubectl { & kubectl --context k3d-mesh-lab @args; if ($LASTEXITCODE -ne 0) { throw "kubectl failed: $args" } }
Invoke-LabKubectl get nodes
Invoke-LabKubectl get pods -n istio-system
Invoke-LabKubectl get pods -n keda
Invoke-LabKubectl get pods,svc,scaledobject,hpa -n demo
Invoke-LabKubectl -n demo describe scaledobject httpbin
