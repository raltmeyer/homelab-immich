# homelab-immich

Golden Source de automação, infraestrutura e operação da stack **Immich** no homelab `altmeyer.local` — com armazenamento ZFS 3-2-1 no `altmeyer-nas`, proxy reverso **Nginx HTTPS (`https://photos.lab.altmeyer.com.br`)** integrado ao wildcard TLS do `homelab-ui`, aceleração nativa **Apple Silicon CoreML** no `rogerios-mac-mini` e consumo multi-usuário seguro pelo `homelab-voice-hub`.

---

## Arquitetura & Topologia

| Componente | Host / IP | Papel |
| :--- | :--- | :--- |
| **VM `303` (`immich`)** | `10.10.1.52/20` (`jupiter`, Tier 0 24/7 — criada no `saturn` e migrada para `jupiter`) | `immich-server`, `immich-nginx`, `immich-postgres` (`VectorChord` em `scsi1` NVMe local `cache=none`), `immich-redis` (`Valkey`) |
| **Armazenamento de Mídia** | `altmeyer-nas` (`10.10.1.54`, VM `204` no `jupiter`) | NFSv4 intra-host: `altmeyer_data/immich` (originais + DB backups, Tier 1 3-2-1) e `altmeyer_data/immich-cache` (thumbs + transcodes regeneráveis) |
| **IA / Machine Learning** | `rogerios-mac-mini` (`macmini.altmeyer.local` / `10.10.1.210:3003`) | `immich-machine-learning` nativo macOS (`uv` + `CoreMLExecutionProvider` + `LaunchAgent`) |
| **Certificados TLS** | `homelab-ui` (`10.10.1.50`, `/options/certificates`) | Wildcard Let's Encrypt `*.lab.altmeyer.com.br` (DNS-01 DigitalOcean) distribuído para `/opt/immich/ssl/` |

### Portas Expostas

| Porta | URL / Uso | Serviço |
| :---: | :--- | :--- |
| **`443/tcp`** | `https://photos.lab.altmeyer.com.br` (LAN, WireGuard, Tailscale) | `immich_nginx` → `immich_server:2283` |
| **`80/tcp`** | Redirect `301` → HTTPS + `/nginx-health` | `immich_nginx` |
| **`2283/tcp`** | `http://immich.altmeyer.local:2283` (acesso LAN interno / `echo-photo-proxy` / debug) | `immich_server` |
| **`8081/tcp`** | Métricas Prometheus API | `immich_server` |
| **`8082/tcp`** | Métricas Prometheus Microservices | `immich_server` |
| **`3003/tcp`** | `http://macmini.altmeyer.local:3003` (ML primário) | `immich-machine-learning` (Mac mini CoreML) |

---

## Divisão de Deploy: Jenkins (VM `303`) vs. Manual no Mac mini

Por segurança (**Zero SSH na conta pessoal macOS**), nenhuma chave SSH do homelab/Vault é instalada no `rogerios-mac-mini`:

| Alvo | Onde Executar | O que Atualiza |
| :--- | :--- | :--- |
| **VM `303` (`10.10.1.52`)** | **Via Jenkins** *(branch `production`)* | Segredos do Vault (`/opt/immich/.env`), `docker-compose.yml`, `versions.env`, configuração Nginx e healthchecks pós-deploy (`verify-vm.sh`). |
| **`rogerios-mac-mini` (CoreML `:3003`)** | **Manual direto no Mac mini** *(Terminal local)* | Código `immich-machine-learning` (mesma tag de `deploy/versions.env`), ambiente Python `uv` (`CoreMLExecutionProvider`), `LaunchAgent` e validação local (`verify-ml.sh`). |

### Instalar / Atualizar o CoreML direto no `rogerios-mac-mini`

```bash
# No Terminal do próprio rogerios-mac-mini (exige `brew install uv` na 1ª vez):
cd ~/dev/raltmeyer/homelab-immich   # ajuste para o caminho do seu clone local
git pull --rebase
bash mac-mini-ml/deploy-ml.sh --local   # ou: make ml-deploy-local
bash mac-mini-ml/verify-ml.sh --local   # ou: make ml-verify-local
```

> **Firewall do macOS:** permita conexões de entrada na porta `3003/tcp` apenas da LAN (`10.10.0.0/20`) ou do IP da VM `303` (`10.10.1.52`).

---

## Comandos Rápidos (`Makefile`)

```bash
# Validação local (zero alteração em produção)
make lint
make provision-dry-run
make migrate-jupiter-dry-run
make ml-deploy-dry-run

# Provisionamento, bootstrap e migração saturn -> jupiter
make provision              # Clona template 9005 -> VM 303 no saturn
make bootstrap              # Configura scsi1 pgdata, Docker, NFSv4 fstab, chrony, node_exporter
make sync-secrets           # ~/.mysecrets + homelab-secrets-provisioner -> /opt/immich/.env (chmod 600)
make sync-certs             # Pull wildcard *.lab.altmeyer.com.br de homelab-ui -> /opt/immich/ssl/
make deploy                 # Sobe stack Immich + Nginx na VM 303
make migrate-jupiter        # Migra VM 303 saturn -> jupiter (scsi0 -> S22SS, scsi1 -> S11NV)

# Operação & Diagnóstico
make verify                 # Healthcheck completo (serviços, mounts, API, HTTPS TLS, Mac mini ML)
make ps                     # Status dos containers na VM 303
make logs SERVICE=immich-server
make restart SERVICE=immich-nginx

# Machine Learning Nativo no Mac mini (CoreML — recomendado rodar localmente no Mac mini)
make ml-deploy-local        # Instala/atualiza localmente no Mac mini (Zero SSH)
make ml-verify-local        # Valida LaunchAgent, :3003/ping e logs CoreML localmente
make ml-deploy              # [Opcional] Deploy via SSH (exige chave SSH configurada no Mac mini)
make ml-verify              # [Opcional] Verify via SSH
make ml-logs                # [Opcional] Tail logs via SSH
make ml-restart             # [Opcional] Reinicia LaunchAgent via SSH
```

---

## CI/CD (`Jenkinsfile` — branch `production`)

O pipeline usa **Build with Parameters** com defaults seguros para pushes automáticos:

- `SYNC_SECRETS = true` — renderiza `/opt/immich/.env` direto do HashiCorp Vault (`secret/app_immich_production`).
- `DEPLOY_IMMICH_VM = true` — sincroniza Compose/Nginx e executa `docker compose up -d`.
- `PULL_IMAGES = false` — força `docker compose pull` quando habilitado manualmente.
- `DEPLOY_MACMINI_ML = false` — **mantenha desabilitado** (sem chave SSH no Mac mini por segurança); instale/atualize manualmente direto no Mac mini com `git pull --rebase && bash mac-mini-ml/deploy-ml.sh --local`.
- `VERIFY_HEALTH = true` — executa `deploy/verify-vm.sh` (e `mac-mini-ml/verify-ml.sh` se `DEPLOY_MACMINI_ML=true`).

---

## Documentação

- **[docs/execution-plan.md](docs/execution-plan.md)** — plano de execução vivo (Fases 0 a 7) e checklist persistente.
- **[docs/operations.md](docs/operations.md)** — runbook de upgrades controlados, TLS, backup/restore PostgreSQL, failover de ML e importação Google Photos (`immich-go`).
- **[docs/immich/README.md](docs/immich/README.md)** — estudo arquitetural original (auditoria, decisões, storage 3-2-1, multi-usuário e `voice-hub`).
