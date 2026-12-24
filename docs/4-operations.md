# ДЗ4. Управление трафиком, доставка и наблюдаемость

## 1. Istio

### MAPPING

В последнем столбце по порядку идут `attempts`, `perTryTimeout`, `retryOn`, `backoff`.

| Связь | Операция и идемпотентность | Бюджет / попытка / число / пауза | VirtualService / маршрут | timeout | retries |
|---|---|---|---|---|---|
| 1a | publicPage, да | 135 / 65 / 2 / 5 | news-feed / public-page | 135ms | 1, 65ms, `503,504`, 5ms |
| 1b | getPhoto, да | 135 / 65 / 2 / 5 | news-feed / get-photo | 135ms | 1, 65ms, `503,504`, 5ms |
| 1c | friendsPage, да | 235 / 115 / 2 / 5 | news-feed / friends-page | 235ms | 1, 115ms, `503,504`, 5ms |
| 1d | profilePage, да | 235 / 115 / 2 / 5 | news-feed / profile-page | 235ms | 1, 115ms, `503,504`, 5ms |
| 2a | uploadPhoto, нет | 2950 / 2950 / 1 / - | news-feed / upload-photo | 2950ms | `attempts: 0` |
| 2b | publishPost, нет | 780 / 780 / 1 / - | news-feed / publish-post | 780ms | `attempts: 0` |
| 2c | setLike, да | 135 / 65 / 2 / 5 | news-feed / set-like | 135ms | 1, 65ms, `503,504`, 5ms |
| 2d | editPost, да | 235 / 115 / 2 / 5 | news-feed / edit-post | 235ms | 1, 115ms, `503,504`, 5ms |
| 2e | deletePost, да | 235 / 115 / 2 / 5 | news-feed / delete-post | 235ms | 1, 115ms, `503,504`, 5ms |
| 10a | registerAccount, нет | 780 / 780 / 1 / - | news-feed / register-account | 780ms | `attempts: 0` |
| 10b | createSession, нет | 780 / 780 / 1 / - | news-feed / create-session | 780ms | `attempts: 0` |
| 11a | setPostHidden, да | 235 / 115 / 2 / 5 | news-feed / set-post-hidden | 235ms | 1, 115ms, `503,504`, 5ms |
| 11b | setUserBlocked, да | 235 / 115 / 2 / 5 | news-feed / set-user-blocked | 235ms | 1, 115ms, `503,504`, 5ms |

**Повторы без дублирования.** В [BUDGET ДЗ2](2-architecture.md#budget) для части операций
заложены повторы и у клиента, и у шлюза. Для связей 9a–9m таймаут задаётся в HTTP-клиенте
пользователя. В ДЗ4 принимаем одну попытку без автоматических повторов. Только Istio на шлюзе
может один раз повторить вызов API при HTTP 503 или 504, если это разрешено в MAPPING.

**Связи вне mesh.** Таймауты и повторы задаёт вызывающий сервис по
[BUDGET](2-architecture.md#budget) и [CONTRACTS](2-architecture.md#contracts).
[Общий чарт](../deploy/news-feed-workload/templates/workload.yaml) передаёт настройки
через `envFrom.secretRef` из `news-feed-<сервис>-config`. Содержимое этих Secret и код
клиентов в репозитории отсутствуют. Ниже указаны требования к настройкам клиентов.

- **PostgreSQL** — 3a–3e (feed-api), 4a–4f (content-api), 12a, 12b (account-api),
  13a, 13b (moderation-api) и 8 (feed-worker). Таймаут запроса задаётся в драйвере,
  число попыток и пауза — в коде вызова транзакции. Для идемпотентных операций допустим
  один повтор при `40001`, `40P01` или `08xxx`. Для 4b, 4c и 12a — одна попытка.
  Для 8 — одна попытка на 14 с, следующая возможна только в новом периоде.
- **Redis (Valkey)** — 5a (GET) и 5b (SET NX). В клиенте Redis у feed-api задаются
  таймаут команды 2 мс и один повтор при таймауте после паузы 1 мс.
  При повторе 5b сохраняется исходный срок [PXAT](../db/redis.md).
- **S3** — в S3 SDK задаются таймаут попытки и политика повторов при HTTP 429 и 5xx.
  Для 6 (GetObject в feed-api) — 17 мс до первого байта и один повтор через 3 мс.
  Для 7 (PutObject в content-api) — 1 000 мс и один повтор через 100 мс с тем же ключом.

### POOL

DestinationRule `news-feed-feed-api` обслуживает страницы и фото с разной длительностью передачи.

| Поле | Значение | Влияние на запросы |
|---|---|---|
| `trafficPolicy.loadBalancer.simple` | `LEAST_REQUEST` | Из выбранных кандидатов прокси предпочитает реплику с меньшим числом активных запросов. Это снижает нагрузку на реплики, занятые выдачей фото. |
| `trafficPolicy.connectionPool.tcp.maxConnections` | 1024 | Один прокси открывает до 1024 соединений к сервису. При исчерпании пула запрос ждёт доступного соединения, при переполнении очереди возможен 503. |
| `trafficPolicy.outlierDetection.consecutive5xxErrors` | 5 | После пяти 5xx подряд прокси может исключить реплику на 30 с. Ограничение в 25% защищает от массового исключения. |

## 2. Argo CD

[Чарт Argo CD](../deploy/argocd/) принимает обязательный параметр `repoURL`.
Адреса кластеров условные. Пространства имён, секреты и доступ Argo CD к кластерам
предполагаются подготовленными. Оба окружения следят за `HEAD`.
Для dev включены автоматическая синхронизация, удаление исчезнувших ресурсов и исправление
отклонений. В prod синхронизация и удаление требуют ручного решения, чтобы проверить изменения до применения.

В каждом кластере первое Application использует `deploy/news-feed` и `values-<окружение>.yaml`.
AppProject разрешает только указанный репозиторий, свой кластер, `news-feed` и `istio-ingress`
для Gateway и Telemetry. В prod разрешены также HPA и PDB. Чарт опускает `replicas` для
`news-feed-feed-api` с HPA. Argo CD игнорирует только его `/spec/replicas` при сравнении
и при синхронизации (`RespectIgnoreDifferences=true`).

Второе Application доставляет YAML из `monitoring/scrape` и `monitoring/rules`.
Отдельный проект разрешает только PodMonitor и PrometheusRule в `monitoring`.
Прав на кластерные ресурсы у проектов нет.

## 3. Сбор метрик

### SCRAPE

| Источник | Вид и имя ресурса сбора | Селектор подов | Порт | Путь | interval |
|---|---|---|---|---|---|
| Шлюз istio-ingress | PodMonitor news-feed-gateway | В `istio-ingress` метка `app=istio-ingress` | `http-envoy-prom` (15090) | `/stats/prometheus` | 30s |
| Приложения feed-api, content-api, account-api, moderation-api и feed-worker | PodMonitor news-feed-applications | В `news-feed` метка `app.kubernetes.io/instance=news-feed` и `app.kubernetes.io/name` из списка слева | `metrics` (9090) | `/metrics` | 30s |
| Прокси feed-api, content-api, account-api, moderation-api и feed-worker | PodMonitor news-feed-proxies | В `news-feed` метка `app.kubernetes.io/instance=news-feed` и `app.kubernetes.io/name` из списка слева | `http-envoy-prom` (15090) | `/stats/prometheus` | 30s |

Релиз kube-prometheus-stack называется `monitoring`. Его стандартные селекторы выбирают
[PodMonitor](../monitoring/scrape/) и [PrometheusRule](../monitoring/rules/friends-feed.yaml)
по метке `release=monitoring`. Operator передаёт Prometheus настройки обнаружения подов
и файлы правил. Prometheus загружает правила записи и оповещения одной группой в порядке объявления.

Для всех четырёх API и worker принимаем, что приложения отдают метрики по HTTP на `/metrics` через порт 9090.
[Общий чарт](../deploy/news-feed-workload/templates/workload.yaml) объявляет этот порт
под именем `metrics`. Prometheus обращается напрямую к IP подов, поэтому отдельный
Service для worker не требуется. Порт 9090 не опубликован через Service или Gateway.

В [PeerAuthentication](../deploy/news-feed/templates/ingress.yaml) разрешён HTTP без mTLS
только на порту 9090. На порту API 8080 сохраняется STRICT. Метрики Envoy собираются
отдельно через служебный порт 15090. В подах приложений отключено объединение метрик
Istio и приложения, порт 15020 не опрашивается. Так каждый источник опрашивается один раз.
За самое короткое окно `rate` в 5 минут получается 300 / 30 = 10 измерений.

## 4-5. Показатели и оповещения

### SLI

Выбран [сценарий S4](1-requirements.md#4-нефункциональные-требования).
[Telemetry](../deploy/news-feed/templates/telemetry.yaml) помечает `GET /friends/feed`
значением `scenario="S4"` без номера страницы. Остальной трафик получает `other`.
Вместо обработки журнала Envoy из METRICS использованы счётчик `istio_requests_total`
и гистограмма `istio_request_duration_milliseconds_bucket`. Учитываются только исходящие
из шлюза запросы (`namespace="istio-ingress"`, `reporter="source"`).
Успех по OpenAPI - HTTP 200. Для задержки нужен тот же код и попадание в стандартный
бакет 500 мс. Prometheus 3.16.0 сохраняет эту границу как `le="500.0"`.
По ней `s4:fast_success:rate5m` считает быстрые ответы для месячного SLI и обоих окон алерта.

| НФТ из ДЗ1 | SLO и окно | Бюджет ошибок | Ряд и файл правил | Бакет | Алерт | Окна и порог | severity |
|---|---|---|---|---|---|---|---|
| S4, доступность 99,9% | ≥ 99,9% за 30 суток | 0,1%, 2 592 000 запросов | `s4:availability:ratio30d`, [monitoring/rules/friends-feed.yaml](../monitoring/rules/friends-feed.yaml) | - | FriendsFeedAvailabilityFastBurn | 1 ч и 5 мин, > 14,4× | page |
| S4, p99 ≤ 500 мс | ≥ 99% за 30 суток | 1%, 25 920 000 запросов | `s4:latency:ratio30d`, [monitoring/rules/friends-feed.yaml](../monitoring/rules/friends-feed.yaml) | 500 мс | FriendsFeedLatencyFastBurn | 1 ч и 5 мин, > 14,4× | page |

Потеря 2% месячного бюджета за час соответствует скорости 0,02 × 30 × 24 = 14,4.
Оба окна должны одновременно показать более 1,44% неуспешных запросов для доступности
или более 14,4% запросов без своевременного успеха для задержки.

### Хранение за 30 суток

В [monitoring-values-prod.yaml](../infra/platform/monitoring-values-prod.yaml)
срок хранения увеличен до `retention: 30d` под оба SLO. Если объём достигнет
`retentionSize: 80GB` раньше, Prometheus начнёт удалять старые блоки до конца окна.

При [максимуме HPA](../deploy/news-feed/values-prod.yaml) получаем
224 + 6 + 4 + 4 + 4 = 242 пода приложений. С учётом прокси и
[192 шлюзов](../infra/platform/gateway-values-prod.yaml) это 242 × 2 + 192 = 676 источников.
Для оценки берём в среднем 500 рядов на источник и ещё 62 000 рядов на платформу
и правила. Итого 400 000 рядов при интервале 30 с.

За 30 суток при 2 байтах на отсчёт получаем
400 000 × (30 × 86 400 / 30) × 2 = 69 120 000 000 байт ≈ 64,4 ГиБ.
С запасом 10% на индекс и служебные данные это 76,032 ГБ, что ниже лимита `80GB`.
На томе `100Gi` остаётся не менее 20 ГиБ сверх лимита под WAL и временные файлы.
Это оценка. На стенде нужно сверить среднюю скорость записи
`rate(prometheus_tsdb_head_samples_appended_total[1h])` с расчётными 13 333 отсчётами/с
и проверить фактический размер блоков.

## 6. Локальная проверка

Все блоки запускаются из корня репозитория в Bash 5.2.21. Версии для воспроизведения —
Helm 4.3.1, kubeconform 0.8.0, Terraform 1.17.3 и yq 3.1.0 (kislyuk)
из [ДЗ3](3-platform.md#проверки), promtool 3.16.0 в паре с Prometheus.
Для Kubernetes 1.34 используем схемы 1.34.0, для CRD — `datreeio/CRDs-catalog` (ветка `main`).
Для загрузки чартов, провайдеров и схем нужен доступ к сети.

### Приложения, Argo CD и манифесты мониторинга

```bash
set -euo pipefail
helm dependency build deploy/news-feed

helm lint deploy/news-feed \
  -f deploy/news-feed/values-dev.yaml \
  --kube-version 1.34.0 \
  --with-subcharts

helm lint deploy/news-feed \
  -f deploy/news-feed/values-prod.yaml \
  --kube-version 1.34.0 \
  --with-subcharts

helm lint deploy/argocd

CRDS=https://raw.githubusercontent.com/datreeio/CRDs-catalog/main

helm template news-feed deploy/news-feed \
  -n news-feed \
  --kube-version 1.34.0 \
  -f deploy/news-feed/values-dev.yaml |
kubeconform -strict -summary \
  -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

helm template news-feed deploy/news-feed \
  -n news-feed \
  --kube-version 1.34.0 \
  -f deploy/news-feed/values-prod.yaml |
kubeconform -strict -summary \
  -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

helm template news-feed-argocd deploy/argocd \
  -n argocd --kube-version 1.34.0 |
kubeconform -strict -summary \
  -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

kubeconform -strict -summary \
  -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
  monitoring/scrape monitoring/rules
```

### Платформа в dev и prod

Релизы, версии и порядок наложения values взяты из [main.tf](../infra/platform/main.tf).
Чарт `base` одинаков для обоих окружений. Для `service.loadBalancerIP` подставляем
тестовый адрес. В каждом окружении проверяем четыре CRD, оператор и экземпляр
Prometheus, в prod дополнительно сверяем срок хранения, лимит и размер тома.

```bash
set -euo pipefail
terraform -chdir=infra/platform init -backend=false
terraform -chdir=infra/platform validate

(
  cd infra/platform
  out=$(mktemp -d)
  istio=(--repo https://blob.istio.io/istio-release/charts --version 1.32.1 --kube-version 1.34.0)
  helm template istio-base base "${istio[@]}" -n istio-system > "$out/base.yaml"
  for env in dev prod; do
    pilot=(-f istiod-values.yaml)
    gateway=(-f gateway-values.yaml)
    if [[ "$env" == prod ]]; then
      pilot+=(-f istiod-values-prod.yaml)
      gateway+=(-f gateway-values-prod.yaml)
    fi
    helm template istiod istiod "${istio[@]}" -n istio-system \
      "${pilot[@]}" > "$out/istiod-$env.yaml"
    helm template istio-ingress gateway "${istio[@]}" -n istio-ingress \
      "${gateway[@]}" --set-string service.loadBalancerIP=192.0.2.10 > "$out/gateway-$env.yaml"
    helm template monitoring kube-prometheus-stack -n monitoring \
      --repo https://prometheus-community.github.io/helm-charts --version 93.5.0 \
      --kube-version 1.34.0 --include-crds -f "monitoring-values-$env.yaml" > "$out/monitoring-$env.yaml"
    yq -r '.kind + " " + .metadata.name' "$out/monitoring-$env.yaml" > "$out/kinds-$env.txt"
    for crd in prometheuses servicemonitors podmonitors prometheusrules; do
      grep -Fx "CustomResourceDefinition $crd.monitoring.coreos.com" "$out/kinds-$env.txt"
    done
    grep -E '^Deployment .*operator$' "$out/kinds-$env.txt"
    grep -E '^Prometheus .+' "$out/kinds-$env.txt"
  done
  yq -r 'select(.kind == "Prometheus") | .spec |
    [.retention, .retentionSize, .storage.volumeClaimTemplate.spec.resources.requests.storage] |
    join(" ")' "$out/monitoring-prod.yaml" | grep -Fx '30d 80GB 100Gi'
)
```

### Правила и тест S4

Извлекаем `spec` из того же PrometheusRule, который доставляет Argo CD.
[Тест](../tests/friends-feed.test.yaml) лежит вне `monitoring/`, чтобы Argo CD
не пытался применить его как манифест.

```bash
set -euo pipefail
out=$(mktemp -d)
yq -y '.spec' monitoring/rules/friends-feed.yaml > "$out/friends-feed.rules.yaml"
cp tests/friends-feed.test.yaml "$out/"
promtool check rules "$out/friends-feed.rules.yaml"
promtool test rules "$out/friends-feed.test.yaml"
```

При постоянных 100 запросах/с первые 15 суток все ответы HTTP 200 попадают в
`le="500.0"`, следующие 15 суток — ни один. Ожидаем `s4:latency:ratio30d = 0.5`.
На быстром трафике алерт молчит. Через 5 минут после замедления доля медленных
ответов за час равна 1/12 ≈ 8,3%. Через 10 минут она достигает 2/12 ≈ 16,7%,
за последние 5 минут — 100%. Оба окна превышают 14,4%, алерт срабатывает.
