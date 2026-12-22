# k3d Mesh Lab 設定ファイルガイド

このディレクトリの Kubernetes / Helm 設定ファイルが何を構成しているかをまとめます。

## 構成の全体像

```text
Istio Gateway
      |
      v
demo/httpbin Service -> httpbin Deployment -> go-httpbin
                              ^
                              |
                    KEDA Prometheus scaler
                              ^
                              |
                         Prometheus
```

- `demo` Namespace に go-httpbin API を配置します。
- Istio Gateway と VirtualService で、Gateway から API へ HTTP を転送します。
- Istio が収集するリクエスト数を Prometheus に保存します。
- KEDA が Prometheus のリクエストレートを読み、httpbin のレプリカ数を 1〜6 Pod の範囲で調整します。

## `manifests/api.yaml`

API アプリケーションの基本リソースを定義します。

### Namespace `demo`

- アプリケーション用の Namespace です。
- `istio-injection: enabled` により、Pod 作成時に Istio Envoy sidecar を自動注入します。
- sidecar によって Istio のルーティングとリクエストメトリクス収集が有効になります。

### Deployment `httpbin`

- `ghcr.io/mccutchen/go-httpbin:2.19.0` を起動します。
- コンテナは 8080 番ポートで HTTP API を提供します。
- readiness probe は `/get` の応答を確認し、準備完了した Pod だけを Service の転送先にします。
- liveness probe は `/get` の応答を確認し、応答できないコンテナの再起動を促します。
- CPU / メモリの request とメモリ limit を設定し、Pod の配置と使用量を制御します。
- `app: httpbin` が Service と Deployment の Pod を結び付けるラベルです。

### Service `httpbin`

- `demo` Namespace 内で `httpbin` という安定した DNS 名を提供します。
- Service の 80 番ポートを、Pod の 8080 番ポートへ転送します。
- 外部へ直接公開せず、Istio Gateway から利用されます。

## `manifests/gateway-values.yaml`

Istio ingress gateway の Helm 設定です。

- Service type を `ClusterIP` にし、外部 LoadBalancer を作成しません。
- `istio: ingressgateway` ラベルで Gateway 用の Envoy Pod を識別します。
- Gateway の自動スケールを無効にします。
- ローカル検証環境用に Gateway を 1 Pod 起動します。

## `manifests/routing.yaml`

Istio の受信口と API へのルーティングを定義します。

### Gateway `httpbin`

- `istio: ingressgateway` ラベルを持つ ingress gateway に設定を適用します。
- HTTP の 80 番ポートを受け付けます。
- ローカル検証用に Host ヘッダーは限定していません。

### VirtualService `httpbin`

- 上記 Gateway に到着した HTTP リクエストを対象にします。
- `httpbin.demo.svc.cluster.local:80` へ転送します。
- その先で Service が httpbin Pod の 8080 番ポートへ転送します。

## `manifests/scaledobject.yaml`

KEDA による httpbin のオートスケール設定です。

- 対象は `demo/httpbin` Deployment です。
- レプリカ数は最小 1、最大 6 です。
- Prometheus を 15 秒間隔でポーリングします。
- Prometheus のクエリは、`demo` Namespace の httpbin に対する直近 1 分間のリクエストレートを集計します。
- 目標値は平均 5 req/s です。
- リクエストが減っても 60 秒間は縮小を安定化し、急激なスケールダウンを避けます。
- `minReplicaCount: 1` のため、この設定では scale-to-zero は行いません。

## `load/namespace.yaml`

負荷生成用 Namespace です。

- Namespace 名は `load` です。
- `istio-injection: disabled` により、負荷生成用 Pod へ Envoy sidecar を注入しません。
- 負荷生成コンテナ自身ではなく、Istio Gateway を通過する API リクエストを測定するための設定です。

## `load/job.yaml`

Grafana k6 による負荷試験 Job のテンプレートです。

- `grafana/k6:1.0.0` を使用して k6 を一度だけ実行します。
- `RATE` は 1 秒あたりのリクエスト数です。
- `DURATION` は負荷試験の実行時間です。
- `__RATE__` と `__DURATION__` は実行時に指定値へ置き換えるプレースホルダーです。
- k6 のスクリプトは `k6-script` ConfigMap から `/scripts` に読み取り専用でマウントします。
- Job は失敗時に自動再実行せず、完了後 1 時間はリソースを保持します。
- k6 のリクエスト先はクラスタ内の Istio ingress gateway です。

## `load/test.js`

k6 の負荷試験シナリオを定義します。

- `constant-arrival-rate` で一定のリクエストレートを維持します。
- `RATE` と `DURATION` は Job の環境変数から読み取ります。
- 初期 VU 数は 15、最大 VU 数は 60 です。
- 各リクエストは Gateway の `/get` エンドポイントへ送信します。
- HTTP 200 を成功とみなし、失敗率 5% 未満をしきい値にします。

## `optional/helmfile.yaml`

プラットフォームコンポーネントを Helm でインストールするための設定です。

- Istio Base
- Istiod
- Istio ingress gateway
- KEDA

上記 4 つの Helm release と、リリース間の依存関係・バージョン・リポジトリを定義します。
Prometheus、Grafana、Kiali のサンプルアドオンや `demo` のマニフェストは、このファイルの対象外です。

## `optional/hpa-cpu.yaml`

KEDA の代わりに CPU 使用率でスケールする HPA の例です。

- 対象は `httpbin` Deployment です。
- レプリカ数は 1〜6 の範囲です。
- Istio Envoy sidecar ではなく、`httpbin` コンテナだけの CPU 使用率を測定します。
- CPU request に対する平均使用率 60% を目標にします。
- KEDA の `ScaledObject` と同時には使用せず、どちらか一方を選択します。

## 設定同士の注意点

- `routing.yaml` の Gateway は `gateway-values.yaml` の `istio: ingressgateway` ラベルを前提にしています。
- `scaledobject.yaml` は Istio が生成する `istio_requests_total` メトリクスを前提にしています。
- `scaledobject.yaml` と `optional/hpa-cpu.yaml` は同じ Deployment のレプリカ数を制御するため、同時適用しないでください。
- `load/job.yaml` の `k6-script` ConfigMap は `load/test.js` の内容から作成される前提です。
