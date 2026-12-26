# Runbook Operacional — `homelab-immich`

Guia prático de operação Day-2 para a stack **Immich** (`VM 303 @ 10.10.1.52`) e motor **CoreML** (`macmini.altmeyer.local @ 10.10.1.210:3003`).

---

## 1. Upgrade Controlado de Versão

Todas as versões são pinadas em [`deploy/versions.env`](../deploy/versions.env) — **nunca** usar `:release` ou `:latest`.

1. **Ler as Release Notes** em `https://github.com/immich-app/immich/releases` (conferir *breaking changes* de `docker-compose.yml`, variáveis `.env` e tag do `postgres:*-vectorchord*`).
2. **Garantir backup recente do banco:** confirmar existência de dump recente em `/mnt/immich/data/backups/immich-db-backup-*.sql.gz` na VM `303`.
3. **Atualizar `deploy/versions.env`** (ex.: `IMMICH_VERSION=v4.x.y` e, se requerido pela release, `IMMICH_POSTGRES_IMAGE` / `IMMICH_VALKEY_IMAGE`).
4. **Aplicar na VM `303`:**
   - Via GitOps/Jenkins: merge para `production` (ou *Build with Parameters* com `DEPLOY_IMMICH_VM=true`, `PULL_IMAGES=true`).
   - Ou manual: `make pull && make verify`.
5. **Alinhar versão do Mac mini ML (CoreML — execução local, Zero SSH):**
   - Por segurança, **não** instalamos chave SSH do homelab/Vault na conta pessoal `raltmeyer` do `rogerios-mac-mini`.
   - No Terminal do próprio `rogerios-mac-mini`, execute:
     ```bash
     cd ~/dev/raltmeyer/homelab-immich   # ajuste para o caminho do seu clone local
     git pull --rebase
     bash mac-mini-ml/deploy-ml.sh --local   # ou: make ml-deploy-local
     bash mac-mini-ml/verify-ml.sh --local   # ou: make ml-verify-local
     ```

---

## 2. Certificados TLS (`*.lab.altmeyer.com.br`)

Os certificados de `https://photos.lab.altmeyer.com.br` são gerados e renovados centralmente no **`homelab-ui`** (`10.10.1.50`) via DNS-01 ACME (DigitalOcean).

- **Via Cockpit (recomendado):** acessar `homelab-ui` → `/options/certificates` → **Renew Wildcard Cert** (se expirando) → **Deploy To... → Immich (`photos.lab.altmeyer.com.br`)**.
- **Via CLI (bootstrap ou contingência):** executar `make sync-certs` (copia `/opt/homelab-ui/ssl/server.{crt,key}` → `/opt/immich/ssl/`, valida `nginx -t` e executa `nginx -s reload`).

---

## 3. Segredos (`Zero Hardcoded Secrets`)

Fluxo obrigatório para adicionar ou rotacionar qualquer parâmetro secreto:

1. Editar `~/.mysecrets/my_secrets.sh` localmente (para `DB_PASSWORD`, usar **apenas `A-Za-z0-9`**, 32+ caracteres).
2. Mapear na biblioteca `app_immich_production` em `~/dev/raltmeyer/homelab-secrets-provisioner/libraries.yaml`.
3. Atualizar o Vault:
   ```bash
   cd ~/dev/raltmeyer/homelab-secrets-provisioner
   ./vault/run_updateVault.sh
   ```
4. Sincronizar com a VM `303`: rodar Jenkins (`SYNC_SECRETS=true`) ou `make sync-secrets`.

---

## 4. Backup & Restore do PostgreSQL (`VectorChord`)

- **Backup automático nativo do Immich:** configurado em *Administration → Settings → Backup Settings* (`02:00`, retenção `14` dumps), gravando `immich-db-backup-*.sql.gz` em `/mnt/immich/data/backups/` (dataset ZFS `altmeyer_data/immich` no TrueNAS → réplica `pbs-master` + Google One 5 TB).
- **Restore em caso de falha do disco local `scsi1` (`/opt/immich/pgdata`):**
  ```bash
  # Na VM 303 (com /opt/immich/pgdata vazio e montado)
  cd /opt/immich
  docker compose --env-file versions.env --env-file .env down -v
  docker compose --env-file versions.env --env-file .env create
  docker start immich_postgres
  sleep 10

  # Restaurar dump mais recente salvo no TrueNAS
  LATEST_DUMP="$(ls -1t /mnt/immich/data/backups/immich-db-backup-*.sql.gz | head -n1)"
  gunzip --stdout "${LATEST_DUMP}" \
    | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
    | docker exec -i immich_postgres psql --dbname=postgres --username=postgres

  docker compose --env-file versions.env --env-file .env up -d
  ```

---

## 5. Failover do Machine Learning (Mac mini Offline)

- **Comportamento padrão (Política A):** se o `rogerios-mac-mini` reiniciar ou ficar offline, uploads, galeria, `photos.lab.altmeyer.com.br` e `echo-photo-proxy` continuam **100% online**. Apenas jobs de CLIP/Faces/OCR ficam enfileirados no Valkey e são processados automaticamente quando o Mac mini voltar.
- **Fallback emergencial CPU na VM `303`:** caso o Mac mini fique fora por vários dias e você queira processar fotos na CPU da VM:
  ```bash
  bash deploy/deploy.sh --profile local-ml-fallback
  ```
  *(Adicionar `http://immich-machine-learning:3003` como 2ª URL em Administration → Machine Learning Settings; depois desligar com `docker compose --profile local-ml-fallback stop immich-machine-learning`.)*

---

## 6. Migração `saturn` → `jupiter`

Após provisionar a VM `303` a partir do template `9005` no `saturn`:

```bash
make migrate-jupiter-dry-run   # Conferir mapeamento scsi0 -> jupiter-S22SS-zfss, scsi1 -> jupiter-S11NV-zfss
make migrate-jupiter           # Executa qm migrate 303 jupiter --with-local-disks --targetstorage ...
```

---

## 7. Importação do Google Photos (Takeout + `immich-go`)

Guia completo e scripts prontos para macOS em:
- **[docs/phase7-google-photos-import.md](phase7-google-photos-import.md)**
- `scripts/google-photos-import/install-immich-go.sh` *(instala `immich-go v0.32.0` em `~/.local/bin/`)*
- `scripts/google-photos-import/import-google-photos.sh` *(wrapper seguro multi-usuário com validação `/api/users/me`, `caffeinate` e prompt oculto de API key)*

```bash
# Dry-run
bash scripts/google-photos-import/import-google-photos.sh \
  --user rogerio@altmeyer.com.br \
  --source /Volumes/NVME500Gb/Media/google-photos-raltmeyer \
  --dry-run

# Importação real (para contas não-admin, adicionar --no-pause-jobs)
bash scripts/google-photos-import/import-google-photos.sh \
  --user rogerio@altmeyer.com.br \
  --source /Volumes/NVME500Gb/Media/google-photos-raltmeyer
```

> **Higiene:** sempre passe **todos** os `takeout-*.zip` na mesma pasta/execução (para cruzar `.json` divididos entre zips) e **revogue imediatamente** a API Key temporária após validar a importação. *(Obs.: no `immich-go v0.32.0`, álbuns são sincronizados automaticamente — não existe flag `--sync-albums`.)*
