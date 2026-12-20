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
заложены повторы и у клиента, и у шлюза. В ДЗ4 для связей 9a-9m принимаем одну попытку
со стороны пользовательского клиента без автоматических повторов. Только Istio на шлюзе
может один раз повторить вызов API при HTTP 503 или 504, если это разрешено в MAPPING.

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
бакет 500 мс. Границы бакетов сохранены.

| НФТ из ДЗ1 | SLO и окно | Бюджет ошибок | Ряд и файл правил | Бакет | Алерт | Окна и порог | severity |
|---|---|---|---|---|---|---|---|
| S4, доступность 99,9% | ≥ 99,9% за 30 суток | 0,1%, 2 592 000 запросов | `s4:availability:ratio30d`, [monitoring/rules/friends-feed.yaml](../monitoring/rules/friends-feed.yaml) | - | FriendsFeedAvailabilityFastBurn | 1 ч и 5 мин, > 14,4× | page |
| S4, p99 ≤ 500 мс | ≥ 99% за 30 суток | 1%, 25 920 000 запросов | `s4:latency:ratio30d`, [monitoring/rules/friends-feed.yaml](../monitoring/rules/friends-feed.yaml) | 500 мс | FriendsFeedLatencyFastBurn | 1 ч и 5 мин, > 14,4× | page |

Потеря 2% месячного бюджета за час соответствует скорости 0,02 × 30 × 24 = 14,4.
Оба окна должны одновременно показать более 1,44% неуспешных запросов для доступности
или более 14,4% запросов без своевременного успеха для задержки.

## 6. Локальная проверка

```bash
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

set -o pipefail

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
  -n argocd |
kubeconform -strict -summary \
  -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

kubeconform -strict -summary \
  -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location "$CRDS/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
  monitoring/scrape monitoring/rules

terraform -chdir=infra/platform init -backend=false

terraform -chdir=infra/platform validate

promtool check rules <(yq '.spec' monitoring/rules/friends-feed.yaml)
```
