# minecraft-server-docker

Minecraft Java Edition в Docker Compose. Для управления нужны Bash, Docker с командой `docker compose` и `flock`.

```bash
./minecraft-server.sh start
./minecraft-server.sh info
```

Запуск второго сервера на Minecraft 26.3.

```bash
./minecraft-server.sh --server survival start --version 26.3 --xms 1G --xmx 3G --port 25566
```

Ежедневный бэкап основного сервера в 04:00 по времени хоста.

```bash
./minecraft-server.sh backup-schedule '0 4 * * *'
```

[Настройки, обновление существующего мира и резервные копии](docs/README.md)
