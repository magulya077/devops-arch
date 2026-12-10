# Архитектура «Бюро находок»

## 1. Назначение и сценарий

Заявитель регистрирует потерю, указав номер заявителя, предмет, место и давность потери. Затем он просматривает заявления и отмечает, что вещь нашлась. Например, после регистрации потерянных ключей одна реплика API сохраняет заявление в PostgreSQL, а при следующем запросе другая реплика может вернуть то же заявление из общей базы.

## 2. C4 Level 1 — Context

```mermaid
C4Context
    title Бюро находок — контекст системы
    Person(applicant, "Заявитель", "Регистрирует потерю и проверяет статус заявления")
    System(lostfound, "Бюро находок", "Хранит заявления о потерянных вещах")
    System_Ext(registry, "Docker Hub", "Публичный реестр образов")
    Rel(applicant, lostfound, "Работает с заявлениями", "HTTP/JSON")
    Rel(lostfound, registry, "Получает образ API", "HTTPS / OCI Registry API")
    UpdateRelStyle(applicant, lostfound, $offsetX="28", $offsetY="-10")
    UpdateRelStyle(lostfound, registry, $offsetX="28", $offsetY="-10")
    UpdateLayoutConfig($c4ShapeInRow="1", $c4BoundaryInRow="1")
```

Docker Hub участвует в доставке образа. Запросы заявителей обрабатываются внутри развёрнутого стека.

## 3. C4 Level 2 — Container

```mermaid
C4Container
    title Бюро находок — контейнеры
    Person(applicant, "Заявитель")
    System_Boundary(lostfound, "Бюро находок") {
        Container(gateway, "API Gateway", "nginx 1.27", "Маршрутизация, Round Robin и лимит запросов")
        Container(api, "Lost Items API ×2", "Java 21 / Spring Boot", "Две реплики одного образа КТ 4")
        ContainerDb(db, "PostgreSQL", "postgres:16", "Заявления, том db_data")
        ContainerDb(redis, "Redis", "redis:7-alpine", "Контейнер будущего кэша, проверка PING")
    }
    Rel(applicant, gateway, "Работает с заявлениями", "HTTP/JSON :8080")
    Rel(gateway, api, "Проксирует", "HTTP :8080")
    Rel(api, db, "CRUD заявлений", "JDBC / TCP :5432")
    Rel(api, redis, "Будущий кэш", "RESP / TCP :6379")
    UpdateRelStyle(applicant, gateway, $offsetX="-5", $offsetY="-58")
    UpdateRelStyle(gateway, api, $offsetX="-42", $offsetY="-30")
    UpdateRelStyle(api, db, $offsetX="-28", $offsetY="-14")
    UpdateRelStyle(api, redis, $offsetX="18", $offsetY="-12")
    UpdateLayoutConfig($c4ShapeInRow="2", $c4BoundaryInRow="1")
```

Шлюз входит в сети `frontend` и `backend`. Обе реплики API, PostgreSQL и Redis подключены только к `backend`.

## 4. C4 Level 3 — Component (Lost Items API)

```mermaid
C4Component
    title Бюро находок — компоненты Lost Items API
    Container(gateway, "API Gateway", "nginx")
    Container_Boundary(api, "Lost Items API") {
        Component(controller, "LostItems", "Spring MVC", "HTTP-маршруты health и lost-items")
        Component(item, "Item", "Java record", "Модель запроса и проверка полей")
        Component(jdbc, "JdbcTemplate", "Spring JDBC", "Выполняет параметризованные SQL-запросы")
    }
    ContainerDb(db, "PostgreSQL", "postgres:16")
    Rel(gateway, controller, "Передаёт запрос", "HTTP/JSON :8080")
    Rel(controller, item, "Валидирует", "Java")
    Rel(controller, jdbc, "Выполняет SQL", "Java")
    Rel(jdbc, db, "CRUD lost_items", "JDBC / TCP :5432")
    UpdateRelStyle(gateway, controller, $offsetX="-8", $offsetY="-62")
    UpdateRelStyle(controller, item, $offsetX="-38", $offsetY="-32")
    UpdateRelStyle(controller, jdbc, $offsetX="-95", $offsetY="0")
    UpdateRelStyle(jdbc, db, $offsetX="55", $offsetY="-32")
    UpdateLayoutConfig($c4ShapeInRow="2", $c4BoundaryInRow="1")
```

## 5. Путь запроса

```mermaid
sequenceDiagram
    actor U as Заявитель
    participant G as API Gateway
    participant A as Выбранная реплика API
    participant P as PostgreSQL
    U->>G: GET /api/lost-items
    alt Лимит исчерпан
        G-->>U: 429 Too Many Requests
    else Запрос принят
        G->>A: GET /lost-items + X-Request-ID
        A->>P: SELECT из lost_items по порядку id
        P-->>A: Строки результата
        A-->>G: 200 + JSON
        G-->>U: 200 + JSON + X-Upstream + X-Request-ID
    end
```

## 6. Роли компонентов

| Компонент | Технология | Роль |
| --- | --- | --- |
| Gateway | nginx | Принимает трафик на порту хоста 8080, удаляет префикс `/api` и распределяет запросы между репликами по Round Robin. |
| Lost Items API | Spring Boot, Java 21 | Проверяет входные данные, реализует CRUD и сообщает о доступности PostgreSQL через `/health`. |
| PostgreSQL | `postgres:16` | Хранит общие для обеих реплик данные в томе `db_data`. |
| Redis | `redis:7-alpine` | Развёрнут во внутренней сети, готовность проверяется командой `redis-cli ping`. |

## 7. Почему Redis

Повторные чтения списка заявлений подходят для краткоживущего общего кэша. Обе реплики смогут читать один ключ и сбрасывать его при создании, изменении или удалении записи. Лимит Redis — 64 МБ, политика вытеснения — `allkeys-lru`. В КТ 5 проверяется готовность самого Redis. Образ КТ 4 получает его адрес, а CRUD пока обращается к PostgreSQL. В текущем сценарии нет обработки фоновых задач и хранения файлов.

## 8. Безопасность

- На хосте опубликован только порт 8080 контейнера nginx. Сеть `backend` объявлена с `internal: true`.
- PostgreSQL получает пароль из локального `.env`. В Git хранится пустой шаблон `.env.example`.
- Для `/api/*` nginx применяет лимит 5 запросов в секунду с одного IP и пропускает до 10 запросов сверх него единовременно. Дальнейшие запросы получают HTTP 429. Несопоставленные адреса получают HTTP 404.
- `X-Request-ID` связывает ответ с журналом шлюза, `X-Upstream` показывает адрес ответившей реплики. Версия nginx скрыта.

## 9. Доставка образа

Docker собирает образ из исходников КТ 4 и отправляет тег `1.0` в публичный репозиторий `devops-kt4-api` на Docker Hub. При запуске КТ 5 Compose скачивает этот тег и использует его для обеих реплик.
