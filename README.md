# devops-arch — Бюро находок

Контрольная точка 5 по DevSecOps. nginx принимает запросы на порту 8080 и распределяет их между двумя репликами API из КТ 4. Заявления хранятся в PostgreSQL 16. Redis 7 развёрнут во внутренней сети для будущего кэша.

## Запуск

Нужны Docker с Linux Engine и Docker Compose. В Bash создайте локальный файл окружения.

```bash
cp .env.example .env
chmod 600 .env
```

Заполните `DOCKERHUB_USER` именем владельца публичного образа `devops-kt4-api:1.0` в Docker Hub. В `DB_PASSWORD` задайте пароль локальной базы. В Windows команды Bash удобно выполнять в Ubuntu (WSL).

```bash
docker compose config --quiet
docker compose up -d --scale api=2
docker compose ps
curl --retry 20 --retry-all-errors --retry-delay 2 -fsS http://localhost:8080/health
```

В статусе ожидаются пять контейнеров, включая две реплики API. У PostgreSQL и Redis ожидается `healthy`. Только шлюз публикует порт хоста.

## Проверка

```bash
curl -i http://localhost:8080/health
curl -i http://localhost:8080/api/lost-items
curl -i http://localhost:8080/admin
docker compose exec -T redis redis-cli ping
bash scripts/smoke-test.sh
```

Скрипт `scripts/smoke-test.sh` проверяет состояние контейнеров, чередование двух реплик, CRUD на временной записи, HTTP 404 и 429, закрытые порты и ответ Redis. В журнале `docker compose logs gateway` поля `upstream=` и `rid=` показывают адрес реплики и идентификатор запроса.

Запускайте приложенный скрипт преподавателя из корня проекта командой `bash check-arch.sh`.

Для остановки используйте `docker compose down`. Том с заявлениями сохраняется.

## Образ API

Используется образ существующей КТ 4. Сборка выполняется из каталога КТ 4. Для публикации войдите в Docker Hub и подставьте свой Docker ID в переменную оболочки `DOCKERHUB_USER`.

```bash
docker login -u "$DOCKERHUB_USER"
docker build -t "$DOCKERHUB_USER/devops-kt4-api:1.0" .
docker push "$DOCKERHUB_USER/devops-kt4-api:1.0"
```

Откройте тег `1.0` на Docker Hub и проверьте публичную видимость репозитория. Compose в КТ 5 скачивает готовый образ из реестра.

## Схемы

- [Описание архитектуры и исходники Mermaid](architecture.md)
- [Контекст](diagrams/c4-context.png)
- [Контейнеры](diagrams/c4-container.png)
- [Компоненты API](diagrams/c4-component.png)
- [Путь запроса](diagrams/request-flow.png)

## Проверенный образ и отчёт

Для воспроизведения укажите в .env значение DOCKERHUB_USER=magulya77 и собственный пароль базы.
[Публичный образ API с тегом 1.0](https://hub.docker.com/r/magulya77/devops-kt4-api) собран из КТ 4.

[Проверка из Docker Hub](https://github.com/magulya077/devops-arch/actions/runs/49907955010) прошла 44 из 44 тестов.
[Отчёт PDF](report.pdf) · [Полный вывод check-arch.sh](check-arch-result.txt)
