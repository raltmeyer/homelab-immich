# Plano de Execução — `homelab-immich`

> **Documento vivo de execução** gravado em `/docs/execution-plan.md` para persistir entre sessões do Antigravity.  
> Baseado no estudo arquitetural em [docs/immich/README.md](immich/README.md) e atualizado com as decisões fechadas de versão, Nginx + TLS (`homelab-ui`), padrão `homelab-voice-hub`, deploy do Mac mini e pipeline Jenkins.

**Última atualização:** 2026-12-29  
**Status Geral:** `Fases 0, 1, 2, 3 e 6 100% concluídas — Immich v4.0.1 + CoreML + Backups 3-2-1 + Observabilidade + Docs Vivas LIVE; Fase 4 (4.1–4.4) e Fase 7 (7.1–7.5 Rogério) concluídas`  
**Branch de produção alvo (CI/CD):** `production` (espelhando `homelab-voice-hub`)

---

## 1. Decisões Consolidadas & Atualizações Técnicas

| Eixo | Decisão Fechada | Detalhes / Observações |
| :--- | :--- | :--- |
| **Versão Pinada do Immich** | **`v4.0.1`** *(release estável de 2026-12-21)* | Controlada em `deploy/versions.env` (VM `303` e `mac-mini-ml` leem a mesma tag). Upgrades futuros serão feitos de forma individual e controlada. |
| **Imagens Base Pinadas** | `ghcr.io/immich-app/immich-server:v4.0.1`<br>`ghcr.io/immich-app/postgres:19-vectorchord1.5.0`<br>`docker.io/valkey/valkey:9@sha256:3add1a336a920ea54770a001ab6feb3da5fceea96a40373a3a2cd469b815f0b7`<br>`nginx:1.27-alpine` | **Atenção (mudança crítica do Immich v2+/v4):** o ponto de montagem de mídia dentro do container `immich-server` mudou de `/usr/src/app/upload` para **`/data`** (`/data/thumbs` e `/data/encoded-video` para sub-mounts separados + `./cache:/cache`). |
| **VM & Host** | **VM `303` (`immich`)** — criada inicialmente a partir do template `9005` no **`saturn`**, e migrada em seguida para o **`jupiter`** (`10.10.1.19`, Tier 0 24/7) | IP `10.10.1.52/20`, `4` vCPU (`x86-64-v2-AES`), `8192 MB` RAM, `scsi0` `40G` OS (`saturn-S22SS-zfss` → `jupiter-S22SS-zfss`, `cache=writeback`) + `scsi1` `32G` NVMe DB (`saturn-S10NV-zfss` → `jupiter-S11NV-zfss`, `cache=none`, IOPS DB). |
| **Reverse Proxy, Portas & Domínio** | **Nginx containerizado na VM `303`** (`:80` → `:443` → **`https://photos.lab.altmeyer.com.br`**) + porta **`:2283` exposta na LAN** (padrão oficial Immich) | Sem usar `web-gateway`. Clientes/celulares (LAN, **WireGuard**, **Tailscale**) usam `https://photos.lab.altmeyer.com.br` (`client_max_body_size 50000M`, `proxy_request_buffering off`, WebSockets, timeouts `600s`). A porta `:2283` permanece acessível na LAN para consumo interno (`echo-photo-proxy`), healthchecks e contingência. |
| **Certificados TLS (Integração `homelab-ui`)** | Reaproveitar o **Wildcard Let's Encrypt `*.lab.altmeyer.com.br`** gerenciado pelo **`homelab-ui`** (`10.10.1.50`) | Zero duplicação de Certbot/ACME! Adicionar **`Immich (photos.lab.altmeyer.com.br)`** no menu **"Deploy To..."** da página `/options/certificates` (`OptionsCertificates.razor` + `CertificateManagementService.cs` + `pipeline/scripts/deploy_immich_certs.sh`), além de `make sync-certs` para bootstrap inicial. |
| **IA / Machine Learning** | **`immich-machine-learning` nativo no `rogerios-mac-mini`** (`macmini.altmeyer.local` / `10.10.1.210:3003`) — **Zero SSH (Opção A)** | Apple Silicon CoreML / Neural Engine via `uv` + `LaunchAgent`, sem Docker e **sem chave SSH do homelab/Vault no Mac mini**. Instalação/upgrades feitos localmente no clone do Mac mini: `git pull --rebase && bash mac-mini-ml/deploy-ml.sh --local`. Fallback CPU opcional atrás do profile `local-ml-fallback` na VM `303`. |
| **Padrão Operacional & CI/CD** | Espelho exato de **`homelab-voice-hub`** (`Makefile`, `deploy/*.sh`, `Jenkinsfile`) com **Build with Parameters** | `Jenkinsfile` na branch `production` (`agent 'jenkins-agent'`, `withVault`) gerencia a VM `303` (`SYNC_SECRETS=true`, `DEPLOY_IMMICH_VM=true`, `VERIFY_HEALTH=true`). O parâmetro `DEPLOY_MACMINI_ML=false` permanece desativado com instrução para executar manualmente direto no Mac mini. |

---

## 2. Mapa de Repositórios Impactados

| Repositório | Escopo das Alterações | Fase |
| :--- | :--- | :---: |
| **`homelab-immich`** *(este repo)* | Estrutura completa: `Makefile`, `Jenkinsfile`, `deploy/` (VM, Compose, Nginx, Vault sync, certs sync, verify), `mac-mini-ml/`, `docs/operations.md`. | Fases 0, 2, 3 |
| **`homelab-dns-updater`** | Adicionar registro `immich` / `photos` (`10.10.1.52`) em `dns_records.yaml` — o `set_dns.tf` gera automaticamente `*.altmeyer.local` (MikroTik + AD) e `*.lab.altmeyer.com.br` (MikroTik). *(Nota: `macmini.altmeyer.local` → `10.10.1.210` já existe na linha 328.)* | Fase 0 |
| **`homelab-secrets-provisioner`** | Criar biblioteca `app_immich_production` em `libraries.yaml` (`IMMICH_DB_PASSWORD`, `IMMICH_DB_USERNAME`, `IMMICH_DB_DATABASE_NAME`, `TZ`) e posteriormente adicionar `IMMICH_URL`, `IMMICH_API_KEY`, `IMMICH_DEFAULT_ALBUM` em `app_echo_hub_production`. | Fases 0, 4 |
| **`homelab-ui`** | Adicionar `pipeline/scripts/deploy_immich_certs.sh`, método `DeployToImmichAsync` em `CertificateManagementService.cs` e nova opção **`Immich (photos.lab.altmeyer.com.br)`** no dropdown *"Deploy To..."* de `OptionsCertificates.razor` (`/options/certificates`). | Fase 3 |
| **`homelab-voice-hub`** | Implementar `ImmichAlbumSource` em `services/photo-proxy/`, testes unitários, variáveis `PHOTO_SOURCE_MODE=immich`, `IMMICH_URL`, `IMMICH_API_KEY`, `IMMICH_DEFAULT_ALBUM` no `Jenkinsfile`/`sync-secrets.sh`. | Fase 5 |
| **`homelab-vm-image-creator`** | Adicionar targets Prometheus (`immich:9100`, `:8081`, `:8082`, Blackbox HTTPS `photos.lab.altmeyer.com.br` + `macmini:3003/ping`) e regras de alerta em `observability/`. | Fase 6 |
| **`homelab`** *(documentação viva)* | Criar `systems/immich/README.md`, atualizar `systems/README.md`, `systems/proxmox/runbooks/pve-VMs-disk-summary.md` e `systems/backups/` (Google One Cloud Sync Task). | Fase 6 |

---

## 3. Estrutura Alvo do Repositório `homelab-immich`

Espelhando `homelab-voice-hub`:

```text
homelab-immich/
├── .gitignore
├── Jenkinsfile                          # CI/CD (branch production): Lint -> Deploy VM 303 -> Deploy Mac mini ML -> Verify
├── Makefile                             # provision, bootstrap, sync-secrets, sync-certs, deploy, ml-deploy, verify, ps, logs
├── README.md                            # Documentação operacional concisa e tabela de portas/comandos
├── deploy/
│   ├── lib.sh                           # Defaults de topologia + helpers SSH (padrão voice-hub)
│   ├── vm.env.example                   # PVE_HOST=jupiter, VM_ID=303, VM_IP=10.10.1.52, disks scsi0+scsi1, MACMINI_HOST
│   ├── versions.env                     # IMMICH_VERSION=v4.0.1 + tags pinadas (Postgres 19-vectorchord1.5.0, Valkey 9, Nginx)
│   ├── .env.example                     # Template sem segredos
│   ├── docker-compose.yml               # immich-server, immich-postgres, immich-valkey, immich-nginx + profile local-ml-fallback
│   ├── config/
│   │   ├── chrony/chrony-local.conf     # NTP LAN consistente com o homelab
│   │   └── nginx/
│   │       └── immich.conf              # Reverse proxy HTTPS photos.lab.altmeyer.com.br (50GB upload, WS, TLS 1.2/1.3)
│   ├── provision-vm.sh                  # Clone template 9005 -> VM 303 no jupiter (2 discos: OS + NVMe pgdata cache=none)
│   ├── bootstrap-vm.sh                  # Disk scsi1 ext4, Docker, NFSv4 fstab, systemd RequiresMountsFor, node_exporter, Alloy
│   ├── sync-secrets.sh                  # homelab-secrets-provisioner / Vault -> /opt/immich/.env (chmod 600)
│   ├── sync-certs.sh                    # Pull inicial /opt/homelab-ui/ssl/server.{crt,key} -> /opt/immich/ssl/ + reload nginx
│   ├── deploy.sh                        # Rsync compose/versions/nginx + docker compose up -d (--dry-run, --pull, --service)
│   └── verify-vm.sh                     # Checks de serviços, mounts NFS/.immich, Postgres, API /ping, HTTPS TLS e Mac mini :3003
├── mac-mini-ml/
│   ├── deploy-ml.sh                     # Instala/atualiza immich-machine-learning na mesma IMMICH_VERSION (uv + CoreML + LaunchAgent)
│   ├── run-immich-ml.sh                 # Wrapper gunicorn/uvicorn (:3003, MODEL_TTL=600, WORKERS=1)
│   ├── com.altmeyer.immich-ml.plist.tmpl# LaunchAgent macOS (RunAtLoad, KeepAlive, logs em ~/Library/Logs/)
│   └── verify-ml.sh                     # Valida launchctl, /ping e CoreMLExecutionProvider nos logs
└── docs/
    ├── execution-plan.md                # Este documento vivo
    ├── operations.md                    # Runbook de upgrades controlados, backup/restore DB e troubleshooting
    └── immich/                          # Estudo arquitetural original (01 a 05)
```

---

## 4. Detalhamento da Integração de Certificados TLS (`homelab-ui` → `immich`)

### Como o `homelab-ui` já funciona hoje (auditado)
1. `homelab-ui` (`10.10.1.50`) executa `pipeline/scripts/renew_wildcard_cert.sh` via `homelab-runner` com ACME **DNS-01** usando `secret/digitalocean_credentials` (`DIGITALOCEAN_TOKEN`) para emitir o certificado wildcard **`*.lab.altmeyer.com.br` + `lab.altmeyer.com.br`**.
2. `CertificateManagementService.cs` persiste o par PEM no MySQL (`TlsCertificates`) e hidrata automaticamente em disco em **`/opt/homelab-ui/ssl/server.crt`** e **`/opt/homelab-ui/ssl/server.key`**.
3. O cockpit **`/options/certificates`** (`OptionsCertificates.razor`) distribui esse certificado para PVE (`deploy_pve_certs.sh`) e K8s (`deploy_k8s_certs.sh`).

### Como integraremos o `immich` (`photos.lab.altmeyer.com.br`)
1. **Novo script no `homelab-ui`**: `pipeline/scripts/deploy_immich_certs.sh` (mesmo padrão de `deploy_pve_certs.sh`; o `homelab-ui/Jenkinsfile` já copia automaticamente todo `pipeline/scripts/*` para `/opt/homelab-ui/scripts/`):
   - Lê `/opt/homelab-ui/ssl/server.{crt,key}`.
   - Envia via `scp` temporário para `raltmeyer@10.10.1.52:/tmp/immich_cert.*` e instala atomicamente em `/opt/immich/ssl/server.crt` (`644`) e `/opt/immich/ssl/server.key` (`600`).
   - Valida `docker exec immich_nginx nginx -t` e recarrega sem downtime com `docker exec immich_nginx nginx -s reload`.
2. **Integração na página `/options/certificates` (`homelab-ui`)**:
   - Adicionar `DeployToImmichAsync()` em `CertificateManagementService.cs`.
   - Adicionar nova opção no dropdown **"Deploy To..."** de `OptionsCertificates.razor` (ao lado de *Proxmox VE Nodes* e *Kubernetes Ingress*): **`Immich (photos.lab.altmeyer.com.br)`** → `StartImmichDeploy` com console de logs em tempo real no mesmo modal.
3. **Bootstrap sem dependência circular (`homelab-immich`)**:
   - `deploy/sync-certs.sh` (`make sync-certs`) copia o certificado ativo diretamente de `raltmeyer@10.10.1.50:/opt/homelab-ui/ssl/server.{crt,key}` para `10.10.1.52:/opt/immich/ssl/` antes do primeiro `make deploy`.
   - O `deploy.sh` valida a presença de `/opt/immich/ssl/server.{crt,key}` antes de subir o Nginx (instruindo `Run make sync-certs` ou usar `/options/certificates` se ainda não existir).
4. **Acesso Remoto (WireGuard + Tailscale)**:
   - DNS MikroTik (`10.10.1.1`) resolve `photos.lab.altmeyer.com.br` → `10.10.1.52`.
   - **WireGuard Mobile** (`UDP :47193` no MikroTik RB3011 — **24/7**) usa `10.10.1.1` como DNS → acessa `https://photos.lab.altmeyer.com.br` com TLS válido a qualquer hora (mesmo no Eco-Mode de fim de semana!).
   - **Tailscale** já possui Split DNS `lab.altmeyer.com.br → 10.10.1.1` → também acessa `https://photos.lab.altmeyer.com.br` com TLS válido. *(Nota: nos fins de semana em Eco-Mode, caso `saturn` / `tailscale-gateway` esteja desligado, o WireGuard nativo do RB3011 ou subnet routing no Mac mini garante continuidade 24/7.)*

---

## 5. Plano Passo a Passo & Checklist Persistente

> **Regra de Governança:** Nenhuma alteração em Proxmox, TrueNAS, Vault, DNS, Jenkins ou VMs de produção será executada sem revisão e aprovação explícita antes de cada fase operacional.

### Fase 0 — Estrutura do Repositório `homelab-immich`, DNS & Segredos
- [x] **0.1** Criar arquivos base no `homelab-immich`: `.gitignore`, `README.md`, `Makefile`, `deploy/lib.sh`, `deploy/vm.env.example`, `deploy/versions.env` (`IMMICH_VERSION=v4.0.1`), `deploy/.env.example`.
- [x] **0.2** Criar `deploy/docker-compose.yml` (v4.0.1 com mounts `/data`, `/data/thumbs`, `/data/encoded-video`, `./cache:/cache`, `postgres:19-vectorchord1.5.0`, `valkey:9`, `immich-nginx` e profile opcional `local-ml-fallback`) + `deploy/config/nginx/immich.conf` + `deploy/config/chrony/chrony-local.conf`.
- [x] **0.3** Criar scripts de ciclo de vida da VM: `deploy/provision-vm.sh` (clone no `saturn` + `--migrate-target` para `jupiter`), `deploy/bootstrap-vm.sh`, `deploy/sync-secrets.sh`, `deploy/sync-certs.sh`, `deploy/deploy.sh`, `deploy/verify-vm.sh`.
- [x] **0.4** Criar automação do Mac mini ML em `mac-mini-ml/`: `deploy-ml.sh`, `run-immich-ml.sh`, `com.altmeyer.immich-ml.plist.tmpl`, `verify-ml.sh`.
- [x] **0.5** Criar `Jenkinsfile` (espelhando `homelab-voice-hub` com *Build with Parameters* e `DEPLOY_MACMINI_ML=false` por padrão) e `docs/operations.md`.
- [x] **0.6** Validar localmente com `make lint`, `docker compose config -q`, `make provision-dry-run`, `make migrate-jupiter-dry-run` e `make ml-deploy-dry-run`.
- [x] **0.7** `homelab-dns-updater/dns_records.yaml` atualizado com `servers_immich` (`immich` + `photos` → `10.10.1.52`, YAML validado). *Pendente apenas commit/push para branch `main` (dispara `Jenkinsfile` → `terraform apply`) ou execução local.*
- [x] **0.8** `sp_IMMICH_DB_PASSWORD` (40 chars alfanuméricos `A-Za-z0-9`) adicionado em `~/.mysecrets/my_secrets.sh`, biblioteca `app_immich_production` adicionada em `homelab-secrets-provisioner/libraries.yaml` e sincronizada no HashiCorp Vault (`secret/data/app_immich_production` criado com sucesso).

### Fase 1 — Storage ZFS & NFSv4 no `altmeyer-nas` (`10.10.1.54`)
- [x] **1.0** Backup prévio da configuração do TrueNAS (`/data/freenas-v1.db` + `/data/pwenc_secret`) salvo em `/mnt/altmeyer_data/truenas-config/pre-immich-phase1-20261224-203423.tar.gz` (`57K`, `chmod 600`) + snapshots `*-nfs.json` e `*-zfs.txt`.
- [x] **1.1** Datasets ZFS criados via `midclt` em `altmeyer_data`:
  - `altmeyer_data/immich` (`compression=lz4`, `atime=off`, `recordsize=1M`)
  - `altmeyer_data/immich-cache` (`compression=lz4`, `atime=off`, `recordsize=128K`)
- [x] **1.2** Estrutura de diretórios e 8 arquivos sentinela `.immich` criados e validados:
  - `/mnt/altmeyer_data/immich/{library,upload,profile,backups}` + `.immich` em cada pasta
  - `/mnt/altmeyer_data/immich-cache/{thumbs,encoded-video}` + `.immich` em cada pasta
- [x] **1.3** 2 exports NFSv4 criados via `midclt` (`id=7` e `id=8`), restritos ao IP `10.10.1.52` (`maproot_user=root`, `maproot_group=root`) e validados via `exportfs -v`.

### Fase 2 — Provisionamento (no `saturn`), Migração (para `jupiter`) & Bootstrap da VM `303` (`immich`)
- [x] **2.1** Revisar saída do `make provision-dry-run` e `make migrate-jupiter-dry-run` — corrigida sintaxe `--targetstorage` de `scsi0:pool` para `source_storage:target_storage` (`saturn-S22SS-zfss:jupiter-S22SS-zfss,saturn-S10NV-zfss:jupiter-S11NV-zfss`) em `deploy/provision-vm.sh`.
- [x] **2.2** VM `303` (`immich`) clonada do template `9005` no `saturn` (`scsi0` `40G` em `saturn-S22SS-zfss` + `scsi1` `32G` em `saturn-S10NV-zfss` `cache=none`, `cpu=x86-64-v2-AES`, `startup=order=3,up=30`), `cloud-init` concluído (kernel `7.0.0-56-generic`), reboot efetuado e SSH ativo em `raltmeyer@10.10.1.52`.
- [x] **2.3** `make bootstrap` executado com sucesso (`/dev/sdb` formatado `ext4` → `/opt/immich/pgdata`, Docker `29.10.2` / Compose `v5.8.1`, `nfs-common`, `chrony`, `prometheus-node-exporter`, `/etc/fstab` NFSv4 e drop-in systemd `RequiresMountsFor=` para `docker.service`).
- [x] **2.4** Mounts persistentes (`/opt/immich/pgdata`, `/mnt/immich/data`, `/mnt/immich/cache`) e sentinelas `.immich` validados na VM `303`.
- [x] **2.5** Live migration `saturn` → **`jupiter`** concluída com `make migrate-jupiter` (**downtime `104 ms`**, duração `15m42s`; `scsi0` + `ide1` em `jupiter-S22SS-zfss`, `scsi1` em `jupiter-S11NV-zfss`).

### Fase 3 — Deploy Immich `v4.0.1`, Nginx + TLS (`homelab-ui`), Mac mini ML & Jenkins CI/CD
- [x] **3.1** `make sync-secrets` executado (Vault / `homelab-secrets-provisioner` → `/opt/immich/.env` `chmod 600`).
- [x] **3.2** Integração de certificados implementada no **`homelab-ui`** (`pipeline/scripts/deploy_immich_certs.sh`, `CertificateManagementService.cs`, nova opção `Immich (photos.lab.altmeyer.com.br)` no dropdown *"Deploy To..."* de `OptionsCertificates.razor` — `dotnet build` com `0 Error(s)`, commit/push na `main`, aguardando promoção para `production` para ativar na UI) e `make sync-certs` executado (`*.lab.altmeyer.com.br`, válido até `2027-02-06`).
- [x] **3.3** `make deploy` executado na VM `303`: `immich_postgres` (`19-vectorchord1.5.0`), `immich_redis` (`valkey:9`), `immich_server` (`v4.0.1`) e `immich_nginx` (`1.27-alpine`) ativos e saudáveis (`1.9 GiB` / `7.2 GiB` RAM).
- [x] **3.4** *(Execução manual local — Opção A Zero SSH no `rogerios-mac-mini`)* `immich-machine-learning` `v4.0.1` rodando nativamente via `LaunchAgent` (`uv run --no-sync python -m immich_ml`). Verificado `pong (HTTP 200)` a partir do MacBook, da VM `303` e de dentro do container `immich_server` (`make verify` 6/6 OK).
- [x] **3.5** Branch `production` criada/enviada no `homelab-immich` e scan disparado no Jenkins (`github-raltmeyer/job/homelab-immich` já descoberto com `HTTP 200`).
- [x] **3.6** `make verify` + testes reais do Mac aprovados: `https://photos.lab.altmeyer.com.br/api/server/ping` (`{"res":"pong"}`, TLS válido), `http://immich.altmeyer.local:2283/api/server/ping` (`{"res":"pong"}`), redirect `301` `:80 → :443` e métricas Prometheus `:8081/:8082` OK.

### Fase 4 — Multi-Usuário, Álbuns Compartilhados & Apps Mobile
- [x] **4.1** Primeiro acesso em `https://photos.lab.altmeyer.com.br` → conta admin `rogerio` criada pelo usuário.
- [x] **4.2** Administração configurada na UI do Immich (`Storage Template`, `Backup Settings`, `Machine Learning` → `http://macmini.altmeyer.local:3003`, `Job Concurrency`).
- [x] **4.3** Contas criadas: `rogerio@altmeyer.com.br` (Admin), `celita@albanus.com.br` e `display-frame@altmeyer.com.br` (conta de serviço).
- [x] **4.4** Álbum `Casa - Porta-Retrato` (`id: e12aeeee-43fb-4d2b-a33c-791a603dcbd3`) criado e compartilhado (`celita`, `display-frame` — **API Key validada `HTTP 200`**). `IMMICH_URL`, `IMMICH_API_KEY` e `IMMICH_DEFAULT_ALBUM` configurados via `~/.mysecrets/my_secrets.sh` + `homelab-secrets-provisioner` → Vault (`secret/data/app_echo_hub_production`). *(Dica: opcionalmente reduzir papel de `display-frame` no álbum de `editor` para `viewer`.)*
- [x] **4.5** Configurar apps iOS/Android apontando para `https://photos.lab.altmeyer.com.br` e validar upload HEIC + vídeo 4K (e testar External Library `:ro` para acervos históricos se desejado).

### Fase 5 — Integração com `homelab-voice-hub` (`echo-photo-proxy`)
> **Migrado para `homelab-voice-hub` em 2026-12-29.** Todos os itens (implementação do `ImmichAlbumSource`, testes unitários, atualização de `Jenkinsfile`/`sync-secrets.sh`, validação nos displays e teste de resiliência offline do cache) foram movidos para [`homelab-voice-hub/docs/todo-immich-integration.md`](file:///Users/raltmeyer/dev/raltmeyer/homelab-voice-hub/docs/todo-immich-integration.md) e listados na seção 5 de [`homelab-voice-hub/docs/todo.md`](file:///Users/raltmeyer/dev/raltmeyer/homelab-voice-hub/docs/todo.md).

### Fase 6 — Backups 3-2-1, Observabilidade & Governança
- [x] **6.1** Backups 3-2-1 configurados e validados:
  - **TrueNAS Snapshots ZFS:** Task ID `15` (`altmeyer_data/immich`, Tier 1, Ter `23:15`, `8` semanas, `auto-weekly-%Y-%m-%d_%H-%M`) e Task ID `16` (`altmeyer_data/immich-cache`, Tier 2, Ter `23:20`, `4` semanas, `auto-media-%Y-%m-%d_%H-%M`).
  - **Réplica ZFS PUSH → `pbs-master`:** Replication Task ID `1` (`altmeyer-nas-personal-to-pbs-master`, Ter & Qui `23:30`) atualizada com `altmeyer_data/immich` + snapshot task ID `15`.
  - **Cloud Sync Google One 5 TB (`rclone crypt`):** Cloud Sync Task ID `6` (`NAS-to-GDrive: immich`, Domingo `02:50`, `nas-personal/immich`, `--max-transfer=700G`) adicionada em `homelab/systems/backups/deploy.sh` e aplicada via `./deploy.sh --target truenas`.
  - **Proxmox PBS (`pbs-master` + `pbs-secondary`):** VM `303` adicionada ao `Week Job` (`backup-e8ebb1af-846b`, Qua `05:00` → storage `pbs-master-weekly`, namespace `weekly` com retenção `5w/2m`; alinhado ao Eco-Mode; banco protegido diariamente via dump nativo do Immich às `02:00` em `/mnt/immich/data/backups/`, já validado com dumps `.sql.gz` diários). GC semanal ativado em `pbs-master` (`thu 04:00`, 1º GC liberou `986 GiB` → `2.98 TiB` livres) e `pbs-secondary` (`tue 06:00`). Documentado em `homelab/systems/backups/README.md`.
- [x] **6.2** Observabilidade configurada e validada (`homelab-observability`, VM `304` @ `10.10.1.21` + Grafana Alloy `v1.23.0` na VM `303`):
  - **Prometheus (6/6 targets `UP`):** `immich.altmeyer.local:9100` (`linux-instances`), `:8081` e `:8082` (`immich-services`), `http://immich.altmeyer.local:2283/api/server/ping` e `http://macmini.altmeyer.local:3003/ping` (`blackbox-http`, Mac mini com `alert_offline: "false"`), `https://photos.lab.altmeyer.com.br/api/server/ping` (`blackbox-ssl`).
  - **Alertas (`alert.rules`, 76 regras válidas):** `ImmichDown`, `ImmichDiskFull` + alertas 3-2-1 existentes (`homelab-backup-collector`, incluindo `immich_nfs_sentinels_missing` para os mounts NFS).
  - **Loki / Alloy:** `deploy/config/alloy/config.alloy` instalado em `/etc/alloy/config.alloy` na VM `303` enviando `immich-docker` + `systemd-journal` para `10.10.1.21:3100` (validado ao vivo).
- [x] **6.3** Validação de backup e integridade concluída: dump mais recente `/mnt/immich/data/backups/immich-db-backup-20261229T020000-v4.0.1-pg19.0.sql.gz` (`327M`) validado com `gzip -t` (`OK`) e cabeçalho SQL PostgreSQL `19.0` íntegro. *(O sub-teste de cache offline do `echo-photo-proxy` foi migrado para `homelab-voice-hub/docs/todo-immich-integration.md`.)*
- [x] **6.4** Documentação viva criada/atualizada em `homelab/systems/`:
  - Criado `homelab/systems/immich/README.md` e `homelab/systems/immich/runbooks/google-photos-import.md` (runbook reutilizável para Fase 7.6).
  - Atualizados `homelab/systems/README.md` e `homelab/systems/proxmox/runbooks/pve-VMs-disk-summary.md` (VM `303` no `jupiter`).

### Fase 7 — Importação do Google Photos para o Immich (`immich-go` — Multi-Usuário)

> **Primeira conta alvo:** `rogerio.altmeyer@gmail.com` (Google Photos) → **`rogerio@altmeyer.com.br`** (Immich).  
> Guia detalhado em [docs/phase7-google-photos-import.md](phase7-google-photos-import.md) • Scripts em `scripts/google-photos-import/`.

- [x] **7.1** Exportar **Google Takeout** (`takeout.google.com`) da conta **`rogerio.altmeyer@gmail.com`** — **7 arquivos `.zip` (`199 GB`)** baixados no NVMe externo (`/Volumes/NVME500Gb/Media/google-photos-raltmeyer/`), que será movido para o `rogerios-mac-mini` para rodar a importação.
- [x] **7.2** `immich-go` instalado, API Key temporária criada na conta **`rogerio@altmeyer.com.br`** e margem de capacidade validada.
- [x] **7.3** `--dry-run` e validação de metadados/EXIF/álbuns concluídos.
- [x] **7.4** Importação completa de `rogerio.altmeyer@gmail.com` → **`rogerio@altmeyer.com.br`** finalizada (`immich-go` + processamento CoreML no Mac mini).
- [x] **7.5** Validação da conta `rogerio@altmeyer.com.br` concluída. *(Lembrete: confirmar revogação da API Key temporária `takeout-import-temp` e limpeza dos `.zip` de staging após validação do 1º ciclo 3-2-1.)*
- [ ] **7.6** *(Multi-usuário — próximas contas)* Repetir o mesmo fluxo parametrizado (7.1–7.5) para as demais contas Google Photos da família (ex.: `celita` → `celita@albanus.com.br`), sempre usando uma API Key temporária gerada na conta destino.

---

## 6. Decisões Finais Alinhadas (Pré-Fase 0)

1. **Jenkins `Build with Parameters`:** `Jenkinsfile` terá parâmetros booleanos granulares:
   - `SYNC_SECRETS` = `true` (padrão)
   - `DEPLOY_IMMICH_VM` = `true` (padrão)
   - `DEPLOY_MACMINI_ML` = **`false`** (padrão — ativável manualmente no Jenkins quando desejar atualizar/reinstalar o ML no `macmini.altmeyer.local`)
   - `VERIFY_HEALTH` = `true` (padrão)
2. **Exposição de portas na VM `303`:** Nginx expõe `:80` (redirect) e `:443` (`https://photos.lab.altmeyer.com.br` com TLS válido), e o `immich-server` mantém a porta padrão **`:2283` acessível na LAN** (sem impacto de performance, mantendo compatibilidade padrão com `echo-photo-proxy`, healthchecks e acesso direto de contingência).
3. **Publicação de Certificados no `homelab-ui`:** confirmado no cockpit `/options/certificates` ([OptionsCertificates.razor](file:///Users/raltmeyer/dev/raltmeyer/homelab-ui/homelab-ui/Components/Pages/Options/OptionsCertificates.razor)), que possui o dropdown **"Deploy To..."** (`Proxmox VE Nodes` e `Kubernetes Ingress`). Adicionaremos **`Immich (photos.lab.altmeyer.com.br)`** no mesmo dropdown seguindo o padrão exato do `homelab-ui`.
