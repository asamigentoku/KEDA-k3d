# k3d Mesh Lab — Windowsローカル検証環境

Windows 11 / PowerShell / Docker Desktop (WSL2、Linuxコンテナ) を想定した、インターネット接続が必要な検証キットです。Docker Desktopが未導入なら先にインストールしてください。管理者権限が必要なのはWSL2の有効化やインストール時などです。

## 何が動くか

- k3d / K3s：1サーバーノード（Kubernetes 1.34.13）
- Istio 1.32.2：sidecar方式、Istiod、Envoy ingress gateway、アプリのEnvoy sidecar
- go-httpbin 2.19.0：公開イメージを使用、DB不要
- Istio公式デモ用 Prometheus / Grafana / Kiali
- KEDA 2.21.1：Prometheus scaler、生成されるHPA
- k6：クラスター内からGatewayへ一定レートでリクエスト
- オプション：CPUベースのHPA例、Helmfile構成例

```mermaid
flowchart LR
    PC[Windows PowerShell] -->|localhost:8080 port-forward| GW[Istio Gateway / Envoy]
    K6[k6 Job] --> GW
    GW --> A[go-httpbin + Envoy]
    P[Prometheus] -->|scrape| A
    P -->|scrape| GW
    K[KEDA] -->|PromQL| P
    K --> H[HPA]
    H -->|replicas| D[Deployment]
    D --> A
    G[Grafana] --> P
    KI[Kiali] --> P
```

## 1. 準備

Docker Desktopを起動し、WSL2エンジンとLinuxコンテナを利用します。
WSL2が未導入なら管理者PowerShellで `wsl --install`、必要に応じて再起動して `wsl --update`。

通常のPowerShellから次を実行します（導入済みのツールは不要）。

```powershell
winget install -e --id Docker.DockerDesktop
winget install -e --id k3d.k3d
winget install -e --id Kubernetes.kubectl
winget install -e --id Helm.Helm
```

PowerShellを開き直し、確認します。

```powershell
docker info --format '{{.OSType}}'
k3d version
kubectl version --client
helm version
```

Dockerの結果は `linux`。kubectlはKubernetes 1.34に対してバージョンスキュー±1 minor（1.33〜1.35）を推奨します。最新版がそれより新しい場合は公式手順で対応版を入手してください。
目安：PCメモリ16GB以上、Docker/WSL2で6〜8GB程度を利用可能にする。空き容量20GB以上。実測値ではありません。

## 2. 一括セットアップ

ZIPを展開して、このREADMEがあるフォルダーでPowerShellを開きます。
スクリプトの内容を確認してから実行してください。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1
```

初回はイメージとチャートをダウンロードするので数分以上かかります。APIサーバーはローカルの6550番ポートを使用します。他のKubernetesクラスターには触れず、明示的に `k3d-mesh-lab` コンテキストを使います。GPU不要です。

- ほかに同名のクラスターが存在する場合は作成が失敗する設計です。削除・上書きはしません。
- 途中で失敗した場合は原因を確認後、同じ検証クラスターに限り `setup.ps1 -Resume` で再開できます。
- メモリが不足する場合は、初回から `setup.ps1 -CoreOnly` を使うとGrafanaとKialiを省略します。後で `-Resume` で追加できます。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -Resume
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\status.ps1
```

`demo` のhttpbin Podが `2/2 Running`（API + Envoy）になっていることを確認します。

## 3. APIと管理画面

作業フォルダーに移動した別々のPowerShellで実行します。各ポートフォワードを停止するには Ctrl+C。

| 対象 | コマンド（それぞれ別ウィンドウ） | URL |
|---|---|---|
| API | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\access.ps1 api` | http://127.0.0.1:8080 |
| Prometheus | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\access.ps1 prometheus` | http://127.0.0.1:9090 |
| Grafana | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\access.ps1 grafana` | http://127.0.0.1:3000 |
| Kiali | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\access.ps1 kiali` | http://127.0.0.1:20001 |

APIポートフォワードはPod直結ではなくIstio Gateway経由です。ポートフォワードはlocalhostのみで待ち受けます。
GrafanaとKialiは公式デモ用設定で、通常は匿名で利用できます。外部公開しないでください。

API疎通確認（APIのポートフォワードを開いておく）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\smoke.ps1
curl.exe -i http://127.0.0.1:8080/get
curl.exe -i http://127.0.0.1:8080/status/503
curl.exe -i http://127.0.0.1:8080/delay/3
```

## 4. KEDAによるオートスケール検証

別々のPowerShellで下記を実行します。負荷テストは外部サイトへ送信しません。クラスター内のIstio Gateway宛だけです。

```powershell
# ウィンドウA：HPAの変化を監視
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\watch.ps1
```

```powershell
# ウィンドウB：毎秒30リクエスト、3分間
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\load-test.ps1 -Rate 30 -Duration 3m
```

Podの様子を別途確認：

```powershell
kubectl --context k3d-mesh-lab -n demo get pods -w
```

期待する挙動（実測ではなく設定上の目安）：

- idle：1 Pod
- 30 req/s ÷ 5 req/s/Pod ≈ 6 Pod（上限6）
- 終了後：1分間のPromQL窓＋HPAの縮小安定化（60秒）等を経て1 Podへ戻る
- 実際の値・所要時間はリクエストレート、メトリクス収集、リソース状況に依存します。

負荷を中止する場合（ログ表示のCtrl+CだけではJobは停止しません）：

```powershell
kubectl --context k3d-mesh-lab -n load delete job api-load --ignore-not-found
```

## 5. Prometheus / Grafana / Kiali

Prometheusの画面から次をクエリします。

**合計RPS**

```promql
sum(rate(istio_requests_total{reporter="destination",destination_workload="httpbin",destination_workload_namespace="demo"}[1m])) or vector(0)
```

**5xx RPS**

```promql
sum(rate(istio_requests_total{reporter="destination",destination_workload="httpbin",destination_workload_namespace="demo",response_code=~"5.."}[1m])) or vector(0)
```

**95パーセンタイル応答時間（ms）**

```promql
histogram_quantile(0.95, sum by (le) (rate(istio_request_duration_milliseconds_bucket{reporter="destination",destination_workload="httpbin",destination_workload_namespace="demo"}[1m])))
```

GrafanaではIstio Workload Dashboardからdemo/httpbinを選択します。Kialiではdemo名前空間を表示し、Traffic Graphを確認します。通信がないとグラフが空になることがあります。

## 6. CPU HPAと比較（オプション）

同じDeploymentを二つのオートスケーラーで管理しないでください。まず負荷テストを停止し、KEDAのScaledObject削除後に生成HPAが無くなったことを確認します。

```powershell
kubectl --context k3d-mesh-lab -n demo delete scaledobject httpbin
kubectl --context k3d-mesh-lab -n demo get hpa
kubectl --context k3d-mesh-lab top pods -n demo
kubectl --context k3d-mesh-lab apply -f .\optional\hpa-cpu.yaml
```

go-httpbinコンテナだけのCPU使用率を基準にするHPAで、EnvoyのCPUは除外します。K3s標準のMetrics Serverが稼働している必要があります。HTTP負荷テストではCPUが十分上がらない場合があります。

KEDAに戻す手順：

```powershell
kubectl --context k3d-mesh-lab -n demo delete hpa httpbin-cpu
kubectl --context k3d-mesh-lab apply -f .\manifests\scaledobject.yaml
```

## 7. Scale to Zero / 追加ツール

本キットのKEDAは **minReplicaCount: 1** が初期値です。単に0に変更すると、Podが消えた状態で宛先EnvoyのHTTPメトリクスが発生しないため、最初のリクエストで復帰できない可能性があります。

HTTPで0→1を試す場合はKEDA HTTP Add-onを別実験として利用してください。InterceptorRoute、ScaledObject、Gateway→Interceptorの経路が必要です。Prometheus scalerとの二重管理を避けてください。本キットでは追加インストールと設定は自動化していません。
https://keda.sh/http-add-on/0.16/

Helmfile構成例は optional/helmfile.yaml にあります。導入済みのHelmリリースを管理する別手段として使えます（Helmfile本体は別途インストール）。この例の対象はIstio/KEDAの4リリースだけです。

```powershell
helmfile --kube-context k3d-mesh-lab -f .\optional\helmfile.yaml sync
```

Argo CD / Headlamp / Rancher / Envoy Gateway / kube-prometheus-stackは本キットの自動構築対象ではありません。基本の検証には不要なので追加していません。EnvoyはIstioによって管理されます。kube-prometheus-stackへ変更する場合はPrometheusの収集設定、KEDAのserverAddress、Kialiの接続先も変更します。

## 8. トラブルシューティング

```powershell
kubectl --context k3d-mesh-lab get events -A --sort-by=.lastTimestamp
kubectl --context k3d-mesh-lab -n demo describe scaledobject httpbin
kubectl --context k3d-mesh-lab -n demo describe hpa
kubectl --context k3d-mesh-lab -n keda logs deployment/keda-operator --tail=100
kubectl --context k3d-mesh-lab -n istio-system logs deployment/istiod --tail=100
```

- 6550ポート競合：別のローカルサービスを停止するかsetup.ps1のAPIポート変更。
- 8080等の競合：access.ps1のローカル側ポートを変更。smoke.ps1のURLも合わせる。
- Podが1/1：demoにistio-injection=enabledが付いているか確認。必要ならDeploymentを再作成ではなくrollout restartする。
- PromQLが空：Gateway経由で数回リクエストを送信し、Prometheus Targets、サイドカー、メトリクス反映を確認。
- HPAがunknown：ScaledObjectのReady条件、Prometheus接続、metrics API、keda-operatorログを確認。
- Pending / OOMKilled：WSL2メモリ・ディスクの余裕を確認。CoreOnlyを検討。
- ImagePullBackOff：Docker Hub/GHCRへの接続、タグ、社内プロキシの設定を確認。
- helmリポジトリやGitHub rawのダウンロードには外部ネットワーク接続が必要。

## 9. 停止・再開・削除

```powershell
k3d cluster stop mesh-lab
k3d cluster start mesh-lab
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\cleanup.ps1
```

cleanup.ps1は確認入力後に、このmesh-labクラスターと内部データを削除します。

## 参考資料・制約

- https://k3d.io/
- https://docs.k3s.io/release-notes/v1.34.X
- https://istio.io/latest/docs/setup/install/helm/
- https://istio.io/latest/docs/ops/integrations/prometheus/
- https://keda.sh/docs/2.21/deploy/
- https://keda.sh/docs/2.21/scalers/prometheus/
- https://github.com/mccutchen/go-httpbin
- https://grafana.com/docs/k6/latest/using-k6/scenarios/executors/constant-arrival-rate/

K3s/Istio/KEDAの対応バージョン範囲を確認し、固定バージョンを使っています。検証用アドオンはIstioの固定タグから取得します。オフライン配布ではありません。運用環境向けの認証、永続化、高可用性、監視保護は構成していません。本キットの作成環境にはDocker/k3d/Helm/PowerShellがないため、実クラスターへの導入・動作・スケーリングは実行未確認です。YAML構文とZIP内容の静的検査を行っています。
