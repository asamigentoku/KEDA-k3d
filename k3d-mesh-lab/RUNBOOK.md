# k3d Mesh Lab 手動実行手順

この手順は PowerShell スクリプトを使わず、`k3d`、`kubectl`、`helm` のコマンドだけで環境を構築します。
基本例は Bash / Git Bash 形式です。Windows の PowerShell で実行する場合は、`\` を行末に付けず、各コマンドを1行で実行してください。
Windows では Docker Desktop を Linux コンテナモードで起動してください。

## 前提ツール

以下のコマンドが実行できることを確認します。

```bash
docker info --format '{{.OSType}}'
k3d version
kubectl version --client
helm version
```

`docker info` の結果は `linux` である必要があります。

## 1. クラスタを作成

既存の `mesh-lab` クラスタがある場合は、同名クラスタを作成する前に停止または削除してください。

```bash
k3d cluster create mesh-lab \
  --servers 1 \
  --agents 0 \
  --image rancher/k3s:v1.34.13-k3s1 \
  --api-port 127.0.0.1:6550 \
  --k3s-arg '--disable=traefik@server:0' \
  --k3s-arg '--disable=servicelb@server:0' \
  --kubeconfig-switch-context=false \
  --wait
```

PowerShell では上の `\` を使わず、次の1行をそのまま実行します。

```text
k3d cluster create mesh-lab --servers 1 --agents 0 --image rancher/k3s:v1.34.13-k3s1 --api-port 127.0.0.1:6550 --k3s-arg "--disable=traefik@server:0" --k3s-arg "--disable=servicelb@server:0" --kubeconfig-switch-context=false --wait
```

以降のコマンドでは、対象クラスタを明示するため `--context k3d-mesh-lab` を付けます。

```bash
kubectl --context k3d-mesh-lab get nodes
kubectl --context k3d-mesh-lab wait --for=condition=Ready node --all --timeout=180s
```

## 2. Istio と KEDA をインストール

Helm リポジトリを登録して更新します。

```bash
helm repo add istio https://blob.istio.io/istio-release/charts
helm repo add kedacore https://kedacore.github.io/charts
helm repo update
```

Istio Base、Istiod、ingress gateway、KEDA の順にインストールします。

```bash
helm --kube-context k3d-mesh-lab upgrade --install istio-base istio/base \
  --version 1.32.2 \
  -n istio-system --create-namespace \
  --set defaultRevision=default \
  --wait --timeout 8m

helm --kube-context k3d-mesh-lab upgrade --install istiod istio/istiod \
  --version 1.32.2 \
  -n istio-system \
  --wait --timeout 8m

helm --kube-context k3d-mesh-lab upgrade --install istio-ingress istio/gateway \
  --version 1.32.2 \
  -n istio-system \
  -f manifests/gateway-values.yaml \
  --wait --timeout 8m

helm --kube-context k3d-mesh-lab upgrade --install keda kedacore/keda \
  --version 2.21.1 \
  -n keda --create-namespace \
  --wait --timeout 8m
```

KEDA の CRD が利用可能になるまで待ちます。

```bash
kubectl --context k3d-mesh-lab wait \
  --for=condition=Established crd/scaledobjects.keda.sh \
  --timeout=120s
```

## 3. Prometheus、Grafana、Kiali を追加

Istio の固定バージョンに対応するサンプルアドオンを適用します。

```bash
kubectl --context k3d-mesh-lab apply \
  -f https://raw.githubusercontent.com/istio/istio/1.32.2/samples/addons/prometheus.yaml

kubectl --context k3d-mesh-lab apply \
  -f https://raw.githubusercontent.com/istio/istio/1.32.2/samples/addons/grafana.yaml

kubectl --context k3d-mesh-lab apply \
  -f https://raw.githubusercontent.com/istio/istio/1.32.2/samples/addons/kiali.yaml

kubectl --context k3d-mesh-lab -n istio-system rollout status deployment/prometheus --timeout=300s
kubectl --context k3d-mesh-lab -n istio-system rollout status deployment/grafana --timeout=300s
kubectl --context k3d-mesh-lab -n istio-system rollout status deployment/kiali --timeout=300s
```

## 4. API と Istio ルーティングを適用

リポジトリの `k3d-mesh-lab` ディレクトリで実行します。

```bash
kubectl --context k3d-mesh-lab apply -f manifests/api.yaml
kubectl --context k3d-mesh-lab -n demo rollout status deployment/httpbin --timeout=300s
kubectl --context k3d-mesh-lab apply -f manifests/routing.yaml
kubectl --context k3d-mesh-lab apply -f manifests/scaledobject.yaml
```

状態を確認します。

```bash
kubectl --context k3d-mesh-lab get pods -n demo
kubectl --context k3d-mesh-lab get scaledobject,hpa -n demo
```

httpbin Pod が `2/2 Running` になれば、アプリコンテナと Envoy sidecar の両方が起動しています。

## 5. ローカルから各サービスへ接続

各コマンドは別のターミナルで実行し、終了するときは `Ctrl+C` を押します。

API:

```bash
kubectl --context k3d-mesh-lab -n istio-system port-forward --address 127.0.0.1 svc/istio-ingress 8080:80
```

Prometheus:

```bash
kubectl --context k3d-mesh-lab -n istio-system port-forward --address 127.0.0.1 svc/prometheus 9090:9090
```

Grafana:

```bash
kubectl --context k3d-mesh-lab -n istio-system port-forward --address 127.0.0.1 svc/grafana 3000:3000
```

Kiali:

```bash
kubectl --context k3d-mesh-lab -n istio-system port-forward --address 127.0.0.1 svc/kiali 20001:20001
```

API の確認:

```bash
curl -i http://127.0.0.1:8080/get
curl -i http://127.0.0.1:8080/status/503
```

## 6. k6 で負荷試験

負荷生成用 Namespace と k6 スクリプトの ConfigMap を作成します。

```bash
kubectl --context k3d-mesh-lab apply -f load/namespace.yaml
kubectl --context k3d-mesh-lab -n load delete job api-load --ignore-not-found --wait=true
kubectl --context k3d-mesh-lab -n load create configmap k6-script \
  --from-file=test.js=load/test.js \
  --dry-run=client -o yaml | kubectl --context k3d-mesh-lab apply -f -
```

`load/job.yaml` の `__RATE__` と `__DURATION__` を置き換えた一時ファイルを作り、Job を適用します。
次の例は 30 req/s を 3 分間実行します。

```bash
sed 's/__RATE__/30/g; s/__DURATION__/3m/g' load/job.yaml > /tmp/api-load.yaml
kubectl --context k3d-mesh-lab apply -f /tmp/api-load.yaml
kubectl --context k3d-mesh-lab -n load logs -f job/api-load --pod-running-timeout=180s
```

別のターミナルで HPA の変化を確認できます。

```bash
kubectl --context k3d-mesh-lab -n demo get hpa -w
```

負荷試験を途中で止める場合:

```bash
kubectl --context k3d-mesh-lab -n load delete job api-load --ignore-not-found
```

## 7. 状態確認とトラブルシューティング

```bash
kubectl --context k3d-mesh-lab get nodes
kubectl --context k3d-mesh-lab get pods -n istio-system
kubectl --context k3d-mesh-lab get pods -n keda
kubectl --context k3d-mesh-lab get pods,svc,scaledobject,hpa -n demo
kubectl --context k3d-mesh-lab -n demo describe scaledobject httpbin
kubectl --context k3d-mesh-lab get events -A --sort-by=.lastTimestamp
```

## 8. オプション: CPU ベースの HPA

KEDA の `ScaledObject` と同時に使わず、どちらか一方だけを使用します。

```bash
kubectl --context k3d-mesh-lab -n demo delete scaledobject httpbin --ignore-not-found
kubectl --context k3d-mesh-lab apply -f optional/hpa-cpu.yaml
kubectl --context k3d-mesh-lab -n demo get hpa
```

KEDA に戻す場合:

```bash
kubectl --context k3d-mesh-lab -n demo delete hpa httpbin-cpu --ignore-not-found
kubectl --context k3d-mesh-lab apply -f manifests/scaledobject.yaml
```

## 9. 停止・再開・削除

一時停止:

```bash
k3d cluster stop mesh-lab
```

再開:

```bash
k3d cluster start mesh-lab
```

クラスタとそのデータを削除:

```bash
k3d cluster delete mesh-lab
```
