#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
base=http://localhost:8080
items="$base/api/lost-items"
scratch=$(mktemp -d)
record_uri=

cleanup() {
    if [[ -n "$record_uri" ]]; then
        curl -fsS --max-time 5 -X DELETE "$record_uri" >/dev/null 2>&1 || true
    fi
    rm -f -- "$scratch"/{headers,body,code.*}
    rmdir -- "$scratch"
}
trap cleanup EXIT

require() {
    local message=$1
    shift
    if "$@"; then
        printf '[OK] %s\n' "$message"
    else
        printf '[FAIL] %s\n' "$message" >&2
        exit 1
    fi
}

request() {
    curl -sS --max-time 10 -D "$scratch/headers" -o "$scratch/body" -w '%{http_code}' "$@"
}

require "Запущены две реплики API" test "$(docker compose ps --status running -q api | wc -l)" -eq 2

for service in db redis; do
    id=$(docker compose ps -q "$service")
    require "$service имеет статус healthy" +        test "$(docker inspect --format '{{.State.Health.Status}}' "$id")" = healthy
done

upstreams=()
for i in {1..6}; do
    require "/health возвращает HTTP 200 ($i/6)" test "$(request "$base/health")" = 200
    require "API сообщает о доступности PostgreSQL" grep -Eq '"status"[[:space:]]*:[[:space:]]*"ok"' "$scratch/body"
    upstream=$(awk 'tolower($1)=="x-upstream:" {sub(/\r$/, "", $2); print $2}' "$scratch/headers")
    require "Получен адрес реплики" test -n "$upstream"
    require "Получен X-Request-ID" grep -qi '^X-Request-ID:' "$scratch/headers"
    upstreams+=("$upstream")
done
printf 'X-Upstream: %s\n' "${upstreams[@]}"
require "Две реплики отвечают по очереди" test "${upstreams[0]} ${upstreams[1]} ${upstreams[0]} ${upstreams[1]} ${upstreams[0]} ${upstreams[1]}" = "${upstreams[*]}"
require "Адреса реплик различаются" test "${upstreams[0]}" != "${upstreams[1]}"

json='{"applicant_id":1,"item":"Smoke test keys","place":"Library","days_ago":1,"found":false}'
require "POST создаёт заявление (201)" test "$(request -H 'Content-Type: application/json' -d "$json" "$items")" = 201
record_id=$(sed -nE 's/.*"id"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p' "$scratch/body")
require "POST возвращает идентификатор" test -n "$record_id"
record_uri="$items/$record_id"
require "Location указывает на маршрут шлюза" grep -qiE "^Location: (https?://[^/]+)?/api/lost-items/$record_id[[:space:]]*$" "$scratch/headers"
require "GET возвращает заявление (200)" test "$(request "$record_uri")" = 200
require "GET возвращает сохранённые данные" grep -q 'Smoke test keys' "$scratch/body"
require "PUT обновляет заявление (200)" test "$(request -X PUT -H 'Content-Type: application/json' -d "${json/false/true}" "$record_uri")" = 200
require "В ответе PUT признак находки установлен" grep -Eq '"found"[[:space:]]*:[[:space:]]*true' "$scratch/body"
require "DELETE удаляет заявление (204)" test "$(request -X DELETE "$record_uri")" = 204
require "Удалённое заявление возвращает 404" test "$(request "$record_uri")" = 404
record_uri=

require "Шлюз возвращает 404 на /admin" test "$(request "$base/admin")" = 404
require "Шлюз возвращает JSON для неизвестного маршрута" grep -q 'route not found' "$scratch/body"
require "Шлюз возвращает 404 на /api" test "$(request "$base/api")" = 404
if docker compose port api 8080 || docker compose port db 5432 || docker compose port redis 6379; then
    printf '[FAIL] Опубликован порт внутреннего сервиса\n' >&2
    exit 1
fi
printf '[OK] Порты API, PostgreSQL и Redis не опубликованы\n'
require "Redis отвечает PONG" test "$(docker compose exec -T redis redis-cli ping | tr -d '\r')" = PONG

sleep 3
pids=()
for i in {1..25}; do
    curl -sS --max-time 10 -o /dev/null -w '%{http_code}\n' "$base/api/health" >"$scratch/code.$i" &
    pids+=("$!")
done
for pid in "${pids[@]}"; do
    wait "$pid"
done
sort "$scratch"/code.* | uniq -c
require "Запросы в пределах лимита возвращают 200" grep -qx 200 "$scratch"/code.*
require "Превышение лимита возвращает 429" grep -qx 429 "$scratch"/code.*
