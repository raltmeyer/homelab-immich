# 05 — Plano de Implementação Detalhado (Fases 0 a 6)

Plano executável passo a passo para colocar a stack completa do **Immich** em produção no homelab `altmeyer.local`, integrada ao **TrueNAS SCALE**, **HashiCorp Vault**, **Observabilidade**, **Backups 3-2-1** e **`homelab-voice-hub`**.

> [!IMPORTANT]
> **Governança de Produção:** Seguindo `.agents/AGENTS.md` e `homelab/systems/security/`, nenhuma alteração em Proxmox, TrueNAS, Vault, DNS ou VMs de produção deve ser executada sem revisão e aprovação explícita de cada fase.

---

## Visão Geral das Fases

| Fase | Escopo | Dependências | Entregável |
| :--- | :--- | :--- | :--- |
| **Fase 0** | Repositório dedicado (`homelab-immich`), DNS e Segredos no Vault | Nenhuma | Repo estruturado + `immich.altmeyer.local` (`10.10.1.52`) + `secret/app_immich_production` |
| **Fase 1** | Storage ZFS & Exports NFS no `altmeyer-nas` (`10.10.1.54`) | Fase 0 | Datasets `altmeyer_data/immich` + `altmeyer_data/immich-cache` + NFSv4 restrito |
| **Fase 2** | Provisionamento da VM `303` (`immich`) no `jupiter` (Tier 0) | Fase 1 | Ubuntu Server 24.04/26.04, Docker Compose, 2 discos (`OS` + `pgdata` `cache=none`), NFS montado |
| **Fase 3** | Deploy da Stack Oficial Immich (VM `303`) + **IA Nativa no Mac mini (CoreML)** | Fase 2 | `immich-server`, `postgres-vectorchord`, `valkey`, TLS ativo + `immich-machine-learning` nativo (`:3003`) no `rogerios-mac-mini` |
| **Fase 4** | Configuração Multi-Usuário, Álbuns Compartilhados & Apps Mobile | Fase 3 | Contas `rogerio`, `celita`, `display-frame` + Storage Template + API Key RO + apps iOS/Android |
| **Fase 5** | Integração com `homelab-voice-hub` (`echo-photo-proxy`) | Fase 4 | Provider `immich` no `photo-proxy` + cache resiliente + testes unitários + validação ESP32/Emulator |
| **Fase 6** | Backups 3-2-1, Observabilidade & Governança | Fase 3–5 | Snapshots/PBS/Google One 5 TB, Prometheus/Loki/Alertas (VM `303` + Mac mini ML `:3003`), doc em `homelab/systems/immich/` |

---

## Fase 0 — Repositório, DNS & Segredos

1. **Criar repositório dedicado `~/dev/raltmeyer/homelab-immich`** (seguindo o padrão do `homelab-voice-hub`):
   ```text
   homelab-immich/
   ├── Makefile                     # provision, bootstrap, sync-secrets, deploy, verify, upgrade
   ├── deploy/
   │   ├── vm.env.example           # VMID=303, VM_IP=10.10.1.52/20, NODE=jupiter
   │   ├── provision-vm.sh
   │   ├── bootstrap-vm.sh
   │   ├── sync-secrets.sh          # Vault -> /opt/immich/.env (chmod 600)
   │   ├── docker-compose.yml       # Stack oficial Immich pinada por versão (nunca :latest)
   │   ├── Caddyfile                # Reverse proxy HTTPS interno (:443 -> :2283)
   │   └── verify-vm.sh
   └── docs/
       └── operations.md
   ```
2. **DNS-as-Code (`homelab-dns-updater/dns_records.yaml`):**
   - Adicionar `immich.altmeyer.local` → `10.10.1.52`
   - Adicionar `photos.altmeyer.local` → `10.10.1.52` (alias amigável para a família)
   - Opcional: `photos.lab.altmeyer.com.br` → `10.10.1.52` (se usar certificado ACME DNS-01 interno).
3. **Segredos no Vault (`homelab-secrets-provisioner`):**
   - Criar biblioteca `app_immich_production` em `libraries.yaml` alimentada por `~/.mysecrets/my_secrets.sh`:
     - `IMMICH_DB_PASSWORD` (senha forte 32+ chars alfanuméricos, sem caracteres especiais que quebrem URL Postgres)
     - `IMMICH_DB_USERNAME=postgres`
     - `IMMICH_DB_DATABASE_NAME=immich`
     - `TZ=America/Sao_Paulo`

---

## Fase 1 — Datasets ZFS & NFS no `altmeyer-nas` (`10.10.1.54`)

1. **Criar datasets ZFS no pool `altmeyer_data`:**
   - `altmeyer_data/immich`: `compression=lz4`, `atime=off`, `recordsize=1M`
   - `altmeyer_data/immich-cache`: `compression=lz4`, `atime=off`, `recordsize=128K`
2. **Criar subpastas e arquivos sentinela `.immich`:**
   ```bash
   mkdir -p /mnt/altmeyer_data/immich/{library,upload,profile,backups}
   mkdir -p /mnt/altmeyer_data/immich-cache/{thumbs,encoded-video}
   touch /mnt/altmeyer_data/immich/.immich
   touch /mnt/altmeyer_data/immich/library/.immich
   touch /mnt/altmeyer_data/immich/upload/.immich
   touch /mnt/altmeyer_data/immich/profile/.immich
   touch /mnt/altmeyer_data/immich/backups/.immich
   touch /mnt/altmeyer_data/immich-cache/thumbs/.immich
   touch /mnt/altmeyer_data/immich-cache/encoded-video/.immich
   ```
3. **Configurar 2 NFS Shares no TrueNAS:**
   - `/mnt/altmeyer_data/immich` → Authorized Hosts: `10.10.1.52`, Maproot User: `root`, Maproot Group: `wheel` (ou UID/GID consistente com o container).
   - `/mnt/altmeyer_data/immich-cache` → Authorized Hosts: `10.10.1.52`, mesmas opções.

---

## Fase 2 — Provisionamento da VM `303` (`immich`) no `jupiter`

### Especificação Recomendada da VM `303`

| Parâmetro | Valor | Justificativa |
| :--- | :--- | :--- |
| **Host Proxmox** | `jupiter.altmeyer.local` (`10.10.1.19`) | Tier 0 (24/7) + localidade intra-host com `truenas` (`VM 204`). |
| **VMID / Nome** | `303` / `immich` | Sequencial ao `301` (`haos`) e `302` (`echo-hub`). |
| **Template Base** | `9005` (`packer-ubuntu2604`) | Mesmo padrão de `echo-hub` e `tailscale-gateway`. |
| **CPU** | `4` vCPUs (`x86-64-v2-AES`, expansível para `6` durante importação inicial) | Permite live migration entre nós Broadwell e reserva folga no `jupiter`. |
| **RAM** | `6144 MB` – `8192 MB` *(enxuta porque o ML roda no Mac mini!)* | Folga confortável para Postgres `shared_buffers` + Valkey + Immich Server + thumbnails. |
| **Disco `scsi0` (OS + Docker + ML Cache)** | `40 GB` em `jupiter-S22SS-zfss` (`aio=io_uring,ssd=1,iothread=1,discard=on,cache=writeback`) | Isola OS e imagens Docker. |
| **Disco `scsi1` (PostgreSQL `VectorChord`)** | `32 GB` em `jupiter-S11NV-zfss` (`aio=io_uring,ssd=1,iothread=1,discard=on,cache=none`, IOPS DB `3000/6000` rd, `2000/4000` wr) | NVMe dedicado com `cache=none` (`O_DIRECT`) seguindo estritamente o padrão ACID de `pve-VMs-disk-summary.md`! |
| **Rede** | `vmbr0`, IP estático `10.10.1.52/20`, GW `10.10.1.1`, DNS `10.10.1.1` | Mesmo segmento LAN do `echo-hub` e `truenas`. |
| **Start on Boot** | `onboot=1`, `startup=order=3,up=30` | Sobe automaticamente **após** `truenas` (`VM 204`). |

### Bootstrap da VM `303`
1. Formatar e montar `scsi1` (`/dev/sdb`) em `/opt/immich/pgdata` (`ext4`, `noatime`).
2. Instalar `docker-ce`, `docker-compose-plugin`, `nfs-common`, `prometheus-node-exporter` e `alloy` (Loki shipper).
3. Configurar `/etc/fstab` para `/mnt/immich/data` e `/mnt/immich/cache` (NFSv4) e testar `mount -a && ls -la /mnt/immich/data/.immich`.
4. Adicionar drop-in systemd em `docker.service` com `RequiresMountsFor=/mnt/immich/data /mnt/immich/cache /opt/immich/pgdata`.

---

## Fase 3 — Stack Oficial Immich (VM `303`) + IA Nativa no Mac mini (`CoreML`)

### 3.1 `deploy/docker-compose.yml` de Referência (VM `303` no `jupiter`)

> [!NOTE]
> - Sempre fixar versões explícitas (`IMMICH_VERSION=v1.x.y` ou `v2.x.y` conforme release estável vigente no dia do deploy) em vez de `:release` ou `:latest`, e manter a **mesma versão** do `immich-machine-learning` no Mac mini!
> - O serviço `immich-machine-learning` local fica atrás de `profiles: ["local-ml-fallback"]` — por padrão **não sobe** na VM `303`, pois toda a IA roda no **`rogerios-mac-mini`**.

```yaml
name: immich

services:
  immich-server:
    container_name: immich-server
    image: ghcr.io/immich-app/immich-server:${IMMICH_VERSION:?IMMICH_VERSION required}
    volumes:
      - /mnt/immich/data:/usr/src/app/upload
      - /mnt/immich/cache/thumbs:/usr/src/app/upload/thumbs
      - /mnt/immich/cache/encoded-video:/usr/src/app/upload/encoded-video
      - /etc/localtime:/etc/localtime:ro
    env_file:
      - .env
    environment:
      DB_HOSTNAME: immich-postgres
      REDIS_HOSTNAME: immich-valkey
      IMMICH_TELEMETRY_INCLUDE: all   # Expoe metricas Prometheus em :8081 (API) e :8082 (microservices)
    ports:
      - "2283:2283"
      - "8081:8081"
      - "8082:8082"
    depends_on:
      immich-valkey:
        condition: service_healthy
      immich-postgres:
        condition: service_healthy
    restart: unless-stopped
    healthcheck:
      test: ["CMD-SHELL", "immich-healthcheck || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 3

  # Opcional: subir apenas com `docker compose --profile local-ml-fallback up -d`
  immich-machine-learning:
    container_name: immich-machine-learning
    profiles: ["local-ml-fallback"]
    image: ghcr.io/immich-app/immich-machine-learning:${IMMICH_VERSION:?IMMICH_VERSION required}
    volumes:
      - /opt/immich/model-cache:/cache
    env_file:
      - .env
    environment:
      MACHINE_LEARNING_WORKERS: "1"
      MACHINE_LEARNING_MODEL_TTL: "300"
    cpus: "2.0"
    mem_limit: "2g"
    restart: unless-stopped

  immich-valkey:
    container_name: immich-valkey
    image: docker.io/valkey/valkey:8-alpine
    healthcheck:
      test: ["CMD", "valkey-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: unless-stopped

  immich-postgres:
    container_name: immich-postgres
    image: ghcr.io/immich-app/postgres:14-vectorchord0.3.0-pgvectors0.2.0
    environment:
      POSTGRES_PASSWORD: ${DB_PASSWORD:?DB_PASSWORD required}
      POSTGRES_USER: ${DB_USERNAME:?DB_USERNAME required}
      POSTGRES_DB: ${DB_DATABASE_NAME:?DB_DATABASE_NAME required}
      POSTGRES_INITDB_ARGS: "--data-checksums"
    volumes:
      - /opt/immich/pgdata:/var/lib/postgresql/data
    shm_size: 256mb
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${DB_USERNAME} -d ${DB_DATABASE_NAME}"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: unless-stopped
```

### 3.2 Setup Nativo do `immich-machine-learning` no `rogerios-mac-mini` (Apple Silicon CoreML)

Rodar **nativamente no macOS** (sem Docker) para usar o **Apple Neural Engine / Metal via CoreML**:

1. **Instalar `uv` e preparar o código da mesma tag `IMMICH_VERSION`:**
   ```bash
   brew install uv
   mkdir -p /opt/immich-ml && cd /opt/immich-ml   # ou ~/services/immich-ml
   git clone --depth 1 --branch "${IMMICH_VERSION}" --filter=blob:none --sparse https://github.com/immich-app/immich.git repo
   cd repo && git sparse-checkout set machine-learning
   cd machine-learning
   uv sync --extra cpu --no-dev   # No macOS arm64, onnxruntime já inclui o CoreMLExecutionProvider nativamente
   ```
2. **Script wrapper (`run-immich-ml.sh`) e variáveis de ambiente:**
   ```bash
   export MACHINE_LEARNING_HOST="0.0.0.0"
   export MACHINE_LEARNING_PORT="3003"
   export MACHINE_LEARNING_CACHE_FOLDER="$HOME/.cache/immich-ml"
   export MACHINE_LEARNING_MODEL_TTL="600"      # Descarrega modelos da RAM após 10 min ocioso
   export MACHINE_LEARNING_WORKERS="1"
   export MACHINE_LEARNING_PRELOAD__CLIP__TEXTUAL=""
   exec uv run gunicorn immich_ml.main:app \
     -k immich_ml.config.CustomUvicornWorker \
     -w 1 -b 0.0.0.0:3003 -t 120 --log-level info
   ```
3. **Persistência via `LaunchAgent` (`~/Library/LaunchAgents/com.altmeyer.immich-ml.plist`):**
   - `RunAtLoad=true`, `KeepAlive=true`, logs em `~/Library/Logs/immich-ml.{out,err}.log`.
   - Fixar IP estático (DHCP reservation no MikroTik) e registro DNS `macmini.altmeyer.local` em `homelab-dns-updater`.
4. **Validação CoreML & Conectividade a partir da VM `303`:**
   ```bash
   # No Mac mini: confirmar CoreMLExecutionProvider nos logs ao primeiro request
   curl -s http://localhost:3003/ping   # esperado: pong

   # Da VM 303 (10.10.1.52): validar firewall macOS + rota LAN
   curl -s http://macmini.altmeyer.local:3003/ping
   ```
   *(Permitir conexões de entrada na porta `3003` apenas da LAN `10.10.0.0/20` ou do IP `10.10.1.52` no Firewall do macOS.)*

---

## Fase 4 — Configuração Multi-Usuário, Álbuns & Apps Mobile

1. **Primeiro acesso (`http://immich.altmeyer.local:2283`):**
   - Criar conta admin `rogerio` (`rogerio@altmeyer.local`).
2. **Configurações de Administração:**
   - **Storage Template:** habilitar `{{y}}/{{y}}-{{MM}}/{{filename}}`.
   - **Backup Settings:** confirmar backup automático diário do PostgreSQL às `02:00` (salvo em `/mnt/immich/data/backups/`, retenção `14` arquivos).
   - **Machine Learning:** configurar URL primária `http://macmini.altmeyer.local:3003` (CoreML nativo), escolher modelo CLIP multilíngue PT-BR (ex.: `ViT-B-16-SigLIP2__webli`), `buffalo_l` para reconhecimento facial e habilitar OCR.
   - **Job Concurrency:** limitar `Thumbnail Generation=2`, `Video Conversion=1`, `Smart Search=2`, `Face Detection=2` (aproveitando a velocidade do Apple Silicon no Mac mini sem sobrecarregar I/O do NAS).
3. **Criar contas familiares e de serviço:**
   - `celita` (cota `500 GB`, Storage Label `celita`).
   - `display-frame` (cota `5 GB`, Storage Label `display-frame`, papel `User`).
4. **Criar Área Compartilhada:**
   - Criar álbum **`Casa - Porta-Retrato`**, adicionar 10–20 fotos de teste, compartilhar com `celita` (**Editor**) e `display-frame` (**Viewer**).
   - Logar em `display-frame` e gerar API Key somente leitura (`album.read`, `asset.read`, `asset.view`, `asset.download`).
   - Salvar `IMMICH_URL`, `IMMICH_API_KEY` e `IMMICH_DEFAULT_ALBUM` em `~/.mysecrets/my_secrets.sh` → `homelab-secrets-provisioner` → Vault (`secret/app_echo_hub_production`).
5. **Configurar Apps Mobile (iOS / Android):**
   - Instalar app oficial **Immich** nos celulares (Rogério, Celita).
   - Configurar Server URL (`http://immich.altmeyer.local:2283` ou `https://photos.altmeyer.local`) e ativar **Background Backup** (preferencialmente `Wi-Fi only` + `Charging` para primeira carga).

---

## Fase 5 — Integração com o `homelab-voice-hub` (`echo-photo-proxy`)

1. **Implementar `ImmichPhotoSource` em `services/photo-proxy/`:**
   - Adicionar `httpx` ao `services/photo-proxy/requirements.txt`.
   - Extrair interface `PhotoSource` com duas implementações: `LocalDirectorySource` (atual) e `ImmichAlbumSource` (nova).
   - Adicionar suporte a `?album=<nome>` em `/manifest.json` e `/latest`.
   - Implementar cache persistente de índice (`/cache/immich_index.json`) para resiliência offline.
2. **Testes automatizados (`services/photo-proxy/tests/`):**
   - Mock HTTP da API do Immich (`/api/albums`, `/api/albums/{id}`, `/api/assets/{id}/thumbnail`).
   - Testar renderização JPEG baseline `cyd28_240` e `sq480`, WebP `show5`/`tv4k`, cache hit, eviction ao remover foto do álbum e fallback offline quando o Immich retorna 503/timeout.
3. **Deploy e Validação:**
   - Sincronizar segredos (`make sync-secrets`) e subir `echo-photo-proxy` (`make deploy-with-services`).
   - Validar no `echo-emulator` (macOS), no `cyd-28-desk` (`240×180`) e no `sq480-wall` (`480×480`).
   - Testar fluxo real: adicionar uma foto nova ao álbum `Casa - Porta-Retrato` pelo iPhone e confirmar aparição automática no display dentro do intervalo de `IMMICH_RESCAN_SECONDS`.

---

## Fase 6 — Backups 3-2-1, Observabilidade & Governança

1. **Backups 3-2-1 (`homelab/systems/backups/`):**
   - **TrueNAS Snapshots:** incluir `altmeyer_data/immich` nas tasks Tier 1 (semanal Ter `23:15`, 8 semanas) e `altmeyer_data/immich-cache` na Tier 2 (4 semanas).
   - **ZFS Replication (`pbs-master`):** incluir `altmeyer_data/immich` na task `altmeyer-nas-personal-to-pbs-master` (Ter & Qui `23:30`).
   - **Google One 5 TB (`deploy.sh --target truenas`):** adicionar 6ª Cloud Sync Task `NAS-to-GDrive: immich` (`/mnt/altmeyer_data/immich` → `nas-personal/immich`, Domingo `02:50`, `rclone crypt`, `--max-transfer=700G`).
   - **PBS VM Backup:** incluir VM `303` no job diário de backup Proxmox → `pbs-master`.
2. **Observabilidade (`homelab-vm-image-creator/observability/`):**
   - **Prometheus:** adicionar scrape jobs para `immich.altmeyer.local:9100` (`node_exporter`), `:8081` (Immich API metrics), `:8082` (Immich microservices metrics) e Blackbox HTTP probes em `http://immich.altmeyer.local:2283/api/server/ping` e `http://macmini.altmeyer.local:3003/ping` (`alert_offline: "false"` se o Mac mini puder desligar).
   - **Alertas (`alert.rules`):** `ImmichDown` (2m), `ImmichDiskFull` (>85% no `/opt/immich/pgdata`), `ImmichNfsUnmounted`.
   - **Loki:** Grafana Alloy na VM `303` enviando `systemd-journal` e logs dos containers Docker para `10.10.1.21:3100`.
3. **Documentação Viva (`homelab/systems/immich/`):**
   - Após estabilização em produção, criar `homelab/systems/immich/README.md` (seguindo o padrão ultra-conciso de `homelab/systems/voice-hub/README.md`) apontando para `homelab-immich` como Golden Source e registrar a VM `303` em `homelab/systems/proxmox/runbooks/pve-VMs-disk-summary.md`.
4. **Checklist de Validação Final (Go-Live):**
   - [ ] `GET http://immich.altmeyer.local:2283/api/server/ping` retorna `{"res":"pong"}` e `GET http://macmini.altmeyer.local:3003/ping` retorna `pong` usando `CoreMLExecutionProvider`.
   - [ ] Upload de foto HEIC + vídeo 4K pelo iPhone aparece no TrueNAS em `/mnt/altmeyer_data/immich/library/<user>/<YYYY>/<YYYY-MM>/`.
   - [ ] Foto privada de `rogerio` ou `celita` **não** aparece na conta `display-frame` nem no `echo-photo-proxy`.
   - [ ] Foto adicionada ao álbum `Casa - Porta-Retrato` aparece nos displays ESP32/Echo Show em até 5 min.
   - [ ] Parar `immich-server` por 2 min e confirmar que `echo-photo-proxy` continua servindo fotos do cache sem erro.
   - [ ] Dump do PostgreSQL presente em `/mnt/immich/data/backups/` e teste de restore validado.
   - [ ] Snapshot ZFS, réplica no `pbs-master`, backup PBS da VM `303` e sync Google One 5 TB confirmados sem erros.
